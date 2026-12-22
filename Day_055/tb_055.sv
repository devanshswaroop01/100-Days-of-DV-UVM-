// ============================================================================
// Day 55 — Multiple TLM Connections and Fan-Out in UVM
// ============================================================================
// Core lesson: ONE analysis_port fans out to THREE independent subscribers.
//
// Why one FIFO PER SUBSCRIBER:
//   - analysis_port.write() is a PUSH (non-blocking broadcast)
//   - get_peek_port.get()  is a PULL (blocking)
//   - Without a FIFO, the push has nowhere to go, and the pull has nothing
//     to pull from
//   - The FIFO is the adapter: analysis_export (push side) → get_peek_export
//     (pull side)
//
// Topology:
//   monitor.analysis_port ──┬──> scoreboard_fifo ──> scoreboard.get_port
//                           ├──> coverage_fifo   ──> coverage.get_port
//                           └──> protocol_fifo   ──> protocol_checker.get_port
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package day55_tlm_pkg;
    import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // 1. Transaction
    // -----------------------------------------------------------------------
    class dma_transaction extends uvm_sequence_item;
        rand int unsigned txn_id;
        rand bit [1:0]    channel;
        rand bit [31:0]   src_addr, dst_addr;
        rand int unsigned length;

        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_int(txn_id,   UVM_ALL_ON)
            `uvm_field_int(channel,  UVM_ALL_ON)
            `uvm_field_int(src_addr, UVM_ALL_ON)
            `uvm_field_int(dst_addr, UVM_ALL_ON)
            `uvm_field_int(length,   UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_transaction");
            super.new(name);
        endfunction

        function string convert2string();
            return $sformatf("ID=%0d CH=%0d SRC=0x%08h DST=0x%08h LEN=%0d",
                             txn_id, channel, src_addr, dst_addr, length);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 2. Monitor — one analysis_port, publishes 6 transactions
    // -----------------------------------------------------------------------
    class dma_monitor extends uvm_monitor;
        `uvm_component_utils(dma_monitor)
        uvm_analysis_port #(dma_transaction) analysis_port;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            analysis_port = new("analysis_port", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            `uvm_info("MON", "Monitor started", UVM_MEDIUM)
            for (int i = 0; i < 6; i++) begin
                #10ns;
                tr = dma_transaction::type_id::create($sformatf("tr_%0d", i));
                tr.txn_id   = i;
                tr.channel  = i % 4;
                tr.src_addr = 32'h1000_0000 + (i * 32'h100);
                tr.dst_addr = 32'h2000_0000 + (i * 32'h100);
                tr.length   = (i + 1) * 16;
                `uvm_info("MON", $sformatf("@%0t publish: %s",
                          $time, tr.convert2string()), UVM_MEDIUM)
                analysis_port.write(tr);   // broadcast to all 3 FIFOs
            end
            `uvm_info("MON", "Monitor done", UVM_MEDIUM)
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 3. Scoreboard subscriber — ordering check
    // -----------------------------------------------------------------------
    class dma_scoreboard extends uvm_component;
        `uvm_component_utils(dma_scoreboard)
        uvm_get_peek_port #(dma_transaction) get_port;
        int unsigned received_count, matched_count, error_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            get_port = new("get_port", this);
            received_count = 0;
            matched_count  = 0;
            error_count    = 0;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            `uvm_info("SCB", "Scoreboard started", UVM_MEDIUM)
            repeat (6) begin
                get_port.get(tr);
                received_count++;
                `uvm_info("SCB", $sformatf("@%0t recv: %s",
                          $time, tr.convert2string()), UVM_MEDIUM)
                if (tr.txn_id == (received_count - 1)) begin
                    matched_count++;
                    `uvm_info("SCB", $sformatf("PASS ID %0d", tr.txn_id), UVM_LOW)
                end else begin
                    error_count++;
                    `uvm_error("SCB", $sformatf("Unexpected ID %0d", tr.txn_id))
                end
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("SCB_REPORT",
                $sformatf("Received=%0d Matched=%0d Errors=%0d",
                          received_count, matched_count, error_count), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 4. Coverage subscriber — covergroup on channel × length
    // -----------------------------------------------------------------------
    class dma_coverage extends uvm_component;
        `uvm_component_utils(dma_coverage)
        uvm_get_peek_port #(dma_transaction) get_port;
        int unsigned received_count;
        bit [1:0]    sampled_channel;
        int unsigned sampled_length;

        covergroup dma_cg;
            option.per_instance = 1;
            cp_channel: coverpoint sampled_channel {
                bins ch[] = {[0:3]};
            }
            cp_length: coverpoint sampled_length {
                bins short_  = {[1:32]};
                bins medium_ = {[33:64]};
                bins long_   = {[65:128]};
                bins ext_    = {[129:256]};
            }
            channel_x_length: cross cp_channel, cp_length;
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            dma_cg = new();
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            get_port = new("get_port", this);
            received_count = 0;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            `uvm_info("COV", "Coverage started", UVM_MEDIUM)
            repeat (6) begin
                get_port.get(tr);
                received_count++;
                sampled_channel = tr.channel;
                sampled_length  = tr.length;
                dma_cg.sample();
                `uvm_info("COV", $sformatf("@%0t sample ID=%0d CH=%0d LEN=%0d",
                          $time, tr.txn_id, tr.channel, tr.length), UVM_MEDIUM)
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("COV_REPORT",
                $sformatf("Samples=%0d Coverage=%0.2f%%",
                          received_count, dma_cg.get_inst_coverage()), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 5. Protocol checker subscriber — 2 rules (channel range is vacuous
    //    because channel is 2 bits; removed)
    // -----------------------------------------------------------------------
    class dma_protocol_checker extends uvm_component;
        `uvm_component_utils(dma_protocol_checker)
        uvm_get_peek_port #(dma_transaction) get_port;
        int unsigned received_count, protocol_errors;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            get_port = new("get_port", this);
            received_count  = 0;
            protocol_errors = 0;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            `uvm_info("PROTO", "Protocol checker started", UVM_MEDIUM)
            repeat (6) begin
                get_port.get(tr);
                received_count++;

                // Rule 1: length non-zero
                if (tr.length == 0) begin
                    protocol_errors++;
                    `uvm_error("PROTO", $sformatf("Zero-length ID=%0d", tr.txn_id))
                end

                // Rule 2: src != dst
                if (tr.src_addr == tr.dst_addr) begin
                    protocol_errors++;
                    `uvm_error("PROTO", $sformatf("src==dst ID=%0d", tr.txn_id))
                end

                `uvm_info("PROTO", $sformatf("@%0t checked ID=%0d",
                          $time, tr.txn_id), UVM_MEDIUM)
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("PROTO_REPORT",
                $sformatf("Checked=%0d Errors=%0d",
                          received_count, protocol_errors), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 6. Environment — fan-out: 1 port → 3 FIFOs → 3 subscribers
    // -----------------------------------------------------------------------
    class dma_fanout_env extends uvm_env;
        `uvm_component_utils(dma_fanout_env)

        dma_monitor          monitor;
        dma_scoreboard       scoreboard;
        dma_coverage         coverage;
        dma_protocol_checker protocol_checker;

        uvm_tlm_analysis_fifo #(dma_transaction) scoreboard_fifo;
        uvm_tlm_analysis_fifo #(dma_transaction) coverage_fifo;
        uvm_tlm_analysis_fifo #(dma_transaction) protocol_fifo;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            monitor          = dma_monitor::type_id::create("monitor", this);
            scoreboard       = dma_scoreboard::type_id::create("scoreboard", this);
            coverage         = dma_coverage::type_id::create("coverage", this);
            protocol_checker = dma_protocol_checker::type_id::create("protocol_checker", this);
            scoreboard_fifo  = new("scoreboard_fifo", this);
            coverage_fifo    = new("coverage_fifo", this);
            protocol_fifo    = new("protocol_fifo", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);

            // FAN-OUT: one analysis_port → three analysis FIFOs.
            // Each FIFO buffers for its own subscriber (push/pull adapter).
            monitor.analysis_port.connect(scoreboard_fifo.analysis_export);
            monitor.analysis_port.connect(coverage_fifo.analysis_export);
            monitor.analysis_port.connect(protocol_fifo.analysis_export);

            // Each subscriber pulls from its own FIFO.
            scoreboard.get_port.connect(scoreboard_fifo.get_peek_export);
            coverage.get_port.connect(coverage_fifo.get_peek_export);
            protocol_checker.get_port.connect(protocol_fifo.get_peek_export);

            `uvm_info("ENV", "Fan-out: 1 port -> 3 FIFOs -> 3 subscribers", UVM_LOW)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 7. Test
    // -----------------------------------------------------------------------
    class dma_fanout_test extends uvm_test;
        `uvm_component_utils(dma_fanout_test)
        dma_fanout_env env;

        function new(string name = "dma_fanout_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_fanout_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            phase.raise_objection(this);
            `uvm_info("TEST", "Day 55 fan-out test started", UVM_LOW)
            #100ns;
            `uvm_info("TEST", "Day 55 fan-out test completed", UVM_LOW)
            phase.drop_objection(this);
        endtask
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import day55_tlm_pkg::*;
    initial begin
        run_test("dma_fanout_test");
    end
endmodule
