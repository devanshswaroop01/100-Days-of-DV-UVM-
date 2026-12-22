// ============================================================================
// Day 62 — UVM Sequencer Arbitration, Locking, and Grabbing
// ============================================================================
// Core lesson: three mechanisms control which sequence gets the driver.
//
//   set_arbitration(mode) — how the sequencer picks among queued sequences
//     UVM_SEQ_ARB_FIFO          — first come, first served
//     UVM_SEQ_ARB_STRICT_FIFO   — strict priority, FIFO within same priority
//     UVM_SEQ_ARB_WEIGHTED      — weighted random
//     UVM_SEQ_ARB_RANDOM        — pure random
//
//   lock(m_sequencer) / unlock(m_sequencer) — block NEW start_item requests
//     from other sequences, but let the CURRENT item finish first.
//     Lower priority — waits for the in-flight item.
//
//   grab(m_sequencer) / ungrab(m_sequencer) — jump ahead of queued sequences.
//     INTERRUPTS the queue. Higher priority. Use for urgent single transactions.
//
// In this test:
//   Exp 1: normal_seq + lock_seq forked. lock waits for normal_seq's current
//          item, then holds the sequencer for 5 exclusive items.
//   Exp 2: normal_seq + grab_seq forked. grab jumps in immediately, runs 3
//          exclusive items, then releases.
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

// ---------------------------------------------------------------------------
// Interface
// ---------------------------------------------------------------------------
interface dma_if(input logic clk);
    logic        reset_n;
    logic        valid;
    logic        ready;
    logic [1:0]  channel;
    logic [31:0] src_addr, dst_addr;
    logic [15:0] length;
endinterface


