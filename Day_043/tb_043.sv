// ============================================================================
// Day 43 — UVM Sequences: Layering, Concurrency, and Arbitration
// ============================================================================
// Base: dma_uvm_pkg with transaction, sequencer, driver, env, test
// All 5 assignments integrated into a single testbench:
//   1. 4-channel sequence (20 transactions)
//   2. Fixed-length burst sequence (burst_len=4)
//   3. Unique transaction ID sequence (FIXED: class member, not static)
//   4. Layered parent sequence (invokes 3 children sequentially)
//   5. Arbitration experiment — TWO tests: FIFO vs RANDOM
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"


package dma_uvm_pkg;
    import uvm_pkg::*;

    // ========================================================================
    // 1. ENUM
    // ========================================================================
    typedef enum bit [1:0] {
        DMA_READ  = 2'b00,
        DMA_WRITE = 2'b01,
        DMA_BURST = 2'b10
    } dma_operation_e;


    // ========================================================================
    // 2. TRANSACTION
    // ========================================================================
    class dma_transaction extends uvm_sequence_item;
        rand dma_operation_e operation;
        rand bit [1:0]       channel;
        rand bit [31:0]      src_addr;
        rand bit [31:0]      dst_addr;
        rand bit [15:0]      length;
        rand bit [7:0]       transaction_id;
        rand bit [3:0]       burst_len;

        constraint channel_c {
            channel inside {[0:3]};
        }
        constraint operation_c {
            operation dist { DMA_READ := 40, DMA_WRITE := 40, DMA_BURST := 20 };
        }
        constraint address_c {
            src_addr inside {[32'h1000:32'hFFFF]};
            dst_addr inside {[32'h1000:32'hFFFF]};
        }
        constraint length_c {
            length inside {[1:256]};
        }
        constraint burst_c {
            if (operation == DMA_BURST)
                burst_len inside {[2:8]};
            else
                burst_len == 1;
        }

        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_enum(dma_operation_e, operation, UVM_DEFAULT)
            `uvm_field_int(channel,        UVM_DEFAULT)
            `uvm_field_int(src_addr,       UVM_DEFAULT)
            `uvm_field_int(dst_addr,       UVM_DEFAULT)
            `uvm_field_int(length,         UVM_DEFAULT)
            `uvm_field_int(transaction_id, UVM_DEFAULT)
            `uvm_field_int(burst_len,      UVM_DEFAULT)
        `uvm_object_utils_end

        function new(string name = "dma_transaction");
            super.new(name);
        endfunction

        function string convert2string();
            return $sformatf("ID=%0d OP=%s CH=%0d SRC=%08h DST=%08h LEN=%0d BURST=%0d",
                             transaction_id, operation.name(), channel,
                             src_addr, dst_addr, length, burst_len);
        endfunction
    endclass


    // ========================================================================
    // 3. SEQUENCER
    // ========================================================================
    class dma_sequencer extends uvm_sequencer #(dma_transaction);
        `uvm_component_utils(dma_sequencer)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass


    // ========================================================================
    // 4. DRIVER — with optional display of transaction order
    // ========================================================================
    class dma_driver extends uvm_driver #(dma_transaction);
        `uvm_component_utils(dma_driver)

        int transaction_count = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction req;
            forever begin
                seq_item_port.get_next_item(req);
                transaction_count++;
                `uvm_info("DMA_DRIVER",
                          $sformatf("[%0d] %s", transaction_count, req.convert2string()),
                          UVM_MEDIUM)
                seq_item_port.item_done();
            end
        endtask
    endclass


    // ========================================================================
    // 5. BASE SEQUENCES (from base file)
    // ========================================================================

    // ---- Random sequence ----
    class dma_random_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_random_sequence)
        function new(string name = "dma_random_sequence"); super.new(name); endfunction
        task body();
            dma_transaction req;
            `uvm_info("RANDOM_SEQ", "Starting random DMA sequence", UVM_LOW)
            repeat (10) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize())
                    `uvm_fatal("RAND", "Random DMA transaction failed")
                finish_item(req);
            end
            `uvm_info("RANDOM_SEQ", "Random sequence completed", UVM_LOW)
        endtask
    endclass

    // ---- Directed READ (ch 0) ----
    class dma_read_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_read_sequence)
        function new(string name = "dma_read_sequence"); super.new(name); endfunction
        task body();
            dma_transaction req;
            `uvm_info("READ_SEQ", "Starting DMA READ sequence", UVM_LOW)
            repeat (5) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize() with { operation == DMA_READ; channel == 0; })
                    `uvm_fatal("RAND", "READ randomize failed")
                finish_item(req);
            end
            `uvm_info("READ_SEQ", "READ sequence completed", UVM_LOW)
        endtask
    endclass

    // ---- Directed WRITE (ch 1) ----
    class dma_write_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_write_sequence)
        function new(string name = "dma_write_sequence"); super.new(name); endfunction
        task body();
            dma_transaction req;
            `uvm_info("WRITE_SEQ", "Starting DMA WRITE sequence", UVM_LOW)
            repeat (5) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize() with { operation == DMA_WRITE; channel == 1; })
                    `uvm_fatal("RAND", "WRITE randomize failed")
                finish_item(req);
            end
            `uvm_info("WRITE_SEQ", "WRITE sequence completed", UVM_LOW)
        endtask
    endclass

    // ---- Directed BURST (ch 2) ----
    class dma_burst_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_burst_sequence)
        function new(string name = "dma_burst_sequence"); super.new(name); endfunction
        task body();
            dma_transaction req;
            `uvm_info("BURST_SEQ", "Starting DMA BURST sequence", UVM_LOW)
            repeat (5) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize() with {
                        operation == DMA_BURST;
                        channel   == 2;
                        burst_len inside {[4:8]};
                    })
                    `uvm_fatal("RAND", "BURST randomize failed")
                finish_item(req);
            end
            `uvm_info("BURST_SEQ", "BURST sequence completed", UVM_LOW)
        endtask
    endclass


    // ========================================================================
    // ASSIGNMENT 1 — 4-Channel Sequence (20 transactions)
    // ========================================================================
    // FIXED: Noted that this is SERIAL with respect to itself — the
    //        channel loop runs ch 0→3, and each channel's 5 transactions
    //        complete before the next channel starts. To demonstrate
    //        CONCURRENT channels, you'd need 4 separate sequence instances
    //        (see Assignment 5's test, which shows this).
    // ========================================================================
    class dma_four_channel_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_four_channel_sequence)
        function new(string name = "dma_four_channel_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            `uvm_info("4CH_SEQ", "Starting 4-Channel DMA sequence", UVM_LOW)
            for (int ch = 0; ch < 4; ch++) begin
                repeat (5) begin
                    req = dma_transaction::type_id::create("req");
                    start_item(req);
                    if (!req.randomize() with { channel == ch; })
                        `uvm_fatal("RAND", $sformatf("4CH randomize failed for ch %0d", ch))
                    finish_item(req);
                end
                `uvm_info("4CH_SEQ", $sformatf("Channel %0d: 5 transactions complete", ch), UVM_MEDIUM)
            end
            `uvm_info("4CH_SEQ", "4-Channel sequence completed (Total 20)", UVM_LOW)
        endtask
    endclass


    // ========================================================================
    // ASSIGNMENT 2 — Fixed-Length Burst Sequence
    // ========================================================================
    class dma_fixed_burst_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_fixed_burst_sequence)
        function new(string name = "dma_fixed_burst_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            `uvm_info("FIXED_BURST", "Starting fixed-length (burst_len=4) burst sequence", UVM_LOW)
            repeat (20) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize() with {
                        operation == DMA_BURST;
                        burst_len == 4;
                    })
                    `uvm_fatal("RAND", "Fixed burst randomize failed")
                finish_item(req);
            end
            `uvm_info("FIXED_BURST", "Fixed-length burst sequence completed", UVM_LOW)
        endtask
    endclass


    // ========================================================================
    // ASSIGNMENT 3 — Unique Transaction ID Sequence
    // ========================================================================
    // FIXED: id_counter is a CLASS MEMBER (not `static` in a task — that's
    //        illegal in SV). Each sequence instance gets its own counter.
    //        If you want GLOBAL uniqueness across all instances, use static
    //        class member — but that's usually wrong (each sequence should
    //        be independently reproducible).
    // ========================================================================
    class dma_unique_id_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_unique_id_sequence)

        // Class member — each sequence instance has its own counter
        protected int unsigned id_counter = 0;

        function new(string name = "dma_unique_id_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            `uvm_info("UID_SEQ", "Starting unique ID sequence", UVM_LOW)

            repeat (15) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize())
                    `uvm_fatal("RAND", "UID randomize failed")
                // Assign unique sequence-local ID (truncate to 8 bits)
                req.transaction_id = 8'(id_counter);
                id_counter++;
                finish_item(req);
            end

            `uvm_info("UID_SEQ",
                      $sformatf("Unique ID sequence completed (%0d items)", id_counter),
                      UVM_LOW)
        endtask
    endclass


    // ========================================================================
    // ASSIGNMENT 4 — Layered Parent Sequence
    // ========================================================================
    // This demonstrates SEQUENTIAL layering: the parent invokes child1,
    // waits for it, then child2, then child3. Total runtime = sum of
    // children's runtimes. To run children CONCURRENTLY, use fork...join.
    // ========================================================================
    class dma_layered_parent_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_layered_parent_sequence)
        function new(string name = "dma_layered_parent_sequence"); super.new(name); endfunction

        task body();
            dma_read_sequence  r_seq;
            dma_write_sequence w_seq;
            dma_burst_sequence b_seq;

            `uvm_info("PARENT_SEQ", "Starting Layered Parent Sequence (sequential)", UVM_LOW)

            r_seq = dma_read_sequence::type_id::create("r_seq");
            w_seq = dma_write_sequence::type_id::create("w_seq");
            b_seq = dma_burst_sequence::type_id::create("b_seq");

            // Sequential execution — each blocks until complete
            r_seq.start(m_sequencer);
            `uvm_info("PARENT_SEQ", "READ finished", UVM_LOW)

            w_seq.start(m_sequencer);
            `uvm_info("PARENT_SEQ", "WRITE finished", UVM_LOW)

            b_seq.start(m_sequencer);
            `uvm_info("PARENT_SEQ", "BURST finished", UVM_LOW)

            `uvm_info("PARENT_SEQ", "All layered sub-sequences completed", UVM_LOW)
        endtask
    endclass


    // ========================================================================
    // ENV + TEST
    // ========================================================================
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        dma_sequencer seqr;
        dma_driver    drv;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            seqr = dma_sequencer::type_id::create("seqr", this);
            drv  = dma_driver::type_id::create("drv", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            drv.seq_item_port.connect(seqr.seq_item_export);
        endfunction
    endclass


    // ========================================================================
    // BASE TEST — 4 concurrent sequences with FIFO arbitration
    // ========================================================================
    class dma_test extends uvm_test;
        `uvm_component_utils(dma_test)
        dma_env env;

        function new(string name = "dma_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_read_sequence   read_seq;
            dma_write_sequence  write_seq;
            dma_burst_sequence  burst_seq;
            dma_random_sequence random_seq;

            phase.raise_objection(this);
            read_seq   = dma_read_sequence::type_id::create("read_seq");
            write_seq  = dma_write_sequence::type_id::create("write_seq");
            burst_seq  = dma_burst_sequence::type_id::create("burst_seq");
            random_seq = dma_random_sequence::type_id::create("random_seq");

            env.seqr.set_arbitration(UVM_SEQ_ARB_FIFO);
            `uvm_info("DMA_TEST", "Starting 4 concurrent sequences (FIFO)", UVM_LOW)

            fork
                read_seq.start(env.seqr);
                write_seq.start(env.seqr);
                burst_seq.start(env.seqr);
                random_seq.start(env.seqr);
            join

            `uvm_info("DMA_TEST",
                      $sformatf("All sequences done. Total = %0d", env.drv.transaction_count),
                      UVM_LOW)
            phase.drop_objection(this);
        endtask
    endclass


    // ========================================================================
    // ASSIGNMENT 5 — Two arbitration tests: FIFO vs RANDOM
    // ========================================================================
    class dma_arb_fifo_test extends uvm_test;
        `uvm_component_utils(dma_arb_fifo_test)
        dma_env env;

        function new(string name = "dma_arb_fifo_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_read_sequence   read_seq;
            dma_write_sequence  write_seq;
            dma_burst_sequence  burst_seq;

            phase.raise_objection(this);
            env.seqr.set_arbitration(UVM_SEQ_ARB_FIFO);

            read_seq  = dma_read_sequence::type_id::create("read_seq");
            write_seq = dma_write_sequence::type_id::create("write_seq");
            burst_seq = dma_burst_sequence::type_id::create("burst_seq");

            `uvm_info("ARB_FIFO", "FIFO arbitration — expect read_seq first, then write, then burst", UVM_LOW)
            fork
                read_seq.start(env.seqr);
                write_seq.start(env.seqr);
                burst_seq.start(env.seqr);
            join
            phase.drop_objection(this);
        endtask
    endclass


    class dma_arb_random_test extends uvm_test;
        `uvm_component_utils(dma_arb_random_test)
        dma_env env;

        function new(string name = "dma_arb_random_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_read_sequence   read_seq;
            dma_write_sequence  write_seq;
            dma_burst_sequence  burst_seq;

            phase.raise_objection(this);
            env.seqr.set_arbitration(UVM_SEQ_ARB_RANDOM);

            read_seq  = dma_read_sequence::type_id::create("read_seq");
            write_seq = dma_write_sequence::type_id::create("write_seq");
            burst_seq = dma_burst_sequence::type_id::create("burst_seq");

            `uvm_info("ARB_RANDOM", "RANDOM arbitration — expect interleaved OP/CH mix", UVM_LOW)
            fork
                read_seq.start(env.seqr);
                write_seq.start(env.seqr);
                burst_seq.start(env.seqr);
            join
            phase.drop_objection(this);
        endtask
    endclass

endpackage


// ============================================================================
// TOP MODULE
// ============================================================================
module tb_top;
    import uvm_pkg::*;
    import dma_uvm_pkg::*;

    initial begin
    //  run_test("dma_test");   // reads +UVM_TESTNAME
    //  run_test("dma_arb_fifo_test");
      run_test("dma_arb_random_test");
    end
endmodule
