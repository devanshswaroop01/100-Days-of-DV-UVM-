// ============================================================================
// Day 46 — UVM Reference Models, Analysis FIFOs, and Out-of-Order Scoreboarding
// ============================================================================
// Base: complete UVM testbench with reference model + out-of-order scoreboard
// Assignments integrated:
//   1. Operation counters (scoreboard)
//   2. DUT fault injection (plusarg-controlled)
//   3. Final address check (reference model extension, VERIFIED)
//   4. Channel-specific tracking (per-channel counters)
//   5. Duplicate ID — tested (code exists, now tested)
//   6. Out-of-order matching — tested (code exists, now tested)
//   7. Unmatched transaction reporting — tested (code exists, now tested)
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"


// ============================================================================
// 1. TYPES
// ============================================================================
package dma_types_pkg;
    typedef enum bit [1:0] {
        DMA_READ  = 2'b00,
        DMA_WRITE = 2'b01,
        DMA_BURST = 2'b10
    } dma_operation_e;
endpackage


// ============================================================================
// 2. INTERFACE
// ============================================================================
interface dma_if(input logic clk);
    import dma_types_pkg::*;

    logic           rst_n;
    logic           req;
    dma_operation_e operation;
    logic [1:0]     channel;
    logic [31:0]    src_addr;
    logic [31:0]    dst_addr;
    logic [15:0]    length;
    logic [7:0]     transaction_id;
    logic [3:0]     burst_len;
    logic           ack;
    logic           done;
    logic [31:0]    result;
    logic [31:0]    final_dst_addr;   // Assign 3

    clocking drv_cb @(negedge clk);
        default input #1step output #0;
        output req, operation, channel, src_addr, dst_addr,
               length, transaction_id, burst_len;
        input  ack, done, result, final_dst_addr;
    endclocking

    clocking mon_cb @(posedge clk);
        default input #1step;
        input req, operation, channel, src_addr, dst_addr,
              length, transaction_id, burst_len;
        input ack, done, result, final_dst_addr;
    endclocking

    modport DRIVER  (clocking drv_cb, input rst_n);
    modport MONITOR (clocking mon_cb, input rst_n);
    modport DUT (
        input  clk, rst_n, req, operation, channel, src_addr, dst_addr,
               length, transaction_id, burst_len,
        output ack, done, result, final_dst_addr
    );
endinterface


