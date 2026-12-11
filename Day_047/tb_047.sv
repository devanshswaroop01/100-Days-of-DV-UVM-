
// ============================================================================
// Day 47 — UVM Functional Coverage: Covergroups, Cross Coverage, Closure
// ============================================================================
// Base: complete UVM env with DMA scoreboard + coverage
// Assignments integrated:
//   1. Cross operation × burst_len (with ignore_bins)
//   2. Address alignment coverage (correct syntax)
//   3. Granular length bins
//   4. Channel × burst cross (2-way, no 3-way explosion)
//   5. Second coverage subscriber (protocol FSM coverage)
//   6. Coverage-driven verification (iterative closure)
//   7. Coverage summary in report_phase
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"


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
    logic [7:0]     transaction_id;
    logic [3:0]     burst_len;
    logic           ack;
    logic           done;
    logic [31:0]    result;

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
        rand bit [3:0]       burst_len;
        bit [7:0]            transaction_id;
        bit [31:0]           result;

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
            `uvm_info("DMA_SEQ", "Starting DMA sequence", UVM_LOW)
            for (int i = 0; i < 10; i++) begin
                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!req.randomize()) `uvm_fatal("RAND", "randomize failed")
                req.transaction_id = i;
                finish_item(req);
            end
            `uvm_info("DMA_SEQ", "DMA sequence complete", UVM_LOW)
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
    // 3.4 DRIVER
    // ========================================================================
    class dma_driver extends uvm_driver #(dma_transaction);
        `uvm_component_utils(dma_driver)
        virtual dma_if.DRIVER vif;
        uvm_analysis_port #(dma_transaction) expected_ap;
        int transaction_count = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            expected_ap = new("expected_ap", this);
        endfunction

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
            vif.drv_cb.transaction_id <= '0;
            vif.drv_cb.burst_len      <= '0;
        endtask

        task wait_for_reset_release();
            do begin @(vif.drv_cb); end while (vif.rst_n !== 1'b1);
        endtask

        task drive_transfer(dma_transaction req);
            dma_transaction expected_tx;
            uvm_object      cloned_object;
            int cycles = 0;
            bit accepted = 0, completed = 0;

            wait_for_reset_release();
            cloned_object = req.clone();
            if (!$cast(expected_tx, cloned_object))
                `uvm_fatal("CLONE", "clone failed")
            expected_ap.write(expected_tx);

            vif.drv_cb.operation      <= req.operation;
            vif.drv_cb.channel        <= req.channel;
            vif.drv_cb.src_addr       <= req.src_addr;
            vif.drv_cb.dst_addr       <= req.dst_addr;
            vif.drv_cb.length         <= req.length;
            vif.drv_cb.transaction_id <= req.transaction_id;
            vif.drv_cb.burst_len      <= req.burst_len;
            vif.drv_cb.req            <= 1'b1;

            while (!accepted && cycles < 50) begin
                @(vif.drv_cb);
                cycles++;
                if (vif.rst_n !== 1'b1) `uvm_fatal("RESET", "reset during ACK")
                if (vif.drv_cb.ack === 1'b1) accepted = 1;
            end
            if (!accepted) `uvm_fatal("ACK_TO", "ACK timeout")
            vif.drv_cb.req <= 1'b0;

            cycles = 0;
            while (!completed && cycles < 100) begin
                @(vif.drv_cb);
                cycles++;
                if (vif.rst_n !== 1'b1) `uvm_fatal("RESET", "reset during DONE")
                if (vif.drv_cb.done === 1'b1) completed = 1;
            end
            if (!completed) `uvm_fatal("DONE_TO", "DONE timeout")

            transaction_count++;
            drive_idle();
        endtask

        task run_phase(uvm_phase phase);
            dma_transaction req;
            drive_idle();
            wait_for_reset_release();
            forever begin
                seq_item_port.get_next_item(req);
                drive_transfer(req);
                seq_item_port.item_done();
            end
        endtask
    endclass


    // ========================================================================
    // 3.5 MONITOR
    // ========================================================================
    class dma_monitor extends uvm_monitor;
        `uvm_component_utils(dma_monitor)
        virtual dma_if.MONITOR vif;
        uvm_analysis_port #(dma_transaction) actual_ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            actual_ap = new("actual_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual dma_if.MONITOR)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "Monitor vif not found")
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction observed_tx;
            bit transfer_pending = 0;
            forever begin
                @(vif.mon_cb);
                if (vif.rst_n !== 1'b1) begin
                    transfer_pending = 0;
                    continue;
                end
           
if (!transfer_pending &&
    vif.mon_cb.ack === 1'b1) begin
                    observed_tx = dma_transaction::type_id::create("observed_tx");
                    observed_tx.operation      = vif.mon_cb.operation;
                    observed_tx.channel        = vif.mon_cb.channel;
                    observed_tx.src_addr       = vif.mon_cb.src_addr;
                    observed_tx.dst_addr       = vif.mon_cb.dst_addr;
                    observed_tx.length         = vif.mon_cb.length;
                    observed_tx.transaction_id = vif.mon_cb.transaction_id;
                    observed_tx.burst_len      = vif.mon_cb.burst_len;
                    transfer_pending = 1;
                end
                if (transfer_pending && vif.mon_cb.done === 1'b1) begin
                    observed_tx.result = vif.mon_cb.result;
                    actual_ap.write(observed_tx);
                    transfer_pending = 0;
                end
            end
        endtask
    endclass


    // ========================================================================
    // 3.6 REFERENCE MODEL
    // ========================================================================
    class dma_reference_model extends uvm_object;
        `uvm_object_utils(dma_reference_model)
        function new(string name = "dma_reference_model"); super.new(name); endfunction
        function void predict(dma_transaction req, output bit [31:0] expected);
            expected = req.src_addr ^ req.dst_addr ^ {16'b0, req.length}
                     ^ {30'b0, req.channel} ^ {30'b0, req.operation}
                     ^ {28'b0, req.burst_len};
        endfunction
    endclass


    // ========================================================================
    // 3.7 SCOREBOARD
    // ========================================================================
    class dma_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(dma_scoreboard)
        uvm_tlm_analysis_fifo #(dma_transaction) expected_fifo;
        uvm_tlm_analysis_fifo #(dma_transaction) actual_fifo;
        dma_reference_model ref_model;
        dma_transaction expected_pending[bit [7:0]];
        dma_transaction actual_pending[bit [7:0]];
        int matched_count = 0, mismatch_count = 0;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            expected_fifo = new("expected_fifo", this);
            actual_fifo   = new("actual_fifo", this);
            ref_model     = dma_reference_model::type_id::create("ref_model");
        endfunction

        function void compare_transaction(dma_transaction exp, dma_transaction act);
            bit [31:0] predicted;
            bit ok = 1;
            ref_model.predict(exp, predicted);
            if (exp.operation !== act.operation) begin ok = 0; `uvm_error("SB", "op") end
            if (exp.channel   !== act.channel)   begin ok = 0; `uvm_error("SB", "ch") end
            if (exp.src_addr  !== act.src_addr)  begin ok = 0; `uvm_error("SB", "src") end
            if (exp.dst_addr  !== act.dst_addr)  begin ok = 0; `uvm_error("SB", "dst") end
            if (exp.length    !== act.length)    begin ok = 0; `uvm_error("SB", "len") end
            if (exp.burst_len !== act.burst_len) begin ok = 0; `uvm_error("SB", "burst") end
            if (act.result    !== predicted)     begin ok = 0;
                `uvm_error("SB", $sformatf("result exp=%08h act=%08h", predicted, act.result))
            end
            matched_count++;
            if (ok) `uvm_info("SB", $sformatf("PASS ID=%0d", exp.transaction_id), UVM_LOW)
            else    mismatch_count++;
        endfunction

        function void try_match(bit [7:0] id);
            if (expected_pending.exists(id) && actual_pending.exists(id)) begin
                compare_transaction(expected_pending[id], actual_pending[id]);
                expected_pending.delete(id);
                actual_pending.delete(id);
            end
        endfunction

        task collect_expected();
            dma_transaction tx;
            forever begin
                expected_fifo.get(tx);
                if (expected_pending.exists(tx.transaction_id))
                    `uvm_error("SB", "Duplicate expected")
                else begin
                    expected_pending[tx.transaction_id] = tx;
                    try_match(tx.transaction_id);
                end
            end
        endtask

        task collect_actual();
            dma_transaction tx;
            forever begin
                actual_fifo.get(tx);
                if (actual_pending.exists(tx.transaction_id))
                    `uvm_error("SB", "Duplicate actual")
                else begin
                    actual_pending[tx.transaction_id] = tx;
                    try_match(tx.transaction_id);
                end
            end
        endtask

        task run_phase(uvm_phase phase);
            fork
                collect_expected();
                collect_actual();
            join
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("SB", $sformatf("Matched=%0d Mismatches=%0d", matched_count, mismatch_count), UVM_LOW)
            if (expected_pending.num() != 0 || actual_pending.num() != 0 || mismatch_count != 0)
                `uvm_error("SB", "Scoreboard failed")
        endfunction
    endclass


    // ========================================================================
    // 3.8 COVERAGE — with Assignments 1, 2, 3, 4, 7
    // ========================================================================
    class dma_coverage extends uvm_subscriber #(dma_transaction);
        `uvm_component_utils(dma_coverage)

        int sample_count = 0;

        covergroup dma_cg with function sample(
            dma_operation_e op,
            bit [1:0]       ch,
            bit [3:0]       burst,
            bit [15:0]      len,
            bit [31:0]      src_addr
        );
            option.per_instance = 1;

            // ---- op ----
            cp_operation: coverpoint op {
                bins read  = {DMA_READ};
                bins write = {DMA_WRITE};
                bins burst = {DMA_BURST};
               // illegal_bins invalid_operation = {2'b11};
            }

            // ---- ch ----
            cp_channel: coverpoint ch {
                bins channel_0 = {0};
                bins channel_1 = {1};
                bins channel_2 = {2};
                bins channel_3 = {3};
            }

            // ---- length (Assign 3: granular 4-unit bins) ----
            cp_length: coverpoint len {
                bins short_length   = {[1:4]};
                bins medium_length  = {[5:8]};
                bins long_length    = {[9:16]};
                illegal_bins invalid_length = {0, [17:65535]};
            }
            // Assign 3: 4-unit granularity (additive — or replace above)
            cp_length_ext: coverpoint len {
                bins len_1_4   = {[1:4]};
                bins len_5_8   = {[5:8]};
                bins len_9_12  = {[9:12]};
                bins len_13_16 = {[13:16]};
            }

            // ---- burst ----
            cp_burst_len: coverpoint burst {
                bins non_burst = {1};
                bins burst_2_4 = {[2:4]};
                bins burst_5_8 = {[5:8]};
                illegal_bins invalid_burst = {0, [9:15]};
            }

            // ---- Assign 2: address alignment (CORRECTED syntax) ----
            // In SV-2012+, use `bins name = {[range]} with (filter)` — most
            // tools support this. For older tools, use explicit ranges.
            cp_src_alignment: coverpoint src_addr {
                bins aligned_16 = {[32'h0:32'hFFFF]} with (item % 16 == 0);
                bins aligned_8  = {[32'h0:32'hFFFF]} with (item % 8  == 0 && item % 16 != 0);
                bins aligned_4  = {[32'h0:32'hFFFF]} with (item % 4  == 0 && item % 8  != 0);
                bins unaligned  = {[32'h0:32'hFFFF]} with (item % 4  != 0);
            }

            // ---- Assign 1: op × burst cross (with ignore_bins) ----
            cross_op_burst: cross cp_operation, cp_burst_len {
                // Non-burst ops must have burst_len == 1
                ignore_bins non_burst_multi =
                    binsof(cp_operation) intersect {DMA_READ, DMA_WRITE}
                    && binsof(cp_burst_len) intersect {[2:8]};
                // BURST must have burst_len >= 2
                ignore_bins burst_single =
                    binsof(cp_operation) intersect {DMA_BURST}
                    && binsof(cp_burst_len) intersect {1};
            }

            // ---- Base: op × ch cross ----
            operation_channel_cross: cross cp_operation, cp_channel;

            // ---- Assign 4: ch × burst cross (2-way, not 3-way) ----
            burst_channel_cross: cross cp_burst_len, cp_channel;
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            dma_cg = new();
        endfunction

        function void write(dma_transaction tx);
            if (tx == null) begin
                `uvm_error("COV", "Null tx"); return;
            end
            sample_count++;
            dma_cg.sample(tx.operation, tx.channel, tx.burst_len, tx.length, tx.src_addr);
        endfunction

        // Assign 7: full summary in report_phase
        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("COV_SUMMARY", "================================", UVM_LOW)
            `uvm_info("COV_SUMMARY", "   DMA COVERAGE SUMMARY", UVM_LOW)
            `uvm_info("COV_SUMMARY", "================================", UVM_LOW)
            `uvm_info("COV_SUMMARY", $sformatf("Transactions sampled : %0d", sample_count), UVM_LOW)
            `uvm_info("COV_SUMMARY", $sformatf("Overall covergroup   : %0.2f%%", dma_cg.get_inst_coverage()), UVM_LOW)
            `uvm_info("COV_SUMMARY", $sformatf("cp_operation         : %0.2f%%", dma_cg.cp_operation.get_inst_coverage()), UVM_LOW)
            `uvm_info("COV_SUMMARY", $sformatf("cp_channel           : %0.2f%%", dma_cg.cp_channel.get_inst_coverage()), UVM_LOW)
            `uvm_info("COV_SUMMARY", $sformatf("cp_length            : %0.2f%%", dma_cg.cp_length.get_inst_coverage()), UVM_LOW)
            `uvm_info("COV_SUMMARY", $sformatf("cp_burst_len         : %0.2f%%", dma_cg.cp_burst_len.get_inst_coverage()), UVM_LOW)
            `uvm_info("COV_SUMMARY", $sformatf("cp_src_alignment     : %0.2f%%", dma_cg.cp_src_alignment.get_inst_coverage()), UVM_LOW)
            `uvm_info("COV_SUMMARY", $sformatf("op x ch cross        : %0.2f%%", dma_cg.operation_channel_cross.get_inst_coverage()), UVM_LOW)
            `uvm_info("COV_SUMMARY", $sformatf("op x burst cross     : %0.2f%%", dma_cg.cross_op_burst.get_inst_coverage()), UVM_LOW)
            `uvm_info("COV_SUMMARY", $sformatf("burst x ch cross     : %0.2f%%", dma_cg.burst_channel_cross.get_inst_coverage()), UVM_LOW)
            `uvm_info("COV_SUMMARY", "================================", UVM_LOW)
        endfunction
    endclass

          
          
    // ---- Assign 6 (Real CDV): coverage-guided sequence ----
    class dma_cdv_sequence extends uvm_sequence #(dma_transaction);
        `uvm_object_utils(dma_cdv_sequence)
        dma_coverage cg_ref;   // ← reference to coverage component (set externally)
        int          tx_id = 0;

        function new(string name = "dma_cdv_sequence"); super.new(name); endfunction

        task body();
            dma_transaction req;
            `uvm_info("CDV_SEQ", "Starting coverage-driven sequence", UVM_LOW)
            for (int round = 0; round < 10; round++) begin
                // Query which bins are uncovered, pick target
                string gap = pick_uncovered_bin(cg_ref);

                req = dma_transaction::type_id::create("req");
                start_item(req);
                if (!randomize_for_gap(req, gap))
                    `uvm_fatal("RAND", $sformatf("CDV randomize failed for %s", gap))
                req.transaction_id = tx_id++;
                finish_item(req);
            end
        endtask

        // Query coverage — return the least-covered category
        function string pick_uncovered_bin(dma_coverage cg);
            real op_cov  = cg.dma_cg.cp_operation.get_coverage();
            real ch_cov  = cg.dma_cg.cp_channel.get_coverage();
            real len_cov = cg.dma_cg.cp_length.get_coverage();
            real bst_cov = cg.dma_cg.cp_burst_len.get_coverage();
            if (op_cov  < 100.0) return "OP";
            if (ch_cov  < 100.0) return "CH";
            if (len_cov < 100.0) return "LEN";
            if (bst_cov < 100.0) return "BST";
            return "ANY";
        endfunction

        // Generate transaction targeting a specific coverage gap
        function bit randomize_for_gap(dma_transaction req, string gap);
            case (gap)
                "OP":  return req.randomize() with { operation == DMA_BURST; };
                "CH":  return req.randomize() with { channel == 2'd3; };
                "LEN": return req.randomize() with { length inside {[13:16]}; };
                "BST": return req.randomize() with {
                           operation == DMA_BURST;
                           burst_len inside {[5:8]};
                       };
                default: return req.randomize();
            endcase
        endfunction
    endclass 

    // ========================================================================
    // 3.9b SECOND COVERAGE (Assign 5) — protocol FSM coverage
    // ========================================================================
    class dma_protocol_coverage extends uvm_subscriber #(dma_transaction);
        `uvm_component_utils(dma_protocol_coverage)

        int completed_count = 0;

        // Protocol state transition coverage (from monitor observations)
        covergroup proto_cg with function sample(dma_operation_e op, bit [1:0] ch);
            option.per_instance = 1;
            cp_op: coverpoint op {
                bins rd = {DMA_READ};
                bins wr = {DMA_WRITE};
                bins br = {DMA_BURST};
            }
            cp_ch: coverpoint ch { bins ch[] = {[0:3]}; }
            // Combined coverage: "every (op, channel) pair was completed"
            op_ch_cross: cross cp_op, cp_ch;
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            proto_cg = new();
        endfunction

        function void write(dma_transaction tx);
            if (tx == null) return;
            completed_count++;
            proto_cg.sample(tx.operation, tx.channel);
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("PROTO_COV",
                $sformatf("Protocol completions=%0d, FSM coverage=%0.2f%%",
                          completed_count, proto_cg.get_inst_coverage()), UVM_LOW)
        endfunction
    endclass


    // ========================================================================
    // 3.9 AGENT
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
    // 3.10 ENV
    // ========================================================================
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        dma_agent            agent;
        dma_scoreboard       scoreboard;
        dma_coverage         coverage;
        dma_protocol_coverage protocol_cov;   // Assign 5

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent        = dma_agent::type_id::create("agent", this);
            scoreboard   = dma_scoreboard::type_id::create("scoreboard", this);
            coverage     = dma_coverage::type_id::create("coverage", this);
            protocol_cov = dma_protocol_coverage::type_id::create("protocol_cov", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            agent.driver.expected_ap.connect(scoreboard.expected_fifo.analysis_export);
            agent.monitor.actual_ap.connect(scoreboard.actual_fifo.analysis_export);
            agent.monitor.actual_ap.connect(coverage.analysis_export);
            agent.monitor.actual_ap.connect(protocol_cov.analysis_export);   // Assign 5 fanout
        endfunction
    endclass


    // ========================================================================
    // 3.11 TESTS
    // ========================================================================

    // ---- Base test ----
    class dma_test extends uvm_test;
        `uvm_component_utils(dma_test)
        dma_env env;
        int     expected_count = 10;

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
            wait (env.scoreboard.matched_count == expected_count);
            phase.drop_objection(this);
        endtask
    endclass


    // ---- Assign 6 test: coverage-driven closure ----
    class dma_cdv_test extends dma_test;
        `uvm_component_utils(dma_cdv_test)
        function new(string name = "dma_cdv_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            dma_cdv_sequence seq;
            phase.raise_objection(this);
            seq = dma_cdv_sequence::type_id::create("seq");
            seq.cg_ref = env.coverage;   // pass coverage reference
            seq.start(env.agent.sequencer);
            wait (env.scoreboard.matched_count == 10);
            phase.drop_objection(this);
        endtask
    endclass

endpackage


// ============================================================================
// 4. DUT
// ============================================================================
module dma_dut(dma_if.DUT bus);
    import dma_types_pkg::*;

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
                    result_reg <= bus.src_addr ^ bus.dst_addr
                                ^ {16'b0, bus.length}
                                ^ {30'b0, bus.channel}
                                ^ {30'b0, bus.operation}
                                ^ {28'b0, bus.burst_len};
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
       run_test("dma_cdv_test");
    end
endmodule 
