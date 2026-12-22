// ============================================================================
// Day 74 — SystemVerilog Assertions (SVA) Integration with UVM
// ============================================================================
// Core lesson: SVA assertions are bound to the DUT non-invasively, and
// failures are propagated to UVM as errors.
//
// Why `bind`?
//   - NON-INVASIVE: the DUT's RTL is unmodified. Assertions are in a
//     separate module (`dma_sva_checker`), bound to the DUT from the
//     testbench. This works for third-party IP or frozen RTL.
//   - PORTABLE: the same checker module can be bound to any DUT that
//     exposes a `dma_if` port.
//   - REMOVABLE FOR SYNTHESIS: assertion bind files are excluded from
//     synthesis. The DUT is unchanged.
//
// The checker sees the DUT's internal signals through the interface.
// `bind dma_training_dut dma_sva_checker sva_checker(.bus(bus))`
// instantiates `dma_sva_checker` inside `dma_training_dut`, connected
// to the `bus` port (a `dma_if`).
//
// How SVA failures reach UVM:
//   - The checker increments `bus.sva_fail_count` on each assertion failure
//   - `dma_sva_monitor` polls `sva_fail_count` every negedge, and issues
//     a `uvm_error` for each new failure
//   - The test checks `sva_monitor.failure_count == 0` at the end
//
// Fault injection (via plusargs):
//   +TEST_MODE=clean   — clean regression, expects 0 SVA failures
//   +TEST_MODE=faults  — injects protocol violations, expects SVA failures
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

// ---------------------------------------------------------------------------
// Interface (with sva_fail_count + fault injection hooks)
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

    // SVA failure accounting + fault injection
    int unsigned sva_fail_count;
    bit          inj_req_unstable;
    bit          inj_rsp_unstable;
    bit          inj_spurious_rsp;
    bit          inj_reset_req_valid;
endinterface


