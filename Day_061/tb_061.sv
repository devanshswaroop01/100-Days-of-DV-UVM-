// ============================================================================
// Day 61 — Advanced UVM Sequences: Callbacks, Pre/Post Hooks, Start Options
// ============================================================================
// Core lesson: a UVM sequence has TWO layers of hooks.
//
//   SEQUENCE-LEVEL (controlled by call_pre_post):
//     pre_start()  → always runs
//     pre_body()   → runs only if call_pre_post=1
//     body()       → the sequence's work
//     post_body()  → runs only if call_pre_post=1
//     post_start() → always runs
//
//   ITEM-LEVEL (always runs, inside start_item/finish_item):
//     start_item(req) → pre_do(is_item) → randomize(req) → mid_do(req)
//                     → finish_item(req) → post_do(req)
//
// `call_pre_post = 0` disables ONLY pre_body/post_body. The item-level
// hooks (pre_do/mid_do/post_do) still fire, and pre_start/post_start
// still fire.
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package day61_advanced_seq_pkg;
    import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // 1. Transaction
    // -----------------------------------------------------------------------
    class dma_transaction extends uvm_sequence_item;
        rand bit [1:0]  channel;
        rand bit [31:0] src_addr, dst_addr;
        rand bit [15:0] length;
        int unsigned    txn_id;

        constraint channel_c   { channel inside {[0:3]}; }
        constraint length_c    { length inside {[1:256]}; }
        constraint alignment_c { src_addr[1:0] == 0; dst_addr[1:0] == 0; }
        constraint diff_addr_c { src_addr != dst_addr; }

        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_int(channel,  UVM_ALL_ON)
            `uvm_field_int(src_addr, UVM_ALL_ON)
            `uvm_field_int(dst_addr, UVM_ALL_ON)
            `uvm_field_int(length,   UVM_ALL_ON)
            `uvm_field_int(txn_id,   UVM_ALL_ON)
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

        virtual dma_if vif;   // forward-declared interface below
        int unsigned driven_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db #(virtual dma_if)::get(this, "", "vif", vif))
                `uvm_fatal("DRV", "vif not configured")
            driven_count = 0;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            vif.valid = 0;
            wait (vif.reset_n === 1'b1);

            forever begin
                seq_item_port.get_next_item(tr);
                @(negedge vif.clk);
                vif.valid    = 1;
                vif.channel  = tr.channel;
                vif.src_addr = tr.src_addr;
                vif.dst_addr = tr.dst_addr;
                vif.length   = tr.length;

                do @(posedge vif.clk); while (vif.ready !== 1);

                @(negedge vif.clk);
                vif.valid = 0;
                driven_count++;
                `uvm_info("DRV", $sformatf("ID=%0d CH=%0d LEN=%0d",
                          tr.txn_id, tr.channel, tr.length), UVM_MEDIUM)
                seq_item_port.item_done();
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 4. Advanced sequence — all 5 sequence-level + 3 item-level hooks
    // -----------------------------------------------------------------------
    class dma_advanced_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_advanced_sequence)

        int unsigned num_transactions = 8;

        function new(string name = "dma_advanced_sequence");
            super.new(name);
        endfunction

        // === SEQUENCE-LEVEL hooks ===
        task pre_start();
            `uvm_info("SEQ_HOOK", "pre_start() — always runs", UVM_LOW)
        endtask

        task pre_body();
            `uvm_info("SEQ_HOOK", "pre_body() — runs only if call_pre_post=1", UVM_LOW)
        endtask

        task body();
            dma_transaction req;
            `uvm_info("SEQ_HOOK", $sformatf("body() — %0d transactions", num_transactions), UVM_LOW)
            repeat (num_transactions) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize()) `uvm_fatal("RAND", "seq randomize failed")
                req.txn_id = req.channel;
                finish_item(req);
            end
        endtask

        task post_body();
            `uvm_info("SEQ_HOOK", "post_body() — runs only if call_pre_post=1", UVM_LOW)
        endtask

        task post_start();
            `uvm_info("SEQ_HOOK", "post_start() — always runs", UVM_LOW)
        endtask

        // === ITEM-LEVEL hooks ===
   // === ITEM-LEVEL hooks ===

// Called before the sequence item is randomized.
virtual task pre_do(bit is_item);
  `uvm_info("SEQ_ITEM_HOOK", "pre_do() — item-level, always runs",UVM_HIGH)
endtask

// Called after randomization and before finish_item().
virtual function void mid_do(uvm_sequence_item this_item);
  `uvm_info("SEQ_ITEM_HOOK", "mid_do() — item-level, always runs",UVM_HIGH)
endfunction

// Called after the driver completes the item.
virtual function void post_do(uvm_sequence_item this_item);
  `uvm_info("SEQ_ITEM_HOOK", "post_do() — item-level, always runs",UVM_HIGH)
endfunction
    endclass


    // -----------------------------------------------------------------------
    // 5. Agent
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
    // 6. Environment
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
    // 7. Test — both default and call_pre_post=0
    // -----------------------------------------------------------------------
    class dma_advanced_test extends uvm_test;
        `uvm_component_utils(dma_advanced_test)
        dma_env env;

        function new(string name = "dma_advanced_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_advanced_sequence seq1, seq2;
            phase.raise_objection(this);

            // Run 1: default (call_pre_post=1)
            `uvm_info("TEST", "===== RUN 1: default call_pre_post=1 =====", UVM_LOW)
            seq1 = dma_advanced_sequence::type_id::create("seq1");
            seq1.num_transactions = 4;
            seq1.start(env.agent.sequencer);

            // Run 2: call_pre_post=0 (disables pre_body/post_body only)
            `uvm_info("TEST", "===== RUN 2: call_pre_post=0 =====", UVM_LOW)
            seq2 = dma_advanced_sequence::type_id::create("seq2");
            seq2.num_transactions = 4;
            seq2.start(env.agent.sequencer, .call_pre_post(0));

            phase.drop_objection(this);
        endtask
    endclass

endpackage


// ---------------------------------------------------------------------------
// Interface — forward declaration moved here
// ---------------------------------------------------------------------------
interface dma_if(input logic clk);
    logic reset_n, valid, ready;
    logic [1:0]  channel;
    logic [31:0] src_addr, dst_addr;
    logic [15:0] length;
endinterface


module tb_top;
    import uvm_pkg::*;
    import day61_advanced_seq_pkg::*;

    logic clk = 0;
    always #5 clk = ~clk;

    dma_if dma_vif(clk);

    initial begin
        dma_vif.reset_n = 0; dma_vif.ready = 1; dma_vif.valid = 0;
        dma_vif.channel = 0; dma_vif.src_addr = 0; dma_vif.dst_addr = 0; dma_vif.length = 0;
        repeat (4) @(posedge clk);
        @(negedge clk);
        dma_vif.reset_n = 1;
    end

    initial begin
        uvm_config_db#(virtual dma_if)::set(null,
            "uvm_test_top.env.agent.driver", "vif", dma_vif);
        run_test("dma_advanced_test");
    end
endmodule
