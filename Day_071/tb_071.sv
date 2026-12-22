// ============================================================================
// Day 71 — Advanced UVM Scoreboards: In-Order and Out-of-Order Checking
// ============================================================================
// Core lesson: match expected vs actual responses, either in-order or
// out-of-order.
//
// In-order vs out-of-order:
//   IN-ORDER (out_of_order=0):
//     - expected_q + actual_q (FIFO queues)
//     - first expected must match first actual
//     - Simple, but FAILS if the DUT reorders responses
//     - Use when the protocol guarantees ordering
//
//   OUT-OF-ORDER (out_of_order=1):
//     - expected_by_id + actual_by_id (associative arrays)
//     - match by id, regardless of order
//     - More complex, but WORKS for any DUT ordering
//     - Use when the DUT can complete transactions out of order
//       (variable latency, multi-channel DMA, AXI)
//
// This file's DUT has variable latency (even IDs +6, odd IDs +2), so
// responses come out of order. The default is out_of_order=1.
//
// Fault injection (via plusargs):
//   +OOO=0/1          — in-order (0) vs out-of-order (1)
//   +CORRUPT_BYTES=1  — corrupt bytes_done (mismatch)
//   +SUPPRESS_ID2=1   — drop response for ID=2 (timeout)
//   +DUP_ID1=1        — replay response for ID=1 (duplicate)
//   +CORRUPT_CH=1     — flip channel on response (mismatch)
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
    `uvm_analysis_imp_decl(_exp)
    `uvm_analysis_imp_decl(_act)

    // -----------------------------------------------------------------------
    // 1. Transactions
    // -----------------------------------------------------------------------
    class dma_request extends uvm_sequence_item;
        rand bit [1:0]  channel;
        rand bit [31:0] src_addr, dst_addr;
        rand bit [15:0] length;
             bit [7:0]  id;

        constraint c_length    { length inside {[16:256]}; length % 4 == 0; }
        constraint c_alignment { src_addr[1:0] == 0; dst_addr[1:0] == 0; }
        constraint c_address   { src_addr != dst_addr; }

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
                `uvm_fatal("DRV", "vif missing")
        endfunction

        task run_phase(uvm_phase phase);
            dma_request req;
            wait (vif.reset_n === 1'b1);
            @(negedge vif.clk);
            vif.req_valid = 0; vif.req_id = 0; vif.req_channel = 0;
            vif.req_src_addr = 0; vif.req_dst_addr = 0; vif.req_length = 0;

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

                `uvm_info("DMA_DRIVER",
                    $sformatf("Accepted request ID=%0d CH=%0d LEN=%0d",
                              req.id, req.channel, req.length), UVM_MEDIUM)

                @(negedge vif.clk);
                vif.req_valid = 0;
                seq_item_port.item_done();
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 4. Monitor
    // -----------------------------------------------------------------------
    class dma_monitor extends uvm_component;
        `uvm_component_utils(dma_monitor)
        virtual dma_if vif;
        uvm_analysis_port #(dma_request)  req_ap;
        uvm_analysis_port #(dma_response) rsp_ap;
        int unsigned request_count, response_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            req_ap = new("req_ap", this);
            rsp_ap = new("rsp_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if)::get(this, "", "vif", vif))
                `uvm_fatal("MON", "vif missing")
        endfunction

        task run_phase(uvm_phase phase);
            dma_request  req;
            dma_response rsp;
            forever begin
                @(posedge vif.clk);
                if (vif.reset_n !== 1) continue;

                if (vif.req_valid === 1 && vif.req_ready === 1) begin
                    req = dma_request::type_id::create("req");
                    req.id       = vif.req_id;
                    req.channel  = vif.req_channel;
                    req.src_addr = vif.req_src_addr;
                    req.dst_addr = vif.req_dst_addr;
                    req.length   = vif.req_length;
                    request_count++;
                    req_ap.write(req);
                end

                if (vif.rsp_valid === 1 && vif.rsp_ready === 1) begin
                    rsp = dma_response::type_id::create("rsp");
                    rsp.id         = vif.rsp_id;
                    rsp.channel    = vif.rsp_channel;
                    rsp.status     = vif.rsp_status;
                    rsp.bytes_done = vif.rsp_bytes_done;
                    response_count++;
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
    // 6. Reference model (stateless: req → predicted rsp)
    // -----------------------------------------------------------------------
    class dma_reference_model extends uvm_component;
        `uvm_component_utils(dma_reference_model)
        uvm_analysis_imp_req #(dma_request, dma_reference_model) req_export;
        uvm_analysis_port #(dma_response) expected_ap;
        int unsigned prediction_count = 0;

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
                expected.status     = 2'b01;
                expected.bytes_done = 0;
            end else begin
                expected.status     = 2'b00;
                expected.bytes_done = req.length;
            end

            prediction_count++;
            `uvm_info("REF_MODEL",
                $sformatf("Predicted ID=%0d CH=%0d STATUS=%0d BYTES=%0d",
                          expected.id, expected.channel, expected.status, expected.bytes_done),
                UVM_MEDIUM)
            expected_ap.write(expected);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 7. Advanced scoreboard — in-order OR out-of-order
    // -----------------------------------------------------------------------
    class dma_scoreboard extends uvm_component;
        `uvm_component_utils(dma_scoreboard)

        uvm_analysis_imp_exp #(dma_response, dma_scoreboard) expected_export;
        uvm_analysis_imp_act #(dma_response, dma_scoreboard) actual_export;

        // Mode selection:
        //   In-order vs out-of-order:
        //     IN-ORDER (out_of_order=0): expected_q + actual_q (FIFO).
        //       first expected must match first actual. Fails if DUT reorders.
        //     OUT-OF-ORDER (out_of_order=1): expected_by_id + actual_by_id.
        //       match by id, regardless of order. Works for any DUT ordering.
        bit out_of_order = 1;
        time id_timeout_ns = 120ns;

        // In-order storage
        dma_response expected_q[$];
        dma_response actual_q[$];

        // Out-of-order storage
        dma_response expected_by_id[int unsigned];
        dma_response actual_by_id[int unsigned];
        time         pending_since_ns[int unsigned];
        bit          completed_id[int unsigned];
        bit          timed_out_id[int unsigned];

        // Counters
        int unsigned expected_count, actual_count;
        int unsigned matched_count, mismatch_count;
        int unsigned duplicate_count, timeout_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            expected_export = new("expected_export", this);
            actual_export   = new("actual_export", this);
        endfunction

        function void write_exp(dma_response expected);
            int unsigned id = expected.id;
            expected_count++;

            if (completed_id.exists(id) || timed_out_id.exists(id)) begin
                duplicate_count++;
                `uvm_error("SCOREBOARD", $sformatf("Duplicate expected ID=%0d", id))
                return;
            end

            if (out_of_order) begin
                if (expected_by_id.exists(id)) begin
                    duplicate_count++;
                    `uvm_error("SCOREBOARD", $sformatf("Duplicate pending expected ID=%0d", id))
                    return;
                end
                expected_by_id[id]   = expected;
                pending_since_ns[id] = $time;
                try_match_id(id);
            end else begin
                expected_q.push_back(expected);
                compare_in_order();
            end
        endfunction

        function void write_act(dma_response actual);
            int unsigned id = actual.id;
            actual_count++;

            if (completed_id.exists(id)) begin
                duplicate_count++;
                `uvm_error("SCOREBOARD", $sformatf("Duplicate actual ID=%0d", id))
                return;
            end

            if (out_of_order) begin
                if (actual_by_id.exists(id)) begin
                    duplicate_count++;
                    `uvm_error("SCOREBOARD", $sformatf("Duplicate pending actual ID=%0d", id))
                    return;
                end
                actual_by_id[id] = actual;
                try_match_id(id);
            end else begin
                actual_q.push_back(actual);
                compare_in_order();
            end
        endfunction

        function void try_match_id(int unsigned id);
            dma_response expected, actual;
            if (expected_by_id.exists(id) && actual_by_id.exists(id)) begin
                expected = expected_by_id[id];
                actual   = actual_by_id[id];
                compare_pair(expected, actual);
                expected_by_id.delete(id);
                actual_by_id.delete(id);
                pending_since_ns.delete(id);
                completed_id[id] = 1;
            end
        endfunction

        function void compare_in_order();
            dma_response expected, actual;
            while (expected_q.size() > 0 && actual_q.size() > 0) begin
                expected = expected_q.pop_front();
                actual   = actual_q.pop_front();
                compare_pair(expected, actual);
                if (expected.id == actual.id)
                    completed_id[expected.id] = 1;
            end
        endfunction

        function void compare_pair(dma_response expected, dma_response actual);
            bit pass = 1;
            if (expected.id         !== actual.id)         pass = 0;
            if (expected.channel    !== actual.channel)    pass = 0;
            if (expected.status     !== actual.status)     pass = 0;
            if (expected.bytes_done !== actual.bytes_done) pass = 0;

            if (pass) begin
                matched_count++;
                `uvm_info("SCOREBOARD",
                    $sformatf("MATCH ID=%0d CH=%0d STATUS=%0d BYTES=%0d",
                              actual.id, actual.channel, actual.status, actual.bytes_done),
                    UVM_LOW)
            end else begin
                mismatch_count++;
                `uvm_error("SCOREBOARD",
                    $sformatf("MISMATCH EXP: ID=%0d CH=%0d STATUS=%0d BYTES=%0d | ACT: ID=%0d CH=%0d STATUS=%0d BYTES=%0d",
                              expected.id, expected.channel, expected.status, expected.bytes_done,
                              actual.id, actual.channel, actual.status, actual.bytes_done))
            end
        endfunction

        // Per-ID timeout watcher
        task run_phase(uvm_phase phase);
            int unsigned expired_ids[$];
            forever begin
                #10ns;
                expired_ids.delete();
                foreach (expected_by_id[id])
                    if (($time - pending_since_ns[id]) >= id_timeout_ns)
                        expired_ids.push_back(id);
                foreach (expired_ids[i]) begin
                    int unsigned id = expired_ids[i];
                    timeout_count++;
                    timed_out_id[id] = 1;
                    expected_by_id.delete(id);
                    pending_since_ns.delete(id);
                    `uvm_error("SCOREBOARD",
                        $sformatf("TIMEOUT ID=%0d after %0t", id, id_timeout_ns))
                end
            end
        endtask

        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (out_of_order) begin
                if (expected_by_id.num() != 0)
                    `uvm_error("SCOREBOARD", $sformatf("Unmatched expected=%0d", expected_by_id.num()))
                if (actual_by_id.num() != 0)
                    `uvm_error("SCOREBOARD", $sformatf("Unmatched actual=%0d", actual_by_id.num()))
            end else begin
                if (expected_q.size() != 0)
                    `uvm_error("SCOREBOARD", $sformatf("Unmatched expected_q=%0d", expected_q.size()))
                if (actual_q.size() != 0)
                    `uvm_error("SCOREBOARD", $sformatf("Unmatched actual_q=%0d", actual_q.size()))
            end

            `uvm_info("SCOREBOARD", "========== FINAL SCOREBOARD ==========", UVM_NONE)
            `uvm_info("SCOREBOARD", $sformatf("Expected: %0d Actual: %0d", expected_count, actual_count), UVM_NONE)
            `uvm_info("SCOREBOARD", $sformatf("Matched: %0d Mismatches: %0d", matched_count, mismatch_count), UVM_NONE)
            `uvm_info("SCOREBOARD", $sformatf("Duplicates: %0d Timeouts: %0d", duplicate_count, timeout_count), UVM_NONE)
            `uvm_info("SCOREBOARD", "=======================================", UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 8. Environment
    // -----------------------------------------------------------------------
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        bit dual_stream = 0;
        dma_agent           agent0;
        dma_agent           agent1;
        dma_reference_model ref_model;
        dma_scoreboard      scoreboard;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            // Read dual_stream from config_db (set by test before env create)
            void'(uvm_config_db#(bit)::get(this, "", "dual_stream", dual_stream));
            agent0 = dma_agent::type_id::create("agent0", this);
            if (dual_stream)
                agent1 = dma_agent::type_id::create("agent1", this);
            ref_model  = dma_reference_model::type_id::create("ref_model", this);
            scoreboard = dma_scoreboard::type_id::create("scoreboard", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            agent0.monitor.req_ap.connect(ref_model.req_export);
            agent0.monitor.rsp_ap.connect(scoreboard.actual_export);
            if (dual_stream) begin
                agent1.monitor.req_ap.connect(ref_model.req_export);
                agent1.monitor.rsp_ap.connect(scoreboard.actual_export);
            end
            ref_model.expected_ap.connect(scoreboard.expected_export);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 9. Parameterized sequence
    // -----------------------------------------------------------------------
    class dma_request_seq extends uvm_sequence #(dma_request);
        `uvm_object_utils(dma_request_seq)
        int unsigned num_items = 4;
        bit [7:0]    id_offset = 0;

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
                req.id = id_offset + i[7:0];
                `uvm_info("DMA_SEQ",
                    $sformatf("Generated ID=%0d CH=%0d LEN=%0d",
                              req.id, req.channel, req.length), UVM_MEDIUM)
                finish_item(req);
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 10. Tests
    // -----------------------------------------------------------------------
    class dma_base_test extends uvm_test;
        `uvm_component_utils(dma_base_test)
        dma_env env;

        function new(string name = "dma_base_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction
    endclass

    class dma_scoreboard_test extends dma_base_test;
        `uvm_component_utils(dma_scoreboard_test)
        function new(string name = "dma_scoreboard_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            dma_request_seq seq;
            phase.raise_objection(this);
            wait (env.agent0.vif.reset_n === 1'b1);
            env.scoreboard.out_of_order = 1;

            seq = dma_request_seq::type_id::create("seq");
            seq.start(env.agent0.sequencer);

            fork
                wait (env.scoreboard.matched_count == 4);
                begin
                    #1000ns;
                    `uvm_fatal("DMA_TEST", "Timeout waiting for scoreboard matches")
                end
            join_any
            disable fork;
            phase.drop_objection(this);
        endtask
    endclass

    class dma_inorder_test extends dma_base_test;
        `uvm_component_utils(dma_inorder_test)
        function new(string name = "dma_inorder_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            dma_request_seq seq;
            phase.raise_objection(this);
            wait (env.agent0.vif.reset_n === 1'b1);
            env.scoreboard.out_of_order = 0;

            seq = dma_request_seq::type_id::create("seq");
            seq.start(env.agent0.sequencer);

            fork
                wait (env.scoreboard.matched_count == 4);
                begin
                    #1000ns;
                    `uvm_fatal("DMA_TEST", "Timeout waiting for in-order matches")
                end
            join_any
            disable fork;
            phase.drop_objection(this);
        endtask
    endclass

    class dma_dual_stream_test extends uvm_test;
        `uvm_component_utils(dma_dual_stream_test)
        dma_env env;

        function new(string name = "dma_dual_stream_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            // Set dual_stream in config_db BEFORE env create
            uvm_config_db#(bit)::set(this, "env", "dual_stream", 1);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_request_seq seq0, seq1;
            phase.raise_objection(this);
            wait (env.agent0.vif.reset_n === 1'b1);

            seq0 = dma_request_seq::type_id::create("seq0");
            seq0.num_items = 4;
            seq0.id_offset = 0;

            seq1 = dma_request_seq::type_id::create("seq1");
            seq1.num_items = 4;
            seq1.id_offset = 10;

            fork
                seq0.start(env.agent0.sequencer);
                seq1.start(env.agent1.sequencer);
            join

            fork
                wait (env.scoreboard.matched_count == 8);
                begin
                    #1500ns;
                    `uvm_fatal("DMA_TEST", "Timeout waiting for dual-stream matches")
                end
            join_any
            disable fork;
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

    dma_if intf0(clk);
    dma_if intf1(clk);

    bit ooo_latency_mode = 0;
    bit corrupt_bytes    = 0;
    bit suppress_id2     = 0;
    bit inject_dup_id1   = 0;
    bit corrupt_channel  = 0;

    typedef struct packed {
        logic [7:0]  id;
        logic [1:0]  channel;
        logic [1:0]  status;
        logic [15:0] bytes_done;
        logic [31:0] due_cycle;
    } rsp_item_t;

    rsp_item_t pending[$];
    integer unsigned cycle_count = 0;

    assign intf0.req_ready = 1;
    assign intf0.rsp_ready = 1;
    assign intf1.req_ready = 1;
    assign intf1.rsp_ready = 1;

task automatic capture_req(virtual dma_if bus);
    rsp_item_t item;

    if (bus.req_valid && bus.req_ready) begin
        item.id      = bus.req_id;
        item.channel = corrupt_channel ? ~bus.req_channel : bus.req_channel;

        if (bus.req_length == 0) begin
            item.status     = 2'b01;
            item.bytes_done = 0;
        end
        else begin
            item.status     = 2'b00;
            item.bytes_done = corrupt_bytes ?
                              (bus.req_length + 16'd4) :
                              bus.req_length;
        end

        if (ooo_latency_mode && (bus.req_id[0] == 0))
            item.due_cycle = cycle_count + 6;
        else
            item.due_cycle = cycle_count + 2;

        pending.push_back(item);
    end
endtask
  virtual dma_if vif0;
virtual dma_if vif1;
  initial begin
    vif0 = intf0;
    vif1 = intf1;
end

    always @(posedge clk) begin
        rsp_item_t item;
        integer idx, selected;

        if (!intf0.reset_n) begin
            pending.delete();
            cycle_count = 0;
            intf0.rsp_valid <= 0; intf0.rsp_id <= 0; intf0.rsp_channel <= 0;
            intf0.rsp_status <= 0; intf0.rsp_bytes_done <= 0;
            intf1.rsp_valid <= 0; intf1.rsp_id <= 0; intf1.rsp_channel <= 0;
            intf1.rsp_status <= 0; intf1.rsp_bytes_done <= 0;
        end else begin
            cycle_count = cycle_count + 1;
            capture_req(intf0);
            capture_req(intf1);

            if (!intf0.rsp_valid || intf0.rsp_ready) begin
                selected = -1;
                for (idx = 0; idx < pending.size(); idx++)
                    if (selected == -1 && pending[idx].due_cycle <= cycle_count)
                        selected = idx;

                if (selected >= 0) begin
                    item = pending[selected];
                    pending.delete(selected);
                    if (suppress_id2 && item.id == 8'd2) begin
                        intf0.rsp_valid <= 0;
                    end else begin
                        intf0.rsp_valid      <= 1;
                        intf0.rsp_id         <= item.id;
                        intf0.rsp_channel    <= item.channel;
                        intf0.rsp_status     <= item.status;
                        intf0.rsp_bytes_done <= item.bytes_done;
                        if (inject_dup_id1 && item.id == 8'd1) begin
                            item.due_cycle = cycle_count + 3;
                            pending.push_back(item);
                            inject_dup_id1 = 0;
                        end
                    end
                end else begin
                    intf0.rsp_valid <= 0;
                end
            end
        end
    end

    initial begin
        intf0.reset_n = 0; intf0.req_valid = 0; intf0.req_id = 0;
        intf0.req_channel = 0; intf0.req_src_addr = 0;
        intf0.req_dst_addr = 0; intf0.req_length = 0;
        intf1.reset_n = 0; intf1.req_valid = 0; intf1.req_id = 0;
        intf1.req_channel = 0; intf1.req_src_addr = 0;
        intf1.req_dst_addr = 0; intf1.req_length = 0;
        repeat (4) @(negedge clk);
        intf0.reset_n = 1; intf1.reset_n = 1;
    end

    initial begin
        void'($value$plusargs("OOO=%b", ooo_latency_mode));
        void'($value$plusargs("CORRUPT_BYTES=%b", corrupt_bytes));
        void'($value$plusargs("SUPPRESS_ID2=%b", suppress_id2));
        void'($value$plusargs("DUP_ID1=%b", inject_dup_id1));
        void'($value$plusargs("CORRUPT_CH=%b", corrupt_channel));

        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env.agent0", "vif", intf0);
        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env.agent1", "vif", intf1);
     // run_test("dma_base_test");   // +UVM_TESTNAME selects test
     // run_test("dma_scoreboard_test"); 
      run_test("dma_inorder_test");
     // run_test("dma_dual_stream_test"); 
    end

    initial begin
        #2000ns;
        $fatal(1, "Global simulation watchdog expired");
    end
endmodule 