package dma_arb_pkg;
    import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // 1. Transaction
    // -----------------------------------------------------------------------
    class dma_transaction extends uvm_sequence_item;
        rand bit [1:0]  channel;
        rand bit [31:0] src_addr, dst_addr;
        rand bit [15:0] length;
        int unsigned    txn_id;
        string          source;

        constraint channel_c     { channel inside {[0:3]}; }
        constraint length_c      { length inside {[1:256]}; }
        constraint alignment_c   { src_addr[1:0] == 0; dst_addr[1:0] == 0; }
        constraint diff_addr_c   { src_addr != dst_addr; }

        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_int(channel,  UVM_ALL_ON)
            `uvm_field_int(src_addr, UVM_ALL_ON)
            `uvm_field_int(dst_addr, UVM_ALL_ON)
            `uvm_field_int(length,   UVM_ALL_ON)
            `uvm_field_int(txn_id,   UVM_ALL_ON)
            `uvm_field_string(source, UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_transaction");
            super.new(name);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 2. Sequencer
    // -----------------------------------------------------------------------
    class dma_sequencer extends uvm_sequencer #(dma_transaction);
        `uvm_component_utils(dma_sequencer)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 3. Driver
    // -----------------------------------------------------------------------
    class dma_driver extends uvm_driver #(dma_transaction);
        `uvm_component_utils(dma_driver)
        virtual dma_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "vif not configured")
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction req;
            vif.valid = 0; vif.channel = 0;
            vif.src_addr = 0; vif.dst_addr = 0; vif.length = 0;
            wait (vif.reset_n == 1);

            forever begin
                seq_item_port.get_next_item(req);
                `uvm_info("DRIVER", $sformatf("ACCEPTED source=%s ID=%0d CH=%0d",
                          req.source, req.txn_id, req.channel), UVM_MEDIUM)

                @(negedge vif.clk);
                vif.valid = 1; vif.channel = req.channel;
                vif.src_addr = req.src_addr; vif.dst_addr = req.dst_addr;
                vif.length = req.length;

                do @(posedge vif.clk); while (vif.ready !== 1);

                `uvm_info("DRIVER", $sformatf("COMPLETED source=%s ID=%0d",
                          req.source, req.txn_id), UVM_MEDIUM)

                @(negedge vif.clk);
                vif.valid = 0;
                seq_item_port.item_done();
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 4. Normal sequence — 6 tx, mixed channels
    // -----------------------------------------------------------------------
    class dma_normal_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_normal_sequence)
        int unsigned first_id;

        function new(string name = "dma_normal_sequence");
            super.new(name);
            first_id = 0;
        endfunction

        task body();
            dma_transaction req;
            `uvm_info("NORMAL", "started", UVM_MEDIUM)
            for (int i = 0; i < 6; i++) begin
                req = dma_transaction::type_id::create($sformatf("normal_%0d", i));
                start_item(req);
                if (!req.randomize() with {
                        channel  == (i % 4);
                        src_addr == (32'h1000_0000 + i*32'h100);
                        dst_addr == (32'h2000_0000 + i*32'h100);
                        length   == 32;
                    })
                    `uvm_fatal("RAND", "normal randomize failed")
                req.txn_id = first_id + i;
                req.source = "NORMAL";
                `uvm_info("NORMAL", $sformatf("request ID=%0d", req.txn_id), UVM_MEDIUM)
                finish_item(req);
                #2ns;
            end
            `uvm_info("NORMAL", "completed", UVM_MEDIUM)
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 5. Lock sequence — 5 tx (was 3), channel 2
    // -----------------------------------------------------------------------
    class dma_lock_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_lock_sequence)

        function new(string name = "dma_lock_sequence");
            super.new(name);
        endfunction

        task body();
            dma_transaction req;
            #12ns;   // let normal_seq start first

            `uvm_info("LOCK_SEQ", "requesting lock", UVM_MEDIUM)
            lock(m_sequencer);
            `uvm_info("LOCK_SEQ", "LOCK GRANTED", UVM_MEDIUM)

            repeat (5) begin   // was repeat(3) — now 5 (from the "extension")
                req = dma_transaction::type_id::create("lock_req");
                start_item(req);
                if (!req.randomize() with { channel == 2; length == 64; })
                    `uvm_fatal("RAND", "lock randomize failed")
                // FIX: single txn_id assignment (was double: 100+ch then 100+$time)
                req.txn_id = 100 + req.channel;   // always 102
                req.source = "LOCK";
                `uvm_info("LOCK_SEQ", $sformatf("exclusive ID=%0d", req.txn_id), UVM_MEDIUM)
                finish_item(req);
            end

            unlock(m_sequencer);
            `uvm_info("LOCK_SEQ", "LOCK RELEASED", UVM_MEDIUM)
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 6. Grab sequence — 3 tx, channel 3
    // -----------------------------------------------------------------------
    class dma_grab_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_grab_sequence)

        function new(string name = "dma_grab_sequence");
            super.new(name);
        endfunction

        task body();
            dma_transaction req;
            #12ns;

            `uvm_info("GRAB_SEQ", "requesting grab", UVM_MEDIUM)
            grab(m_sequencer);
            `uvm_info("GRAB_SEQ", "GRAB GRANTED", UVM_MEDIUM)

            for (int i = 0; i < 3; i++) begin
                req = dma_transaction::type_id::create($sformatf("grab_%0d", i));
                start_item(req);
                if (!req.randomize() with { channel == 3; length == 128; })
                    `uvm_fatal("RAND", "grab randomize failed")
                req.txn_id = 200 + i;
                req.source = "GRAB";
                `uvm_info("GRAB_SEQ", $sformatf("exclusive ID=%0d", req.txn_id), UVM_MEDIUM)
                finish_item(req);
            end

            ungrab(m_sequencer);
            `uvm_info("GRAB_SEQ", "GRAB RELEASED", UVM_MEDIUM)
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 7. Agent
    // -----------------------------------------------------------------------
    class dma_agent extends uvm_agent;
        `uvm_component_utils(dma_agent)
        dma_sequencer sequencer;
        dma_driver    driver;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sequencer = dma_sequencer::type_id::create("sequencer", this);
            driver    = dma_driver::type_id::create("driver", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            driver.seq_item_port.connect(sequencer.seq_item_export);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 8. Env
    // -----------------------------------------------------------------------
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        dma_agent agent;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent = dma_agent::type_id::create("agent", this);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 9. Test — lock + grab experiments
    // -----------------------------------------------------------------------
    class dma_arbitration_test extends uvm_test;
        `uvm_component_utils(dma_arbitration_test)
        dma_env env;

        function new(string name = "dma_arbitration_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        function void end_of_elaboration_phase(uvm_phase phase);
            super.end_of_elaboration_phase(phase);
            // STRICT_FIFO with equal priorities (both default = 100) is FIFO
            env.agent.sequencer.set_arbitration(UVM_SEQ_ARB_STRICT_FIFO);
            `uvm_info("TEST", "arbitration: STRICT_FIFO (equal priority = FIFO)", UVM_MEDIUM)
        endfunction

        task run_phase(uvm_phase phase);
            dma_normal_sequence normal_seq1, normal_seq2;
            dma_lock_sequence   lock_seq;
            dma_grab_sequence   grab_seq;

            phase.raise_objection(this, "arbitration experiments");

            // ===== Experiment 1: lock =====
            // lock() waits for normal_seq's CURRENT item, then blocks new
            // start_item requests until unlock. Lower priority.
            `uvm_info("TEST", "========== LOCK EXPERIMENT ==========", UVM_MEDIUM)
            normal_seq1 = dma_normal_sequence::type_id::create("normal_seq1");
            lock_seq    = dma_lock_sequence::type_id::create("lock_seq");
            fork
                normal_seq1.start(env.agent.sequencer);   // no priority arg
                lock_seq.start(env.agent.sequencer);
            join

            // ===== Experiment 2: grab =====
            // grab() jumps ahead of queued sequences. Higher priority.
            `uvm_info("TEST", "========== GRAB EXPERIMENT ==========", UVM_MEDIUM)
            normal_seq2 = dma_normal_sequence::type_id::create("normal_seq2");
            normal_seq2.first_id = 50;
            grab_seq    = dma_grab_sequence::type_id::create("grab_seq");
            fork
                normal_seq2.start(env.agent.sequencer);
                grab_seq.start(env.agent.sequencer);
            join

            `uvm_info("TEST", "both experiments completed", UVM_MEDIUM)
            phase.drop_objection(this, "done");
        endtask
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import dma_arb_pkg::*;

    logic clk;
    dma_if dma_vif(clk);

    initial begin
        clk = 0;
        forever #5 clk = ~clk;
    end

    initial begin
        dma_vif.reset_n = 0;
        dma_vif.ready   = 1;   // always-ready receiver
        dma_vif.valid   = 0;
        dma_vif.channel = 0;
        dma_vif.src_addr = 0;
        dma_vif.dst_addr = 0;
        dma_vif.length   = 0;
        repeat (3) @(posedge clk);
        @(negedge clk);
        dma_vif.reset_n = 1;
    end

    initial begin
        uvm_config_db#(virtual dma_if)::set(null,
            "uvm_test_top.env.agent.driver", "vif", dma_vif);
        run_test("dma_arbitration_test");
    end
endmodule
