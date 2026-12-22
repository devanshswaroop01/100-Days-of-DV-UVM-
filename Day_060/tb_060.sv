// ============================================================================
// Day 60 — UVM TLM Integration Mini-Project: Multi-Subscriber DMA Pipeline
// ============================================================================
// Core lesson: one monitor fans out to FOUR independent analysis FIFOs,
// each feeding a different subscriber. The FIFOs are the decoupling
// buffers — the monitor doesn't wait for any subscriber.
//
// Pipeline:
//   monitor.analysis_port ──┬──> scoreboard_fifo  ──> scoreboard (clone + check)
//                           ├──> coverage_fifo    ──> coverage (delayed 25ns)
//                           ├──> protocol_fifo    ──> protocol checker (3 rules)
//                           └──> performance_fifo ──> perf monitor (bytes)
//
// The coverage subscriber is deliberately slow (#25ns per get). The FIFO
// buffers transactions while the monitor runs ahead. The env's occupancy
// monitor tracks max_coverage_used — proving the FIFO buffered.
//
// Extensions kept: 1 (4th subscriber), 2 (error injection ID 3),
//                  3 (alignment coverpoints), 4 (channel×error cross),
//                  5 (delayed coverage), 6 (FIFO occupancy monitor)
// Extensions removed: 7 (deliberate mismatch — off-topic, pollutes report),
//                    8 (snapshot queue — duplicate of base's clone)
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package day60_dma_tlm_pkg;
    import uvm_pkg::*;

    localparam int NUM_DMA_TX = 8;

    // -----------------------------------------------------------------------
    // A. Transaction
    // -----------------------------------------------------------------------
    class dma_transaction extends uvm_sequence_item;
        int unsigned txn_id;
        bit [1:0]    channel;
        bit [31:0]   src_addr, dst_addr;
        int unsigned length;
        bit          transfer_error;

        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_int(txn_id,         UVM_ALL_ON)
            `uvm_field_int(channel,        UVM_ALL_ON)
            `uvm_field_int(src_addr,       UVM_ALL_ON)
            `uvm_field_int(dst_addr,       UVM_ALL_ON)
            `uvm_field_int(length,         UVM_ALL_ON)
            `uvm_field_int(transfer_error, UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_transaction");
            super.new(name);
        endfunction

        function string convert2string();
            return $sformatf("ID=%0d CH=%0d SRC=0x%08h DST=0x%08h LEN=%0d ERR=%0b",
                             txn_id, channel, src_addr, dst_addr, length, transfer_error);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // B. Monitor — publishes 8 tx, injects error on ID 3 (Ext2)
    // -----------------------------------------------------------------------
    class dma_monitor extends uvm_monitor;
        `uvm_component_utils(dma_monitor)
        uvm_analysis_port #(dma_transaction) analysis_port;
        int unsigned published_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            analysis_port = new("analysis_port", this);
            published_count = 0;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            `uvm_info("MON", "started", UVM_MEDIUM)
            for (int i = 0; i < NUM_DMA_TX; i++) begin
                #10ns;
                tr = dma_transaction::type_id::create($sformatf("tr_%0d", i));
                tr.txn_id = i; tr.channel = i % 4;
                tr.src_addr = 32'h1000_0000 + i*32'h100;
                tr.dst_addr = 32'h2000_0000 + i*32'h100;
                tr.length = (i + 1) * 16;
                tr.transfer_error = (i == 3) ? 1 : 0;   // Ext2
                if (i == 3) `uvm_warning("MON", "injecting error on ID 3")
                `uvm_info("MON", $sformatf("publish: %s", tr.convert2string()), UVM_MEDIUM)
                analysis_port.write(tr);
                published_count++;
            end
            `uvm_info("MON", $sformatf("done: published=%0d", published_count), UVM_LOW)
        endtask
    endclass


    // -----------------------------------------------------------------------
    // C. Scoreboard — clone before retain, expected-model check (Ext2)
    // -----------------------------------------------------------------------
    class dma_scoreboard extends uvm_component;
        `uvm_component_utils(dma_scoreboard)
        uvm_get_peek_port #(dma_transaction) get_port;
        int unsigned received_count, matched_count, mismatch_count;
        dma_transaction retained[$];   // clone-before-retain (no Ext8 duplicate)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            get_port = new("get_port", this);
            received_count = 0; matched_count = 0; mismatch_count = 0;
        endfunction

        function bit check_expected(dma_transaction actual, int unsigned idx);
            bit [1:0]    exp_ch  = idx % 4;
            bit [31:0]   exp_src = 32'h1000_0000 + idx*32'h100;
            bit [31:0]   exp_dst = 32'h2000_0000 + idx*32'h100;
            int unsigned exp_len = (idx + 1) * 16;
            bit          exp_err = (idx == 3) ? 1 : 0;   // Ext2: ID 3 has error
            bit result = 1;
            if (actual.txn_id         != idx)     result = 0;
            if (actual.channel        != exp_ch)  result = 0;
            if (actual.src_addr       != exp_src) result = 0;
            if (actual.dst_addr       != exp_dst) result = 0;
            if (actual.length         != exp_len) result = 0;
            if (actual.transfer_error != exp_err) result = 0;
            return result;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr, clone_tr;
            `uvm_info("SCB", "started", UVM_MEDIUM)
            repeat (NUM_DMA_TX) begin
                get_port.get(tr);
                if (!$cast(clone_tr, tr.clone()))
                    `uvm_fatal("SCB", "clone failed")
                retained.push_back(clone_tr);   // clone-before-retain

                if (check_expected(clone_tr, received_count))
                    matched_count++;
                else begin
                    mismatch_count++;
                    `uvm_error("SCB", $sformatf("mismatch ID=%0d", clone_tr.txn_id))
                end
                received_count++;
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("SCB_REPORT",
                $sformatf("received=%0d matched=%0d mismatches=%0d retained=%0d",
                          received_count, matched_count, mismatch_count, retained.size()), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // D. Coverage — 5 coverpoints + 2 crosses, deliberately slow (Ext3,4,5)
    // -----------------------------------------------------------------------
    class dma_coverage_collector extends uvm_component;
        `uvm_component_utils(dma_coverage_collector)
        uvm_get_peek_port #(dma_transaction) get_port;
        int unsigned sampled_count;
        bit [1:0]    sampled_channel;
        int unsigned sampled_length;
        bit          sampled_error, sampled_src_aligned, sampled_dst_aligned;

        covergroup dma_cg;
            option.per_instance = 1;
            cp_channel: coverpoint sampled_channel { bins ch[] = {[0:3]}; }
            cp_length:  coverpoint sampled_length  {
                bins short_  = {[1:32]};
                bins medium_ = {[33:64]};
                bins long_   = {[65:128]};
                bins ext_    = {[129:256]};
            }
            cp_error:   coverpoint sampled_error   { bins no_err = {0}; bins err = {1}; }
            cp_src_align: coverpoint sampled_src_aligned { bins a = {1}; bins u = {0}; }
            cp_dst_align: coverpoint sampled_dst_aligned { bins a = {1}; bins u = {0}; }
            channel_x_error:  cross cp_channel, cp_error;   // Ext4
            channel_x_length: cross cp_channel, cp_length;
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            dma_cg = new();
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            get_port = new("get_port", this);
            sampled_count = 0;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            `uvm_info("COV", "started (deliberately slow: #25ns per get)", UVM_MEDIUM)
            repeat (NUM_DMA_TX) begin
                // Why the #25ns delay?
                //   The monitor publishes all 8 tx in 80ns (10ns apart).
                //   This subscriber is deliberately slow (25ns per get).
                //   Result: the coverage FIFO BUFFERS 2-3 transactions while
                //   the monitor runs ahead. That's the whole point of
                //   uvm_tlm_analysis_fifo — the monitor doesn't wait.
                //   The env's max_coverage_used (Ext6) proves this buffering.
                #25ns;
                get_port.get(tr);
                sampled_channel     = tr.channel;
                sampled_length      = tr.length;
                sampled_error       = tr.transfer_error;
                sampled_src_aligned = (tr.src_addr[1:0] == 2'b00);
                sampled_dst_aligned = (tr.dst_addr[1:0] == 2'b00);
                dma_cg.sample();
                sampled_count++;
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("COV_REPORT",
                $sformatf("samples=%0d coverage=%.2f%%",
                          sampled_count, dma_cg.get_inst_coverage()), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // E. Protocol checker — 3 rules (Rule 4 removed — ID 3 has error)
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
            received_count = 0; protocol_errors = 0;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            `uvm_info("PROTO", "started", UVM_MEDIUM)
            repeat (NUM_DMA_TX) begin
                get_port.get(tr);
                received_count++;
                if (tr.length == 0) begin
                    protocol_errors++;
                    `uvm_error("PROTO", $sformatf("zero-length ID=%0d", tr.txn_id))
                end
                if (tr.src_addr == tr.dst_addr) begin
                    protocol_errors++;
                    `uvm_error("PROTO", $sformatf("src==dst ID=%0d", tr.txn_id))
                end
                if (tr.src_addr[1:0] != 2'b00 || tr.dst_addr[1:0] != 2'b00) begin
                    protocol_errors++;
                    `uvm_error("PROTO", $sformatf("unaligned ID=%0d", tr.txn_id))
                end
                // Rule 4 (no transfer_error) removed — ID 3 intentionally has error
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("PROTO_REPORT",
                $sformatf("received=%0d protocol_errors=%0d",
                          received_count, protocol_errors), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // F. Performance monitor — 4th subscriber (Ext1)
    // -----------------------------------------------------------------------
    class dma_performance_monitor extends uvm_component;
        `uvm_component_utils(dma_performance_monitor)
        uvm_get_peek_port #(dma_transaction) get_port;
        int unsigned total_transactions, total_bytes;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            get_port = new("get_port", this);
            total_transactions = 0; total_bytes = 0;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            `uvm_info("PERF", "started", UVM_MEDIUM)
            repeat (NUM_DMA_TX) begin
                get_port.get(tr);
                total_transactions++;
                total_bytes += tr.length;
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("PERF_REPORT",
                $sformatf("total_tx=%0d total_bytes=%0d",
                          total_transactions, total_bytes), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // G. Environment — 1 monitor → 4 FIFOs → 4 subscribers (Ext1)
    //    plus FIFO occupancy monitor (Ext6)
    // -----------------------------------------------------------------------
    class dma_tlm_env extends uvm_env;
        `uvm_component_utils(dma_tlm_env)

        dma_monitor             monitor;
        dma_scoreboard          scoreboard;
        dma_coverage_collector  coverage;
        dma_protocol_checker    protocol_checker;
        dma_performance_monitor perf_monitor;

        uvm_tlm_analysis_fifo #(dma_transaction) scoreboard_fifo;
        uvm_tlm_analysis_fifo #(dma_transaction) coverage_fifo;
        uvm_tlm_analysis_fifo #(dma_transaction) protocol_fifo;
        uvm_tlm_analysis_fifo #(dma_transaction) performance_fifo;

        int unsigned max_scoreboard_used, max_coverage_used;   // Ext6

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            monitor         = dma_monitor::type_id::create("monitor", this);
            scoreboard      = dma_scoreboard::type_id::create("scoreboard", this);
            coverage        = dma_coverage_collector::type_id::create("coverage", this);
            protocol_checker = dma_protocol_checker::type_id::create("protocol_checker", this);
            perf_monitor    = dma_performance_monitor::type_id::create("perf_monitor", this);
            scoreboard_fifo  = new("scoreboard_fifo", this);
            coverage_fifo    = new("coverage_fifo", this);
            protocol_fifo    = new("protocol_fifo", this);
            performance_fifo = new("performance_fifo", this);
            max_scoreboard_used = 0;
            max_coverage_used   = 0;
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            // Fan-out: 1 → 4
            monitor.analysis_port.connect(scoreboard_fifo.analysis_export);
            monitor.analysis_port.connect(coverage_fifo.analysis_export);
            monitor.analysis_port.connect(protocol_fifo.analysis_export);
            monitor.analysis_port.connect(performance_fifo.analysis_export);
            // Pull side
            scoreboard.get_port.connect(scoreboard_fifo.get_peek_export);
            coverage.get_port.connect(coverage_fifo.get_peek_export);
            protocol_checker.get_port.connect(protocol_fifo.get_peek_export);
            perf_monitor.get_port.connect(performance_fifo.get_peek_export);
        endfunction

        // Ext6: occupancy sampler — runs alongside the subscribers, killed
        // by phase end (the test's objection outlives the FIFO fill window)
        task run_phase(uvm_phase phase);
            forever begin
                #5ns;
                if (scoreboard_fifo.used() > max_scoreboard_used)
                    max_scoreboard_used = scoreboard_fifo.used();
                if (coverage_fifo.used() > max_coverage_used)
                    max_coverage_used = coverage_fifo.used();
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("FIFO_MON_REPORT",
                $sformatf("max_scoreboard_used=%0d max_coverage_used=%0d",
                          max_scoreboard_used, max_coverage_used), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // H. Test — objection + wait for all 4 subscribers + timeout
    // -----------------------------------------------------------------------
    class dma_tlm_integration_test extends uvm_test;
        `uvm_component_utils(dma_tlm_integration_test)
        dma_tlm_env env;

        function new(string name = "dma_tlm_integration_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_tlm_env::type_id::create("env", this);
            uvm_root::get().set_timeout(600ns, 1);
        endfunction

        task run_phase(uvm_phase phase);
            phase.raise_objection(this, "integration test running");
            `uvm_info("TEST", "started", UVM_LOW)
            wait (env.scoreboard.received_count          == NUM_DMA_TX &&
                  env.coverage.sampled_count             == NUM_DMA_TX &&
                  env.protocol_checker.received_count    == NUM_DMA_TX &&
                  env.perf_monitor.total_transactions    == NUM_DMA_TX);
            #5ns;
            `uvm_info("TEST", "all 4 subscribers done", UVM_LOW)
            phase.drop_objection(this, "test done");
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("FINAL_REPORT", "========================================", UVM_NONE)
            `uvm_info("FINAL_REPORT", $sformatf("Monitor Published : %0d", env.monitor.published_count), UVM_NONE)
            `uvm_info("FINAL_REPORT", $sformatf("Scoreboard Matched: %0d / Mismatches: %0d",
                      env.scoreboard.matched_count, env.scoreboard.mismatch_count), UVM_NONE)
            `uvm_info("FINAL_REPORT", $sformatf("Coverage Samples  : %0d", env.coverage.sampled_count), UVM_NONE)
            `uvm_info("FINAL_REPORT", $sformatf("Protocol Errors   : %0d", env.protocol_checker.protocol_errors), UVM_NONE)
            `uvm_info("FINAL_REPORT", $sformatf("Perf Bytes        : %0d", env.perf_monitor.total_bytes), UVM_NONE)
            `uvm_info("FINAL_REPORT", "========================================", UVM_NONE)
        endfunction
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import day60_dma_tlm_pkg::*;
    initial begin
        run_test("dma_tlm_integration_test");
    end
endmodule
