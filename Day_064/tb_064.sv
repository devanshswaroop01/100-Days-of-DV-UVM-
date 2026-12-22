// ============================================================================
// Day 64 — Layered Sequences and Sequence Reuse
// ============================================================================
// Core lesson: compose reusable leaf sequences into layered parents.
//
//   Layer 1 (leaf):   cpu_reg_write_sequence, cpu_reg_read_sequence
//                     — one transaction, parameterized
//   Layer 2 (config): dma_channel_config_sequence
//                     — 4 reg-writes (src, dst, len, en) for one channel
//   Layer 3 (dual):   dma_dual_channel_config_sequence
//                     — 2 channels × 4 reg-writes = 8 writes
//   Layer 4 (master): dma_master_control_sequence (virtual)
//                     — forks dual-cfg ‖ triple-status
//
// The composition mechanism: child_seq.start(m_sequencer, this)
//   arg1 = m_sequencer — run on this sequencer
//   arg2 = this        — PARENT sequence (enables hierarchy, priority,
//                        error propagation)
// Without `this`, the child is an orphan.
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

// ---------------------------------------------------------------------------
// Interfaces
// ---------------------------------------------------------------------------
interface cpu_if(input logic clk);
    logic        reset_n, valid, ready, write;
    logic [31:0] address, wdata, rdata;
endinterface

interface dma_if(input logic clk);
    logic        reset_n, valid, ready;
    logic [1:0]  channel;
    logic [31:0] src_addr, dst_addr;
    logic [15:0] length;
endinterface


