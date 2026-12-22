// ============================================================================
// Day 73 — Advanced Functional Coverage and Coverage-Driven Verification
// ============================================================================
// Core lesson: covergroups sample stimulus, and coverage-driven verification
// targets unhit bins with directed sequences.
//
// Why uvm_component + explicit analysis_imp instead of uvm_subscriber?
//   uvm_subscriber #(T) provides ONE analysis_export (for one stream).
//   This coverage collector needs TWO streams: requests AND responses.
//   So it extends uvm_component and declares TWO analysis_imp:
//     - uvm_analysis_imp_req #(dma_request,  dma_coverage) req_export
//     - uvm_analysis_imp_rsp #(dma_response, dma_coverage) rsp_export
//   The monitor's req_ap connects to req_export, rsp_ap to rsp_export.
//   Each write_req/write_rsp samples the appropriate covergroup.
//
//   For a single-stream coverage collector, uvm_subscriber #(T) is simpler:
//     class dma_cov extends uvm_subscriber #(dma_request);
//       covergroup cg; ... endgroup
//       function void write(dma_request t); cg.sample(...); endfunction
//     endclass
//     monitor.req_ap.connect(cov.analysis_export);
//
// Coverage closure:
//   The baseline sequence covers 20 transactions (4 channels × 5 lengths).
//   But the 3-way cross (channel × length × status) has 4×5×2 = 40 bins.
//   20 transactions can't hit all 40 — so a TARGETED sequence fills the gaps
//   (CH=3, lengths 0/24/192 → covers the CH3 × status × length bins).
//   This is coverage-driven verification: run baseline, inspect holes, run targeted.
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

