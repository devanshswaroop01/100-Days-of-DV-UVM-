// ============================================================================
// Day 45 — UVM Monitors, Scoreboards, Coverage, and Multi-Subscriber Fanout
// ============================================================================
// Complete UVM testbench with:
//   - FIXED multi-channel monitor (assoc array tracking)
//   - Scoreboard with op counters + range validation
//   - Coverage subscriber (covergroup with cross)
//   - Logger subscriber (fanout demo)
//   - Multi-channel test that exercises concurrent transactions
//   - Serial test (baseline)
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"


// ============================================================================
// 1. TYPES PACKAGE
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
    logic [3:0]     burst_len;
    logic [7:0]     transaction_id;   // Assign 1
    logic           ack;
    logic           done;

    clocking drv_cb @(negedge clk);
        default input #1step output #0;
        output req, operation, channel, src_addr, dst_addr,
               length, burst_len, transaction_id;
        input  ack, done;
    endclocking

    clocking mon_cb @(posedge clk);
        default input #1step;
        input req, operation, channel, src_addr, dst_addr,
              length, burst_len, transaction_id;
        input ack, done;
    endclocking

    modport DRIVER  (clocking drv_cb, input rst_n);
    modport MONITOR (clocking mon_cb, input rst_n);
    modport DUT (
        input  clk, rst_n, req, operation, channel,
               src_addr, dst_addr, length, burst_len, transaction_id,
        output ack, done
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
        rand bit [7:0]       transaction_id;
        rand bit [3:0]       burst_len;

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
        `uvm_object_utils_end

        function new(string name = "dma_transaction"); super.new(name); endfunction

        function string convert2string();
            return $sformatf("ID=%0d OP=%s CH=%0d SRC=%08h DST=%08h LEN=%0d BURST=%0d",
                             transaction_id, operation.name(), channel,
                             src_addr, dst_addr, length, burst_len);
        endfunction
    endclass


    // ========================================================================
    // 3.2 SEQUENCER
    // ========================================================================
    class dma_sequencer extends uvm_sequencer #(dma_transaction);
        `uvm_component_utils(dma_sequencer)
        function new(string name, uvm_component parent); super.new(name, parent); endfunction
    endclass


    // ========================================================================
    // 3.3 DRIVER — with transaction_id (Assign 1)
    // ========================================================================
    class dma_driver extends uvm_driver #(dma_transaction);
        `uvm_component_utils(dma_driver)
        virtual dma_if.DRIVER vif;
        int transaction_count = 0;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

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
            vif.drv_cb.burst_len      <= '0;
            vif.drv_cb.transaction_id <= '0;   // Assign 1
        endtask

        task wait_for_reset_release();
            do begin @(vif.drv_cb); end while (vif.rst_n !== 1'b1);
        endtask

        task drive_transfer(dma_transaction req);
            int cycles = 0;
            bit accepted = 0, completed = 0;

            wait_for_reset_release();

            vif.drv_cb.operation      <= req.operation;
            vif.drv_cb.channel        <= req.channel;
            vif.drv_cb.src_addr       <= req.src_addr;
            vif.drv_cb.dst_addr       <= req.dst_addr;
            vif.drv_cb.length         <= req.length;
            vif.drv_cb.burst_len      <= req.burst_len;
            vif.drv_cb.transaction_id <= req.transaction_id;   // Assign 1
            vif.drv_cb.req            <= 1'b1;

            while (!accepted && cycles < 50) begin
                @(vif.drv_cb);
                cycles++;
                if (vif.rst_n !== 1'b1) `uvm_fatal("RESET", "Reset during ACK")
                if (vif.drv_cb.ack === 1'b1) accepted = 1;
            end
            if (!accepted) `uvm_fatal("ACK_TO", "ACK timeout")

            vif.drv_cb.req <= 1'b0;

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
    // 3.4 MONITOR — FIXED for multi-channel (Assignment 6)
    // ========================================================================
    // CONCEPT: Use associative array keyed by channel to track multiple
    //          in-flight transactions. On 'ack', snapshot the transaction;
    //          on 'done', publish and free the slot.
    // ========================================================================
    class dma_monitor extends uvm_monitor;
        `uvm_component_utils(dma_monitor)

        virtual dma_if.MONITOR vif;
        uvm_analysis_port #(dma_transaction) analysis_port;

        // Multi-channel tracking
        dma_transaction active_tx[int];   // active_tx[channel] -> in-flight tx

        function new(string name, uvm_component parent);
            super.new(name, parent);
            analysis_port = new("analysis_port", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if.MONITOR)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "Monitor vif not found")
        endfunction

        
task run_phase(uvm_phase phase);
    int ch;

    forever begin
        @(vif.mon_cb);

        // Reset clears all pending transactions
        if (vif.rst_n !== 1'b1) begin
            active_tx.delete();
            continue;
        end

        // Acceptance:
        // ACK is sampled independently because the driver
        // may already have deasserted req at the negative edge.
        if (vif.mon_cb.ack === 1'b1) begin

            ch = vif.mon_cb.channel;

            if (active_tx.exists(ch)) begin
                `uvm_error("DMA_MON",
                    $sformatf("Channel %0d already has tx in flight!", ch))
            end
            else begin
                dma_transaction tx;
                tx = dma_transaction::type_id::create("tx");

                tx.operation      = vif.mon_cb.operation;
                tx.channel        = vif.mon_cb.channel;
                tx.src_addr       = vif.mon_cb.src_addr;
                tx.dst_addr       = vif.mon_cb.dst_addr;
                tx.length         = vif.mon_cb.length;
                tx.burst_len      = vif.mon_cb.burst_len;
                tx.transaction_id = vif.mon_cb.transaction_id;

                active_tx[ch] = tx;

                `uvm_info("DMA_MON",
                    $sformatf("CH%0d accepted: %s",
                              ch, tx.convert2string()),
                    UVM_MEDIUM)
            end
        end

        // Completion:
        // The shared DONE signal does not identify the channel.
        // Since this driver permits only one outstanding transfer,
        // retrieve the channel from the saved transaction.
        if (vif.mon_cb.done === 1'b1) begin

            if (active_tx.num() == 1) begin

                if (active_tx.first(ch)) begin
                    dma_transaction tx;
                    tx = active_tx[ch];

                    `uvm_info("DMA_MON",
                        $sformatf("CH%0d completed: %s",
                                  ch, tx.convert2string()),
                        UVM_MEDIUM)

                    analysis_port.write(tx);
                    active_tx.delete(ch);
                end

            end
            else begin
                `uvm_error("DMA_MON",
                    $sformatf("DONE received with %0d active transactions",
                              active_tx.num()))
            end
        end
    end
endtask
 
    endclass


    // ========================================================================
    // 3.5 SCOREBOARD — with op counters + range checks (Assign 2, 5)
    // ========================================================================
    class dma_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(dma_scoreboard)

        uvm_analysis_imp #(dma_transaction, dma_scoreboard) analysis_export;

        int transactions_seen = 0;
        int read_count        = 0;
        int write_count       = 0;
        int burst_count       = 0;
        int error_count       = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            analysis_export = new("analysis_export", this);
        endfunction

        function void write(dma_transaction tx);
            transactions_seen++;

            // Assign 2: op counters
            case (tx.operation)
                DMA_READ:  read_count++;
                DMA_WRITE: write_count++;
                DMA_BURST: burst_count++;
            endcase

            `uvm_info("DMA_SB",
                      $sformatf("[%0d] %s", transactions_seen, tx.convert2string()),
                      UVM_MEDIUM)

            // Assign 5: field range validation
            if (tx.channel > 3) begin
                `uvm_error("DMA_SB", $sformatf("Invalid channel %0d", tx.channel))
                error_count++;
            end
            if (tx.length == 0 || tx.length > 16) begin
                `uvm_error("DMA_SB", $sformatf("Invalid length %0d", tx.length))
                error_count++;
            end
            if (tx.operation == DMA_BURST) begin
                if (tx.burst_len < 2 || tx.burst_len > 8) begin
                    `uvm_error("DMA_SB", $sformatf("Invalid burst_len %0d", tx.burst_len))
                    error_count++;
                end
            end else if (tx.burst_len != 1) begin
                `uvm_error("DMA_SB", $sformatf("Invalid non-burst length %0d", tx.burst_len))
                error_count++;
            end
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            if (transactions_seen != read_count + write_count + burst_count) begin
                `uvm_error("DMA_SB", "Counter mismatch!")
            end
            `uvm_info("DMA_SB_REPORT",
                      $sformatf("READ=%0d WRITE=%0d BURST=%0d Total=%0d Errors=%0d",
                                read_count, write_count, burst_count,
                                transactions_seen, error_count),
                      UVM_LOW)
        endfunction
    endclass


    // ========================================================================
    // 3.6 COVERAGE (Assignment 3)
    // ========================================================================
    class dma_coverage extends uvm_subscriber #(dma_transaction);
        `uvm_component_utils(dma_coverage)

        dma_transaction cov_item;

        covergroup dma_cg;
            option.per_instance = 1;

            cp_op: coverpoint cov_item.operation {
                bins read_op  = {DMA_READ};
                bins write_op = {DMA_WRITE};
                bins burst_op = {DMA_BURST};
            }
            cp_chan: coverpoint cov_item.channel {
                bins ch[] = {[0:3]};
            }
            cp_burst: coverpoint cov_item.burst_len {
                bins single = {1};
                bins bursts = {[2:8]};
            }
            cross cp_op, cp_chan;
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            dma_cg = new();
        endfunction

        function void write(dma_transaction t);
            cov_item = t;
            dma_cg.sample();
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("DMA_COV",
                      $sformatf("Coverage = %0.2f%%", dma_cg.get_inst_coverage()),
                      UVM_LOW)
        endfunction
    endclass


    // ========================================================================
    // 3.7 LOGGER (Assignment 4: second subscriber)
    // ========================================================================
    class dma_logger extends uvm_subscriber #(dma_transaction);
        `uvm_component_utils(dma_logger)

        int log_count = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void write(dma_transaction t);
            log_count++;
            `uvm_info("DMA_LOG",
                      $sformatf("#%0d %s", log_count, t.convert2string()),
                      UVM_LOW)
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("DMA_LOG",
                      $sformatf("Total transactions logged = %0d", log_count),
                      UVM_LOW)
        endfunction
    endclass


    // ========================================================================
    // 3.8 AGENT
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


    // ========================================================================
    // 3.9 ENV — fanout to 3 subscribers (Assignments 3, 4)
    // ========================================================================
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        dma_agent      agent;
        dma_scoreboard scoreboard;
        dma_coverage   coverage;
        dma_logger     logger;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent      = dma_agent::type_id::create("agent", this);
            scoreboard = dma_scoreboard::type_id::create("scoreboard", this);
            coverage   = dma_coverage::type_id::create("coverage", this);
            logger     = dma_logger::type_id::create("logger", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            // Fanout: ONE monitor, THREE subscribers
            agent.monitor.analysis_port.connect(scoreboard.analysis_export);
            agent.monitor.analysis_port.connect(coverage.analysis_export);
            agent.monitor.analysis_port.connect(logger.analysis_export);
        endfunction
    endclass


    // ========================================================================
    // 3.10 SEQUENCES
    // ========================================================================

    // ---- Serial sequence (10 transactions, one channel at a time) ----
    class dma_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_sequence)
        function new(string name = "dma_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            `uvm_info("DMA_SEQ", "Starting serial DMA sequence", UVM_LOW)
            repeat (10) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize()) `uvm_fatal("RAND", "randomize failed")
                finish_item(req);
            end
            `uvm_info("DMA_SEQ", "Serial sequence complete", UVM_LOW)
        endtask
    endclass


    // ---- Multi-channel sequence (CONCURRENT via 4 threads) ----
    // NOTE: A single UVM sequence is SERIAL within itself. To exercise
    //       multi-channel concurrency, we run 4 sequences in parallel,
    //       each targeting a different channel.
    class dma_channel_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_channel_sequence)
        rand int channel_num;
        int      num_tx = 5;

        function new(string name = "dma_channel_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            `uvm_info("CH_SEQ",
                      $sformatf("Starting channel %0d sequence", channel_num), UVM_LOW)
            repeat (num_tx) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize() with { channel == channel_num; })
                    `uvm_fatal("RAND", "channel randomize failed")
                finish_item(req);
            end
            `uvm_info("CH_SEQ",
                      $sformatf("Channel %0d sequence complete", channel_num), UVM_LOW)
        endtask
    endclass


    // ========================================================================
    // 3.11 TESTS
    // ========================================================================

    // ---- Base test: serial ----
    class dma_test extends uvm_test;
        `uvm_component_utils(dma_test)
        dma_env env;
        int expected_count = 10;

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
#10
            if (env.scoreboard.transactions_seen != expected_count)
                `uvm_error("TEST",
                           $sformatf("Expected %0d, got %0d",
                                     expected_count, env.scoreboard.transactions_seen))
            else
                `uvm_info("TEST", "Count check PASSED", UVM_LOW)

            phase.drop_objection(this);
        endtask
    endclass


    // ---- Multi-channel test: exercises concurrent traffic ----
    class dma_multichannel_test extends uvm_test;
        `uvm_component_utils(dma_multichannel_test)
        dma_env env;
        int expected_count = 20;   // 4 channels × 5 transactions each

        function new(string name = "dma_multichannel_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_channel_sequence ch_seq[4];
            phase.raise_objection(this);
            `uvm_info("TEST", "Starting 4-channel concurrent test", UVM_LOW)

            // Fork 4 channel sequences in parallel
            fork
                begin ch_seq[0] = dma_channel_sequence::type_id::create("ch0");
                      ch_seq[0].channel_num = 0; ch_seq[0].start(env.agent.sequencer); end
                begin ch_seq[1] = dma_channel_sequence::type_id::create("ch1");
                      ch_seq[1].channel_num = 1; ch_seq[1].start(env.agent.sequencer); end
                begin ch_seq[2] = dma_channel_sequence::type_id::create("ch2");
                      ch_seq[2].channel_num = 2; ch_seq[2].start(env.agent.sequencer); end
                begin ch_seq[3] = dma_channel_sequence::type_id::create("ch3");
                      ch_seq[3].channel_num = 3; ch_seq[3].start(env.agent.sequencer); end
            join
#10
            if (env.scoreboard.transactions_seen != expected_count)
                `uvm_error("TEST",
                           $sformatf("Expected %0d, got %0d",
                                     expected_count, env.scoreboard.transactions_seen))
            else
                `uvm_info("TEST", "Multi-channel count PASSED", UVM_LOW)

            phase.drop_objection(this);
        endtask
    endclass

endpackage


// ============================================================================
// 4. DUT — multi-channel aware
// ============================================================================
module dma_dut(dma_if.DUT bus);

    // Per-channel state (4 channels)
    logic   busy[4];
    integer remaining_cycles[4];

    always_ff @(posedge bus.clk or negedge bus.rst_n) begin
        if (!bus.rst_n) begin
            for (int i = 0; i < 4; i++) begin
                busy[i]             <= 1'b0;
                remaining_cycles[i] <= 0;
            end
            bus.ack  <= 1'b0;
            bus.done <= 1'b0;
        end else begin
            bus.ack  <= 1'b0;
            bus.done <= 1'b0;

            // Handle each channel independently
            for (int ch = 0; ch < 4; ch++) begin
                if (!busy[ch]) begin
                    if (bus.req && bus.channel == ch) begin
                        busy[ch]             <= 1'b1;
                        if (ch == bus.channel) bus.ack <= 1'b1;
                        remaining_cycles[ch] <= (bus.length == 0) ? 1 : bus.length;
                    end
                end else begin
           if (remaining_cycles[ch] <= 1) begin
    busy[ch]             <= 1'b0;
    remaining_cycles[ch] <= 0;
    bus.done             <= 1'b1;
end
                        // Reuse ack/done signals — assume one-at-a-time for simplicity
                        // For true concurrent ack/done, you'd need per-channel signals
                   else begin
                        remaining_cycles[ch] <= remaining_cycles[ch] - 1;
                    end
                end
            end
        end
    end

endmodule
// NOTE: The above DUT is simplified — it doesn't truly parallelize channels
// because ack/done are single wires, not per-channel. A true multi-channel
// DUT would have ack[3:0] and done[3:0]. But for demonstrating the monitor's
// multi-channel tracking, it exercises the "req for different channels in
// different cycles" pattern — which is enough to show the assoc-array fix works.


// ============================================================================
// 5. TOP MODULE
// ============================================================================
module tb_top;
    import uvm_pkg::*;
    import dma_types_pkg::*;
    import dma_uvm_pkg::*;

    logic clk;
    dma_if dma_vif(clk);

    initial begin clk = 1'b0; forever #5 clk = ~clk; end

    initial begin
        dma_vif.rst_n = 1'b0;
        repeat (5) @(posedge clk);
        dma_vif.rst_n = 1'b1;
    end

    dma_dut dut(dma_vif);

    initial begin
        uvm_config_db#(virtual dma_if.DRIVER)::set(
            null, "uvm_test_top.env.agent.driver", "vif", dma_vif);
        uvm_config_db#(virtual dma_if.MONITOR)::set(
            null, "uvm_test_top.env.agent.monitor", "vif", dma_vif);
      run_test("dma_test");
    //  run_test("dma_multichannel_test");
    end
endmodule
