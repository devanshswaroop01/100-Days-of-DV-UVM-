// ============================================================
// Day 040 — File 1 of 6: FIFO interface
// File: fifo_if.sv
// Purpose: The interface bundles DUT signals.
// ============================================================

interface fifo_if #(
    parameter int WIDTH = 8,
    parameter int DEPTH = 8
) (input logic clk);

    localparam int CW = $clog2(DEPTH + 1);

    logic             rst_n;
    logic             wr_en;
    logic             rd_en;
    logic [WIDTH-1:0] wr_data;
    logic [WIDTH-1:0] rd_data;
    logic             full;
    logic             empty;
    logic [CW-1:0]    count;

endinterface

// ============================================================
// Day 040 — File 2 of 6: Synchronous FIFO DUT
// File: sync_fifo.sv
// Purpose: The RTL under test. Has a built-in fault injection
//          path for verifying the scoreboard catches bugs.
// ============================================================

`timescale 1ns/1ps

module sync_fifo #(
    parameter int WIDTH = 8,
    parameter int DEPTH = 8
)(
    input  logic             clk,
    input  logic             rst_n,
    input  logic             wr_en,
    input  logic             rd_en,
    input  logic [WIDTH-1:0] wr_data,
    input  logic             inject_fault,
    output logic [WIDTH-1:0] rd_data,
    output logic             full,
    output logic             empty,
    output logic [$clog2(DEPTH+1)-1:0] count
);

    localparam int PW = $clog2(DEPTH);

    logic [WIDTH-1:0] mem [0:DEPTH-1];
    logic [PW-1:0]    wptr, rptr;
    logic             wr_fire, rd_fire;

    assign full    = (count == DEPTH);
    assign empty   = (count == 0);
    assign wr_fire = wr_en && !full;
    assign rd_fire = rd_en && !empty;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wptr    <= '0;
            rptr    <= '0;
            count   <= '0;
            rd_data <= '0;
        end
        else begin
            if (wr_fire) begin
                mem[wptr] <= wr_data;
                wptr      <= (wptr == DEPTH-1) ? '0 : wptr + 1'b1;
            end
            if (rd_fire) begin
                // Fault injection: flip LSB when inject_fault=1
                rd_data <= mem[rptr] ^ (inject_fault ? WIDTH'(1) : '0);
                rptr    <= (rptr == DEPTH-1) ? '0 : rptr + 1'b1;
            end

            case ({wr_fire, rd_fire})
                2'b10:   count <= count + 1'b1;
                2'b01:   count <= count - 1'b1;
                default: count <= count;
            endcase
        end
    end

endmodule 

// ============================================================
// Day 040 — File 3 of 6: FIFO transaction
// File: fifo_tx.sv
// Purpose: Constrained-random transaction for the FIFO.
//
// FIX: `endfunctio` typo corrected to `endfunction`.
// ============================================================

`timescale 1ns/1ps

class fifo_tx;

    rand bit       wr_en;
    rand bit       rd_en;
    rand bit [7:0] data;
    int unsigned   id;

    constraint operation_c {
        {wr_en, rd_en} inside {2'b00, 2'b01, 2'b10, 2'b11};
    }

    constraint operation_dist_c {
        {wr_en, rd_en} dist {
            2'b00 := 10,   // idle
            2'b01 := 30,   // read
            2'b10 := 30,   // write
            2'b11 := 30    // simultaneous
        };
    }

    function void display();
        $display("[TX] ID=%0d WR=%0b RD=%0b DATA=%02h",
                 id, wr_en, rd_en, data);
    endfunction

endclass  


// ============================================================
// Day 040 — File 4 of 6: FIFO generator
// File: fifo_generator.sv
// Purpose: Produces directed + random transactions.
// ============================================================