// ---------------------------------------------------------------------------
// Interface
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

        // Monitor-derived metadata
        bit [3:0]  outstanding_depth;
        bit        out_of_order;

        `uvm_object_utils_begin(dma_response)
            `uvm_field_int(id,                UVM_ALL_ON)
            `uvm_field_int(channel,           UVM_ALL_ON)
            `uvm_field_int(status,            UVM_ALL_ON)
            `uvm_field_int(bytes_done,        UVM_ALL_ON)
            `uvm_field_int(outstanding_depth, UVM_ALL_ON)
            `uvm_field_int(out_of_order,      UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_response");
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
            vif.req_valid = 0;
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
                @(negedge vif.clk);
                vif.req_valid = 0;
                seq_item_port.item_done();
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 4. Monitor — tracks outstanding depth + reorder
    // -----------------------------------------------------------------------
    class dma_monitor extends uvm_component;
        `uvm_component_utils(dma_monitor)
        virtual dma_if vif;
        uvm_analysis_port #(dma_request)  req_ap;
        uvm_analysis_port #(dma_response) rsp_ap;
        bit [7:0] active_ids[$];

        function new(string name, uvm_component parent);
            super.new(name, parent);
            req_ap = new("req_ap", this);
            rsp_ap = new("rsp_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if)::get(this, "", "vif", vif))
                `uvm_fatal("MONITOR", "vif missing")
        endfunction

        task run_phase(uvm_phase phase);
            dma_request  req;
            dma_response rsp;
            int          found_index;

            forever begin
                @(posedge vif.clk);

                if (vif.reset_n !== 1) begin
                    active_ids.delete();
                    continue;
                end

                // REQUEST
                if (vif.req_valid === 1 && vif.req_ready === 1) begin
                    req = dma_request::type_id::create("req");
                    req.id       = vif.req_id;
                    req.channel  = vif.req_channel;
                    req.src_addr = vif.req_src_addr;
                    req.dst_addr = vif.req_dst_addr;
                    req.length   = vif.req_length;

                    found_index = -1;
                    foreach (active_ids[i])
                        if (active_ids[i] == req.id) found_index = i;
                    if (found_index != -1)
                        `uvm_error("MONITOR", $sformatf("Duplicate outstanding ID=%0d", req.id))
                    else
                        active_ids.push_back(req.id);

                    req_ap.write(req);
                end

                // RESPONSE
                if (vif.rsp_valid === 1 && vif.rsp_ready === 1) begin
                    rsp = dma_response::type_id::create("rsp");
                    rsp.id         = vif.rsp_id;
                    rsp.channel    = vif.rsp_channel;
                    rsp.status     = vif.rsp_status;
                    rsp.bytes_done = vif.rsp_bytes_done;
                    rsp.outstanding_depth = active_ids.size();

                    found_index = -1;
                    foreach (active_ids[i])
                        if (active_ids[i] == rsp.id) found_index = i;

                    if (found_index == -1) begin
                        `uvm_error("MONITOR", $sformatf("Response ID=%0d has no outstanding request", rsp.id))
                        rsp.out_of_order = 0;
                    end else begin
                        rsp.out_of_order = (found_index != 0);
                        active_ids.delete(found_index);
                    end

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
    // 6. Reference model
    // -----------------------------------------------------------------------
    class dma_reference_model extends uvm_component;
        `uvm_component_utils(dma_reference_model)
        uvm_analysis_imp_req #(dma_request, dma_reference_model) req_export;
        uvm_analysis_port #(dma_response) expected_ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            req_export  = new("req_export", this);
            expected_ap = new("expected_ap", this);
        endfunction

        function void write_req(dma_request req);
            dma_response expected = dma_response::type_id::create("expected");
            expected.id      = req.id;
            expected.channel = req.channel;
            if (req.length == 0) begin
                expected.status = 2'b01; expected.bytes_done = 0;
            end else begin
                expected.status = 2'b00; expected.bytes_done = req.length;
            end
            expected_ap.write(expected);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 7. Scoreboard
    // -----------------------------------------------------------------------
    class dma_scoreboard extends uvm_component;
        `uvm_component_utils(dma_scoreboard)
        uvm_analysis_imp_exp #(dma_response, dma_scoreboard) expected_export;
        uvm_analysis_imp_act #(dma_response, dma_scoreboard) actual_export;

        dma_response expected_by_id[int unsigned];
        dma_response actual_by_id[int unsigned];
        bit          completed_id[int unsigned];

        int unsigned matched_count, mismatch_count, duplicate_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            expected_export = new("expected_export", this);
            actual_export   = new("actual_export", this);
        endfunction

        function void write_exp(dma_response expected);
            int unsigned id = expected.id;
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
            bit pass;
            if (!expected_by_id.exists(id) || !actual_by_id.exists(id)) return;
            expected = expected_by_id[id];
            actual   = actual_by_id[id];
            pass = 1;
            if (expected.id         !== actual.id)         pass = 0;
            if (expected.channel    !== actual.channel)    pass = 0;
            if (expected.status     !== actual.status)     pass = 0;
            if (expected.bytes_done !== actual.bytes_done) pass = 0;
            if (pass) begin
                matched_count++;
                `uvm_info("SCOREBOARD", $sformatf("MATCH ID=%0d", id), UVM_LOW)
            end else begin
                mismatch_count++;
                `uvm_error("SCOREBOARD", $sformatf("MISMATCH ID=%0d", id))
            end
            expected_by_id.delete(id);
            actual_by_id.delete(id);
            completed_id[id] = 1;
        endfunction

        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (expected_by_id.num() != 0) `uvm_error("SCOREBOARD", "Unmatched expected")
            if (actual_by_id.num() != 0)   `uvm_error("SCOREBOARD", "Unmatched actual")
            `uvm_info("SCOREBOARD",
                $sformatf("Matched=%0d Mismatches=%0d Duplicates=%0d",
                          matched_count, mismatch_count, duplicate_count), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 8. Coverage — dual-stream, 3-way cross
    // -----------------------------------------------------------------------
    class dma_coverage extends uvm_component;
        `uvm_component_utils(dma_coverage)
        uvm_analysis_imp_req #(dma_request,  dma_coverage) req_export;
        uvm_analysis_imp_rsp #(dma_response, dma_coverage) rsp_export;
        bit [15:0] req_len_by_id[int unsigned];

        covergroup request_cg with function sample(
            bit [1:0]  channel,
            bit [15:0] length,
            bit        src_aligned,
            bit        dst_aligned
        );
            option.per_instance = 1;
            option.goal = 100;
            cp_channel: coverpoint channel {
                bins ch0 = {0}; bins ch1 = {1}; bins ch2 = {2}; bins ch3 = {3};
            }
            cp_length: coverpoint length {
                bins zero     = {0};
                bins short_   = {[1:32]};
                bins medium_  = {[33:64]};
                bins long_    = {[65:128]};
                bins extended = {[129:256]};
                illegal_bins invalid_length = {[257:65535]};
            }
            cp_src_alignment: coverpoint src_aligned { bins a = {1}; bins m = {0}; }
            cp_dst_alignment: coverpoint dst_aligned { bins a = {1}; bins m = {0}; }
            channel_length_cross: cross cp_channel, cp_length;
            alignment_cross:      cross cp_src_alignment, cp_dst_alignment;
        endgroup

        covergroup response_cg with function sample(
            bit [1:0]  channel,
            bit [15:0] req_length,
            bit [1:0]  status,
            bit [15:0] bytes_done,
            bit [3:0]  outstanding_depth,
            bit        out_of_order
        );
            option.per_instance = 1;
            option.goal = 100;
            cp_response_channel: coverpoint channel {
                bins ch0 = {0}; bins ch1 = {1}; bins ch2 = {2}; bins ch3 = {3};
            }
            cp_resp_length: coverpoint req_length {
                bins zero     = {0};
                bins short_   = {[1:32]};
                bins medium_  = {[33:64]};
                bins long_    = {[65:128]};
                bins extended = {[129:256]};
            }
            cp_status: coverpoint status {
                bins success = {0};
                bins error   = {1};
                illegal_bins invalid_status = {[2:3]};
            }
            cp_bytes_done: coverpoint bytes_done {
                bins zero     = {0};
                bins smalll    = {[1:32]};
                bins mediumm   = {[33:64]};
                bins largee    = {[65:128]};
                bins extended = {[129:256]};
                illegal_bins unexpected = {[257:65535]};
            }
            cp_outstanding_depth: coverpoint outstanding_depth {
                bins depth_1   = {1};
                bins depth_2   = {2};
                bins depth_3_4 = {[3:4]};
                bins depth_5_8 = {[5:8]};
                illegal_bins zero = {0};
                illegal_bins excessive = {[9:15]};
            }
            cp_completion_order: coverpoint out_of_order { bins in = {0}; bins ooo = {1}; }
            channel_status_cross:  cross cp_response_channel, cp_status;
            channel_order_cross:   cross cp_response_channel, cp_completion_order;
            depth_order_cross:     cross cp_outstanding_depth, cp_completion_order;
            channel_length_status_cross: cross cp_response_channel, cp_resp_length, cp_status;
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            req_export  = new("req_export", this);
            rsp_export  = new("rsp_export", this);
            request_cg  = new();
            response_cg = new();
        endfunction

        function void write_req(dma_request req);
            bit src_a = (req.src_addr[1:0] == 2'b00);
            bit dst_a = (req.dst_addr[1:0] == 2'b00);
            req_len_by_id[req.id] = req.length;
            request_cg.sample(req.channel, req.length, src_a, dst_a);
        endfunction

        function void write_rsp(dma_response rsp);
            bit [15:0] orig_len = req_len_by_id.exists(rsp.id) ? req_len_by_id[rsp.id] : rsp.bytes_done;
            response_cg.sample(rsp.channel, orig_len, rsp.status, rsp.bytes_done,
                               rsp.outstanding_depth, rsp.out_of_order);
            req_len_by_id.delete(rsp.id);   // FIX: clean up after use
        endfunction

        function void report_phase(uvm_phase phase);
            real req_cov, rsp_cov;
            super.report_phase(phase);
            req_cov = request_cg.get_coverage();
            rsp_cov = response_cg.get_coverage();
            `uvm_info("COVERAGE", "========== COVERAGE REPORT ==========", UVM_NONE)
            `uvm_info("COVERAGE", $sformatf("Request:  %.2f%%", req_cov), UVM_NONE)
            `uvm_info("COVERAGE", $sformatf("Response: %.2f%%", rsp_cov), UVM_NONE)
            `uvm_info("COVERAGE", $sformatf("Ch-Len cross: %.2f%%", request_cg.channel_length_cross.get_coverage()), UVM_NONE)
            `uvm_info("COVERAGE", $sformatf("Ch-Len-Status cross: %.2f%%", response_cg.channel_length_status_cross.get_coverage()), UVM_NONE)
            `uvm_info("COVERAGE", "=====================================", UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 9. Environment
    // -----------------------------------------------------------------------
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        dma_agent           agent;
        dma_reference_model ref_model;
        dma_scoreboard      scoreboard;
        dma_coverage        coverage;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent      = dma_agent::type_id::create("agent", this);
            ref_model  = dma_reference_model::type_id::create("ref_model", this);
            scoreboard = dma_scoreboard::type_id::create("scoreboard", this);
            coverage   = dma_coverage::type_id::create("coverage", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            agent.monitor.req_ap.connect(ref_model.req_export);
            agent.monitor.req_ap.connect(coverage.req_export);
            ref_model.expected_ap.connect(scoreboard.expected_export);
            agent.monitor.rsp_ap.connect(scoreboard.actual_export);
            agent.monitor.rsp_ap.connect(coverage.rsp_export);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 10. Baseline coverage sequence (20 tx)
    // -----------------------------------------------------------------------
    class dma_coverage_seq extends uvm_sequence #(dma_request);
        `uvm_object_utils(dma_coverage_seq)
        function new(string name = "dma_coverage_seq");
            super.new(name);
        endfunction

        task body();
            dma_request req;
            int unsigned len;
            int unsigned src_off, dst_off;
            for (int i = 0; i < 20; i++) begin
                req = dma_request::type_id::create($sformatf("req_%0d", i));
                start_item(req);
                if (!req.randomize()) `uvm_fatal("SEQ", "rand")
                req.id      = i;
                req.channel = i / 5;
                case (i % 5)
                    0: len = 0; 1: len = 16; 2: len = 48;
                    3: len = 80; 4: len = 144;
                    default: len = 16;
                endcase
                req.length = len;
                case (i % 4)
                    0: begin src_off = 0; dst_off = 0; end
                    1: begin src_off = 1; dst_off = 0; end
                    2: begin src_off = 0; dst_off = 2; end
                    3: begin src_off = 1; dst_off = 2; end
                endcase
                req.src_addr = 32'h1000_0000 + (i * 32'h100) + src_off;
                req.dst_addr = 32'h2000_0000 + (i * 32'h100) + dst_off;
                finish_item(req);
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 11. Targeted hole sequence (coverage closure)
    // -----------------------------------------------------------------------
    class dma_targeted_hole_seq extends uvm_sequence #(dma_request);
        `uvm_object_utils(dma_targeted_hole_seq)
        function new(string name = "dma_targeted_hole_seq");
            super.new(name);
        endfunction

        task body();
            dma_request req;
            int unsigned target_lens[3] = '{0, 24, 192};
            for (int i = 0; i < 3; i++) begin
                req = dma_request::type_id::create($sformatf("hole_req_%0d", i));
                start_item(req);
                if (!req.randomize()) `uvm_fatal("SEQ", "rand")
                req.id       = 8'd100 + i[7:0];
                req.channel  = 2'd3;
                req.length   = target_lens[i];
                req.src_addr = 32'h1000_F000 + (i * 32'h100);
                req.dst_addr = 32'h2000_F000 + (i * 32'h100);
                finish_item(req);
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 12. Test
    // -----------------------------------------------------------------------
    class dma_coverage_test extends uvm_test;
        `uvm_component_utils(dma_coverage_test)
        dma_env env;

        function new(string name = "dma_coverage_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_coverage_seq      seq1;
            dma_targeted_hole_seq seq2;
            bit corrupt_rsp_arg = 0;
            bit run_hole_seq_arg = 1;
            int unsigned expected_matches = 23;

            phase.raise_objection(this);
            wait (env.agent.vif.reset_n === 1'b1);

            void'($value$plusargs("CORRUPT_RSP=%b", corrupt_rsp_arg));
            void'($value$plusargs("RUN_HOLE_SEQ=%b", run_hole_seq_arg));
            if (!run_hole_seq_arg) expected_matches = 20;

            seq1 = dma_coverage_seq::type_id::create("seq1");
            seq1.start(env.agent.sequencer);

            if (run_hole_seq_arg) begin
                seq2 = dma_targeted_hole_seq::type_id::create("seq2");
                seq2.start(env.agent.sequencer);
            end

            fork
                wait ((env.scoreboard.matched_count + env.scoreboard.mismatch_count) == expected_matches);
                begin
                    #2000ns;
                    `uvm_fatal("TEST",
                        $sformatf("Timeout waiting for %0d responses", expected_matches))
                end
            join_any
            disable fork;

            if (corrupt_rsp_arg) begin
                if (env.scoreboard.mismatch_count == 0)
                    `uvm_error("TEST", "Expected mismatch on corrupt response, got none")
                else
                    `uvm_info("TEST",
                        "Verified: scoreboard detected corrupt response", UVM_LOW)
            end else begin
                if (env.scoreboard.mismatch_count != 0)
                    `uvm_error("TEST", "Unexpected mismatch detected")
            end
            if (env.scoreboard.duplicate_count != 0)
                `uvm_error("TEST", "Duplicate detected")

            phase.drop_objection(this);
        endtask
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import dma_uvm_pkg::*;

    logic clk = 0;
    always #5 clk = ~clk;

    dma_if intf(clk);

    bit corrupt_rsp = 0;

    typedef struct packed {
        logic [7:0]  id;
        logic [1:0]  channel;
        logic [1:0]  status;
        logic [15:0] bytes_done;
        logic [31:0] due_cycle;
    } response_item_t;

    response_item_t  pending[$];
    integer unsigned cycle_count = 0;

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
            if (intf.req_valid && intf.req_ready) begin
                item.id      = intf.req_id;
                item.channel = intf.req_channel;
                if (intf.req_length == 0) begin
                    item.status = 2'b01; item.bytes_done = 0;
                end else begin
                    item.status = 2'b00;
                    item.bytes_done = (corrupt_rsp && intf.req_id == 8'd7)
                                        ? (intf.req_length + 16'd16)
                                        : intf.req_length;
                end
                case (intf.req_id % 5)
                    0: item.due_cycle = cycle_count + 12;
                    1: item.due_cycle = cycle_count + 3;
                    2: item.due_cycle = cycle_count + 9;
                    3: item.due_cycle = cycle_count + 5;
                    4: item.due_cycle = cycle_count + 11;
                    default: item.due_cycle = cycle_count + 5;
                endcase
                pending.push_back(item);
            end

            if (!intf.rsp_valid || intf.rsp_ready) begin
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

    initial begin
        intf.reset_n = 0;
        intf.req_valid = 0; intf.req_id = 0; intf.req_channel = 0;
        intf.req_src_addr = 0; intf.req_dst_addr = 0; intf.req_length = 0;
        repeat (4) @(negedge clk);
        intf.reset_n = 1;
    end

    initial begin
        void'($value$plusargs("CORRUPT_RSP=%b", corrupt_rsp));
        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env.agent", "vif", intf);
        run_test("dma_coverage_test");
    end

    initial begin
        #4000ns;
        $fatal(1, "Global simulation watchdog expired");
    end
endmodule