// ---------------------------------------------------------------------------
// SVA checker (bound to DUT)
// ---------------------------------------------------------------------------
module dma_sva_checker(dma_if bus);
    wire req_fire = bus.req_valid && bus.req_ready;
    wire rsp_fire = bus.rsp_valid && bus.rsp_ready;

    int unsigned outstanding_count;
    int unsigned post_reset_cycles;

    always_ff @(posedge bus.clk or negedge bus.reset_n) begin
        if (!bus.reset_n) begin
            outstanding_count <= 0;
            post_reset_cycles <= 0;
        end else begin
            post_reset_cycles <= post_reset_cycles + 1;
            case ({req_fire, rsp_fire})
                2'b10: outstanding_count <= outstanding_count + 1;
                2'b01: if (outstanding_count > 0) outstanding_count <= outstanding_count - 1;
                default: outstanding_count <= outstanding_count;
            endcase
        end
    end

    // 1. Request stability during backpressure
    property p_request_stable;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        (bus.req_valid && !bus.req_ready) |=>
        (bus.req_valid && $stable({bus.req_id, bus.req_channel, bus.req_src_addr, bus.req_dst_addr, bus.req_length}));
    endproperty
    a_request_stable: assert property (p_request_stable) else begin
        bus.sva_fail_count++;
        $error("[SVA] Request changed while waiting for READY");
    end

    // 2. Response stability during backpressure
    property p_response_stable;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        (bus.rsp_valid && !bus.rsp_ready) |=>
        (bus.rsp_valid && $stable({bus.rsp_id, bus.rsp_channel, bus.rsp_status, bus.rsp_bytes_done}));
    endproperty
    a_response_stable: assert property (p_response_stable) else begin
        bus.sva_fail_count++;
        $error("[SVA] Response changed while waiting for READY");
    end

    // 3. Word-aligned addresses
    property p_address_alignment;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        req_fire |-> (bus.req_src_addr[1:0] == 2'b00 && bus.req_dst_addr[1:0] == 2'b00);
    endproperty
    a_address_alignment: assert property (p_address_alignment) else begin
        bus.sva_fail_count++;
        $error("[SVA] Misaligned address");
    end

    // 4. Word-aligned length
    property p_length_alignment;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        req_fire |-> (bus.req_length[1:0] == 2'b00);
    endproperty
    a_length_alignment: assert property (p_length_alignment) else begin
        bus.sva_fail_count++;
        $error("[SVA] Length not word-aligned");
    end

    // 5. Distinct src/dst
    property p_address_difference;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        req_fire |-> (bus.req_src_addr != bus.req_dst_addr);
    endproperty
    a_address_difference: assert property (p_address_difference) else begin
        bus.sva_fail_count++;
        $error("[SVA] src == dst");
    end

    // 6. Response requires outstanding request
    property p_response_has_outstanding_request;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        rsp_fire |-> (outstanding_count > 0);
    endproperty
    a_response_has_outstanding_request: assert property (p_response_has_outstanding_request) else begin
        bus.sva_fail_count++;
        $error("[SVA] Response without outstanding request");
    end

    // 7. Status vs. bytes_done consistency
    property p_response_status_consistency;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        rsp_fire |->
            ((bus.rsp_status == 2'b00 && bus.rsp_bytes_done > 0) ||
             (bus.rsp_status == 2'b01 && bus.rsp_bytes_done == 0));
    endproperty
    a_response_status_consistency: assert property (p_response_status_consistency) else begin
        bus.sva_fail_count++;
        $error("[SVA] Invalid status/byte-count combination");
    end

    // 8. Known request / response payloads
    property p_request_known;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        bus.req_valid |-> !$isunknown({bus.req_id, bus.req_channel, bus.req_src_addr, bus.req_dst_addr, bus.req_length});
    endproperty
    a_request_known: assert property (p_request_known) else begin
        bus.sva_fail_count++;
        $error("[SVA] Unknown request payload");
    end

    property p_response_known;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        bus.rsp_valid |-> !$isunknown({bus.rsp_id, bus.rsp_channel, bus.rsp_status, bus.rsp_bytes_done});
    endproperty
    a_response_known: assert property (p_response_known) else begin
        bus.sva_fail_count++;
        $error("[SVA] Unknown response payload");
    end

    // 9. Reset-related assertions
    property p_no_request_during_reset;
        @(posedge bus.clk)
        !bus.reset_n |-> (!bus.req_valid);
    endproperty
    a_no_request_during_reset: assert property (p_no_request_during_reset) else begin
        bus.sva_fail_count++;
        $error("[SVA] Request VALID during reset");
    end

    property p_reset_release_idle;
        @(posedge bus.clk) disable iff (bus.reset_n !== 1'b1)
        $rose(bus.reset_n) |-> (!bus.req_valid);
    endproperty
    a_reset_release_idle: assert property (p_reset_release_idle) else begin
        bus.sva_fail_count++;
        $error("[SVA] Request VALID high on reset release");
    end

    // 10. $past-based assertion with reset + history guard
    property p_consecutive_req_unique_id;
        @(posedge bus.clk) disable iff (!bus.reset_n || post_reset_cycles < 2)
        (req_fire && $past(req_fire)) |-> (bus.req_id != $past(bus.req_id));
    endproperty
    a_consecutive_req_unique_id: assert property (p_consecutive_req_unique_id) else begin
        bus.sva_fail_count++;
        $error("[SVA] Consecutive requests reused same ID");
    end

    // Cover properties
    c_request_backpressure: cover property (@(posedge bus.clk) disable iff (!bus.reset_n) bus.req_valid && !bus.req_ready);
    c_response_backpressure: cover property (@(posedge bus.clk) disable iff (!bus.reset_n) bus.rsp_valid && !bus.rsp_ready);
    c_successful_response: cover property (@(posedge bus.clk) disable iff (!bus.reset_n) rsp_fire && bus.rsp_status == 2'b00);
    c_error_response:      cover property (@(posedge bus.clk) disable iff (!bus.reset_n) rsp_fire && bus.rsp_status == 2'b01);
    c_multiple_outstanding: cover property (@(posedge bus.clk) disable iff (!bus.reset_n) outstanding_count >= 2);
endmodule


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
    // 3. Driver (with fault-injection hooks)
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

                do begin
                    @(posedge vif.clk);
                    if (vif.inj_req_unstable && vif.req_valid && !vif.req_ready) begin
                        @(negedge vif.clk);
                        vif.req_length = req.length + 16'd4;
                    end
                end while (vif.req_ready !== 1);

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
        int unsigned req_bp_cycles, rsp_bp_cycles;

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
            forever begin
                @(posedge vif.clk);
                if (vif.reset_n !== 1) continue;

                if (vif.req_valid && !vif.req_ready) req_bp_cycles++;
                if (vif.rsp_valid && !vif.rsp_ready) rsp_bp_cycles++;

                if (vif.req_valid === 1 && vif.req_ready === 1) begin
                    req = dma_request::type_id::create("req");
                    req.id       = vif.req_id;
                    req.channel  = vif.req_channel;
                    req.src_addr = vif.req_src_addr;
                    req.dst_addr = vif.req_dst_addr;
                    req.length   = vif.req_length;
                    req_ap.write(req);
                end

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

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("MONITOR",
                $sformatf("req_bp=%0d rsp_bp=%0d", req_bp_cycles, rsp_bp_cycles),
                UVM_NONE)
        endfunction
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
                return;
            end
            expected_by_id[id] = expected;
            try_match(id);
        endfunction

        function void write_act(dma_response actual);
            int unsigned id = actual.id;
            if (completed_id.exists(id) || actual_by_id.exists(id)) begin
                duplicate_count++;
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
            pass = (expected.id === actual.id) &&
                   (expected.channel === actual.channel) &&
                   (expected.status === actual.status) &&
                   (expected.bytes_done === actual.bytes_done);
            if (pass) matched_count++;
            else begin
                mismatch_count++;
                `uvm_error("SCOREBOARD", $sformatf("Mismatch ID=%0d", id))
            end
            expected_by_id.delete(id);
            actual_by_id.delete(id);
            completed_id[id] = 1;
        endfunction

        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (expected_by_id.num() != 0) `uvm_error("SCOREBOARD", "Unmatched expected")
            if (actual_by_id.num() != 0)   `uvm_error("SCOREBOARD", "Unmatched actual")
            if (mismatch_count != 0)       `uvm_error("SCOREBOARD", "Mismatches detected")
            if (duplicate_count != 0)      `uvm_error("SCOREBOARD", "Duplicates detected")
            `uvm_info("SCOREBOARD",
                $sformatf("Matched=%0d Mismatches=%0d Duplicates=%0d",
                          matched_count, mismatch_count, duplicate_count), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 8. SVA monitor — bridges bus.sva_fail_count to UVM errors
    // -----------------------------------------------------------------------
    class dma_sva_monitor extends uvm_component;
        `uvm_component_utils(dma_sva_monitor)
        virtual dma_if vif;
        int unsigned last_seen_count = 0;
        int unsigned failure_count   = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if)::get(this, "", "vif", vif))
                `uvm_fatal("SVA_MON", "vif missing")
        endfunction

        task run_phase(uvm_phase phase);
            forever begin
                @(negedge vif.clk);
                while (last_seen_count < vif.sva_fail_count) begin
                    last_seen_count++;
                    failure_count++;
                    `uvm_error("SVA_FAILURE",
                        $sformatf("SVA failure #%0d", last_seen_count))
                end
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("SVA_MON",
                $sformatf("Total SVA failures: %0d", failure_count), UVM_NONE)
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
        dma_sva_monitor     sva_monitor;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent       = dma_agent::type_id::create("agent", this);
            ref_model   = dma_reference_model::type_id::create("ref_model", this);
            scoreboard  = dma_scoreboard::type_id::create("scoreboard", this);
            sva_monitor = dma_sva_monitor::type_id::create("sva_monitor", this);
            uvm_config_db#(virtual dma_if)::set(this, "sva_monitor", "vif", agent.vif);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            agent.monitor.req_ap.connect(ref_model.req_export);
            ref_model.expected_ap.connect(scoreboard.expected_export);
            agent.monitor.rsp_ap.connect(scoreboard.actual_export);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 10. Sequence
    // -----------------------------------------------------------------------
    class dma_sva_seq extends uvm_sequence #(dma_request);
        `uvm_object_utils(dma_sva_seq)
        function new(string name = "dma_sva_seq");
            super.new(name);
        endfunction

        task body();
            dma_request req;
            for (int i = 0; i < 8; i++) begin
                req = dma_request::type_id::create($sformatf("req_%0d", i));
                start_item(req);
                req.id       = i;
                req.channel  = i % 4;
                req.length   = (i == 0) ? 0 : i * 16;
                req.src_addr = 32'h1000_0000 + (i * 32'h100);
                req.dst_addr = 32'h2000_0000 + (i * 32'h100);
                finish_item(req);
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 11. Tests
    // -----------------------------------------------------------------------
    class dma_sva_test extends uvm_test;
        `uvm_component_utils(dma_sva_test)
        dma_env env;

        function new(string name = "dma_sva_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_sva_seq seq;
            phase.raise_objection(this);
            wait (env.agent.vif.reset_n === 1'b1);
            seq = dma_sva_seq::type_id::create("seq");
            seq.start(env.agent.sequencer);

            fork
                wait (env.scoreboard.matched_count == 8);
                begin
                    #2000ns;
                    `uvm_fatal("TEST", "Timeout waiting for scoreboard")
                end
            join_any
            disable fork;

            repeat (3) @(negedge env.agent.vif.clk);
            if (env.scoreboard.mismatch_count != 0)
                `uvm_error("TEST", "Mismatches detected")
            if (env.sva_monitor.failure_count != 0)
                `uvm_error("TEST", "SVA failures detected in clean regression")
            if (env.scoreboard.matched_count != 8)
                `uvm_error("TEST", "Incorrect match count")

            `uvm_info("TEST", "Clean SVA regression passed", UVM_LOW)
            phase.drop_objection(this);
        endtask
    endclass

    class dma_sva_fault_test extends uvm_test;
        `uvm_component_utils(dma_sva_fault_test)
        dma_env env;

        function new(string name = "dma_sva_fault_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_sva_seq seq;
            phase.raise_objection(this);
            wait (env.agent.vif.reset_n === 1'b1);
            seq = dma_sva_seq::type_id::create("seq");
            seq.start(env.agent.sequencer);

            fork
                wait (env.scoreboard.matched_count == 8);
                begin
                    #2000ns;
                    `uvm_fatal("FAULT_TEST", "Timeout waiting for scoreboard")
                end
            join_any
            disable fork;

            repeat (3) @(negedge env.agent.vif.clk);
            if (env.sva_monitor.failure_count == 0)
                `uvm_error("FAULT_TEST", "Expected SVA failures, got none")
            else
                `uvm_info("FAULT_TEST",
                    $sformatf("PASS: %0d SVA failures detected", env.sva_monitor.failure_count),
                    UVM_LOW)

            phase.drop_objection(this);
        endtask
    endclass

endpackage


// ---------------------------------------------------------------------------
// DUT (with fault injection)
// ---------------------------------------------------------------------------
module dma_training_dut(dma_if bus);
    typedef struct packed {
        logic [7:0]  id;
        logic [1:0]  channel;
        logic [1:0]  status;
        logic [15:0] bytes_done;
        logic [31:0] due_cycle;
    } response_item_t;

    response_item_t  pending[$];
    integer unsigned cycle_count = 0;

    always @(posedge bus.clk) begin
        response_item_t item;
        integer selected, idx;

        if (!bus.reset_n) begin
            pending.delete();
            cycle_count = 0;
            bus.rsp_valid <= 0; bus.rsp_id <= 0; bus.rsp_channel <= 0;
            bus.rsp_status <= 0; bus.rsp_bytes_done <= 0;
        end else begin
            cycle_count = cycle_count + 1;
            if (bus.req_valid && bus.req_ready) begin
                item.id      = bus.req_id;
                item.channel = bus.req_channel;
                if (bus.req_length == 0) begin
                    item.status = 2'b01; item.bytes_done = 0;
                end else begin
                    item.status = 2'b00; item.bytes_done = bus.req_length;
                end
                case (bus.req_id % 4)
                    0: item.due_cycle = cycle_count + 12;
                    1: item.due_cycle = cycle_count + 3;
                    2: item.due_cycle = cycle_count + 8;
                    3: item.due_cycle = cycle_count + 5;
                    default: item.due_cycle = cycle_count + 4;
                endcase
                pending.push_back(item);
            end

            if (!bus.rsp_valid || bus.rsp_ready) begin
                selected = -1;
                for (idx = 0; idx < pending.size(); idx++)
                    if (selected == -1 && pending[idx].due_cycle <= cycle_count)
                        selected = idx;
                if (selected >= 0) begin
                    item = pending[selected];
                    pending.delete(selected);
                    bus.rsp_valid <= 1;
                    bus.rsp_id <= item.id;
                    bus.rsp_channel <= item.channel;
                    bus.rsp_status <= item.status;
                    bus.rsp_bytes_done <= item.bytes_done;
                end else if (bus.inj_spurious_rsp) begin
                    bus.rsp_valid <= 1;
                    bus.rsp_id <= 8'hFF;
                    bus.rsp_channel <= 2'd0;
                    bus.rsp_status <= 2'b00;
                    bus.rsp_bytes_done <= 16'd16;
                end else begin
                    bus.rsp_valid <= 0;
                end
            end else if (bus.inj_rsp_unstable && bus.rsp_valid && !bus.rsp_ready) begin
                bus.rsp_bytes_done <= bus.rsp_bytes_done + 16'd4;
            end
        end
    end
endmodule


// ---------------------------------------------------------------------------
// Top with TEST_MODE plusarg
// ---------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import dma_uvm_pkg::*;

    logic clk = 0;
    always #5 clk = ~clk;

    dma_if intf(clk);
    dma_training_dut dut(intf);

    integer unsigned ready_cycle = 0;
    string           test_mode   = "clean";

    always @(posedge clk) ready_cycle <= ready_cycle + 1;

    always @(negedge clk) begin
        intf.req_ready = ((ready_cycle % 4) != 0);
        intf.rsp_ready = ((ready_cycle % 6) != 0);
    end

    initial begin
        void'($value$plusargs("TEST_MODE=%s", test_mode));

        intf.reset_n = 0;
        intf.sva_fail_count = 0;
        intf.inj_req_unstable = 0;
        intf.inj_rsp_unstable = 0;
        intf.inj_spurious_rsp = 0;
        intf.inj_reset_req_valid = 0;
        intf.req_valid = 0; intf.req_id = 0; intf.req_channel = 0;
        intf.req_src_addr = 0; intf.req_dst_addr = 0; intf.req_length = 0;

        if (test_mode == "faults") begin
            @(negedge clk);
            intf.inj_reset_req_valid = 1; intf.req_valid = 1;
            @(negedge clk);
            intf.req_valid = 0; intf.inj_reset_req_valid = 0;
        end

        repeat (3) @(negedge clk);
        intf.reset_n = 1;

        if (test_mode == "faults") begin
            #120ns; intf.inj_req_unstable = 1;
            #80ns;  intf.inj_req_unstable = 0;
                    intf.inj_rsp_unstable = 1;
            #80ns;  intf.inj_rsp_unstable = 0;
                    intf.inj_spurious_rsp = 1;
            #40ns;  intf.inj_spurious_rsp = 0;
        end
    end

    initial begin
        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env*", "vif", intf);
        if (test_mode == "faults")
            run_test("dma_sva_fault_test");
        else
            run_test("dma_sva_test");
    end

    initial begin
        #4000ns;
        $fatal(1, "Global watchdog expired");
    end
endmodule

bind dma_training_dut dma_sva_checker sva_checker (.bus(bus));
