// ============================================================================
// Day 44 — UVM Drivers and Interfaces: Protocol-Accurate Driving
// ============================================================================
// Base: dma_uvm_pkg with full protocol driver + interface + DUT
// All 7 assignments integrated:
//   1. Timeout parameter (configurable via config_db)
//   2. ACK-timeout test (separate test class)
//   3. DONE-timeout test (separate test class)
//   4. Reset-behavior test (separate test class)
//   5. priority_level field (end-to-end: transaction→interface→driver→DUT)
//   6. try_next_item() variant driver
//   7. Directed sequence (3+3+3 across channels)
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"


// ============================================================================
// INTERFACE — must be declared BEFORE package (package uses dma_operation_e)
// ============================================================================
// FIXED: Moved interface's operation enum out of the package, or split.
//        Simplest fix: put enum in a tiny types package, or use bit [1:0]
//        in interface and cast in driver. For this demo, keep enum in package
//        and ensure package compiles first.
// ============================================================================
package dma_types_pkg;
    typedef enum bit [1:0] {
        DMA_READ  = 2'b00,
        DMA_WRITE = 2'b01,
        DMA_BURST = 2'b10
    } dma_operation_e;
endpackage


interface dma_if(input logic clk);
    import dma_types_pkg::*;

    logic           rst_n;
    logic           req;
    dma_operation_e operation;
    logic [1:0]     channel;
    logic [31:0]    src_addr;
    logic [31:0]    dst_addr;
    logic [15:0]    length;
    logic [3:0]     burst_len;

    // Assignment 5: new priority field
    logic [1:0]     priority_level;

    logic           ack;
    logic           done;

    clocking drv_cb @(negedge clk);
        default input #1step output #0;
        output req, operation, channel, src_addr, dst_addr, length, burst_len;
        output priority_level;   // Assign 5
        input  ack, done;
    endclocking

    modport DRIVER (clocking drv_cb, input rst_n);
    modport DUT (
        input  clk, rst_n, req, operation, channel,
               src_addr, dst_addr, length, burst_len, priority_level,
        output ack, done
    );
endinterface