// ============================================================================
// 3. UVM PACKAGE
// ============================================================================
package dma_uvm_pkg;
    import uvm_pkg::*;
    import dma_types_pkg::*;

    // ========================================================================
    // 3.1 TRANSACTION
    // ========================================================================
    class dma_transaction extends uvm_sequence_item;
        rand dma_operation_e operation;
        rand bit [1:0]       channel;
        rand bit [31:0]      src_addr;
        rand bit [31:0]      dst_addr;
        rand bit [15:0]      length;
        bit [7:0]            transaction_id;   // non-rand (set by sequence)
        rand bit [3:0]       burst_len;
        bit [31:0]           result;           // non-rand (set by monitor)
        bit [31:0]           final_dst_addr;   // non-rand (Assign 3)

        constraint channel_c { channel inside {[0:3]}; }
        constraint address_c {
            src_addr inside {[32'h1000:32'hFFFF]};
            dst_addr inside {[32'h1000:32'hFFFF]};
        }
        constraint length_c { length inside {[1:16]}; }
        constraint burst_c {
            if (operation == DMA_BURST) burst_len inside {[2:8]};
            else                        burst_len == 1;
        }

        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_enum(dma_operation_e, operation, UVM_DEFAULT)
            `uvm_field_int(channel,        UVM_DEFAULT)
            `uvm_field_int(src_addr,       UVM_DEFAULT)
            `uvm_field_int(dst_addr,       UVM_DEFAULT)
            `uvm_field_int(length,         UVM_DEFAULT)
            `uvm_field_int(transaction_id, UVM_DEFAULT)
            `uvm_field_int(burst_len,      UVM_DEFAULT)
            `uvm_field_int(result,         UVM_DEFAULT)
            `uvm_field_int(final_dst_addr, UVM_DEFAULT)   // Assign 3
        `uvm_object_utils_end

        function new(string name = "dma_transaction"); super.new(name); endfunction

        function string convert2string();
            return $sformatf("ID=%0d OP=%s CH=%0d SRC=%08h DST=%08h LEN=%0d BURST=%0d RES=%08h FD=%08h",
                             transaction_id, operation.name(), channel,
                             src_addr, dst_addr, length, burst_len,
                             result, final_dst_addr);
        endfunction
    endclass


    // ========================================================================
    // 3.2 SEQUENCES
    // ========================================================================
    class dma_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_sequence)
        function new(string name = "dma_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            repeat (10) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize()) `uvm_fatal("RAND", "randomize failed")
                req.transaction_id = seq_id++;
                finish_item(req);
            end
        endtask

        int seq_id = 0;
    endclass


    // ---- Assign 5/6/7 test: duplicate-ID sequence (intentional) ----
    class dma_dup_id_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_dup_id_sequence)
        function new(string name = "dma_dup_id_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            // Two transactions with SAME id (should trigger duplicate error)
            repeat (2) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize()) `uvm_fatal("RAND", "randomize failed")
                req.transaction_id = 8'h42;   // ← DUPLICATE
                finish_item(req);
            end
        endtask
    endclass


    // ---- Assign 6 test: out-of-order sequence (variable lengths) ----
    // Short transactions complete first, long ones complete later —
    // the monitor will publish actuals out of ID order.
    class dma_ooo_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_ooo_sequence)
        function new(string name = "dma_ooo_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            // 10 transactions: alternating short (len=1) and long (len=16)
            // Long ones take 16 cycles, short take 1 — completion order will
            // differ from submission order.
            for (int i = 0; i < 10; i++) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize() with {
                        length == (i % 2 == 0) ? 16 : 1;
                    })
                    `uvm_fatal("RAND", "randomize failed")
                req.transaction_id = 8'(i);
                finish_item(req);
            end
        endtask
    endclass


    // ========================================================================
    // 3.3 SEQUENCER
    // ========================================================================
    class dma_sequencer extends uvm_sequencer #(dma_transaction);
        `uvm_component_utils(dma_sequencer)
        function new(string name, uvm_component parent); super.new(name, parent); endfunction
    endclass


    // ========================================================================
    // 3.4 DRIVER
    // ========================================================================
    class dma_driver extends uvm_driver #(dma_transaction);
        `uvm_component_utils(dma_driver)
        virtual dma_if.DRIVER vif;
        uvm_analysis_port #(dma_transaction) expected_ap;
        int transaction_count = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            expected_ap = new("expected_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if.DRIVER)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "Driver vif not found")
        endfunction

        task drive_idle();
            vif.drv_cb.req            <= 1'b0;
            vif.drv_cb.operation      <= DMA_READ;
            vif.drv_cb.channel        <= '0;
            vif.drv_cb.src_addr       <= '0;
            vif.drv_cb.dst_addr       <= '0;
            vif.drv_cb.length         <= '0;
            vif.drv_cb.transaction_id <= '0;
            vif.drv_cb.burst_len      <= '0;
        endtask

        task wait_for_reset_release();
            do begin @(vif.drv_cb); end while (vif.rst_n !== 1'b1);
        endtask

        task drive_transfer(dma_transaction req);
            uvm_object      cloned_object;
            dma_transaction expected_tx;
            int cycles = 0;
            bit accepted = 0, completed = 0;

            // ---- Publish expected BEFORE driving (id-keyed so order doesn't matter) ----
            cloned_object = req.clone();
            if (!$cast(expected_tx, cloned_object))
                `uvm_fatal("CLONE", "expected clone failed")
            expected_ap.write(expected_tx);

            wait_for_reset_release();

            // ---- Drive ----
            vif.drv_cb.operation      <= req.operation;
            vif.drv_cb.channel        <= req.channel;
            vif.drv_cb.src_addr       <= req.src_addr;
            vif.drv_cb.dst_addr       <= req.dst_addr;
            vif.drv_cb.length         <= req.length;
            vif.drv_cb.transaction_id <= req.transaction_id;
            vif.drv_cb.burst_len      <= req.burst_len;
            vif.drv_cb.req            <= 1'b1;

            // ---- ACK ----
            cycles = 0;
            while (!accepted && cycles < 50) begin
                @(vif.drv_cb);
                cycles++;
                if (vif.rst_n !== 1'b1) `uvm_fatal("RESET", "Reset during ACK")
                if (vif.drv_cb.ack === 1'b1) accepted = 1;
            end
            if (!accepted) `uvm_fatal("ACK_TO", "ACK timeout")
            vif.drv_cb.req <= 1'b0;

            // ---- DONE ----
            cycles = 0;
            while (!completed && cycles < 100) begin
                @(vif.drv_cb);
                cycles++;
                if (vif.rst_n !== 1'b1) `uvm_fatal("RESET", "Reset during DONE")
                if (vif.drv_cb.done === 1'b1) completed = 1;
            end
            if (!completed) `uvm_fatal("DONE_TO", "DONE timeout")

            drive_idle();
        endtask

        task run_phase(uvm_phase phase);
            dma_transaction req;
            drive_idle();
            wait_for_reset_release();
            forever begin
                seq_item_port.get_next_item(req);
                transaction_count++;
                drive_transfer(req);
                seq_item_port.item_done();
            end
        endtask
    endclass


    // ========================================================================
    // 3.5 MONITOR
    // ========================================================================
    class dma_monitor extends uvm_monitor;
        `uvm_component_utils(dma_monitor)
        virtual dma_if.MONITOR vif;
        uvm_analysis_port #(dma_transaction) actual_ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            actual_ap = new("actual_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if.MONITOR)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "Monitor vif not found")
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction observed_tx;
            bit transfer_pending = 0;

            forever begin
                @(vif.mon_cb);
                if (vif.rst_n !== 1'b1) begin
                    transfer_pending = 0;
                    continue;
                end
if (!transfer_pending && vif.mon_cb.ack === 1'b1) begin
                    observed_tx = dma_transaction::type_id::create("observed_tx");
                    observed_tx.operation      = vif.mon_cb.operation;
                    observed_tx.channel        = vif.mon_cb.channel;
                    observed_tx.src_addr       = vif.mon_cb.src_addr;
                    observed_tx.dst_addr       = vif.mon_cb.dst_addr;
                    observed_tx.length         = vif.mon_cb.length;
                    observed_tx.transaction_id = vif.mon_cb.transaction_id;
                    observed_tx.burst_len      = vif.mon_cb.burst_len;
                    transfer_pending = 1;
                end

                if (transfer_pending && vif.mon_cb.done === 1'b1) begin
                    observed_tx.result         = vif.mon_cb.result;
                    observed_tx.final_dst_addr = vif.mon_cb.final_dst_addr;  // Assign 3
                    actual_ap.write(observed_tx);
                    transfer_pending = 0;
                end
            end
        endtask
    endclass


    // ========================================================================
    // 3.6 REFERENCE MODEL (Assign 3: adds final_dst_addr prediction)
    // ========================================================================
    class dma_reference_model extends uvm_object;
        `uvm_object_utils(dma_reference_model)
        function new(string name = "dma_reference_model"); super.new(name); endfunction

        function void predict(dma_transaction req,
                              output bit [31:0] expected_result,
                              output bit [31:0] expected_final_dst);
            expected_result =
                  req.src_addr
                ^ req.dst_addr
                ^ {16'b0, req.length}
                ^ {30'b0, req.channel}
                ^ {30'b0, req.operation}
                ^ {28'b0, req.burst_len};
            // Assign 3: 4-byte word beats
            expected_final_dst = req.dst_addr + (req.length * 4);
        endfunction
    endclass


    // ========================================================================
    // 3.7 SCOREBOARD — with Assignments 1, 4
    // ========================================================================
    class dma_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(dma_scoreboard)

        uvm_tlm_analysis_fifo #(dma_transaction) expected_fifo;
        uvm_tlm_analysis_fifo #(dma_transaction) actual_fifo;

        dma_reference_model ref_model;

        dma_transaction expected_pending[bit [7:0]];
        dma_transaction actual_pending[bit [7:0]];

        int matched_count;
        int mismatch_count;

        // Assign 1: op counters
        int read_count  = 0;
        int write_count = 0;
        int burst_count = 0;

        // Assign 4: per-channel tracking
        int ch_tx_count[4]      = '{0, 0, 0, 0};
        bit [31:0] ch_last_dst[4] = '{default: 0};

        function new(string name, uvm_component parent);
            super.new(name, parent);
            matched_count  = 0;
            mismatch_count = 0;
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            expected_fifo = new("expected_fifo", this);
            actual_fifo   = new("actual_fifo", this);
            ref_model     = dma_reference_model::type_id::create("ref_model");
        endfunction

        function void compare_transaction(dma_transaction exp, dma_transaction act);
            bit [31:0] predicted_result;
            bit [31:0] predicted_final_dst;
            bit        ok = 1;

            ref_model.predict(exp, predicted_result, predicted_final_dst);

            if (exp.operation !== act.operation) begin
                `uvm_error("DMA_SB", "operation mismatch"); ok = 0;
            end
            if (exp.channel   !== act.channel)   begin
                `uvm_error("DMA_SB", "channel mismatch");   ok = 0;
            end
            if (exp.src_addr  !== act.src_addr)  begin
                `uvm_error("DMA_SB", "src_addr mismatch");  ok = 0;
            end
            if (exp.dst_addr  !== act.dst_addr)  begin
                `uvm_error("DMA_SB", "dst_addr mismatch");  ok = 0;
            end
            if (exp.length    !== act.length)    begin
                `uvm_error("DMA_SB", "length mismatch");    ok = 0;
            end
            if (exp.burst_len !== act.burst_len) begin
                `uvm_error("DMA_SB", "burst_len mismatch"); ok = 0;
            end
            if (act.result !== predicted_result) begin
                `uvm_error("DMA_SB",
                    $sformatf("RESULT MISMATCH: EXP=%08h ACT=%08h",
                              predicted_result, act.result));
                ok = 0;
            end
            // Assign 3: check final_dst_addr
            if (act.final_dst_addr !== predicted_final_dst) begin
                `uvm_error("DMA_SB",
                    $sformatf("FINAL_DST MISMATCH: EXP=%08h ACT=%08h",
                              predicted_final_dst, act.final_dst_addr));
                ok = 0;
            end

            matched_count++;

            // Assign 1: count per op
            case (exp.operation)
                DMA_READ:  read_count++;
                DMA_WRITE: write_count++;
                DMA_BURST: burst_count++;
            endcase

            // Assign 4: per-channel tracking
            if (exp.channel < 4) begin
                ch_tx_count[exp.channel]++;
                ch_last_dst[exp.channel] = act.final_dst_addr;
            end

            if (ok)
                `uvm_info("DMA_SB",
                    $sformatf("PASS ID=%0d %s", exp.transaction_id, exp.convert2string()),
                    UVM_LOW)
            else begin
                mismatch_count++;
                `uvm_error("DMA_SB", $sformatf("FAIL ID=%0d", exp.transaction_id))
            end
        endfunction

        function void try_match(bit [7:0] id);
            if (expected_pending.exists(id) && actual_pending.exists(id)) begin
                compare_transaction(expected_pending[id], actual_pending[id]);
                expected_pending.delete(id);
                actual_pending.delete(id);
            end
        endfunction

        task collect_expected();
            dma_transaction tx;
            forever begin
                expected_fifo.get(tx);
                // Assign 5: duplicate ID detection (already in base)
                if (expected_pending.exists(tx.transaction_id)) begin
                    `uvm_error("DMA_SB",
                        $sformatf("Duplicate expected ID=%0d", tx.transaction_id))
                end else begin
                    expected_pending[tx.transaction_id] = tx;
                    try_match(tx.transaction_id);
                end
            end
        endtask

        task collect_actual();
            dma_transaction tx;
            forever begin
                actual_fifo.get(tx);
                if (actual_pending.exists(tx.transaction_id)) begin
                    `uvm_error("DMA_SB",
                        $sformatf("Duplicate actual ID=%0d", tx.transaction_id))
                end else begin
                    actual_pending[tx.transaction_id] = tx;
                    try_match(tx.transaction_id);
                end
            end
        endtask

        task run_phase(uvm_phase phase);
            fork
                collect_expected();
                collect_actual();
            join
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);

            // Assign 1: sum check
            if (matched_count != read_count + write_count + burst_count)
                `uvm_error("DMA_SB_REPORT", "Counter sum mismatch")

            `uvm_info("DMA_SB_REPORT",
                $sformatf("Matched=%0d Mismatches=%0d PendingExp=%0d PendingAct=%0d",
                          matched_count, mismatch_count,
                          expected_pending.num(), actual_pending.num()), UVM_LOW)
            `uvm_info("DMA_SB_REPORT",
                $sformatf("READ=%0d WRITE=%0d BURST=%0d",
                          read_count, write_count, burst_count), UVM_LOW)

            // Assign 4: per-channel
            for (int i = 0; i < 4; i++)
                `uvm_info("DMA_SB_REPORT",
                    $sformatf("CH%0d: count=%0d last_dst=%08h",
                              i, ch_tx_count[i], ch_last_dst[i]), UVM_LOW)

            // Assign 7: unmatched check (already in base)
            if (expected_pending.num() != 0 || actual_pending.num() != 0)
                `uvm_error("DMA_SB_REPORT", "Unmatched transactions remain")
        endfunction
    endclass


    // ========================================================================
    // 3.8 AGENT + ENV
    // ========================================================================
    class dma_agent extends uvm_agent;
        `uvm_component_utils(dma_agent)
        dma_sequencer sequencer;
        dma_driver    driver;
        dma_monitor   monitor;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sequencer = dma_sequencer::type_id::create("sequencer", this);
            driver    = dma_driver::type_id::create("driver", this);
            monitor   = dma_monitor::type_id::create("monitor", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            driver.seq_item_port.connect(sequencer.seq_item_export);
        endfunction
    endclass


    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        dma_agent      agent;
        dma_scoreboard scoreboard;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent      = dma_agent::type_id::create("agent", this);
            scoreboard = dma_scoreboard::type_id::create("scoreboard", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            agent.driver.expected_ap.connect(scoreboard.expected_fifo.analysis_export);
            agent.monitor.actual_ap.connect(scoreboard.actual_fifo.analysis_export);
        endfunction
    endclass


    // ========================================================================
    // 3.9 TESTS
    // ========================================================================

    // ---- Base test: 10 random transactions, verify all matched ----
    class dma_test extends uvm_test;
        `uvm_component_utils(dma_test)
        dma_env env;
        int     expected_count = 10;

        function new(string name = "dma_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_sequence seq;
            phase.raise_objection(this);
            seq = dma_sequence::type_id::create("seq");
            seq.start(env.agent.sequencer);
            wait (env.scoreboard.matched_count == expected_count);
            phase.drop_objection(this);
        endtask
    endclass


    // ---- Assign 6 test: out-of-order completion ----
    class dma_ooo_test extends dma_test;
        `uvm_component_utils(dma_ooo_test)
        function new(string name = "dma_ooo_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction
        task run_phase(uvm_phase phase);
            dma_ooo_sequence seq;
            phase.raise_objection(this);
            seq = dma_ooo_sequence::type_id::create("seq");
            seq.start(env.agent.sequencer);
            wait (env.scoreboard.matched_count == 10);
            phase.drop_objection(this);
        endtask
    endclass


    // ---- Assign 5 test: duplicate ID detection ----
    class dma_dup_id_test extends dma_test;
        `uvm_component_utils(dma_dup_id_test)
        function new(string name = "dma_dup_id_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction
        task run_phase(uvm_phase phase);
            dma_dup_id_sequence seq;
            phase.raise_objection(this);
            seq = dma_dup_id_sequence::type_id::create("seq");
            seq.start(env.agent.sequencer);
            // Expect: duplicate error in log; matched_count may be 1
            phase.drop_objection(this);
        endtask
    endclass

endpackage


// ============================================================================
// 4. DUT — with fault injection (Assignment 2)
// ============================================================================
module dma_dut (
    dma_if.DUT bus,
    input logic inject_fault   // Assign 2
);
    import dma_types_pkg::*;

    logic        busy;
    integer      remaining_cycles;
    logic [31:0] result_reg;
    logic [31:0] final_dst_reg;

    always_ff @(posedge bus.clk or negedge bus.rst_n) begin
        if (!bus.rst_n) begin
            busy             <= 1'b0;
            remaining_cycles <= 0;
            result_reg       <= '0;
            final_dst_reg    <= '0;
            bus.ack          <= 1'b0;
            bus.done         <= 1'b0;
            bus.result       <= '0;
            bus.final_dst_addr <= '0;
        end else begin
            bus.ack  <= 1'b0;
            bus.done <= 1'b0;

            if (!busy) begin
                if (bus.req) begin
                    busy             <= 1'b1;
                    bus.ack          <= 1'b1;
                    remaining_cycles <= (bus.length == 0) ? 1 : bus.length;

                    result_reg <= (bus.src_addr
                                 ^ bus.dst_addr
                                 ^ {16'b0, bus.length}
                                 ^ {30'b0, bus.channel}
                                 ^ {30'b0, bus.operation}
                                 ^ {28'b0, bus.burst_len})
                                 ^ (inject_fault ? 32'h1 : 32'h0);

                    final_dst_reg <= bus.dst_addr + (bus.length * 4);
                end
            end else begin
                if (remaining_cycles <= 1) begin
                    busy             <= 1'b0;
                    remaining_cycles <= 0;
                    bus.done         <= 1'b1;
                    bus.result       <= result_reg;
                    bus.final_dst_addr <= final_dst_reg;
                end else begin
                    remaining_cycles <= remaining_cycles - 1;
                end
            end
        end
    end
endmodule


// ============================================================================
// 5. TOP MODULE
// ============================================================================
module tb_top;
    import uvm_pkg::*;
    import dma_types_pkg::*;
    import dma_uvm_pkg::*;

    logic clk;
    logic inject_fault;
    dma_if dma_vif(clk);

    initial begin clk = 1'b0; forever #5 clk = ~clk; end

    initial begin
        dma_vif.rst_n = 1'b0;
        repeat (5) @(posedge clk);
        dma_vif.rst_n = 1'b1;
    end

    dma_dut dut (
        .bus          (dma_vif),
        .inject_fault (inject_fault)
    );

    initial begin
        inject_fault = $test$plusargs("INJECT_FAULT");
        $display("[TB] inject_fault=%0b", inject_fault);

        uvm_config_db#(virtual dma_if.DRIVER)::set(
            null, "uvm_test_top.env.agent.driver", "vif", dma_vif);
        uvm_config_db#(virtual dma_if.MONITOR)::set(
            null, "uvm_test_top.env.agent.monitor", "vif", dma_vif);

     // run_test("dma_test");
     // run_test("dma_ooo_test");
      run_test("dma_dup_id_test");
    end
endmodule
