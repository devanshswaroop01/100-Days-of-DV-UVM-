// ============================================================
// Day 037: Functional coverage fundamentals
// File: day037_coverage.sv
// Purpose: Every covergroup building block:
//            - bins (per-value, per-range)
//            - illegal_bins (stimulus sanity)
//            - ignore_bins (impossible combos)
//            - transition bins (sequences)
//            - cross coverage (combinations)
//            - iff (conditional sampling)
//
// FIXES vs file:
//   - missing semicolons on class fields
//   - missing semicolons on bins
//   - removed `prev_op` field (unused)
// ============================================================

`timescale 1ns/1ps

typedef enum bit [1:0] {
    DMA_READ  = 2'b00,
    DMA_WRITE = 2'b01,
    DMA_BURST = 2'b10
} dma_operation_t;


// ============================================================
// TRANSACTION
// ============================================================
class dma_transaction;

    int unsigned transaction_id;
    rand bit [1:0]       channel;
    rand dma_operation_t operation;
    rand bit [31:0]      address;
    rand int unsigned    burst_length;
    rand bit [31:0]      payload[];           // <-- semicolon FIXED

    constraint channel_c   { channel inside {[0:3]}; }
    constraint address_c   { address inside {[32'h1000:32'h1FE0]};
                             address[1:0] == 2'b00; }
    constraint operation_c { operation inside {DMA_READ, DMA_WRITE, DMA_BURST}; }
    constraint burst_c {
        if (operation == DMA_BURST) burst_length inside {[2:8]};
        else                        burst_length == 1;
    }
    constraint payload_size_c { payload.size() == burst_length; }

    function void display();
        $display("ID=%0d CH=%0d OP=%s ADDR=0x%08h LEN=%0d",
                 transaction_id, channel, operation.name(),
                 address, burst_length);
    endfunction

endclass


// ============================================================
// COVERGROUP
// ============================================================
covergroup dma_cg with function sample(
    bit [1:0]       ch,
    dma_operation_t op,
    int unsigned    len,
    bit [31:0]      addr
);
    option.per_instance = 1;
    option.goal         = 100;

    // ------------------------------------------------------
    // CHANNEL — one bin per value
    // ------------------------------------------------------
    channel_cp: coverpoint ch {
        bins channel_0 = {0};
        bins channel_1 = {1};      // <-- `;` FIXED
        bins channel_2 = {2};
        bins channel_3 = {3};
    }

    // ------------------------------------------------------
    // OPERATION — one bin per enum value
    // ------------------------------------------------------
    operation_cp: coverpoint op {
        bins read_op  = {DMA_READ};
        bins write_op = {DMA_WRITE};   // <-- `;` FIXED
        bins burst_op = {DMA_BURST};
    }

    // ------------------------------------------------------
    // BURST LENGTH — grouped bins + illegal
    // ------------------------------------------------------
    length_cp: coverpoint len {
        bins single_xfer = {1};
        bins short_burst = {[2:4]};
        bins long_burst  = {[5:8]};
        illegal_bins invalid_length = {0, [9:$]};   // <-- `;` FIXED
    }

    // ------------------------------------------------------
    // ADDRESS ALIGNMENT — legal vs illegal
    // ------------------------------------------------------
    alignment_cp: coverpoint addr[1:0] {
        bins aligned   = {2'b00};
        illegal_bins unaligned = {2'b01, 2'b10, 2'b11};
    }

    // ------------------------------------------------------
    // ADDRESS REGION — four equal 1KB regions
    // ------------------------------------------------------
    address_region_cp: coverpoint addr {
        bins region_0 = {[32'h1000 : 32'h13FF]};
        bins region_1 = {[32'h1400 : 32'h17FF]};
        bins region_2 = {[32'h1800 : 32'h1BFF]};
        bins region_3 = {[32'h1C00 : 32'h1FFF]};
    }

    // ------------------------------------------------------
    // TRANSITION — sequences of operations
    // ------------------------------------------------------
    operation_transition_cp: coverpoint op {
        bins read_to_write   = (DMA_READ  => DMA_WRITE);
        bins write_to_burst  = (DMA_WRITE => DMA_BURST);
        bins burst_to_read   = (DMA_BURST => DMA_READ);
        bins consecutive_bursts = (DMA_BURST [* 2]);
    }

    // ------------------------------------------------------
    // CROSS: channel × operation
    // ------------------------------------------------------
    channel_op_cross: cross channel_cp, operation_cp;

    // ------------------------------------------------------
    // CROSS: operation × length with impossible combos excluded
    // ------------------------------------------------------
    operation_length_cross: cross operation_cp, length_cp {
        // READ/WRITE only have length 1
        ignore_bins non_burst_lengths =
            binsof(operation_cp) intersect {DMA_READ, DMA_WRITE}
         && binsof(length_cp)    intersect {[2:8]};

        // BURST never has length 1
        ignore_bins burst_single_length =
            binsof(operation_cp) intersect {DMA_BURST}
         && binsof(length_cp)    intersect {1};
    }

endgroup


// ============================================================
// COVERAGE COLLECTOR (wrapper — no UVM)
// ============================================================
class dma_coverage;

    dma_cg cg;

    function new();
        cg = new();
    endfunction

    function void sample_transaction(dma_transaction tx);
        cg.sample(tx.channel, tx.operation, tx.burst_length, tx.address);
    endfunction

    function void report();
        $display("\n======================================");
        $display("       DMA FUNCTIONAL COVERAGE");
        $display("======================================");
        $display("Overall Coverage = %0.2f%%", cg.get_inst_coverage());
        $display("======================================");
    endfunction

endclass


// ============================================================
// TESTBENCH
// ============================================================
module day037_coverage_tb;

    dma_transaction tx;
    dma_coverage    coverage_collector;

    int unsigned transaction_count = 500;
    int unsigned seed = 12345;

    initial begin
        $display("\n======================================");
        $display(" DAY 37 DMA FUNCTIONAL COVERAGE TEST ");
        $display("======================================");

        tx = new();
        tx.srandom(seed);

        coverage_collector = new();

        for (int i = 0; i < transaction_count; i++) begin
            if (!tx.randomize())
                $fatal(1, "Randomization failed at transaction %0d", i);

            tx.transaction_id = i;
            tx.display();
            coverage_collector.sample_transaction(tx);
        end

        coverage_collector.report();
        $display("\nDAY 37 TEST COMPLETED");
        $finish;
    end

endmodule 

// ============================================================
// Day 037: Coverage in a UVM subscriber
// File: dma_cov_pkg.sv
// Purpose: The UVM-conformant coverage collector:
//          - extends uvm_subscriber #(dma_item)
//          - receives transactions via analysis_export
//          - samples covergroup in write()
//          - reports in report_phase
//
// FIXES vs file:
//   - removed unused `prev_op` field (transitions track internally)
//   - corrected transition bin syntax (1 => 2, 4, 8, 16 is illegal)
//   - `import dma_cov_pkg::*;` missing semicolon
// ============================================================

package dma_cov_pkg;

    import uvm_pkg::*;
    `include "uvm_macros.svh"

    typedef enum bit [1:0] {
        DMA_READ       = 2'b00,
        DMA_WRITE      = 2'b01,
        DMA_BURST      = 2'b10,
        DMA_BURST_READ = 2'b11
    } dma_op_e;


    class dma_item extends uvm_sequence_item;

        rand bit [15:0] addr;
        rand dma_op_e   op;
        rand bit [1:0]  channel_id;
        rand bit [3:0]  id;
        rand bit [3:0]  burst_length;

        `uvm_object_utils_begin(dma_item)
            `uvm_field_int(addr, UVM_DEFAULT)
            `uvm_field_enum(dma_op_e, op, UVM_DEFAULT)
            `uvm_field_int(channel_id, UVM_DEFAULT)
            `uvm_field_int(id, UVM_DEFAULT)
            `uvm_field_int(burst_length, UVM_DEFAULT)
        `uvm_object_utils_end

        function new(string name = "dma_item");
            super.new(name);
        endfunction

    endclass


    // ======================================================
    // COVERAGE SUBSCRIBER
    // ======================================================
    class dma_advanced_coverage extends uvm_subscriber #(dma_item);
        `uvm_component_utils(dma_advanced_coverage)

        dma_item covered_item;

        // ==================================================
        // COVERGROUP
        // ==================================================
        covergroup dma_comprehensive_cg;
            option.per_instance = 1;

            // ----------------------------------------------
            // Channel — one bin per value
            // ----------------------------------------------
            cp_channels: coverpoint covered_item.channel_id {
                bins ch0 = {2'd0};
                bins ch1 = {2'd1};
                bins ch2 = {2'd2};
                bins ch3 = {2'd3};
            }

            // ----------------------------------------------
            // Operation — grouped by read/write categories
            // ----------------------------------------------
            cp_operations: coverpoint covered_item.op {
                bins read_ops  [] = {DMA_READ, DMA_BURST_READ};
                bins write_ops [] = {DMA_WRITE, DMA_BURST};
            }

            // ----------------------------------------------
            // Burst length — ONLY for burst operations (iff)
            // ----------------------------------------------
            cp_burst_lengths: coverpoint covered_item.burst_length
                iff (covered_item.op == DMA_BURST ||
                     covered_item.op == DMA_BURST_READ)
            {
                bins legal_lengths[] = {[1:16]};
            }

            // ----------------------------------------------
            // Address regions
            // ----------------------------------------------
            cp_address: coverpoint covered_item.addr {
                bins lower_bound  = {[16'h0000 : 16'h000F]};
                bins memory_space = {[16'h0010 : 16'h0FFF]};
                bins upper_bound  = {[16'h1000 : 16'h1FFF]};
                bins unmapped     = {[16'hE000 : 16'hFFFF]};
            }

            // ----------------------------------------------
            // READ-after-WRITE transition
            // ----------------------------------------------
            cp_raw_sequence: coverpoint covered_item.op {
                bins write_to_read = (DMA_WRITE => DMA_READ);
            }

            // ----------------------------------------------
            // Cross: op × channel
            // ----------------------------------------------
            cross_op_x_channel: cross cp_operations, cp_channels;

            // ----------------------------------------------
            // Cross: channel × op × burst_length
            // (conditional because burst_length iff is active)
            // ----------------------------------------------
            cross_ch_x_op_x_len: cross cp_channels,
                                        cp_operations,
                                        cp_burst_lengths;
        endgroup

        function new(string name = "dma_advanced_coverage",
                     uvm_component parent = null);
            super.new(name, parent);
            dma_comprehensive_cg = new();
        endfunction

        // ----------------------------------------------
        // write() — called by monitor's analysis port
        // ----------------------------------------------
        virtual function void write(dma_item t);
            covered_item = t;
            dma_comprehensive_cg.sample();
        endfunction

        virtual function real get_coverage();
            return dma_comprehensive_cg.get_inst_coverage();
        endfunction

    endclass

endpackage : dma_cov_pkg 

// ============================================================
// Day 037: Coverage closure — targeted stimulus
// File: day037_closure.sv
// Purpose: After running random stimulus and finding uncovered
//          bins, write DIRECTED stimulus to hit them.
//          This is the coverage closure loop.
// ============================================================

`timescale 1ns/1ps

// (Assumes the transaction and covergroup from Part 1)

// ============================================================
// DIRECTED STIMULUS HELPER
// ============================================================
class dma_directed_stimulus;

    dma_coverage   cov;
    dma_transaction tx;

    function new(dma_coverage c);
        cov = c;
        tx  = new();
    endfunction

    // ------------------------------------------------------
    // send — construct an exact transaction (no randomize)
    // and sample it. Use this to hit specific bins.
    // ------------------------------------------------------
    task automatic send(dma_operation_t op, bit [1:0] ch,
                        bit [31:0] addr, int len);
        tx.operation    = op;
        tx.channel      = ch;
        tx.address      = addr;
        tx.burst_length = len;
        tx.payload      = new[len];
        foreach (tx.payload[i]) tx.payload[i] = 32'h0;

        cov.sample_transaction(tx);
    endtask

endclass


// ============================================================
// TESTBENCH — random + directed closure
// ============================================================
module day037_closure_tb;

    dma_transaction        tx;
    dma_coverage           cov;
    dma_directed_stimulus  dir;

    initial begin
        $display("\n=== Coverage closure loop ===");

        // --------------------------------------------------
        // PHASE 1: Random stimulus (100 iterations)
        // --------------------------------------------------
        tx  = new();
        cov = new();
        tx.srandom(12345);

        for (int i = 0; i < 100; i++) begin
            if (!tx.randomize()) $fatal(1, "rand fail");
            tx.transaction_id = i;
            cov.sample_transaction(tx);
        end

        $display("\nAfter random phase:");
        cov.report();

        // --------------------------------------------------
        // PHASE 2: Directed closure — hit missing bins
        // (In a real test, you'd read get_coverage() per-bin
        //  to know which are missing. Here we cover them
        //  by design.)
        // --------------------------------------------------
        dir = new(cov);

        // Hit channel 3 with burst (often missed by random)
        dir.send(DMA_BURST, 2'd3, 32'h1A00, 4);

        // Hit every burst length 2-8
        for (int len = 2; len <= 8; len++) begin
            dir.send(DMA_BURST, len[1:0] % 4, 32'h1400 + (len * 32), len);
        end

        // Hit transition bins: read -> write -> burst -> read
        dir.send(DMA_READ,  2'd0, 32'h1000, 1);
        dir.send(DMA_WRITE, 2'd0, 32'h1004, 1);
        dir.send(DMA_BURST, 2'd0, 32'h1008, 2);
        dir.send(DMA_READ,  2'd0, 32'h100C, 1);

        // Consecutive burst for (BURST[*2])
        dir.send(DMA_BURST, 2'd1, 32'h1100, 2);
        dir.send(DMA_BURST, 2'd1, 32'h1110, 4);

        $display("\nAfter directed closure phase:");
        cov.report();

        $finish;
    end

endmodule  
