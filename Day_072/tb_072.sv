// ============================================================================
// Day 72 — Advanced UVM Reference Model Design
// ============================================================================
// Core lesson: a STATEFUL reference model tracks in-flight state, not just
// predicts responses.
//
// Why a STATEFUL reference model?
//   A stateless model just predicts (req -> expected rsp). A stateful model
//   also tracks in-flight state, which lets it catch:
//   - DUPLICATE REQUESTS: id already outstanding -> protocol violation
//   - UNKNOWN RESPONSES: id not outstanding -> response with no request
//   - PER-CHANNEL ACCOUNTING: outstanding_count[ch] tracks in-flight per channel
//   - MAX-OUTSTANDING VIOLATIONS: outstanding_count[ch] > limit -> error
//   - RESET CANCELLATION: write_rst() cancels outstanding, counts aborted
//   - LATENCY: accept_time_ns[id] lets us compute response latency
//
// The model has two analysis imports (req, rsp), one reset import, and one
// analysis export (expected_ap). It observes BOTH the request and response
// streams, and publishes expected responses.
//
// Fault injection (plusargs):
//   +CORRUPT_BYTES=1          — corrupt bytes_done on ID=3
//   +UNKNOWN_RSP=1            — emit response with unknown ID=99
//   +MID_RESET=1              — assert reset while requests are pending
//   +MAX_OUTSTANDING=<N>      — per-channel max outstanding limit
//   +DUP_OUTSTANDING_ID=1     — reuse outstanding ID=0 (duplicate request)
//   +REUSE_COMPLETED_ID=1     — reuse completed ID=1 (ID reuse after retirement)
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

// ---------------------------------------------------------------------------
// Interface (with reset + fault injection knobs)
// ---------------------------------------------------------------------------
interface dma_if(input logic clk);
    logic        reset_n;
    logic        req_valid, req_ready;
    logic [7:0]  req_id;
    logic [1:0]  req_channel;
    logic [31:0] req_src_addr, req_dst_addr;
    logic [15:0] req_length;
    logic        rsp_valid, rsp_ready;
    logic [7:0]  rsp_id;
    logic [1:0]  rsp_channel;
    logic [1:0]  rsp_status;
    logic [15:0] rsp_bytes_done;
endinterface


