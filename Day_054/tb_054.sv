// ============================================================================
// Day 54 — UVM Analysis FIFOs: Dual-Stream (Expected + Actual) Scoreboard
// ============================================================================
// Core lesson: uvm_tlm_analysis_fifo sits between an analysis_port (push,
// non-blocking) and a scoreboard's get_peek_port (pull, blocking). It buffers
// transactions so the monitor can run ahead of the scoreboard.
//
// Two FIFOs:
//   exp_fifo : expected stream (from monitor's exp_ap)
//   act_fifo : actual   stream (from monitor's act_ap)
//
// Scoreboard: peek exp → get exp → get act → compare.
// Accounting : published == received, matched == published, fifo.used()==0.
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"


package dma_analysis_fifo_pkg;
import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // Transaction — rand fields + convert2string for logging
    // -----------------------------------------------------------------------
    class dma_txn extends uvm_sequence_item;
        int unsigned    txn_id;
        rand bit [2:0]  channel;
        rand bit [31:0] src_addr, dst_addr;
        rand int unsigned length;

        `uvm_object_utils_begin(dma_txn)
            `uvm_field_int(txn_id,   UVM_ALL_ON)
            `uvm_field_int(channel,  UVM_ALL_ON)
            `uvm_field_int(src_addr, UVM_ALL_ON)
            `uvm_field_int(dst_addr, UVM_ALL_ON)
            `uvm_field_int(length,   UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_txn");
            super.new(name);
        endfunction

        function string convert2string();
            return $sformatf("[ID:%0d | CH:%0d | SRC:0x%08h->DST:0x%08h | LEN:%0d]",
                             txn_id, channel, src_addr, dst_addr, length);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // Monitor — two analysis ports (expected + actual streams)
    // -----------------------------------------------------------------------
    class dma_monitor extends uvm_monitor;
        `uvm_component_utils(dma_monitor)

        uvm_analysis_port #(dma_txn) exp_ap;
        uvm_analysis_port #(dma_txn) act_ap;

        int unsigned exp_published_count = 0;
        int unsigned act_published_count = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            exp_ap = new("exp_ap", this);
            act_ap = new("act_ap", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_txn exp_txn, act_txn;
            phase.raise_objection(this);
            `uvm_info("MON", $sformatf("@%0t starting dual-stream observation", $time), UVM_LOW)

            for (int i = 1; i <= 4; i++) begin
                #10ns;

                // Expected stream
                exp_txn = dma_txn::type_id::create($sformatf("exp_txn_%0d", i));
                if (!exp_txn.randomize() with { length inside {[8:64]}; })
                    `uvm_fatal("RAND", "exp_txn randomize failed")
                exp_txn.txn_id = i;
                `uvm_info("MON", $sformatf("@%0t publish EXP: %s",
                          $time, exp_txn.convert2string()), UVM_LOW)
                exp_ap.write(exp_txn);
                exp_published_count++;

                // Actual stream (matching copy, #3ns later)
                #3ns;
                act_txn = dma_txn::type_id::create($sformatf("act_txn_%0d", i));
                act_txn.copy(exp_txn);
                `uvm_info("MON", $sformatf("@%0t publish ACT: %s",
                          $time, act_txn.convert2string()), UVM_LOW)
                act_ap.write(act_txn);
                act_published_count++;
            end

            #10ns;
            phase.drop_objection(this);
        endtask
    endclass


    // -----------------------------------------------------------------------
    // Scoreboard — two get/peek ports, compare expected vs actual
    // -----------------------------------------------------------------------
    class dma_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(dma_scoreboard)

        uvm_get_peek_port #(dma_txn) exp_get_peek_port;
        uvm_get_peek_port #(dma_txn) act_get_peek_port;

        int unsigned exp_received_count = 0;
        int unsigned act_received_count = 0;
        int unsigned matched_count      = 0;
        int unsigned mismatch_count     = 0;
        int unsigned empty_try_gets     = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            exp_get_peek_port = new("exp_get_peek_port", this);
            act_get_peek_port = new("act_get_peek_port", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_txn exp_peek, exp_txn, act_txn;

            // STEP 1 — try_get on empty FIFOs (both must return null)
            `uvm_info("SCB", $sformatf("@%0t STEP 1: try_get on empty FIFOs", $time), UVM_LOW)
            if (!exp_get_peek_port.try_get(exp_txn) && exp_txn == null) begin
                empty_try_gets++;
                `uvm_info("SCB", "EXP fifo empty as expected", UVM_LOW)
            end
            if (!act_get_peek_port.try_get(act_txn) && act_txn == null) begin
                empty_try_gets++;
                `uvm_info("SCB", "ACT fifo empty as expected", UVM_LOW)
            end

            // STEP 2 — peek exp → get exp → get act → compare (×4)
            `uvm_info("SCB", $sformatf("@%0t STEP 2: compare 4 pairs", $time), UVM_LOW)
            repeat (4) begin
                // Blocking peek on exp (does not remove)
                exp_get_peek_port.peek(exp_peek);
                `uvm_info("SCB", $sformatf("@%0t peek EXP: %s",
                          $time, exp_peek.convert2string()), UVM_LOW)

                // Blocking get on exp (removes — must match peek)
                exp_get_peek_port.get(exp_txn);
                exp_received_count++;
                if (exp_txn.txn_id != exp_peek.txn_id)
                    `uvm_error("SCB", "peek/get mismatch on exp stream")

                // Blocking get on act
                act_get_peek_port.get(act_txn);
                act_received_count++;

                // Compare
                if (exp_txn.txn_id == act_txn.txn_id && exp_txn.compare(act_txn)) begin
                    matched_count++;
                    `uvm_info("SCB", $sformatf("@%0t MATCH [ID:%0d]",
                              $time, exp_txn.txn_id), UVM_LOW)
                end
                else begin
                    mismatch_count++;
                    `uvm_error("SCB", $sformatf("MISMATCH: EXP ID=%0d ACT ID=%0d",
                               exp_txn.txn_id, act_txn.txn_id))
                end
            end

            // STEP 3 — both FIFOs drained
            `uvm_info("SCB", $sformatf("@%0t STEP 3: verify FIFOs drained", $time), UVM_LOW)
            if (!exp_get_peek_port.try_get(exp_txn) && !act_get_peek_port.try_get(act_txn)) begin
                empty_try_gets += 2;
                `uvm_info("SCB", "both analysis FIFOs drained", UVM_LOW)
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // Environment — two analysis FIFOs, wiring, accounting
    // -----------------------------------------------------------------------
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)

        dma_monitor      mon;
        dma_scoreboard   scb;
        uvm_tlm_analysis_fifo #(dma_txn) exp_fifo;
        uvm_tlm_analysis_fifo #(dma_txn) act_fifo;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            mon      = dma_monitor::type_id::create("mon", this);
            scb      = dma_scoreboard::type_id::create("scb", this);
            exp_fifo = new("exp_fifo", this);
            act_fifo = new("act_fifo", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            // monitor analysis_port → FIFO analysis_export
            mon.exp_ap.connect(exp_fifo.analysis_export);
            mon.act_ap.connect(act_fifo.analysis_export);
            // scoreboard get_peek_port → FIFO get_peek_export
            scb.exp_get_peek_port.connect(exp_fifo.get_peek_export);
            scb.act_get_peek_port.connect(act_fifo.get_peek_export);
        endfunction

        function void check_phase(uvm_phase phase);
            super.check_phase(phase);

            `uvm_info("ACCT", "========== DUAL-STREAM ACCOUNTING ==========", UVM_LOW)
            `uvm_info("ACCT", $sformatf("Published -> EXP:%0d ACT:%0d",
                      mon.exp_published_count, mon.act_published_count), UVM_LOW)
            `uvm_info("ACCT", $sformatf("Received  -> EXP:%0d ACT:%0d",
                      scb.exp_received_count, scb.act_received_count), UVM_LOW)
            `uvm_info("ACCT", $sformatf("Matched:%0d Mismatch:%0d Empty try_gets:%0d",
                      scb.matched_count, scb.mismatch_count, scb.empty_try_gets), UVM_LOW)
            `uvm_info("ACCT", $sformatf("Residual  -> EXP:%0d ACT:%0d",
                      exp_fifo.used(), act_fifo.used()), UVM_LOW)

            if (mon.exp_published_count == scb.exp_received_count &&
                mon.act_published_count == scb.act_received_count &&
                scb.matched_count      == mon.exp_published_count &&
                scb.mismatch_count     == 0 &&
                exp_fifo.used() == 0 && act_fifo.used() == 0)
                `uvm_info("ACCT", "PASS: all published transactions received, matched, FIFOs empty", UVM_LOW)
            else
                `uvm_error("ACCT", "FAIL: accounting mismatch or residual FIFO items")

            `uvm_info("ACCT", "============================================", UVM_LOW)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // Test
    // -----------------------------------------------------------------------
    class dma_analysis_test extends uvm_test;
        `uvm_component_utils(dma_analysis_test)
        dma_env env;

        function new(string name = "dma_analysis_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import dma_analysis_fifo_pkg::*;
    initial begin
        run_test("dma_analysis_test");
    end
endmodule
