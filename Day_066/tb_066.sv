`timescale 1ns/1ps
`include "uvm_macros.svh"

// ============================================================================
// Day 66: UVM Configuration Objects and Reusable Agents
// ============================================================================

// ---------------------------------------------------------------------------
// 1. DMA Interface
// ---------------------------------------------------------------------------
interface dma_if(input logic clk);

    logic        rst_n;
    logic        valid;
    logic        ready;
    logic [1:0]  channel;
    logic [31:0] src_addr, dst_addr;
    logic [15:0] length;

    // Driver drives at negedge so signals settle before monitor samples.
    clocking drv_cb @(negedge clk);
        output valid, channel, src_addr, dst_addr, length;
        input  ready;
    endclocking

    // Monitor samples at posedge — clean observation point.
    clocking mon_cb @(posedge clk);
        input rst_n, valid, ready, channel;
        input src_addr, dst_addr, length;
    endclocking

endinterface


// ---------------------------------------------------------------------------
// 2. UVM Package
// ---------------------------------------------------------------------------
package dma_day66_pkg;

    import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // 2.1 Agent Configuration Object
    // -----------------------------------------------------------------------
    // One config object per agent instance; carries all per-agent knobs.
    // -----------------------------------------------------------------------
    class dma_agent_config extends uvm_object;

        rand bit [1:0]          channel_id;       // This agent's DMA channel
        uvm_active_passive_enum is_active = UVM_ACTIVE;

        bit enable_driver  = 1'b1;                // Finer control than is_active
        bit enable_monitor = 1'b1;

        virtual dma_if vif;                       // Populated by test or agent

        `uvm_object_utils_begin(dma_agent_config)
            `uvm_field_int(channel_id, UVM_ALL_ON)
            `uvm_field_enum(uvm_active_passive_enum, is_active, UVM_ALL_ON)
            `uvm_field_int(enable_driver, UVM_ALL_ON)
            `uvm_field_int(enable_monitor, UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_agent_config");
            super.new(name);
        endfunction

    endclass


    // -----------------------------------------------------------------------
    // 2.2 DMA Transaction
    // -----------------------------------------------------------------------
    // Stimulus item; constraints encode protocol assumptions.
    // -----------------------------------------------------------------------
    class dma_transaction extends uvm_sequence_item;

        rand bit [1:0]  channel;
        rand bit [31:0] src_addr, dst_addr;
        rand bit [15:0] length;

        int unsigned txn_id;                      // Correlation tag

        constraint channel_c     { channel inside {[0:3]}; }
        constraint length_c      { length inside {[16:256]}; length % 4 == 0; }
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
    // 2.3 DMA Sequencer
    // -----------------------------------------------------------------------
    // Standard sequencer — no custom arbitration needed.
    // -----------------------------------------------------------------------
    class dma_sequencer extends uvm_sequencer #(dma_transaction);

        `uvm_component_utils(dma_sequencer)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

    endclass


    // -----------------------------------------------------------------------
    // 2.4 DMA Driver
    // -----------------------------------------------------------------------
    // Drives transaction fields at negedge, waits for `ready`, then drops valid.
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
                `uvm_fatal("DRV", "Virtual interface not found")
        endfunction

        task run_phase(uvm_phase phase);

            dma_transaction tr;

            vif.drv_cb.valid <= 0;            // Start idle
            wait (vif.rst_n == 1'b1);         // Wait for reset release

            forever begin
                seq_item_port.get_next_item(tr);

                @(vif.drv_cb);                 // Advance to next negedge
                vif.drv_cb.valid    <= 1;
                vif.drv_cb.channel  <= tr.channel;
                vif.drv_cb.src_addr <= tr.src_addr;
                vif.drv_cb.dst_addr <= tr.dst_addr;
                vif.drv_cb.length   <= tr.length;

                // Handshake: wait until slave accepts.
                do
                    @(vif.drv_cb);
                while (vif.drv_cb.ready !== 1'b1);

                vif.drv_cb.valid <= 0;         // Deassert after accept

                `uvm_info("DRIVER",
                    $sformatf("Driven ch=%0d src=%08h dst=%08h len=%0d",
                        tr.channel, tr.src_addr, tr.dst_addr, tr.length),
                    UVM_MEDIUM)

                seq_item_port.item_done();
            end
        endtask

    endclass


    // -----------------------------------------------------------------------
    // 2.5 DMA Monitor
    // -----------------------------------------------------------------------
    // Publishes a transaction whenever valid && ready at posedge.
    // -----------------------------------------------------------------------
    class dma_monitor extends uvm_monitor;

        `uvm_component_utils(dma_monitor)

        virtual dma_if vif;
        uvm_analysis_port #(dma_transaction) analysis_port;
        int unsigned observed_count = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            analysis_port = new("analysis_port", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if)::get(this, "", "vif", vif))
                `uvm_fatal("MON", "Virtual interface not found")
        endfunction

        task run_phase(uvm_phase phase);

            dma_transaction tr;

            forever begin
                @(vif.mon_cb);

                if (!vif.mon_cb.rst_n)        // Ignore reset cycles
                    continue;

                if (vif.mon_cb.valid === 1'b1 &&
                    vif.mon_cb.ready === 1'b1) begin

                    tr = dma_transaction::type_id::create("tr");
                    tr.channel  = vif.mon_cb.channel;
                    tr.src_addr = vif.mon_cb.src_addr;
                    tr.dst_addr = vif.mon_cb.dst_addr;
                    tr.length   = vif.mon_cb.length;

                    observed_count++;

                    `uvm_info("MONITOR",
                        $sformatf("Observed #%0d ch=%0d len=%0d",
                            observed_count, tr.channel, tr.length),
                        UVM_MEDIUM)

                    analysis_port.write(tr);
                end
            end
        endtask

    endclass


    // -----------------------------------------------------------------------
    // 2.6 Reusable DMA Agent
    // -----------------------------------------------------------------------
    // Encapsulates driver + sequencer + monitor. Config-driven creation.
    // -----------------------------------------------------------------------
    class dma_agent extends uvm_agent;

        `uvm_component_utils(dma_agent)

        dma_agent_config cfg;

        dma_sequencer sequencer;
        dma_driver    driver;
        dma_monitor   monitor;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            // Fetch agent config; create default if absent.
            if (!uvm_config_db#(dma_agent_config)::get(this, "", "cfg", cfg)) begin
                `uvm_info("AGENT", "No config found - creating default", UVM_LOW)
                cfg = dma_agent_config::type_id::create("cfg");
            end

            // Fetch vif if test didn't set it in cfg.
            // tb_top sets config_db#(vif) at agent's full path.
            if (cfg.vif == null) begin
                if (!uvm_config_db#(virtual dma_if)::get(this, "", "vif", cfg.vif))
                    `uvm_fatal("AGENT",
                        $sformatf("Virtual interface not found for %s", get_full_name()))
            end

            if (cfg.vif == null)
                `uvm_fatal("AGENT", "Agent virtual interface is null")

            `uvm_info("AGENT_CONFIG",
                $sformatf("Agent=%s | ch=%0d | mode=%s | drv=%0b | mon=%0b",
                    get_full_name(),
                    cfg.channel_id,
                    (cfg.is_active == UVM_ACTIVE) ? "ACTIVE" : "PASSIVE",
                    cfg.enable_driver,
                    cfg.enable_monitor),
                UVM_NONE)

            // Forward vif to children so they can get it independently.
            if (cfg.enable_monitor)
                uvm_config_db#(virtual dma_if)::set(this, "monitor", "vif", cfg.vif);

            if (cfg.is_active == UVM_ACTIVE && cfg.enable_driver)
                uvm_config_db#(virtual dma_if)::set(this, "driver", "vif", cfg.vif);

            // Create monitor when enabled.
            if (cfg.enable_monitor)
                monitor = dma_monitor::type_id::create("monitor", this);

            // Create sequencer + driver only for active agents.
            if (cfg.is_active == UVM_ACTIVE && cfg.enable_driver) begin
                sequencer = dma_sequencer::type_id::create("sequencer", this);
                driver    = dma_driver::type_id::create("driver", this);
            end

        endfunction

        function void connect_phase(uvm_phase phase);

            super.connect_phase(phase);

            // Connect driver <-> sequencer only if both exist.
            if (cfg.is_active == UVM_ACTIVE &&
                cfg.enable_driver &&
                driver != null && sequencer != null) begin
                driver.seq_item_port.connect(sequencer.seq_item_export);
            end

        endfunction

    endclass


    // -----------------------------------------------------------------------
    // 2.7 DMA Environment
    // -----------------------------------------------------------------------
    // Instantiates five agents; configs are delivered by the test.
    // -----------------------------------------------------------------------
    class dma_env extends uvm_env;

        `uvm_component_utils(dma_env)

        dma_agent act_agent1;
        dma_agent act_agent2;
        dma_agent pass_agent1;
        dma_agent pass_agent2;
        dma_agent pass_agent3;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            act_agent1  = dma_agent::type_id::create("act_agent1",  this);
            act_agent2  = dma_agent::type_id::create("act_agent2",  this);
            pass_agent1 = dma_agent::type_id::create("pass_agent1", this);
            pass_agent2 = dma_agent::type_id::create("pass_agent2", this);
            pass_agent3 = dma_agent::type_id::create("pass_agent3", this);

        endfunction

    endclass


    // -----------------------------------------------------------------------
    // 2.8 DMA Sequence
    // -----------------------------------------------------------------------
    // Generates 3 randomized transactions.
    // -----------------------------------------------------------------------
    class dma_sequence extends uvm_sequence #(dma_transaction);

        `uvm_object_utils(dma_sequence)

        function new(string name = "dma_sequence");
            super.new(name);
        endfunction

        task body();

            dma_transaction tr;

            repeat (3) begin
                tr = dma_transaction::type_id::create("tr");
                start_item(tr);
                if (!tr.randomize())
                    `uvm_fatal("SEQ", "Randomization failed")
                finish_item(tr);

                `uvm_info("SEQ",
                    $sformatf("Generated ch=%0d len=%0d", tr.channel, tr.length),
                    UVM_MEDIUM)
            end
        endtask

    endclass


    // -----------------------------------------------------------------------
    // 2.9 DMA Configuration Test
    // -----------------------------------------------------------------------
    // Sets per-agent configs, publishes them, then creates env.
    // -----------------------------------------------------------------------
    class dma_config_test extends uvm_test;

        `uvm_component_utils(dma_config_test)

        dma_env env;

        function new(string name = "dma_config_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            // Active agent 1 — channel 0, active mode.
            begin
                dma_agent_config cfg = dma_agent_config::type_id::create("cfg1");
                cfg.channel_id     = 2'b00;
                cfg.is_active      = UVM_ACTIVE;
                cfg.enable_driver  = 1'b1;
                cfg.enable_monitor = 1'b1;
                uvm_config_db#(dma_agent_config)::set(this, "env.act_agent1", "cfg", cfg);
            end

            // Active agent 2 — channel 1, active mode.
            begin
                dma_agent_config cfg = dma_agent_config::type_id::create("cfg2");
                cfg.channel_id     = 2'b01;
                cfg.is_active      = UVM_ACTIVE;
                cfg.enable_driver  = 1'b1;
                cfg.enable_monitor = 1'b1;
                uvm_config_db#(dma_agent_config)::set(this, "env.act_agent2", "cfg", cfg);
            end

            // Passive agent 1 — channel 2, monitor only.
            begin
                dma_agent_config cfg = dma_agent_config::type_id::create("pcfg1");
                cfg.channel_id     = 2'b10;
                cfg.is_active      = UVM_PASSIVE;
                cfg.enable_driver  = 1'b0;
                cfg.enable_monitor = 1'b1;
                uvm_config_db#(dma_agent_config)::set(this, "env.pass_agent1", "cfg", cfg);
            end

            // Passive agent 2 — channel 3, monitor only.
            begin
                dma_agent_config cfg = dma_agent_config::type_id::create("pcfg2");
                cfg.channel_id     = 2'b11;
                cfg.is_active      = UVM_PASSIVE;
                cfg.enable_driver  = 1'b0;
                cfg.enable_monitor = 1'b1;
                uvm_config_db#(dma_agent_config)::set(this, "env.pass_agent2", "cfg", cfg);
            end

            // Passive agent 3 — channel 0, monitor disabled (empty agent).
            begin
                dma_agent_config cfg = dma_agent_config::type_id::create("pcfg3");
                cfg.channel_id     = 2'b00;
                cfg.is_active      = UVM_PASSIVE;
                cfg.enable_driver  = 1'b0;
                cfg.enable_monitor = 1'b0;
                uvm_config_db#(dma_agent_config)::set(this, "env.pass_agent3", "cfg", cfg);
            end

            // Create env LAST so all agent configs are already published.
            env = dma_env::type_id::create("env", this);

        endfunction

        function void end_of_elaboration_phase(uvm_phase phase);
            super.end_of_elaboration_phase(phase);
            uvm_root::get().print_topology();
        endfunction

        task run_phase(uvm_phase phase);

            dma_sequence seq;

            phase.raise_objection(this, "config test");

            `uvm_info("TEST", "Starting sequence on act_agent1", UVM_LOW)

            seq = dma_sequence::type_id::create("seq");
            seq.start(env.act_agent1.sequencer);

            // Drain time so passive monitors finish observing.
            repeat (5) @(posedge env.act_agent1.cfg.vif.clk);

            `uvm_info("TEST", "Sequence completed", UVM_LOW)

            phase.drop_objection(this, "done");

        endtask

    endclass

endpackage


// ---------------------------------------------------------------------------
// 3. Top-Level Testbench
// ---------------------------------------------------------------------------
// Instantiates 5 independent interfaces; injects external traffic on
// passive interfaces; publishes each vif at its agent's full path.
// ---------------------------------------------------------------------------
module tb_top;

    import uvm_pkg::*;
    import dma_day66_pkg::*;

    logic clk = 0;
    always #5 clk = ~clk;

    // One interface per agent — enables reuse without sharing state.
    dma_if vif1(clk);  // act_agent1  (ch 0)
    dma_if vif2(clk);  // act_agent2  (ch 1)
    dma_if vif3(clk);  // pass_agent1 (ch 2) — external traffic
    dma_if vif4(clk);  // pass_agent2 (ch 3) — external traffic
    dma_if vif5(clk);  // pass_agent3 (ch 0) — monitor disabled

    // Reset all interfaces, then release.
    initial begin

        vif1.rst_n = 0; vif1.ready = 1; vif1.valid = 0;
        vif2.rst_n = 0; vif2.ready = 1; vif2.valid = 0;
        vif3.rst_n = 0; vif3.ready = 1; vif3.valid = 0;
        vif4.rst_n = 0; vif4.ready = 1; vif4.valid = 0;
        vif5.rst_n = 0; vif5.ready = 1; vif5.valid = 0;

        repeat (3) @(posedge clk);
        @(negedge clk);

        vif1.rst_n = 1; vif2.rst_n = 1; vif3.rst_n = 1;
        vif4.rst_n = 1; vif5.rst_n = 1;
    end

    // External traffic on vif3 — passive monitor observes it.
    initial begin
        wait (vif3.rst_n == 1);
        repeat (2) @(negedge clk);

        vif3.valid    = 1;
        vif3.channel  = 2;
        vif3.src_addr = 32'h1000_0000;
        vif3.dst_addr = 32'h2000_0000;
        vif3.length   = 32'd64;

        @(negedge clk);
        vif3.src_addr = 32'h1000_0100;
        vif3.dst_addr = 32'h2000_0100;
        vif3.length   = 32'd128;

        @(negedge clk);
        vif3.valid = 0;
    end

    // External traffic on vif4 — passive monitor observes it.
    initial begin
        wait (vif4.rst_n == 1);
        repeat (3) @(negedge clk);

        vif4.valid    = 1;
        vif4.channel  = 3;
        vif4.src_addr = 32'h3000_0000;
        vif4.dst_addr = 32'h4000_0000;
        vif4.length   = 32'd96;

        @(negedge clk);
        vif4.valid = 0;
    end

    // Publish each vif at its agent's full hierarchical path.
    initial begin

        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env.act_agent1",  "vif", vif1);
        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env.act_agent2",  "vif", vif2);
        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env.pass_agent1", "vif", vif3);
        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env.pass_agent2", "vif", vif4);
        uvm_config_db#(virtual dma_if)::set(null, "uvm_test_top.env.pass_agent3", "vif", vif5);

        run_test("dma_config_test");
    end

endmodule