// ============================================================================
// PACKAGE
// ============================================================================
package dma_uvm_pkg;
    import uvm_pkg::*;
    import dma_types_pkg::*;

    // ========================================================================
    // 1. TRANSACTION — with priority_level (Assign 5)
    // ========================================================================
    class dma_transaction extends uvm_sequence_item;
        rand dma_operation_e operation;
        rand bit [1:0]       channel;
        rand bit [31:0]      src_addr;
        rand bit [31:0]      dst_addr;
        rand bit [15:0]      length;
        rand bit [7:0]       transaction_id;
        rand bit [3:0]       burst_len;
        rand bit [1:0]       priority_level;   // Assign 5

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
        constraint priority_c { priority_level inside {[0:3]}; }   // Assign 5

        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_enum(dma_operation_e, operation, UVM_DEFAULT)
            `uvm_field_int(channel,        UVM_DEFAULT)
            `uvm_field_int(src_addr,       UVM_DEFAULT)
            `uvm_field_int(dst_addr,       UVM_DEFAULT)
            `uvm_field_int(length,         UVM_DEFAULT)
            `uvm_field_int(transaction_id, UVM_DEFAULT)
            `uvm_field_int(burst_len,      UVM_DEFAULT)
            `uvm_field_int(priority_level, UVM_DEFAULT)   // Assign 5
        `uvm_object_utils_end

        function new(string name = "dma_transaction"); super.new(name); endfunction

        function string convert2string();
            return $sformatf("ID=%0d OP=%s CH=%0d SRC=%08h DST=%08h LEN=%0d BURST=%0d PRI=%0d",
                             transaction_id, operation.name(), channel,
                             src_addr, dst_addr, length, burst_len, priority_level);
        endfunction
    endclass


    // ========================================================================
    // 2. SEQUENCER
    // ========================================================================
    class dma_sequencer extends uvm_sequencer #(dma_transaction);
        `uvm_component_utils(dma_sequencer)
        function new(string name, uvm_component parent); super.new(name, parent); endfunction
    endclass


    // ========================================================================
    // 3. DRIVER — full protocol with configurable timeouts
    // ========================================================================
    class dma_driver extends uvm_driver #(dma_transaction);
        `uvm_component_utils(dma_driver)

        virtual dma_if.DRIVER vif;
        int transaction_count = 0;

        // Assignment 1: configurable timeouts via config_db
        int ack_timeout  = 50;
        int done_timeout = 100;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if.DRIVER)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "DMA virtual interface not configured")
            // Assignment 1: pull timeout overrides if any
            void'(uvm_config_db#(int)::get(this, "", "ack_timeout",  ack_timeout));
            void'(uvm_config_db#(int)::get(this, "", "done_timeout", done_timeout));
        endfunction

        task drive_idle();
            vif.drv_cb.req            <= 1'b0;
            vif.drv_cb.operation      <= DMA_READ;
            vif.drv_cb.channel        <= '0;
            vif.drv_cb.src_addr       <= '0;
            vif.drv_cb.dst_addr       <= '0;
            vif.drv_cb.length         <= '0;
            vif.drv_cb.burst_len      <= '0;
            vif.drv_cb.priority_level <= '0;   // Assign 5
        endtask

        task wait_for_reset_release();
            do begin
                @(vif.drv_cb);
            end while (vif.rst_n !== 1'b1);
        endtask

        task drive_transfer(dma_transaction req);
            int  cycles;
            bit  accepted, completed;

            accepted  = 0;
            completed = 0;

            `uvm_info("DMA_DRIVER",
                      $sformatf("Driving: %s", req.convert2string()), UVM_MEDIUM)

            wait_for_reset_release();

            // Drive all fields including priority_level
            vif.drv_cb.operation      <= req.operation;
            vif.drv_cb.channel        <= req.channel;
            vif.drv_cb.src_addr       <= req.src_addr;
            vif.drv_cb.dst_addr       <= req.dst_addr;
            vif.drv_cb.length         <= req.length;
            vif.drv_cb.burst_len      <= req.burst_len;
            vif.drv_cb.priority_level <= req.priority_level;   // Assign 5
            vif.drv_cb.req            <= 1'b1;

            // ACK wait with configurable timeout
            cycles = 0;
            while (!accepted && cycles < ack_timeout) begin
                @(vif.drv_cb);
                cycles++;
                if (vif.rst_n !== 1'b1) `uvm_fatal("RESET", "Reset during ACK wait")
                if (vif.drv_cb.ack === 1'b1) accepted = 1;
            end
            if (!accepted) `uvm_fatal("ACK_TIMEOUT",
                $sformatf("DMA ACK timeout after %0d cycles", ack_timeout))

            `uvm_info("DMA_DRIVER", "DMA request accepted", UVM_LOW)
            vif.drv_cb.req <= 1'b0;

            // DONE wait with configurable timeout
            cycles = 0;
            while (!completed && cycles < done_timeout) begin
                @(vif.drv_cb);
                cycles++;
                if (vif.rst_n !== 1'b1) `uvm_fatal("RESET", "Reset during DONE wait")
                if (vif.drv_cb.done === 1'b1) completed = 1;
            end
            if (!completed) `uvm_fatal("DONE_TIMEOUT",
                $sformatf("DMA DONE timeout after %0d cycles", done_timeout))

            `uvm_info("DMA_DRIVER", "DMA transfer completed", UVM_LOW)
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
    // 3b. TRY_NEXT_ITEM DRIVER (Assignment 6)
    // ========================================================================
    // CONCEPT: try_next_item is non-blocking — returns null if no item ready.
    //          Combined with a clock wait, it prevents the driver from
    //          busy-spinning on the sequencer.
    // ========================================================================
    class dma_driver_nonblocking extends dma_driver;
        `uvm_component_utils(dma_driver_nonblocking)

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        task run_phase(uvm_phase phase);
            dma_transaction req;
            drive_idle();
            wait_for_reset_release();

            forever begin
                seq_item_port.try_next_item(req);
                if (req != null) begin
                    transaction_count++;
                    drive_transfer(req);
                    seq_item_port.item_done();
                end else begin
                    // No item ready — wait one clock instead of busy-spinning
                    @(vif.drv_cb);
                end
            end
        endtask
    endclass


    // ========================================================================
    // 4. AGENT — chooses driver via config_db (base or non-blocking)
    // ========================================================================
    class dma_agent extends uvm_agent;
        `uvm_component_utils(dma_agent)

        dma_sequencer seqr;
        dma_driver    drv;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            bit use_nonblocking;
            super.build_phase(phase);
            seqr = dma_sequencer::type_id::create("seqr", this);
            void'(uvm_config_db#(bit)::get(this, "", "use_nonblocking", use_nonblocking));
            if (use_nonblocking)
                drv = dma_driver_nonblocking::type_id::create("drv", this);
            else
                drv = dma_driver::type_id::create("drv", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            drv.seq_item_port.connect(seqr.seq_item_export);
        endfunction
    endclass


    // ========================================================================
    // 5. ENV
    // ========================================================================
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        dma_agent agent;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent = dma_agent::type_id::create("agent", this);
        endfunction
    endclass


    // ========================================================================
    // 6. SEQUENCES
    // ========================================================================
    class dma_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_sequence)
        function new(string name = "dma_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            `uvm_info("DMA_SEQ", "Starting DMA sequence", UVM_LOW)
            repeat (10) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize()) `uvm_fatal("RAND", "DMA randomize failed")
                finish_item(req);
            end
            `uvm_info("DMA_SEQ", "DMA sequence completed", UVM_LOW)
        endtask
    endclass


    // ---- Assignment 7: Directed sequence (3+3+3) ----
    class dma_directed_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_directed_sequence)
        function new(string name = "dma_directed_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            `uvm_info("DIR_SEQ", "Starting Directed DMA Sequence", UVM_LOW)

            // 3 READ on ch 0
            repeat (3) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize() with { operation == DMA_READ; channel == 2'd0; })
                    `uvm_fatal("RAND", "READ randomize failed")
                finish_item(req);
            end
            // 3 WRITE on ch 1
            repeat (3) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize() with { operation == DMA_WRITE; channel == 2'd1; })
                    `uvm_fatal("RAND", "WRITE randomize failed")
                finish_item(req);
            end
            // 3 BURST on ch 2
            repeat (3) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize() with { operation == DMA_BURST; channel == 2'd2; })
                    `uvm_fatal("RAND", "BURST randomize failed")
                finish_item(req);
            end
            `uvm_info("DIR_SEQ", "Directed sequence completed (9 transactions)", UVM_LOW)
        endtask
    endclass


    // ========================================================================
    // 7. TESTS
    // ========================================================================

    // ---- Base test (Assignment 1: configurable timeout) ----
    class dma_test extends uvm_test;
        `uvm_component_utils(dma_test)
        dma_env env;
        int     ack_timeout  = 50;    // can be overridden by config_db
        int     done_timeout = 100;

        function new(string name = "dma_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            // Assign 1: propagate timeout config
            uvm_config_db#(int)::set(this, "env.agent.drv", "ack_timeout",  ack_timeout);
            uvm_config_db#(int)::set(this, "env.agent.drv", "done_timeout", done_timeout);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_sequence seq;
            phase.raise_objection(this);
            seq = dma_sequence::type_id::create("seq");
            seq.start(env.agent.seqr);
            `uvm_info("DMA_TEST",
                      $sformatf("Test done. Transactions=%0d", env.agent.drv.transaction_count),
                      UVM_LOW)
            phase.drop_objection(this);
        endtask
    endclass


    // ---- Assignment 1: short-timeout test (with tight DUT) ----
    class dma_test_short_timeout extends dma_test;
        `uvm_component_utils(dma_test_short_timeout)
        function new(string name = "dma_test_short_timeout", uvm_component parent = null);
            super.new(name, parent);
            ack_timeout  = 10;    // tight timeout
            done_timeout = 50;
        endfunction
    endclass


    // ---- Assignment 2: ACK-timeout test (DUT doesn't ack) ----
    class dma_test_missing_ack extends dma_test;
        `uvm_component_utils(dma_test_missing_ack)
        function new(string name = "dma_test_missing_ack", uvm_component parent = null);
            super.new(name, parent);
            ack_timeout  = 10;
            done_timeout = 50;
        endfunction
        // Relies on DUT being in "no ACK" mode via tb_top plusarg
    endclass


    // ---- Assignment 3: DONE-timeout test (DUT doesn't complete) ----
    class dma_test_missing_done extends dma_test;
        `uvm_component_utils(dma_test_missing_done)
        function new(string name = "dma_test_missing_done", uvm_component parent = null);
            super.new(name, parent);
            ack_timeout  = 10;
            done_timeout = 20;
        endfunction
        // Relies on DUT being in "no DONE" mode via tb_top plusarg
    endclass


    // ---- Assignment 6: try_next_item test ----
    class dma_test_nonblocking extends dma_test;
        `uvm_component_utils(dma_test_nonblocking)
        function new(string name = "dma_test_nonblocking", uvm_component parent = null);
            super.new(name, parent);
        endfunction
        function void build_phase(uvm_phase phase);
            uvm_config_db#(bit)::set(this, "env.agent", "use_nonblocking", 1'b1);
            super.build_phase(phase);
        endfunction
    endclass


    // ---- Assignment 7: directed sequence test ----
    class dma_test_directed extends dma_test;
        `uvm_component_utils(dma_test_directed)
        function new(string name = "dma_test_directed", uvm_component parent = null);
            super.new(name, parent);
        endfunction
        task run_phase(uvm_phase phase);
            dma_directed_sequence dseq;
            phase.raise_objection(this);
            dseq = dma_directed_sequence::type_id::create("dseq");
            dseq.start(env.agent.seqr);
            `uvm_info("DMA_TEST",
                      $sformatf("Directed test done. Transactions=%0d",
                                env.agent.drv.transaction_count), UVM_LOW)
            phase.drop_objection(this);
        endtask
    endclass

endpackage


// ============================================================================
// DUT — with mode selectors for fault injection (Assignments 2 & 3)
// ============================================================================
module dma_dut (
    dma_if.DUT bus,
    input  logic inject_no_ack,
    input  logic inject_no_done
);
    logic   busy;
    integer remaining_cycles;

    always_ff @(posedge bus.clk or negedge bus.rst_n) begin
        if (!bus.rst_n) begin
            busy             <= 1'b0;
            remaining_cycles <= 0;
            bus.ack          <= 1'b0;
            bus.done         <= 1'b0;
        end else begin
            bus.ack  <= 1'b0;
            bus.done <= 1'b0;

            if (!busy) begin
                if (bus.req) begin
                    busy <= 1'b1;
                    // Assign 2: optionally skip ACK
                    if (!inject_no_ack) bus.ack <= 1'b1;
                    remaining_cycles <= (bus.length == 0) ? 1 : bus.length;
                end
            end else begin
                if (remaining_cycles <= 1) begin
                    busy             <= 1'b0;
                    remaining_cycles <= 0;
                    // Assign 3: optionally skip DONE
                    if (!inject_no_done) bus.done <= 1'b1;
                end else begin
                    remaining_cycles <= remaining_cycles - 1;
                end
            end
        end
    end
endmodule


// ============================================================================
// TOP MODULE
// ============================================================================
module tb_top;
    import uvm_pkg::*;
    import dma_types_pkg::*;
    import dma_uvm_pkg::*;

    logic clk;
    logic inject_no_ack;
    logic inject_no_done;
    int   reset_cycles;

    dma_if dma_vif(clk);

    // ---- Clock ----
    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    // ---- Reset (Assignment 4: duration configurable via plusarg) ----
    initial begin
        reset_cycles = 5;
        void'($value$plusargs("RESET_CYCLES=%d", reset_cycles));
        dma_vif.rst_n = 1'b0;
        repeat (reset_cycles) @(posedge clk);
        dma_vif.rst_n = 1'b1;
        $display("[TB] Reset released after %0d cycles", reset_cycles);
    end

    // ---- DUT ----
    dma_dut dut (
        .bus           (dma_vif),
        .inject_no_ack (inject_no_ack),
        .inject_no_done(inject_no_done)
    );

    // ---- UVM configuration ----
    initial begin
        inject_no_ack  = $test$plusargs("INJECT_NO_ACK");
        inject_no_done = $test$plusargs("INJECT_NO_DONE");
        $display("[TB] inject_no_ack=%0b inject_no_done=%0b", inject_no_ack, inject_no_done);

        uvm_config_db#(virtual dma_if.DRIVER)::set(
            null, "uvm_test_top.env.agent.drv", "vif", dma_vif
        );

      //run_test("dma_test_short_timeout");
      //run_test("dma_test_missing_ack");
      //run_test("dma_test_missing_done"); 
     // run_test("dma_test_nonblocking");
      run_test("dma_test_directed");
      
      
    end
endmodule 