package dma_uvm_pkg;
    import uvm_pkg::*;

    `uvm_analysis_imp_decl(_req)
    `uvm_analysis_imp_decl(_rsp)
    `uvm_analysis_imp_decl(_exp)
    `uvm_analysis_imp_decl(_act)
    `uvm_analysis_imp_decl(_rst)

    // -----------------------------------------------------------------------
    // 1. Transactions
    // -----------------------------------------------------------------------
    class dma_request extends uvm_sequence_item;
        rand bit [7:0]  id;
        rand bit [1:0]  channel;
        rand bit [31:0] src_addr, dst_addr;
        rand bit [15:0] length;

        `uvm_object_utils_begin(dma_request)
            `uvm_field_int(id,       UVM_ALL_ON)
            `uvm_field_int(channel,  UVM_ALL_ON)
            `uvm_field_int(src_addr, UVM_ALL_ON)
            `uvm_field_int(dst_addr, UVM_ALL_ON)
            `uvm_field_int(length,   UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_request");
            super.new(name);
        endfunction
    endclass

    class dma_response extends uvm_sequence_item;
        bit [7:0]  id;
        bit [1:0]  channel;
        bit [1:0]  status;
        bit [15:0] bytes_done;

        `uvm_object_utils_begin(dma_response)
            `uvm_field_int(id,         UVM_ALL_ON)
            `uvm_field_int(channel,    UVM_ALL_ON)
            `uvm_field_int(status,     UVM_ALL_ON)
            `uvm_field_int(bytes_done, UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_response");
            super.new(name);
        endfunction
    endclass

    class dma_reset_event extends uvm_sequence_item;
        int unsigned reset_epoch;
        `uvm_object_utils_begin(dma_reset_event)
            `uvm_field_int(reset_epoch, UVM_ALL_ON)
        `uvm_object_utils_end
        function new(string name = "dma_reset_event");
            super.new(name);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 2. Sequencer
    // -----------------------------------------------------------------------
    class dma_sequencer extends uvm_sequencer #(dma_request);
        `uvm_component_utils(dma_sequencer)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 3. Driver
    // -----------------------------------------------------------------------
    class dma_driver extends uvm_driver #(dma_request);
        `uvm_component_utils(dma_driver)
        virtual dma_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if)::get(this, "", "vif", vif))
                `uvm_fatal("DRIVER", "vif missing")
        endfunction

        task run_phase(uvm_phase phase);
            dma_request req;
            vif.req_valid = 0; vif.req_id = 0; vif.req_channel = 0;
            vif.req_src_addr = 0; vif.req_dst_addr = 0; vif.req_length = 0;
            wait (vif.reset_n === 1);
            forever begin
                seq_item_port.get_next_item(req);
                @(negedge vif.clk);
                vif.req_valid    = 1;
                vif.req_id       = req.id;
                vif.req_channel  = req.channel;
                vif.req_src_addr = req.src_addr;
                vif.req_dst_addr = req.dst_addr;
                vif.req_length   = req.length;
                do @(posedge vif.clk); while (vif.req_ready !== 1);
                `uvm_info("DRIVER",
                    $sformatf("Accepted ID=%0d CH=%0d LEN=%0d",
                              req.id, req.channel, req.length), UVM_MEDIUM)
                @(negedge vif.clk);
                vif.req_valid = 0;
                seq_item_port.item_done();
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 4. Monitor — three analysis ports (req, rsp, reset)
    // -----------------------------------------------------------------------
    class dma_monitor extends uvm_component;
        `uvm_component_utils(dma_monitor)
        virtual dma_if vif;
        uvm_analysis_port #(dma_request)     req_ap;
        uvm_analysis_port #(dma_response)    rsp_ap;
        uvm_analysis_port #(dma_reset_event) reset_ap;
        int unsigned reset_epoch = 0;
        bit          reset_seen  = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            req_ap   = new("req_ap", this);
            rsp_ap   = new("rsp_ap", this);
            reset_ap = new("reset_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if)::get(this, "", "vif", vif))
                `uvm_fatal("MONITOR", "vif missing")
        endfunction

        task run_phase(uvm_phase phase);
            dma_request     req;
            dma_response    rsp;
            dma_reset_event rst;

            forever begin
                @(posedge vif.clk);

                // RESET EVENT
                if (vif.reset_n !== 1) begin
                    if (!reset_seen) begin
                        reset_seen = 1;
                        reset_epoch++;
                        rst = dma_reset_event::type_id::create("rst");
                        rst.reset_epoch = reset_epoch;
                        reset_ap.write(rst);
                        `uvm_info("MONITOR",
                            $sformatf("Reset event published, epoch=%0d", reset_epoch),
                            UVM_LOW)
                    end
                    continue;
                end
                reset_seen = 0;

                // REQUEST
                if (vif.req_valid === 1 && vif.req_ready === 1) begin
                    req = dma_request::type_id::create("req");
                    req.id       = vif.req_id;
                    req.channel  = vif.req_channel;
                    req.src_addr = vif.req_src_addr;
                    req.dst_addr = vif.req_dst_addr;
                    req.length   = vif.req_length;
                    req_ap.write(req);
                end

                // RESPONSE
                if (vif.rsp_valid === 1 && vif.rsp_ready === 1) begin
                    rsp = dma_response::type_id::create("rsp");
                    rsp.id         = vif.rsp_id;
                    rsp.channel    = vif.rsp_channel;
                    rsp.status     = vif.rsp_status;
                    rsp.bytes_done = vif.rsp_bytes_done;
                    rsp_ap.write(rsp);
                end
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 5. Agent
    // -----------------------------------------------------------------------
    class dma_agent extends uvm_agent;
        `uvm_component_utils(dma_agent)
        virtual dma_if vif;
        dma_sequencer sequencer;
        dma_driver    driver;
        dma_monitor   monitor;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if)::get(this, "", "vif", vif))
                `uvm_fatal("AGENT", "vif missing")
            monitor = dma_monitor::type_id::create("monitor", this);
            uvm_config_db#(virtual dma_if)::set(this, "monitor", "vif", vif);
            if (is_active == UVM_ACTIVE) begin
                sequencer = dma_sequencer::type_id::create("sequencer", this);
                driver    = dma_driver::type_id::create("driver", this);
                uvm_config_db#(virtual dma_if)::set(this, "driver", "vif", vif);
            end
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            if (is_active == UVM_ACTIVE)
                driver.seq_item_port.connect(sequencer.seq_item_export);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 6. STATEFUL DMA reference model
    // -----------------------------------------------------------------------
    class dma_reference_model extends uvm_component;
        `uvm_component_utils(dma_reference_model)

        uvm_analysis_imp_req #(dma_request,     dma_reference_model) req_export;
        uvm_analysis_imp_rsp #(dma_response,    dma_reference_model) rsp_export;
        uvm_analysis_imp_rst #(dma_reset_event, dma_reference_model) reset_export;
        uvm_analysis_port    #(dma_response)    expected_ap;

        dma_response outstanding[int unsigned];
        time         accept_time_ns[int unsigned];

        int unsigned accepted_count[4];
        int unsigned completed_count[4];
        int unsigned outstanding_count[4];
        int unsigned cancelled_count[4];
        int unsigned max_outstanding_per_ch[4];

        int unsigned total_predictions = 0;
        int unsigned total_completions = 0;
        int unsigned total_cancelled   = 0;
        int unsigned duplicate_request_count = 0;
        int unsigned unknown_response_count  = 0;
        int unsigned max_outstanding_violation_count = 0;
        int unsigned reset_count = 0;

        time         total_latency_ns = 0;
        time         min_latency_ns   = '1;
        time         max_latency_ns   = 0;
        int unsigned latency_samples  = 0;

        bit [1:0]    cov_channel;
        bit [15:0]   cov_length;
        int unsigned cov_out_depth;

        covergroup dma_cov;
            option.per_instance = 1;
            cp_channel: coverpoint cov_channel {
                bins ch0 = {0}; bins ch1 = {1}; bins ch2 = {2}; bins ch3 = {3};
            }
            cp_length: coverpoint cov_length {
                bins zero  = {0};
                bins smalll = {[16:64]};
                bins med   = {[68:128]};
                bins largee = {[132:256]};
            }
            cp_out_depth: coverpoint cov_out_depth {
                bins d1  = {1}; bins d2 = {2};
                bins d3  = {3}; bins d4p = {[4:$]};
            }
            cx_ch_len_depth: cross cp_channel, cp_length, cp_out_depth;
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            req_export   = new("req_export", this);
            rsp_export   = new("rsp_export", this);
            reset_export = new("reset_export", this);
            expected_ap  = new("expected_ap", this);
            dma_cov      = new();
            for (int i = 0; i < 4; i++) begin
                accepted_count[i]         = 0;
                completed_count[i]        = 0;
                outstanding_count[i]      = 0;
                cancelled_count[i]        = 0;
                max_outstanding_per_ch[i] = 4;
            end
        endfunction

        function void set_max_outstanding_all(int unsigned max_val);
            for (int i = 0; i < 4; i++) max_outstanding_per_ch[i] = max_val;
        endfunction

        function void write_req(dma_request req);
            dma_response expected;
            int unsigned id = req.id;
            int unsigned ch = req.channel;

            // Duplicate detection: ID reused while outstanding
            if (outstanding.exists(id)) begin
                duplicate_request_count++;
                `uvm_error("REF_MODEL",
                    $sformatf("Request ID=%0d reused while outstanding on CH=%0d", id, ch))
                return;
            end

            // Max outstanding violation check
            if (outstanding_count[ch] >= max_outstanding_per_ch[ch]) begin
                max_outstanding_violation_count++;
                `uvm_error("REF_MODEL",
                    $sformatf("Max outstanding exceeded CH=%0d current=%0d max=%0d (ID=%0d)",
                              ch, outstanding_count[ch], max_outstanding_per_ch[ch], id))
            end

            expected = dma_response::type_id::create("expected");
            expected.id      = req.id;
            expected.channel = req.channel;
            if (req.length == 0) begin
                expected.status = 2'b01; expected.bytes_done = 0;
            end else begin
                expected.status = 2'b00; expected.bytes_done = req.length;
            end

            accepted_count[ch]++;
            outstanding_count[ch]++;
            total_predictions++;
            outstanding[id]    = expected;
            accept_time_ns[id] = $time;

            // Coverage sample
            cov_channel   = req.channel;
            cov_length    = req.length;
            cov_out_depth = outstanding_count[ch];
            dma_cov.sample();

            `uvm_info("REF_MODEL",
                $sformatf("PREDICT ID=%0d CH=%0d STATUS=%0d BYTES=%0d (out_ch=%0d)",
                          expected.id, expected.channel, expected.status,
                          expected.bytes_done, outstanding_count[ch]),
                UVM_MEDIUM)
            expected_ap.write(expected);
        endfunction

        function void write_rsp(dma_response actual);
            int unsigned id = actual.id;
            int unsigned ch;
            time         lat;

            // Unknown response detection
            if (!outstanding.exists(id)) begin
                unknown_response_count++;
                `uvm_error("REF_MODEL",
                    $sformatf("Response ID=%0d has no outstanding request", id))
                return;
            end

            ch = outstanding[id].channel;
            if (actual.channel !== outstanding[id].channel) begin
                `uvm_error("REF_MODEL",
                    $sformatf("Channel mismatch ID=%0d exp CH=%0d act CH=%0d",
                              id, outstanding[id].channel, actual.channel))
            end

            // Latency tracking
            if (accept_time_ns.exists(id)) begin
                lat = $time - accept_time_ns[id];
                total_latency_ns += lat;
                if (lat < min_latency_ns) min_latency_ns = lat;
                if (lat > max_latency_ns) max_latency_ns = lat;
                latency_samples++;
                accept_time_ns.delete(id);
            end

            outstanding.delete(id);
            if (outstanding_count[ch] > 0) outstanding_count[ch]--;
            completed_count[ch]++;
            total_completions++;

            `uvm_info("REF_MODEL",
                $sformatf("RETIRED ID=%0d CH=%0d lat=%0t", id, ch, lat), UVM_MEDIUM)
        endfunction

        function void write_rst(dma_reset_event rst);
            int unsigned id;
            int unsigned ch;
            int unsigned ids[$];

            reset_count++;
            foreach (outstanding[id]) ids.push_back(id);
            foreach (ids[i]) begin
                id = ids[i];
                ch = outstanding[id].channel;
                cancelled_count[ch]++;
                if (outstanding_count[ch] > 0) outstanding_count[ch]--;
                total_cancelled++;
            end
            outstanding.delete();
            accept_time_ns.delete();
            for (int i = 0; i < 4; i++) begin
                accepted_count[i]    = 0;
                completed_count[i]   = 0;
                outstanding_count[i] = 0;
            end
            `uvm_info("REF_MODEL",
                $sformatf("RESET epoch=%0d cancelled=%0d", rst.reset_epoch, ids.size()),
                UVM_LOW)
        endfunction

        function void report_phase(uvm_phase phase);
            real avg_lat = (latency_samples > 0) ? (real'(total_latency_ns) / real'(latency_samples)) : 0.0;
            super.report_phase(phase);

            `uvm_info("REF_MODEL", "========== REF MODEL REPORT ==========", UVM_NONE)
            `uvm_info("REF_MODEL", $sformatf("Predictions: %0d Completions: %0d Cancelled: %0d",
                      total_predictions, total_completions, total_cancelled), UVM_NONE)
            `uvm_info("REF_MODEL", $sformatf("Outstanding: %0d Duplicates: %0d Unknown: %0d",
                      outstanding.num(), duplicate_request_count, unknown_response_count), UVM_NONE)
            `uvm_info("REF_MODEL", $sformatf("Max-out violations: %0d", max_outstanding_violation_count), UVM_NONE)
            if (latency_samples > 0)
                `uvm_info("REF_MODEL", $sformatf("Latency (ns): min=%0t avg=%0.2f max=%0t",
                          min_latency_ns, avg_lat, max_latency_ns), UVM_NONE)
            `uvm_info("REF_MODEL", $sformatf("Coverage: %.2f%%", dma_cov.get_inst_coverage()), UVM_NONE)
            `uvm_info("REF_MODEL", "=======================================", UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 7. State-aware scoreboard
    // -----------------------------------------------------------------------
    class dma_scoreboard extends uvm_component;
        `uvm_component_utils(dma_scoreboard)

        uvm_analysis_imp_exp #(dma_response,    dma_scoreboard) expected_export;
        uvm_analysis_imp_act #(dma_response,    dma_scoreboard) actual_export;
        uvm_analysis_imp_rst #(dma_reset_event, dma_scoreboard) reset_export;

        dma_response expected_by_id[int unsigned];
        dma_response actual_by_id[int unsigned];
        bit          completed_id[int unsigned];

        int unsigned expected_count, actual_count, matched_count;
        int unsigned mismatch_count, duplicate_count;
        int unsigned aborted_expected_count, aborted_actual_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            expected_export = new("expected_export", this);
            actual_export   = new("actual_export", this);
            reset_export    = new("reset_export", this);
        endfunction

        function void write_exp(dma_response expected);
            int unsigned id = expected.id;
            expected_count++;
            if (completed_id.exists(id) || expected_by_id.exists(id)) begin
                duplicate_count++;
                `uvm_error("SCOREBOARD", $sformatf("Duplicate expected ID=%0d", id))
                return;
            end
            expected_by_id[id] = expected;
            try_match(id);
        endfunction

        function void write_act(dma_response actual);
            int unsigned id = actual.id;
            actual_count++;
            if (completed_id.exists(id) || actual_by_id.exists(id)) begin
                duplicate_count++;
                `uvm_error("SCOREBOARD", $sformatf("Duplicate actual ID=%0d", id))
                return;
            end
            actual_by_id[id] = actual;
            try_match(id);
        endfunction

        function void try_match(int unsigned id);
            dma_response expected, actual;
            bit pass = 1;
            if (!expected_by_id.exists(id) || !actual_by_id.exists(id)) return;
            expected = expected_by_id[id];
            actual   = actual_by_id[id];

            if (expected.id         !== actual.id)         pass = 0;
            if (expected.channel    !== actual.channel)    pass = 0;
            if (expected.status     !== actual.status)     pass = 0;
            if (expected.bytes_done !== actual.bytes_done) pass = 0;

            if (pass) begin
                matched_count++;
                `uvm_info("SCOREBOARD",
                    $sformatf("MATCH ID=%0d CH=%0d BYTES=%0d",
                              id, actual.channel, actual.bytes_done), UVM_LOW)
            end else begin
                mismatch_count++;
                `uvm_error("SCOREBOARD",
                    $sformatf("MISMATCH ID=%0d EXP CH=%0d STATUS=%0d BYTES=%0d ACT CH=%0d STATUS=%0d BYTES=%0d",
                              id, expected.channel, expected.status, expected.bytes_done,
                              actual.channel, actual.status, actual.bytes_done))
            end

            expected_by_id.delete(id);
            actual_by_id.delete(id);
            completed_id[id] = 1;
        endfunction

        function void write_rst(dma_reset_event rst);
            int unsigned expected_pending = expected_by_id.num();
            int unsigned actual_pending   = actual_by_id.num();
            aborted_expected_count += expected_pending;
            aborted_actual_count   += actual_pending;
            expected_by_id.delete();
            actual_by_id.delete();
            completed_id.delete();
            `uvm_info("SCOREBOARD",
                $sformatf("RESET epoch=%0d exp_aborted=%0d act_aborted=%0d",
                          rst.reset_epoch, expected_pending, actual_pending), UVM_LOW)
        endfunction

        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (expected_by_id.num() != 0)
                `uvm_error("SCOREBOARD", "Unmatched expected remain")
            if (actual_by_id.num() != 0)
                `uvm_error("SCOREBOARD", "Unmatched actual remain")
            `uvm_info("SCOREBOARD", "========== FINAL SCOREBOARD ==========", UVM_NONE)
            `uvm_info("SCOREBOARD", $sformatf("Expected: %0d Actual: %0d", expected_count, actual_count), UVM_NONE)
            `uvm_info("SCOREBOARD", $sformatf("Matched: %0d Mismatches: %0d", matched_count, mismatch_count), UVM_NONE)
            `uvm_info("SCOREBOARD", $sformatf("Duplicates: %0d Aborted: %0d/%0d",
                      duplicate_count, aborted_expected_count, aborted_actual_count), UVM_NONE)
            `uvm_info("SCOREBOARD", "======================================", UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 8. Environment
    // -----------------------------------------------------------------------
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        dma_agent           agent;
        dma_reference_model ref_model;
        dma_scoreboard      scoreboard;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent      = dma_agent::type_id::create("agent", this);
            ref_model  = dma_reference_model::type_id::create("ref_model", this);
            scoreboard = dma_scoreboard::type_id::create("scoreboard", this);
        endfunction

function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);

    // Request monitor sends requests to the reference model
    agent.monitor.req_ap.connect(ref_model.req_export);

    // Reference model generates expected responses for the scoreboard
    ref_model.expected_ap.connect(scoreboard.expected_export);

    // Actual responses are sent to the reference model and scoreboard
    agent.monitor.rsp_ap.connect(ref_model.rsp_export);
    agent.monitor.rsp_ap.connect(scoreboard.actual_export);

    // Reset notifications
    agent.monitor.reset_ap.connect(ref_model.reset_export);
    agent.monitor.reset_ap.connect(scoreboard.reset_export);
endfunction 
      
    endclass


    // -----------------------------------------------------------------------
    // 9. Request sequence
    // -----------------------------------------------------------------------
    class dma_request_seq extends uvm_sequence #(dma_request);
        `uvm_object_utils(dma_request_seq)
        int unsigned num_items = 8;
        bit [7:0]    id_offset = 0;
        bit          force_dup = 0;

        function new(string name = "dma_request_seq");
            super.new(name);
        endfunction

        task body();
            dma_request req;
            for (int i = 0; i < num_items; i++) begin
                req = dma_request::type_id::create($sformatf("req_%0d", i));
                start_item(req);
                if (!req.randomize())
                    `uvm_fatal("DMA_SEQ", "Randomization failed")
                req.id       = (force_dup && i == 2) ? (id_offset + 8'd0) : (id_offset + i[7:0]);
                req.channel  = i % 4;
                req.length   = (i == 0) ? 0 : 16 * (i + 1);
                req.src_addr = 32'h1000_0000 + (i * 32'h100);
                req.dst_addr = 32'h2000_0000 + (i * 32'h100);
                `uvm_info("DMA_SEQ",
                    $sformatf("Generated ID=%0d CH=%0d LEN=%0d",
                              req.id, req.channel, req.length), UVM_MEDIUM)
                finish_item(req);
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 10. Reuse sequence (for Ex7)
    // -----------------------------------------------------------------------
    class dma_reuse_seq extends uvm_sequence #(dma_request);
        `uvm_object_utils(dma_reuse_seq)
        bit [7:0] reuse_id = 8'd1;
        function new(string name = "dma_reuse_seq");
            super.new(name);
        endfunction
        task body();
            dma_request req = dma_request::type_id::create("req_reuse");
            start_item(req);
            if (!req.randomize()) `uvm_fatal("SEQ", "randomize failed")
            req.id       = reuse_id;
            req.channel  = 2'd1;
            req.length   = 16'd64;
            req.src_addr = 32'h1000_8000;
            req.dst_addr = 32'h2000_8000;
            finish_item(req);
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 11. Test
    // -----------------------------------------------------------------------
    class dma_reference_model_test extends uvm_test;
        `uvm_component_utils(dma_reference_model_test)
        dma_env env;

        function new(string name = "dma_reference_model_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_request_seq seq;
            dma_reuse_seq   reuse_seq;
            int unsigned max_out_arg = 4;
            bit          dup_arg     = 0;
            bit          reuse_arg   = 0;

            phase.raise_objection(this);
            wait (env.agent.vif.reset_n === 1'b1);

            void'($value$plusargs("MAX_OUTSTANDING=%d", max_out_arg));
            void'($value$plusargs("DUP_OUTSTANDING_ID=%b", dup_arg));
            void'($value$plusargs("REUSE_COMPLETED_ID=%b", reuse_arg));
            env.ref_model.set_max_outstanding_all(max_out_arg);

            seq = dma_request_seq::type_id::create("seq");
            seq.force_dup = dup_arg;
            seq.start(env.agent.sequencer);

            #200ns;

            // Ex7 — reuse completed ID (wrapped in sequence)
            if (reuse_arg) begin
                reuse_seq = dma_reuse_seq::type_id::create("reuse_seq");
                reuse_seq.reuse_id = 8'd1;
                reuse_seq.start(env.agent.sequencer);
                #100ns;
            end

            phase.drop_objection(this);
        endtask
    endclass

endpackage


// ---------------------------------------------------------------------------
// Top with fault injection
// ---------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import dma_uvm_pkg::*;

    logic clk = 0;
    always #5 clk = ~clk;

    dma_if intf(clk);

    bit corrupt_bytes  = 0;
    bit unknown_rsp    = 0;
    bit mid_reset      = 0;

    typedef struct packed {
        logic [7:0]  id;
        logic [1:0]  channel;
        logic [1:0]  status;
        logic [15:0] bytes_done;
        logic [31:0] due_cycle;
    } response_item_t;

    response_item_t  pending[$];
    integer unsigned cycle_count = 0;
    bit              unknown_rsp_active = 0;

    assign intf.req_ready = 1;
    assign intf.rsp_ready = 1;

    always @(posedge clk) begin
        response_item_t item;
        integer selected, idx;

        if (!intf.reset_n) begin
            pending.delete();
            cycle_count = 0;
            intf.rsp_valid <= 0; intf.rsp_id <= 0; intf.rsp_channel <= 0;
            intf.rsp_status <= 0; intf.rsp_bytes_done <= 0;
        end else begin
            cycle_count = cycle_count + 1;

            // Accept request
            if (intf.req_valid && intf.req_ready) begin
                item.id      = intf.req_id;
                item.channel = intf.req_channel;
                if (intf.req_length == 0) begin
                    item.status = 2'b01; item.bytes_done = 0;
                end else begin
                    item.status = 2'b00;
                    item.bytes_done = (corrupt_bytes && intf.req_id == 8'd3)
                                        ? (intf.req_length + 16'd8)
                                        : intf.req_length;
                end
                case (intf.req_id % 3)
                    0: item.due_cycle = cycle_count + 9;
                    1: item.due_cycle = cycle_count + 2;
                    2: item.due_cycle = cycle_count + 5;
                    default: item.due_cycle = cycle_count + 4;
                endcase
                pending.push_back(item);
            end

            // Select completed response
            if (!unknown_rsp_active && (!intf.rsp_valid || intf.rsp_ready)) begin
                selected = -1;
                for (idx = 0; idx < pending.size(); idx++)
                    if (selected == -1 && pending[idx].due_cycle <= cycle_count)
                        selected = idx;

                if (selected >= 0) begin
                    item = pending[selected];
                    pending.delete(selected);
                    intf.rsp_valid <= 1;
                    intf.rsp_id <= item.id;
                    intf.rsp_channel <= item.channel;
                    intf.rsp_status <= item.status;
                    intf.rsp_bytes_done <= item.bytes_done;
                end else begin
                    intf.rsp_valid <= 0;
                end
            end
        end
    end

    // Unknown response injection
    initial begin
        wait (intf.reset_n === 1'b1);
        if (unknown_rsp) begin
            #140ns;
            @(negedge clk);
            unknown_rsp_active = 1;
            intf.rsp_valid <= 1;
            intf.rsp_id <= 8'd99;
            intf.rsp_channel <= 2'd2;
            intf.rsp_status <= 2'b00;
            intf.rsp_bytes_done <= 16'd32;
            @(negedge clk);
            intf.rsp_valid <= 0;
            unknown_rsp_active = 0;
        end
    end

    // Reset generation (with optional mid-flight reset)
    initial begin
        intf.reset_n = 0;
        intf.req_valid = 0; intf.req_id = 0; intf.req_channel = 0;
        intf.req_src_addr = 0; intf.req_dst_addr = 0; intf.req_length = 0;
        repeat (4) @(negedge clk);
        intf.reset_n = 1;
        if (mid_reset) begin
            #75ns;
            @(negedge clk);
            intf.reset_n = 0;
            repeat (3) @(negedge clk);
            intf.reset_n = 1;
        end
    end

    initial begin
        void'($value$plusargs("CORRUPT_BYTES=%b", corrupt_bytes));
        void'($value$plusargs("UNKNOWN_RSP=%b",   unknown_rsp));
        void'($value$plusargs("MID_RESET=%b",     mid_reset));
        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env.agent", "vif", intf);
        run_test("dma_reference_model_test");
    end

    initial begin
        #2000ns;
        $fatal(1, "Global simulation watchdog expired");
    end
endmodule
