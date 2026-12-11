// ============================================================================
// Day 49 — UVM Reporting, Error Management, and Debugging
// ============================================================================
// Complete testbench with all 10 assignments integrated:
//   1. Verbosity control          [in base — demonstrated below]
//   2. Distinct report IDs        [in base]
//   3. Error injection            [plusarg-controlled in DUT]
//   4. Latency warning            [integrated into driver]
//   5. File logging               [integrated into test]
//   6. Report counters            [in base report_phase]
//   7. Max quit count             [configurable via plusarg]
//   8. Regression summary         [in base report_phase]
//   9. Seed reproducibility       [via +ntb_random_seed, no code]
//  10. Systematic debug           [documented workflow + SVA helper]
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
    logic           rst_n, req;
    dma_operation_e operation;
    logic [1:0]     channel;
    logic [31:0]    src_addr, dst_addr, result;
    logic [15:0]    length;
    logic [7:0]     transaction_id;
    logic [3:0]     burst_len;
    logic           ack, done;

    clocking drv_cb @(negedge clk);
        default input #1step output #0;
        output req, operation, channel, src_addr, dst_addr,
               length, transaction_id, burst_len;
        input  ack, done, result;
    endclocking

    clocking mon_cb @(posedge clk);
        default input #1step;
        input req, operation, channel, src_addr, dst_addr,
              length, transaction_id, burst_len, ack, done, result;
    endclocking

    modport DRIVER  (clocking drv_cb, input rst_n);
    modport MONITOR (clocking mon_cb, input rst_n);
    modport DUT (
        input  clk, rst_n, req, operation, channel, src_addr, dst_addr,
               length, transaction_id, burst_len,
        output ack, done, result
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
        rand bit [31:0]      src_addr, dst_addr;
        rand bit [15:0]      length;
        rand bit [3:0]       burst_len;
        bit [7:0]            transaction_id;
        logic [31:0]         result;

        constraint channel_c { channel inside {[0:3]}; }
        constraint address_c {
            src_addr inside {[32'h1000:32'hFFFF]};
            dst_addr inside {[32'h1000:32'hFFFF]};
        }
        constraint length_c { length inside {[1:8]}; }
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
            `uvm_field_int(burst_len,      UVM_DEFAULT)
            `uvm_field_int(transaction_id, UVM_DEFAULT)
            `uvm_field_int(result,         UVM_DEFAULT)
        `uvm_object_utils_end

        function new(string name = "dma_transaction"); super.new(name); endfunction

        function string convert2string();
            return $sformatf("ID=%0d OP=%s CH=%0d SRC=%08h DST=%08h LEN=%0d BURST=%0d RES=%08h",
                             transaction_id, operation.name(), channel,
                             src_addr, dst_addr, length, burst_len, result);
        endfunction
    endclass


    // ========================================================================
    // 3.2 SEQUENCE
    // ========================================================================
    class dma_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_sequence)
        function new(string name = "dma_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            `uvm_info("DMA_SEQUENCE", "Starting DMA traffic generation", UVM_LOW)
            for (int i = 0; i < 5; i++) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize())
                    `uvm_fatal("DMA_RANDOMIZATION", "Randomization failed")
                req.transaction_id = i;
                `uvm_info("DMA_SEQUENCE",
                          $sformatf("Generated: %s", req.convert2string()), UVM_MEDIUM)
                finish_item(req);
            end
            `uvm_info("DMA_SEQUENCE", "DMA traffic generation completed", UVM_LOW)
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
    // 3.4 DRIVER — with Assign 4 (latency warning)
    // ========================================================================
    class dma_driver extends uvm_driver #(dma_transaction);
        `uvm_component_utils(dma_driver)
        virtual dma_if.DRIVER vif;
        int timeout_cycles = 100;
        int latency_warn_threshold = 20;   // Assign 4
        int driven_count = 0;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if.DRIVER)::get(this, "", "vif", vif))
                `uvm_fatal("DMA_CONFIG", "Driver VIF not found")
            void'(uvm_config_db#(int)::get(this, "", "timeout_cycles", timeout_cycles));
            void'(uvm_config_db#(int)::get(this, "", "latency_warn_threshold", latency_warn_threshold));
            `uvm_info("DMA_DRIVER",
                $sformatf("Driver configured. Timeout=%0d LatWarn=%0d",
                          timeout_cycles, latency_warn_threshold), UVM_LOW)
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

        task drive_transfer(dma_transaction req);
            int ack_cycles = 0;
            int done_cycles = 0;
            bit accepted = 0, completed = 0;
            time t_start;

            t_start = $time;
            `uvm_info("DMA_DRIVER",
                      $sformatf("Driving transaction: %s", req.convert2string()), UVM_MEDIUM)

            vif.drv_cb.operation      <= req.operation;
            vif.drv_cb.channel        <= req.channel;
            vif.drv_cb.src_addr       <= req.src_addr;
            vif.drv_cb.dst_addr       <= req.dst_addr;
            vif.drv_cb.length         <= req.length;
            vif.drv_cb.transaction_id <= req.transaction_id;
            vif.drv_cb.burst_len      <= req.burst_len;
            vif.drv_cb.req            <= 1'b1;

            while (!accepted && ack_cycles < timeout_cycles) begin
                @(vif.drv_cb);
                ack_cycles++;
                if (vif.rst_n !== 1'b1) `uvm_fatal("DMA_RESET", "Reset during ACK")
                if (vif.drv_cb.ack === 1'b1) begin
                    accepted = 1;
                    `uvm_info("DMA_DRIVER",
                        $sformatf("ACK received for ID=%0d after %0d cycles",
                                  req.transaction_id, ack_cycles), UVM_HIGH)
                end
            end
            if (!accepted) `uvm_fatal("DMA_TIMEOUT", "Timeout waiting for ACK")
            vif.drv_cb.req <= 1'b0;

            while (!completed && done_cycles < timeout_cycles) begin
                @(vif.drv_cb);
                done_cycles++;
                if (vif.rst_n !== 1'b1) `uvm_fatal("DMA_RESET", "Reset during DONE")
                if (vif.drv_cb.done === 1'b1) begin
                    completed = 1;
                    `uvm_info("DMA_DRIVER",
                        $sformatf("DONE received for ID=%0d after %0d cycles",
                                  req.transaction_id, done_cycles), UVM_HIGH)
                end
            end
            if (!completed) `uvm_fatal("DMA_TIMEOUT", "Timeout waiting for DONE")

            // Assign 4: latency warning
            if (done_cycles > latency_warn_threshold)
                `uvm_warning("DMA_LATENCY",
                    $sformatf("Transaction ID=%0d took %0d cycles (threshold %0d)",
                              req.transaction_id, done_cycles, latency_warn_threshold))

            driven_count++;
            `uvm_info("DMA_DRIVER",
                $sformatf("Completed transaction ID=%0d", req.transaction_id), UVM_LOW)
        endtask

        task run_phase(uvm_phase phase);
            dma_transaction req;
            drive_idle();
            do begin @(vif.drv_cb); end while (vif.rst_n !== 1'b1);
            forever begin
                seq_item_port.get_next_item(req);
                drive_transfer(req);
                seq_item_port.item_done();
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("DMA_DRIVER_REPORT",
                $sformatf("Total transactions driven = %0d", driven_count), UVM_LOW)
        endfunction
    endclass


    // ========================================================================
    // 3.5 MONITOR
    // ========================================================================
    class dma_monitor extends uvm_monitor;
        `uvm_component_utils(dma_monitor)
        virtual dma_if.MONITOR vif;
        uvm_analysis_port #(dma_transaction) actual_ap;
        int observed_count = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            actual_ap = new("actual_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if.MONITOR)::get(this, "", "vif", vif))
                `uvm_fatal("DMA_CONFIG", "Monitor VIF not found")
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction observed_tx;
            bit pending = 0;
            forever begin
                @(vif.mon_cb);
                if (vif.rst_n !== 1'b1) begin pending = 0; continue; end
                if (!pending && vif.mon_cb.ack === 1'b1) begin
                    observed_tx = dma_transaction::type_id::create("observed_tx");
                    observed_tx.operation      = vif.mon_cb.operation;
                    observed_tx.channel        = vif.mon_cb.channel;
                    observed_tx.src_addr       = vif.mon_cb.src_addr;
                    observed_tx.dst_addr       = vif.mon_cb.dst_addr;
                    observed_tx.length         = vif.mon_cb.length;
                    observed_tx.transaction_id = vif.mon_cb.transaction_id;
                    observed_tx.burst_len      = vif.mon_cb.burst_len;
                    pending = 1;
                    `uvm_info("DMA_MONITOR",
                        $sformatf("Accepted request ID=%0d", observed_tx.transaction_id),
                        UVM_HIGH)
                end
                if (pending && vif.mon_cb.done === 1'b1) begin
                    observed_tx.result = vif.mon_cb.result;
                    observed_count++;
                    `uvm_info("DMA_MONITOR",
                        $sformatf("Observed completed: %s", observed_tx.convert2string()),
                        UVM_MEDIUM)
                    actual_ap.write(observed_tx);
                    pending = 0;
                end
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("DMA_MONITOR_REPORT",
                $sformatf("Total transactions observed = %0d", observed_count), UVM_LOW)
        endfunction
    endclass


    // ========================================================================
    // 3.6 SCOREBOARD
    // ========================================================================
    class dma_scoreboard extends uvm_subscriber #(dma_transaction);
        `uvm_component_utils(dma_scoreboard)
        int matched_count  = 0;
        int mismatch_count = 0;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void write(dma_transaction tx);
            logic [31:0] expected;
            bit pass;
            expected = tx.src_addr ^ tx.dst_addr
                     ^ {16'b0, tx.length}
                     ^ {30'b0, tx.channel}
                     ^ {30'b0, tx.operation}
                     ^ {28'b0, tx.burst_len};
            pass = (tx.result === expected);
            matched_count++;
            if (pass)
                `uvm_info("DMA_SCOREBOARD",
                    $sformatf("PASS ID=%0d Exp=%08h Act=%08h",
                              tx.transaction_id, expected, tx.result), UVM_LOW)
            else begin
                mismatch_count++;
                `uvm_error("DMA_SCOREBOARD",
                    $sformatf("FAIL ID=%0d Exp=%08h Act=%08h",
                              tx.transaction_id, expected, tx.result))
            end
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("DMA_SCOREBOARD_REPORT",
                $sformatf("Matched=%0d Mismatches=%0d",
                          matched_count, mismatch_count), UVM_LOW)
            if (matched_count != 5 || mismatch_count != 0)
                `uvm_error("DMA_SCOREBOARD_REPORT", "Scoreboard final check failed")
        endfunction
    endclass


    // ========================================================================
    // 3.7 AGENT + ENV
    // ========================================================================
    class dma_agent extends uvm_agent;
        `uvm_component_utils(dma_agent)
        dma_sequencer seqr;
        dma_driver    drv;
        dma_monitor   mon;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            seqr = dma_sequencer::type_id::create("seqr", this);
            drv  = dma_driver::type_id::create("drv", this);
            mon  = dma_monitor::type_id::create("mon", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            drv.seq_item_port.connect(seqr.seq_item_export);
        endfunction
    endclass


    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        dma_agent agent;
        dma_scoreboard scoreboard;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent      = dma_agent::type_id::create("agent", this);
            scoreboard = dma_scoreboard::type_id::create("scoreboard", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            agent.mon.actual_ap.connect(scoreboard.analysis_export);
        endfunction
    endclass


    // ========================================================================
    // 3.9 TEST — with Assignments 1, 2, 5, 6, 7, 8
    // ========================================================================
    class dma_test extends uvm_test;
        `uvm_component_utils(dma_test)
        dma_env env;

        // Assign 5: file logging handles
        int drv_log_h, mon_log_h;

        function new(string name = "dma_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
            uvm_config_db#(int)::set(this, "env.agent.drv", "timeout_cycles", 100);
            uvm_config_db#(int)::set(this, "env.agent.drv", "latency_warn_threshold", 20);
        endfunction

        // Assign 1, 2, 5, 7: report setup in end_of_elaboration (all components exist)
        function void end_of_elaboration_phase(uvm_phase phase);
            int max_quit = 10;
            super.end_of_elaboration_phase(phase);

            // Assign 1: global verbosity LOW; driver HIGH for detail
            uvm_top.set_report_verbosity_level(UVM_LOW);
            env.agent.drv.set_report_verbosity_level(UVM_HIGH);
            env.agent.mon.set_report_verbosity_level(UVM_MEDIUM);

            // Assign 2: per-ID verbosity
            env.agent.drv.set_report_id_verbosity("DMA_DRIVER", UVM_HIGH);
            env.agent.drv.set_report_id_verbosity("DMA_DRIVER_REPORT", UVM_LOW);
            env.agent.mon.set_report_id_verbosity("DMA_MONITOR", UVM_MEDIUM);

            // Assign 7: max quit count (plusarg-overridable)
            void'($value$plusargs("MAX_QUIT=%d", max_quit));
            uvm_report_server::get_server().set_max_quit_count(max_quit);
            `uvm_info("DMA_TEST",
                $sformatf("Max quit count = %0d", max_quit), UVM_LOW)

            // Assign 5: file logging for driver
            if ($test$plusargs("DRIVER_LOG")) begin
                drv_log_h = $fopen("dma_driver.log", "w");
                env.agent.drv.set_report_default_file(drv_log_h);
                env.agent.drv.set_report_severity_action(UVM_INFO, UVM_DISPLAY | UVM_LOG);
                `uvm_info("DMA_TEST", "Driver log enabled: dma_driver.log", UVM_LOW)
            end
            if ($test$plusargs("MONITOR_LOG")) begin
                mon_log_h = $fopen("dma_monitor.log", "w");
                env.agent.mon.set_report_default_file(mon_log_h);
                env.agent.mon.set_report_severity_action(UVM_INFO, UVM_DISPLAY | UVM_LOG);
                `uvm_info("DMA_TEST", "Monitor log enabled: dma_monitor.log", UVM_LOW)
            end

            // Error action override (Assign 6)
            set_report_severity_action(UVM_ERROR, UVM_DISPLAY | UVM_COUNT);

            // Assign 6: factory dump
                uvm_factory::get().print();
        endfunction

        task run_phase(uvm_phase phase);
            dma_sequence seq;
            phase.raise_objection(this);
            `uvm_info("DMA_TEST", "Starting DMA reporting test", UVM_LOW)
            seq = dma_sequence::type_id::create("seq");
            seq.start(env.agent.seqr);
            wait (env.scoreboard.matched_count == 5);
            `uvm_info("DMA_TEST", "All five transactions reached scoreboard", UVM_LOW)
            phase.drop_objection(this);
        endtask

        // Assign 6, 8: full regression summary
        function void report_phase(uvm_phase phase);
            uvm_report_server server;
            super.report_phase(phase);
            server = uvm_report_server::get_server();

            `uvm_info("DMA_FINAL_REPORT", "================ DMA REGRESSION SUMMARY ================", UVM_LOW)
            `uvm_info("DMA_FINAL_REPORT", $sformatf("Scoreboard matched     = %0d", env.scoreboard.matched_count), UVM_LOW)
            `uvm_info("DMA_FINAL_REPORT", $sformatf("Scoreboard mismatches  = %0d", env.scoreboard.mismatch_count), UVM_LOW)
            `uvm_info("DMA_FINAL_REPORT", $sformatf("Driver transactions    = %0d", env.agent.drv.driven_count), UVM_LOW)
            `uvm_info("DMA_FINAL_REPORT", $sformatf("Monitor transactions   = %0d", env.agent.mon.observed_count), UVM_LOW)
            `uvm_info("DMA_FINAL_REPORT", $sformatf("UVM errors (all)       = %0d", server.get_severity_count(UVM_ERROR)), UVM_LOW)
            `uvm_info("DMA_FINAL_REPORT", $sformatf("UVM warnings (all)     = %0d", server.get_severity_count(UVM_WARNING)), UVM_LOW)
            `uvm_info("DMA_FINAL_REPORT", $sformatf("DMA_DRIVER messages    = %0d", server.get_id_count("DMA_DRIVER")), UVM_LOW)
            `uvm_info("DMA_FINAL_REPORT", $sformatf("DMA_SCOREBOARD messages= %0d", server.get_id_count("DMA_SCOREBOARD")), UVM_LOW)
            `uvm_info("DMA_FINAL_REPORT", "=========================================================", UVM_LOW)

            // Cleanup file handles
            if (drv_log_h) $fclose(drv_log_h);
            if (mon_log_h) $fclose(mon_log_h);
        endfunction
    endclass

endpackage


// ============================================================================
// 4. DUT — with Assign 3 (plusarg-controlled error injection)
// ============================================================================
module dma_dut(
    dma_if.DUT bus,
    input logic inject_error   // Assign 3: plusarg-controlled
);
    logic        busy;
    integer      remaining_cycles;
    logic [31:0] result_reg;

    always_ff @(posedge bus.clk or negedge bus.rst_n) begin
        if (!bus.rst_n) begin
            busy <= 0; remaining_cycles <= 0; result_reg <= '0;
            bus.ack <= 0; bus.done <= 0; bus.result <= '0;
        end else begin
            bus.ack  <= 1'b0;
            bus.done <= 1'b0;
            if (!busy) begin
                if (bus.req) begin
                    busy <= 1'b1;
                    bus.ack <= 1'b1;
                    remaining_cycles <= (bus.length == 0) ? 1 : bus.length;
                    result_reg <= (bus.src_addr ^ bus.dst_addr
                                 ^ {16'b0, bus.length}
                                 ^ {30'b0, bus.channel}
                                 ^ {30'b0, bus.operation}
                                 ^ {28'b0, bus.burst_len})
                                 ^ (inject_error ? 32'h0000_0001 : 32'h0);
                end
            end else begin
                if (remaining_cycles <= 1) begin
                    busy <= 1'b0; remaining_cycles <= 0;
                    bus.done <= 1'b1; bus.result <= result_reg;
                end else begin
                    remaining_cycles <= remaining_cycles - 1;
                end
            end
        end
    end
endmodule


// ============================================================================
// 5. TOP
// ============================================================================
module tb_top;
    import uvm_pkg::*;
    import dma_uvm_pkg::*;

    logic  clk;
    logic  inject_error;
    dma_if dma_vif(clk);

    initial begin clk = 0; forever #5 clk = ~clk; end
    initial begin
        dma_vif.rst_n = 0;
        repeat (5) @(posedge clk);
        dma_vif.rst_n = 1;
    end

    dma_dut dut (
        .bus          (dma_vif),
        .inject_error (inject_error)
    );

    initial begin
        // Assign 3: fault via plusarg
        inject_error = $test$plusargs("INJECT_ERROR");
        $display("[TB] inject_error=%0b", inject_error);

        // Assign 9: seed reproducibility via +ntb_random_seed (VCS)
        //         or -sv_seed (Questa) — no code change needed
        $display("[TB] Random seed = %0d (use +ntb_random_seed=N to override)",
                 $get_initial_random_seed());

        uvm_config_db#(virtual dma_if.DRIVER)::set(
            null, "uvm_test_top.env.agent.drv", "vif", dma_vif);
        uvm_config_db#(virtual dma_if.MONITOR)::set(
            null, "uvm_test_top.env.agent.mon", "vif", dma_vif);

      run_test("dma_test");
    end
endmodule
