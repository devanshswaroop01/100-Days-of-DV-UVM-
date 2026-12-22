// ============================================================================
// Day 63 — UVM Virtual Sequences and Virtual Sequencers
// ============================================================================
// Core lesson: a virtual sequencer coordinates MULTIPLE physical sequencers.
//
//   Physical sequencer (uvm_sequencer #(T)) — produces T transactions for a driver
//   Virtual sequencer  (uvm_sequencer, no #(T)) — holds handles to physical
//     sequencers; produces NOTHING. Its body() routes child sequences.
//
//   `uvm_declare_p_sequencer(dma_virtual_sequencer)` gives the virtual sequence
//   a typed p_sequencer handle, so it can access p_sequencer.cpu_seqr and
//   p_sequencer.dma_seqr.
//
// This file coordinates THREE streams:
//   1. CPU config (sequential, first)
//   2. CPU status polling (concurrent)
//   3. DMA ch1 + DMA ch2 (concurrent with each other, inside outer fork)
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


package dma_day63_pkg;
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
    // Physical sequencers (with #(T))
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
    // Drivers (with tx counters as diagnostics)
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
                req.rdata = vif.rdata;   // static rdata in this TB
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
                #10ns;   // diagnostic: show concurrency in the log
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
    // Child sequences
    // -----------------------------------------------------------------------
    class cpu_config_sequence extends uvm_sequence #(cpu_transaction);
        `uvm_object_utils(cpu_config_sequence)
        function new(string name = "cpu_config_sequence");
            super.new(name);
        endfunction

        task body();
            cpu_transaction req;
            bit [31:0] addr[4] = '{32'h10, 32'h14, 32'h18, 32'h1C};
            bit [31:0] val[4]  = '{32'h1000_0000, 32'h2000_0000, 32'h40, 32'h1};
            for (int i = 0; i < 4; i++) begin
                req = cpu_transaction::type_id::create($sformatf("cfg_%0d", i));
                start_item(req);
                req.write = 1; req.address = addr[i]; req.wdata = val[i];
                finish_item(req);
            end
        endtask
    endclass

    class cpu_status_sequence extends uvm_sequence #(cpu_transaction);
        `uvm_object_utils(cpu_status_sequence)
        function new(string name = "cpu_status_sequence");
            super.new(name);
        endfunction

        task body();
            cpu_transaction req;
            repeat (3) begin
                req = cpu_transaction::type_id::create("status");
                start_item(req);
                req.write = 0; req.address = 32'h20; req.wdata = 0;
                finish_item(req);
                `uvm_info("CPU_STATUS", $sformatf("status=%08h", req.rdata), UVM_MEDIUM)
            end
        endtask
    endclass

    class dma_transfer_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_transfer_sequence)
        function new(string name = "dma_transfer_sequence");
            super.new(name);
        endfunction

        task body();
            dma_transaction req = dma_transaction::type_id::create("dma_ch1");
            start_item(req);
            if (!req.randomize() with {
                    channel  == 1;
                    src_addr == 32'h1000_0000;
                    dst_addr == 32'h2000_0000;
                    length   == 64;
                })
                `uvm_fatal("RAND", "ch1 randomize failed")
            finish_item(req);
        endtask
    endclass

    class dma_channel2_transfer_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_channel2_transfer_sequence)
        function new(string name = "dma_channel2_transfer_sequence");
            super.new(name);
        endfunction

        task body();
            dma_transaction req = dma_transaction::type_id::create("dma_ch2");
            start_item(req);
            if (!req.randomize() with {
                    channel  == 2;
                    src_addr == 32'h3000_0000;
                    dst_addr == 32'h4000_0000;
                    length   == 128;
                })
                `uvm_fatal("RAND", "ch2 randomize failed")
            finish_item(req);
        endtask
    endclass


    // -----------------------------------------------------------------------
    // Virtual sequencer — no #(T), just handles
    // -----------------------------------------------------------------------
    class dma_virtual_sequencer extends uvm_sequencer;   // no #(T)
        `uvm_component_utils(dma_virtual_sequencer)
        cpu_sequencer cpu_seqr;
        dma_sequencer dma_seqr;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // Virtual sequence — nested fork: 3 concurrent streams
    // -----------------------------------------------------------------------
    class dma_extended_virtual_sequence extends uvm_sequence #(uvm_sequence_item);
        `uvm_object_utils(dma_extended_virtual_sequence)
        `uvm_declare_p_sequencer(dma_virtual_sequencer)

        function new(string name = "dma_extended_virtual_sequence");
            super.new(name);
        endfunction

        task body();
            cpu_config_sequence            cfg_seq;
            cpu_status_sequence            status_seq;
            dma_transfer_sequence          ch1_seq;
            dma_channel2_transfer_sequence ch2_seq;

            cfg_seq    = cpu_config_sequence::type_id::create("cfg_seq");
            status_seq = cpu_status_sequence::type_id::create("status_seq");
            ch1_seq    = dma_transfer_sequence::type_id::create("ch1_seq");
            ch2_seq    = dma_channel2_transfer_sequence::type_id::create("ch2_seq");

            // 1. Configure (sequential, first)
            cfg_seq.start(p_sequencer.cpu_seqr);

            // 2. Status ‖ (ch1 ‖ ch2) — THREE concurrent streams
            fork
                status_seq.start(p_sequencer.cpu_seqr);
                begin
                    fork
                        ch1_seq.start(p_sequencer.dma_seqr);
                        ch2_seq.start(p_sequencer.dma_seqr);
                    join   // wait for both DMA streams
                end
            join       // wait for status + both DMA streams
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
    class dma_virtual_sequence_test extends uvm_test;
        `uvm_component_utils(dma_virtual_sequence_test)
        dma_env env;

        function new(string name = "dma_virtual_sequence_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_extended_virtual_sequence vseq;
            vseq = dma_extended_virtual_sequence::type_id::create("vseq");
            phase.raise_objection(this, "virtual sequence test");
            vseq.start(env.virtual_sequencer);
            phase.drop_objection(this, "done");
        endtask
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import dma_day63_pkg::*;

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
        cpu_vif.rdata = 32'h1;   // static status value
        repeat (3) @(posedge clk);
        @(negedge clk);
        cpu_vif.reset_n = 1; dma_vif.reset_n = 1;
    end

    initial begin
        uvm_config_db#(virtual cpu_if)::set(null,
            "uvm_test_top.env.cpu_ag.driver", "vif", cpu_vif);
        uvm_config_db#(virtual dma_if)::set(null,
            "uvm_test_top.env.dma_ag.driver", "vif", dma_vif);
        run_test("dma_virtual_sequence_test");
    end
endmodule