`timescale 1ns/1ps

class fifo_generator;

    mailbox #(fifo_tx) gen2drv;
    int unsigned       seed;

    function new(mailbox #(fifo_tx) mbx, int unsigned seed_in = 12345);
        gen2drv = mbx;
        seed    = seed_in;
    endfunction

    // ------------------------------------------------------
    // Directed send
    // ------------------------------------------------------
    task automatic send_directed(bit wr, bit rd,
                                 bit [7:0] data, int unsigned id);
        fifo_tx tx = new();
        tx.wr_en = wr;
        tx.rd_en = rd;
        tx.data  = data;
        tx.id    = id;
        gen2drv.put(tx);
    endtask

    // ------------------------------------------------------
    // Full generation: fill, overflow, drain, underflow, random
    // ------------------------------------------------------
    task automatic generate_transaction(int unsigned random_count);
        fifo_tx      tx; 
        int unsigned id = 0;

        // Fill FIFO completely
        repeat (8) begin
            send_directed(1, 0, 8'(id + 1), id);
            id++;
        end

        // Overflow attempt — should be rejected by DUT
        send_directed(1, 0, 8'hAA, id++);

        // Drain FIFO completely
        repeat (8) begin
            send_directed(0, 1, 0, id++);
        end

        // Underflow attempt — should be rejected by DUT
        send_directed(0, 1, 0, id++);

        // Random operations
        repeat (random_count) begin
            tx = new();
            tx.srandom(int'(seed + id));
            if (!tx.randomize())
                $fatal(1, "Transaction randomization failed");
            tx.id = id++;
            gen2drv.put(tx);
        end

        $display("[GEN] Generated %0d transactions", id);
    endtask

endclass 
      
      // ============================================================
// Day 040 — File 5 of 6: Verification components
// File: fifo_verification_components.sv
// Purpose: Driver, monitor, scoreboard, coverage.
//
// FIXES vs file:
//   - `bit [7:0] expected_q[$]` — missing `;` added
//   - Missing `;` on multiple `check_equal` calls
//   - `endfunctio` in scoreboard's `new()` — fixed
// ============================================================

`timescale 1ns/1ps


