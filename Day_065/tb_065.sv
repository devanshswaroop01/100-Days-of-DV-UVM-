// ============================================================================
// Day 65 — UVM Factory and Factory Overrides
// ============================================================================
// Core lesson: the factory lets you swap types WITHOUT editing source code.
//
// Two override mechanisms:
//   set_type_override_by_type(BASE, DERIVED)
//     GLOBAL — every create() for BASE returns DERIVED, regardless of path.
//
//   set_inst_override_by_type(BASE, DERIVED, "path.to.instance")
//     PATH-SPECIFIC — only create() at that path returns DERIVED.
//
// This file demonstrates:
//   - Type override: dma_transaction -> dma_tagged_transaction (ALL tx)
//   - Type override: dma_basic_sequence -> dma_error_sequence (ALL seq)
//   - Instance override: dma_driver -> dma_error_driver at agent1 ONLY
//     (agent2 keeps base driver — proves path specificity)
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

// ---------------------------------------------------------------------------
// Interface
// ---------------------------------------------------------------------------
interface dma_if(input logic clk);
    logic        reset_n, valid, ready;
    logic [1:0]  channel;
    logic [31:0] src_addr, dst_addr;
    logic [15:0] length;
endinterface


package dma_day65_pkg;
    import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // 1. Base transaction
    // -----------------------------------------------------------------------
    class dma_transaction extends uvm_sequence_item;
        rand bit [1:0]  channel;
        rand bit [31:0] src_addr, dst_addr;
        rand bit [15:0] length;
        int unsigned    txn_id;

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
        `uvm_object_utils_end

        function new(string name = "dma_transaction");
            super.new(name);
        endfunction
    endclass

    // -----------------------------------------------------------------------
    // 2. Derived transaction: tagged
    // -----------------------------------------------------------------------
    class dma_tagged_transaction extends dma_transaction;
        bit [7:0] factory_tag = 8'hA5;
        `uvm_object_utils_begin(dma_tagged_transaction)
            `uvm_field_int(factory_tag, UVM_ALL_ON)
        `uvm_object_utils_end
        function new(string name = "dma_tagged_transaction");
            super.new(name);
        endfunction
    endclass

    // -----------------------------------------------------------------------
    // 3. Derived transaction: extended with burst_mode
    // -----------------------------------------------------------------------
    class dma_extended_transaction extends dma_transaction;
        rand bit [1:0] burst_mode;   // 0=SINGLE, 1=INCR, 2=WRAP
        `uvm_object_utils_begin(dma_extended_transaction)
            `uvm_field_int(burst_mode, UVM_ALL_ON)
        `uvm_object_utils_end
        function new(string name = "dma_extended_transaction");
            super.new(name);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 4. Sequencer
    // -----------------------------------------------------------------------
    class dma_sequencer extends uvm_sequencer #(dma_transaction);
        `uvm_component_utils(dma_sequencer)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 5. Base driver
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
                `uvm_fatal("NOVIF", "DMA vif missing")
        endfunction
        task run_phase(uvm_phase phase);
            dma_transaction req;
            vif.valid = 0; vif.channel = 0;
            vif.src_addr = 0; vif.dst_addr = 0; vif.length = 0;
            wait (vif.reset_n == 1);
            forever begin
                seq_item_port.get_next_item(req);
                `uvm_info("BASE_DRIVER", $sformatf("ID=%0d CH=%0d LEN=%0d",
                          req.txn_id, req.channel, req.length), UVM_MEDIUM)
                @(negedge vif.clk);
                vif.valid = 1; vif.channel = req.channel;
                vif.src_addr = req.src_addr; vif.dst_addr = req.dst_addr;
                vif.length = req.length;
                do @(posedge vif.clk); while (vif.ready !== 1);
                @(negedge vif.clk);
                vif.valid = 0;
                seq_item_port.item_done();
            end
        endtask
    endclass

    // -----------------------------------------------------------------------
    // 6. Derived driver: debug
    // -----------------------------------------------------------------------
    class dma_debug_driver extends dma_driver;
        `uvm_component_utils(dma_debug_driver)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        task run_phase(uvm_phase phase);
            `uvm_info("DEBUG_DRIVER", "Debug driver active", UVM_MEDIUM)
            super.run_phase(phase);
        endtask
    endclass

    // -----------------------------------------------------------------------
    // 7. Derived driver: error
    // -----------------------------------------------------------------------
    class dma_error_driver extends dma_driver;
        `uvm_component_utils(dma_error_driver)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        task run_phase(uvm_phase phase);
            `uvm_info("ERROR_DRIVER", "Error driver active (would inject errors)", UVM_LOW)
            super.run_phase(phase);
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 8. Base sequence
    // -----------------------------------------------------------------------
    class dma_basic_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_basic_sequence)
        function new(string name = "dma_basic_sequence");
            super.new(name);
        endfunction
        task body();
            dma_transaction req;
            for (int i = 0; i < 3; i++) begin
                req = dma_transaction::type_id::create($sformatf("req_%0d", i));
                start_item(req);
                if (!req.randomize() with {
                        channel  == (i % 4);
                        src_addr == (32'h1000_0000 + i*32'h100);
                        dst_addr == (32'h2000_0000 + i*32'h100);
                        length   == ((i + 1) * 32);
                    })
                    `uvm_fatal("RAND", "randomize failed")
                req.txn_id = i;
                finish_item(req);
            end
        endtask
    endclass

    // -----------------------------------------------------------------------
    // 9. Derived sequence: error
    // -----------------------------------------------------------------------
    class dma_error_sequence extends dma_basic_sequence;
        `uvm_object_utils(dma_error_sequence)
        function new(string name = "dma_error_sequence");
            super.new(name);
        endfunction
        task body();
            `uvm_info("ERROR_SEQ", "error sequence active", UVM_LOW)
            super.body();
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 10. Agent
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
    // 11. Env with TWO agents
    // -----------------------------------------------------------------------
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        dma_agent agent1;
        dma_agent agent2;
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent1 = dma_agent::type_id::create("agent1", this);
            agent2 = dma_agent::type_id::create("agent2", this);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 12. Test
    // -----------------------------------------------------------------------
    class dma_factory_test extends uvm_test;
        `uvm_component_utils(dma_factory_test)
        dma_env env;

        function new(string name = "dma_factory_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);

            // Type override (GLOBAL): ALL dma_transaction -> dma_tagged_transaction
            uvm_factory::get().set_type_override_by_type(
                dma_transaction::get_type(),
                dma_tagged_transaction::get_type()
            );

            // Type override (GLOBAL): ALL dma_basic_sequence -> dma_error_sequence
            uvm_factory::get().set_type_override_by_type(
                dma_basic_sequence::get_type(),
                dma_error_sequence::get_type()
            );

            // Instance override (PATH-SPECIFIC): only agent1.driver -> dma_error_driver
            // agent2.driver stays as dma_driver — proves path specificity.
            uvm_factory::get().set_inst_override_by_type(
                dma_driver::get_type(),
                dma_error_driver::get_type(),
                "uvm_test_top.env.agent1.driver"
            );

            env = dma_env::type_id::create("env", this);
        endfunction

        function void end_of_elaboration_phase(uvm_phase phase);
            super.end_of_elaboration_phase(phase);
            uvm_root::get().print_topology();   // FIX: uvm_root, not uvm_top
            uvm_factory::get().print();
        endfunction

        task run_phase(uvm_phase phase);
            dma_basic_sequence seq1, seq2;
            phase.raise_objection(this, "factory test");
            seq1 = dma_basic_sequence::type_id::create("seq1");  // -> dma_error_sequence
            seq2 = dma_basic_sequence::type_id::create("seq2");  // -> dma_error_sequence
            fork
                seq1.start(env.agent1.sequencer);
                seq2.start(env.agent2.sequencer);
            join
            phase.drop_objection(this, "done");
        endtask
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import dma_day65_pkg::*;

    logic clk;
    dma_if dma_vif1(clk);
    dma_if dma_vif2(clk);

    initial begin
        clk = 0;
        forever #5 clk = ~clk;
    end

    initial begin
        dma_vif1.reset_n = 0; dma_vif1.ready = 1;
        dma_vif1.valid = 0; dma_vif1.channel = 0;
        dma_vif1.src_addr = 0; dma_vif1.dst_addr = 0; dma_vif1.length = 0;

        dma_vif2.reset_n = 0; dma_vif2.ready = 1;
        dma_vif2.valid = 0; dma_vif2.channel = 0;
        dma_vif2.src_addr = 0; dma_vif2.dst_addr = 0; dma_vif2.length = 0;

        repeat (3) @(posedge clk);
        @(negedge clk);
        dma_vif1.reset_n = 1; dma_vif2.reset_n = 1;
    end

    initial begin
        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env.agent1.driver", "vif", dma_vif1);
        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env.agent2.driver", "vif", dma_vif2);
        run_test("dma_factory_test");
    end
endmodule