package day64_layered_pkg;
    import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // Transactions
    // -----------------------------------------------------------------------
    class cpu_transaction extends uvm_sequence_item;
        rand bit        write;
        rand bit [31:0] address, wdata;
        bit [31:0]      rdata;

        `uvm_object_utils_begin(cpu_transaction)
            `uvm_field_int(write,   UVM_ALL_ON)
            `uvm_field_int(address, UVM_ALL_ON)
            `uvm_field_int(wdata,   UVM_ALL_ON)
            `uvm_field_int(rdata,   UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "cpu_transaction");
            super.new(name);
        endfunction
    endclass

    class dma_transaction extends uvm_sequence_item;
        rand bit [1:0]  channel;
        rand bit [31:0] src_addr, dst_addr;
        rand bit [15:0] length;

        constraint channel_c     { channel inside {[0:3]}; }
        constraint length_c      { length inside {[1:256]}; }
        constraint alignment_c   { src_addr[1:0] == 0; dst_addr[1:0] == 0; }
        constraint diff_addr_c   { src_addr != dst_addr; }

        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_int(channel,  UVM_ALL_ON)
            `uvm_field_int(src_addr, UVM_ALL_ON)
            `uvm_field_int(dst_addr, UVM_ALL_ON)
            `uvm_field_int(length,   UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_transaction");
            super.new(name);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // Sequencers
    // -----------------------------------------------------------------------
    class cpu_sequencer extends uvm_sequencer #(cpu_transaction);
        `uvm_component_utils(cpu_sequencer)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass

    class dma_sequencer extends uvm_sequencer #(dma_transaction);
        `uvm_component_utils(dma_sequencer)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // Drivers
    // -----------------------------------------------------------------------
    class cpu_driver extends uvm_driver #(cpu_transaction);
        `uvm_component_utils(cpu_driver)
        virtual cpu_if vif;
        int unsigned tx_count = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual cpu_if)::get(this, "", "vif", vif))
                `uvm_fatal("CPU_NOVIF", "CPU vif missing")
        endfunction

        task run_phase(uvm_phase phase);
            cpu_transaction req;
            vif.valid = 0; vif.write = 0; vif.address = 0; vif.wdata = 0;
            wait (vif.reset_n == 1);

            forever begin
                seq_item_port.get_next_item(req);
                `uvm_info("CPU_DRIVER", $sformatf("WRITE=%0b ADDR=%08h DATA=%08h",
                          req.write, req.address, req.wdata), UVM_MEDIUM)
                @(negedge vif.clk);
                vif.valid = 1; vif.write = req.write;
                vif.address = req.address; vif.wdata = req.wdata;
                do @(posedge vif.clk); while (vif.ready !== 1);
                req.rdata = vif.rdata;
                tx_count++;
                @(negedge vif.clk);
                vif.valid = 0;
                seq_item_port.item_done();
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("CPU_DRIVER_REPORT",
                $sformatf("CPU transactions: %0d", tx_count), UVM_NONE)
        endfunction
    endclass

    class dma_driver extends uvm_driver #(dma_transaction);
        `uvm_component_utils(dma_driver)
        virtual dma_if vif;
        int unsigned tx_count = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if)::get(this, "", "vif", vif))
                `uvm_fatal("DMA_NOVIF", "DMA vif missing")
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction req;
            vif.valid = 0; vif.channel = 0;
            vif.src_addr = 0; vif.dst_addr = 0; vif.length = 0;
            wait (vif.reset_n == 1);

            forever begin
                seq_item_port.get_next_item(req);
                `uvm_info("DMA_DRIVER", $sformatf("CH=%0d SRC=%08h DST=%08h LEN=%0d",
                          req.channel, req.src_addr, req.dst_addr, req.length), UVM_MEDIUM)
                @(negedge vif.clk);
                vif.valid = 1; vif.channel = req.channel;
                vif.src_addr = req.src_addr; vif.dst_addr = req.dst_addr;
                vif.length = req.length;
                do @(posedge vif.clk); while (vif.ready !== 1);
                #10ns;
                tx_count++;
                @(negedge vif.clk);
                vif.valid = 0;
                seq_item_port.item_done();
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("DMA_DRIVER_REPORT",
                $sformatf("DMA transactions: %0d", tx_count), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // Agents
    // -----------------------------------------------------------------------
    class cpu_agent extends uvm_agent;
        `uvm_component_utils(cpu_agent)
        cpu_sequencer sequencer;
        cpu_driver    driver;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sequencer = cpu_sequencer::type_id::create("sequencer", this);
            driver    = cpu_driver::type_id::create("driver", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            driver.seq_item_port.connect(sequencer.seq_item_export);
        endfunction
    endclass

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
    // Layer 1: leaf sequences
    // -----------------------------------------------------------------------
    class cpu_reg_write_sequence extends uvm_sequence #(cpu_transaction);
        `uvm_object_utils(cpu_reg_write_sequence)
        bit [31:0] reg_address, reg_data;

        function new(string name = "cpu_reg_write_sequence");
            super.new(name);
        endfunction

        task body();
            cpu_transaction req = cpu_transaction::type_id::create("req");
            start_item(req);
            req.write = 1; req.address = reg_address; req.wdata = reg_data;
            finish_item(req);
            `uvm_info("REG_WRITE", $sformatf("ADDR=%08h DATA=%08h",
                      reg_address, reg_data), UVM_HIGH)
        endtask
    endclass

    class cpu_reg_read_sequence extends uvm_sequence #(cpu_transaction);
        `uvm_object_utils(cpu_reg_read_sequence)
        bit [31:0] reg_address, reg_data;

        function new(string name = "cpu_reg_read_sequence");
            super.new(name);
        endfunction

        task body();
            cpu_transaction req = cpu_transaction::type_id::create("req");
            start_item(req);
            req.write = 0; req.address = reg_address; req.wdata = 0;
            finish_item(req);
            reg_data = req.rdata;
            `uvm_info("REG_READ", $sformatf("ADDR=%08h DATA=%08h",
                      reg_address, reg_data), UVM_HIGH)
        endtask
    endclass


    // -----------------------------------------------------------------------
    // Layer 2: per-channel config (4 reg-writes)
    // -----------------------------------------------------------------------
    class dma_channel_config_sequence extends uvm_sequence #(cpu_transaction);
        `uvm_object_utils(dma_channel_config_sequence)
        bit [31:0] src_addr = 32'h1000_0000;
        bit [31:0] dst_addr = 32'h2000_0000;
        bit [31:0] length   = 32'h0000_0040;
        bit [1:0]  channel_id = 0;

        function new(string name = "dma_channel_config_sequence");
            super.new(name);
        endfunction

        task write_register(string name, bit [31:0] addr, bit [31:0] data);
            cpu_reg_write_sequence child_seq;
            child_seq = cpu_reg_write_sequence::type_id::create(name);
            child_seq.reg_address = addr;
            child_seq.reg_data    = data;
            child_seq.start(m_sequencer, this);   // parent-child
        endtask

        task body();
            bit [31:0] base_offset = channel_id * 32'h0000_0020;
            write_register("src_w", 32'h0000_0010 + base_offset, src_addr);
            write_register("dst_w", 32'h0000_0014 + base_offset, dst_addr);
            write_register("len_w", 32'h0000_0018 + base_offset, length);
            write_register("en_w",  32'h0000_001C + base_offset, 32'h1);
        endtask
    endclass


    // -----------------------------------------------------------------------
    // Layer 3: dual-channel config (2 × channel_config)
    // -----------------------------------------------------------------------
    class dma_dual_channel_config_sequence extends uvm_sequence #(cpu_transaction);
        `uvm_object_utils(dma_dual_channel_config_sequence)

        function new(string name = "dma_dual_channel_config_sequence");
            super.new(name);
        endfunction

        task body();
            dma_channel_config_sequence ch0_cfg, ch1_cfg;
            ch0_cfg = dma_channel_config_sequence::type_id::create("ch0_cfg");
            ch0_cfg.channel_id = 0;
            ch0_cfg.src_addr   = 32'h1000_0000;
            ch0_cfg.dst_addr   = 32'h2000_0000;

            ch1_cfg = dma_channel_config_sequence::type_id::create("ch1_cfg");
            ch1_cfg.channel_id = 1;
            ch1_cfg.src_addr   = 32'h3000_0000;
            ch1_cfg.dst_addr   = 32'h4000_0000;

            ch0_cfg.start(m_sequencer, this);
            ch1_cfg.start(m_sequencer, this);
        endtask
    endclass


    // -----------------------------------------------------------------------
    // Layer 2': triple status (3 × read)
    // -----------------------------------------------------------------------
    class cpu_triple_status_sequence extends uvm_sequence #(cpu_transaction);
        `uvm_object_utils(cpu_triple_status_sequence)

        function new(string name = "cpu_triple_status_sequence");
            super.new(name);
        endfunction

        task body();
            cpu_reg_read_sequence read_seq;
            repeat (3) begin
                read_seq = cpu_reg_read_sequence::type_id::create("read_seq");
                read_seq.reg_address = 32'h0000_0020;
                read_seq.start(m_sequencer, this);
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // Layer 4: master control (virtual)
    // -----------------------------------------------------------------------
    class dma_virtual_sequencer extends uvm_sequencer;
        `uvm_component_utils(dma_virtual_sequencer)
        cpu_sequencer cpu_seqr;
        dma_sequencer dma_seqr;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass

    class dma_master_control_sequence extends uvm_sequence #(uvm_sequence_item);
        `uvm_object_utils(dma_master_control_sequence)
        `uvm_declare_p_sequencer(dma_virtual_sequencer)

        function new(string name = "dma_master_control_sequence");
            super.new(name);
        endfunction

        task body();
            dma_dual_channel_config_sequence dual_cfg;
            cpu_triple_status_sequence       status_seq;

            dual_cfg   = dma_dual_channel_config_sequence::type_id::create("dual_cfg");
            status_seq = cpu_triple_status_sequence::type_id::create("status_seq");

            fork
                dual_cfg.start(p_sequencer.cpu_seqr, this);   // Level 2 CPU branch
                status_seq.start(p_sequencer.cpu_seqr, this); // Level 2 CPU polling
            join
        endtask
    endclass


    // -----------------------------------------------------------------------
    // Env
    // -----------------------------------------------------------------------
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        cpu_agent            cpu_ag;
        dma_agent            dma_ag;
        dma_virtual_sequencer virtual_sequencer;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            cpu_ag            = cpu_agent::type_id::create("cpu_ag", this);
            dma_ag            = dma_agent::type_id::create("dma_ag", this);
            virtual_sequencer = dma_virtual_sequencer::type_id::create("virtual_sequencer", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            virtual_sequencer.cpu_seqr = cpu_ag.sequencer;
            virtual_sequencer.dma_seqr = dma_ag.sequencer;
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // Test
    // -----------------------------------------------------------------------
    class dma_layered_test extends uvm_test;
        `uvm_component_utils(dma_layered_test)
        dma_env env;

        function new(string name = "dma_layered_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_master_control_sequence master_seq;
            master_seq = dma_master_control_sequence::type_id::create("master_seq");
            phase.raise_objection(this, "layered test");
            master_seq.start(env.virtual_sequencer);
            phase.drop_objection(this, "done");
        endtask
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import day64_layered_pkg::*;

    logic clk;
    cpu_if cpu_vif(clk);
    dma_if dma_vif(clk);

    initial begin
        clk = 0;
        forever #5 clk = ~clk;
    end

    initial begin
        cpu_vif.reset_n = 0; dma_vif.reset_n = 0;
        cpu_vif.ready = 1;   dma_vif.ready = 1;
        cpu_vif.rdata = 32'h1;
        repeat (3) @(posedge clk);
        @(negedge clk);
        cpu_vif.reset_n = 1; dma_vif.reset_n = 1;
    end

    initial begin
        uvm_config_db#(virtual cpu_if)::set(null,
            "uvm_test_top.env.cpu_ag.driver", "vif", cpu_vif);
        uvm_config_db#(virtual dma_if)::set(null,
            "uvm_test_top.env.dma_ag.driver", "vif", dma_vif);
        run_test("dma_layered_test");
    end
endmodule