// ============================================================
// DRIVER
// ============================================================
class fifo_driver;

    virtual fifo_if #(8, 8) vif;
    mailbox #(fifo_tx)      gen2drv;

    function new(virtual fifo_if #(8, 8) vif_in,
                 mailbox #(fifo_tx) mbx);
        vif     = vif_in;
        gen2drv = mbx;
    endfunction

    task run(int unsigned total);
        fifo_tx tx;
        repeat (total) begin
            gen2drv.get(tx);
            @(negedge vif.clk);
            vif.wr_en   = tx.wr_en;
            vif.rd_en   = tx.rd_en;
            vif.wr_data = tx.data;
            $display("[DRV] ID=%0d WR=%0b RD=%0b DATA=%02h",
                     tx.id, tx.wr_en, tx.rd_en, tx.data);
        end
        @(negedge vif.clk);
        vif.wr_en = 0;
        vif.rd_en = 0;
    endtask

endclass


// ============================================================
// MONITOR SAMPLE — the struct passed to scoreboard/coverage
// ============================================================
class fifo_sample;
    bit         wr_en, rd_en;
    logic [7:0] wr_data, rd_data;
    logic       pre_full, pre_empty;
    logic [3:0] pre_count;
    logic       post_full, post_empty;
    logic [3:0] post_count;
endclass


// ============================================================
// SCOREBOARD — queue as reference FIFO
// ============================================================
class fifo_scoreboard;

    bit [7:0]   expected_q[$];          // <-- `;` FIXED
    logic [7:0] expected_rd_data;

    int unsigned samples, checks, errors;

    function new();
        samples = 0;
        checks  = 0;
        errors  = 0;
        expected_rd_data = '0;
    endfunction

    function void check_equal(string name,
                              logic [31:0] expected,
                              logic [31:0] actual);
        checks++;
        if (expected !== actual) begin
            errors++;
            $error("[SCB] %s mismatch EXPECTED=%h ACTUAL=%h",
                   name, expected, actual);   // <-- `;` FIXED
        end
    endfunction

    function void write(fifo_sample s);
        bit [7:0]    popped;
        bit          wr_fire, rd_fire;
        int unsigned old_size;

        samples++;
        old_size = expected_q.size();

        // Pre-edge checks
        check_equal("PRE_COUNT", old_size, s.pre_count);   // <-- `;` FIXED
        check_equal("PRE_FULL",  (old_size == 8), s.pre_full);
        check_equal("PRE_EMPTY", (old_size == 0), s.pre_empty);

        // Model DUT acceptance
        wr_fire = s.wr_en && (old_size < 8);
        rd_fire = s.rd_en && (old_size > 0);

        // Read first (old queue data)
        if (rd_fire) begin
            popped = expected_q.pop_front();
            expected_rd_data = popped;
        end

        // Then write
        if (wr_fire)
            expected_q.push_back(s.wr_data);

        // Registered read data
        check_equal("READ_DATA", expected_rd_data, s.rd_data);   // <-- `;` FIXED

        // Post-edge checks
        check_equal("POST_COUNT", expected_q.size(), s.post_count);
        check_equal("POST_FULL",  (expected_q.size() == 8), s.post_full);
        check_equal("POST_EMPTY", (expected_q.size() == 0), s.post_empty);
    endfunction

    function void report();
        $display("\n==================================");
        $display("FIFO SCOREBOARD SUMMARY");
        $display("==================================");
        $display("Samples     = %0d", samples);
        $display("Comparisons = %0d", checks);
        $display("Errors      = %0d", errors);
        $display("Final depth = %0d", expected_q.size());
        if (errors == 0)
            $display("SCOREBOARD RESULT = PASS");
        else
            $display("SCOREBOARD RESULT = FAIL");
        $display("==================================");
    endfunction

endclass


// ============================================================
// COVERAGE
// ============================================================
class fifo_coverage;

    bit          sample_wr, sample_rd;
    bit          sample_full, sample_empty;
    int unsigned sample_count;

    covergroup fifo_cg;
        option.per_instance = 1;

        operation_cp: coverpoint {sample_wr, sample_rd} {
            bins idle       = {2'b00};
            bins read       = {2'b01};
            bins write      = {2'b10};
            bins concurrent = {2'b11};
        }

        occupancy_cp: coverpoint sample_count {
            bins empty_level = {0};
            bins low         = {[1:3]};
            bins middle      = {4};
            bins high        = {[5:7]};
            bins full_level  = {8};
        }

        full_cp: coverpoint sample_full {
            bins not_full = {0};
            bins is_full  = {1};
        }

        empty_cp: coverpoint sample_empty {
            bins not_empty = {0};
            bins is_empty  = {1};
        }

        operation_occupancy_cross: cross operation_cp, occupancy_cp;
    endgroup

    function new();
        fifo_cg = new();
    endfunction

    function void sample(fifo_sample s);
        sample_wr    = s.wr_en;
        sample_rd    = s.rd_en;
        sample_full  = s.pre_full;
        sample_empty = s.pre_empty;
        sample_count = s.pre_count;
        fifo_cg.sample();
    endfunction

    function void report();
        $display("[COV] Functional coverage = %0.2f%%",
                 fifo_cg.get_inst_coverage());
    endfunction

endclass


// ============================================================
// MONITOR — samples DUT at posedge, registers post-NBA
// ============================================================
class fifo_monitor;

    virtual fifo_if #(8, 8) vif;
    fifo_scoreboard         sb;
    fifo_coverage           cov;
    bit                     stop;

    function new(virtual fifo_if #(8, 8) vif_in,
                 fifo_scoreboard sb_in,
                 fifo_coverage cov_in);
        vif  = vif_in;
        sb   = sb_in;
        cov  = cov_in;
        stop = 0;
    endfunction

    task run();
        fifo_sample s;
        forever begin
            @(posedge vif.clk);
            if (stop) break;
            if (!vif.rst_n) continue;

            s = new();
            // Pre-NBA observation
            s.wr_en     = vif.wr_en;
            s.rd_en     = vif.rd_en;
            s.wr_data   = vif.wr_data;
            s.pre_full  = vif.full;
            s.pre_empty = vif.empty;
            s.pre_count = vif.count;

            // Allow registered outputs to settle
            #1;
            s.rd_data    = vif.rd_data;
            s.post_full  = vif.full;
            s.post_empty = vif.empty;
            s.post_count = vif.count;

            sb.write(s);
            cov.sample(s);
        end
    endtask

endclass 
      
      // ============================================================
// Day 040 — File 6 of 6: SVA checker + top-level testbench
// File: fifo_checker.sv + day40_fifo_capstone.sv
// Purpose: 6 SVA properties + 3 covers, then the full TB.
// ============================================================

`timescale 1ns/1ps


// ============================================================
// SVA CHECKER
// ============================================================
module fifo_checker #(parameter int DEPTH = 8) (
    input logic       clk,
    input logic       rst_n,
    input logic       wr_en,
    input logic       rd_en,
    input logic       full,
    input logic       empty,
    input logic [3:0] count,
    input logic [2:0] wptr,
    input logic [2:0] rptr
);

    a_count_range: assert property (
        @(posedge clk) disable iff (!rst_n) count <= DEPTH
    ) else $error("[SVA] count > DEPTH");

    a_full: assert property (
        @(posedge clk) disable iff (!rst_n) full == (count == DEPTH)
    ) else $error("[SVA] full flag incorrect");

    a_empty: assert property (
        @(posedge clk) disable iff (!rst_n) empty == (count == 0)
    ) else $error("[SVA] empty flag incorrect");

    a_no_overflow: assert property (
        @(posedge clk) disable iff (!rst_n)
        (wr_en && full) |=> $stable(wptr)
    ) else $error("[SVA] wptr advanced while full");

    a_no_underflow: assert property (
        @(posedge clk) disable iff (!rst_n)
        (rd_en && empty) |=> $stable(rptr)
    ) else $error("[SVA] rptr advanced while empty");

    a_simultaneous: assert property (
        @(posedge clk) disable iff (!rst_n)
        (wr_en && !full && rd_en && !empty) |=> $stable(count)
    ) else $error("[SVA] simultaneous op changed count");

    c_full:         cover property (@(posedge clk) disable iff (!rst_n) full);
    c_empty:        cover property (@(posedge clk) disable iff (!rst_n) empty);
    c_simultaneous: cover property (
        @(posedge clk) disable iff (!rst_n)
        wr_en && rd_en && !full && !empty
    );

endmodule


// ============================================================
// TOP TESTBENCH
// ============================================================
module day40_fifo_capstone;

    localparam int RANDOM_COUNT    = 200;
    localparam int DIRECTED_COUNT  = 18;
    localparam int TOTAL           = RANDOM_COUNT + DIRECTED_COUNT;

    logic clk = 0;
    logic inject_fault;

    always #5 clk = ~clk;

    fifo_if #(8, 8) fif (clk);

    // DUT
    sync_fifo #(.WIDTH(8), .DEPTH(8)) dut (
        .clk(clk), .rst_n(fif.rst_n),
        .wr_en(fif.wr_en), .rd_en(fif.rd_en),
        .wr_data(fif.wr_data),
        .inject_fault(inject_fault),
        .rd_data(fif.rd_data),
        .full(fif.full), .empty(fif.empty), .count(fif.count)
    );

    // SVA checker
    fifo_checker checker (
        .clk(clk), .rst_n(fif.rst_n),
        .wr_en(fif.wr_en), .rd_en(fif.rd_en),
        .full(fif.full), .empty(fif.empty), .count(fif.count),
        .wptr(dut.wptr), .rptr(dut.rptr)
    );

    // Components
    mailbox #(fifo_tx) gen2drv;
    fifo_generator     gen;
    fifo_driver        drv;
    fifo_monitor       mon;
    fifo_scoreboard    sb;
    fifo_coverage      cov;

    int unsigned seed;

    initial begin
        $display("\n==================================");
        $display("DAY 40 FIFO VERIFICATION CAPSTONE");
        $display("==================================");

        // Init
        fif.rst_n    = 0;
        fif.wr_en    = 0;
        fif.rd_en    = 0;
        fif.wr_data  = 0;
        inject_fault = $test$plusargs("INJECT_FAULT");

        seed = 12345;
        void'($value$plusargs("SEED=%d", seed));
        $display("Seed            = %0d", seed);
        $display("Fault injection = %0b", inject_fault);

        // Components
        gen2drv = new();
        gen = new(gen2drv, seed);
        drv = new(fif, gen2drv);
        sb  = new();
        cov = new();
        mon = new(fif, sb, cov);

        repeat (3) @(negedge clk);
        fif.rst_n = 1;

        // Generate
        gen.generate_transaction(RANDOM_COUNT);

        // Run driver + monitor concurrently
        fork
            begin
                drv.run(TOTAL);
                repeat (2) @(negedge clk);
                mon.stop = 1;
            end
            begin
                mon.run();
            end
        join

        sb.report();
        cov.report();

        if (inject_fault) begin
            if (sb.errors > 0)
                $display("FAULT DETECTION = SUCCESS");
            else
                $error("FAULT DETECTION = FAILED");
        end
        else begin
            if (sb.errors == 0)
                $display("REGRESSION = PASS");
            else
                $error("REGRESSION = FAIL");
        end

        $finish;
    end

endmodule 


      
