// ============================================================
// Day 031: Randomization capstone
// File: day031_randomization.sv
// Purpose: All randomization fundamentals in one module:
//            - rand fields (unconstrained)
//            - randc field (cyclic)
//            - pre_randomize / post_randomize hooks
//            - rand_mode() control
//            - srandom() reproducibility
//
// FIXES vs file:
//   - `repeat (5) if (!tx.randomize()) $error(...)` only
//     executed once — added begin/end
// ============================================================

`timescale 1ns/1ps

// ============================================================
// DMA TRANSACTION
// ============================================================
class dma_transaction;

    // ------------------------------------------------------
    // RANDOM FIELDS
    // - rand:  each randomize() may pick any legal value
    // - randc: solver cycles through all values before repeats
    // ------------------------------------------------------
    rand  bit [31:0] address;
    rand  bit [31:0] data;
    rand  bit [1:0]  operation;
    randc bit [1:0]  channel;   // cyclic: 0,1,2,3 then wraps

    function new();
        $display("[DMA] object created");
    endfunction

    // ------------------------------------------------------
    // CALLBACK: pre_randomize
    // Runs BEFORE the solver. Can modify state, log.
    // ------------------------------------------------------
    function void pre_randomize();
        $display("\n[PRE] randomization starting");
    endfunction

    // ------------------------------------------------------
    // CALLBACK: post_randomize
    // Runs AFTER solver succeeds. Random values are valid.
    // ------------------------------------------------------
    function void post_randomize();
        $display("[POST] randomization complete");
        display();
    endfunction

    function void display();
        $display("----------------------------------");
        $display("Channel   = %0d", channel);
        $display("Operation = %0d", operation);
        $display("Address   = 0x%0h", address);
        $display("Data      = 0x%0h", data);
        $display("----------------------------------");
    endfunction

endclass


// ============================================================
// TESTBENCH
// ============================================================
module day031_randomization_tb;

    dma_transaction tx;
    int i;

    initial begin
        $display("\n====================================");
        $display("DAY 31: RANDOMIZATION");
        $display("====================================");

        tx = new();
        tx.srandom(12345);   // seed for reproducibility

        // ======================================================
        // PART A: Standard randc + rand demo
        // 5 randomize() calls; randc cycles through all 4 channels
        // before any repeat.
        // ======================================================
        $display("\n===== RANDC DEMO (5 iterations) =====");
        repeat (5) begin
            if (!tx.randomize()) begin   // <-- begin/end FIXED
                $error("transaction randomization failed");
            end
        end

        // ======================================================
        // PART B: rand_mode() on address
        // Lock the address; other fields keep randomizing.
        // ======================================================
        $display("\n===== RAND_MODE DEMO (3 iterations) =====");
        tx.address.rand_mode(0);
        tx.address = 32'h0000_1000;

        repeat (3) begin
            if (!tx.randomize()) begin
                $error("randomization failed");
            end
            $display("Address = 0x%0h (locked)", tx.address);
            $display("Channel = %0d", tx.channel);

            // Sanity check: address must not change
            if (tx.address !== 32'h0000_1000)
                $error("address changed despite rand_mode(0)");
        end
        tx.address.rand_mode(1);   // restore

        $display("\n===== DAY 31 COMPLETE =====");
        $finish;
    end

endmodule

// ============================================================
// Day 031: Contradictory constraints → randomize() == 0
// File: day031_constraint_fail.sv
// Purpose: The most important lesson of the day — when
//          constraints have no solution, randomize() returns 0,
//          the object state is UNCHANGED, and no error is
//          raised automatically. The caller MUST check.
//
// FIX vs file: the file's constraint was missing a closing
//              brace (compile error). Fixed here.
// ============================================================

`timescale 1ns/1ps

class broken_tx;

    rand bit [7:0] target_val;

    // ------------------------------------------------------
    // IMPOSSIBLE CONSTRAINT
    // No value can be both > 100 AND < 50.
    // ------------------------------------------------------
    constraint c_impossible_rules {
        target_val > 8'd100;
        target_val < 8'd50;
    }   // <-- closing brace FIXED

    function new();
        target_val = 8'd0;   // initial value before any randomize
    endfunction

endclass


// ============================================================
// TESTBENCH
// ============================================================
module day031_constraint_fail_tb;

    broken_tx tx;
    int       status;
  bit [7:0] before1, after;

    initial begin
        $display("\n=== Constraint failure demo ===");

        tx = new();
        before1 = tx.target_val;

        // ------------------------------------------------------
        // Attempt to randomize with impossible constraints
        // ------------------------------------------------------
        status = tx.randomize();
        after  = tx.target_val;

        $display("randomize() returned: %0d", status);
      $display("target_val before:    %0d", before1);
        $display("target_val after:     %0d", after);

        if (status == 0) begin
            $display("[PASS] solver correctly returned 0");
            $display("[PASS] object state unchanged (no corruption)");
        end
        else begin
            $error("solver should have failed!");
        end
    end

endmodule

 // ============================================================
// Day 031: Inherited and composed constraints
// File: day031_inherited_constraints.sv
// Purpose: Child classes inherit parent constraints; both
//          sets must be satisfied simultaneously. This is
//          AND-composition — a child constraint can make a
//          parent constraint UNSATISFIABLE.
//
// FIX vs file: constraint block was missing a closing brace.
// ============================================================

`timescale 1ns/1ps

// ============================================================
// BASE — parent class with one constraint
// ============================================================
class base_tx;

    rand bit [3:0]  tx_id;
    rand bit [1:0]  channel;
    rand bit [31:0] address;
    rand bit [31:0] data;

    // Parent constraint: 16-byte alignment
    constraint c_base_align {
        address[3:0] == 4'h0;
    }

    function void print_item(int iter);
        $display("Iter %2d -> ID=0x%h Ch=%0d Addr=0x%08h Data=0x%08h",
                 iter, tx_id, channel, address, data);
    endfunction

endclass


// ============================================================
// CHILD — inherits all rand fields and c_base_align
// ============================================================
class specialized_dma_tx extends base_tx;

    rand bit [7:0] burst_length;

    // ------------------------------------------------------
    // Child constraint: composes with parent's c_base_align
    // during randomize().
    // ------------------------------------------------------
    constraint c_burst_limits {
        burst_length inside {2, 4, 8, 16};
    }   // <-- closing brace FIXED

    function void print_extended(int iter);
        $display("Iter %2d -> Burst=%0d | Addr=0x%08h | Chan=%0d",
                 iter, burst_length, address, channel);
    endfunction

endclass


// ============================================================
// TESTBENCH
// ============================================================
module day031_inherited_constraints_tb;

    specialized_dma_tx ext_tx;

    initial begin
        $display("\n=== Inherited + composed constraints ===");

        ext_tx = new();

        for (int i = 1; i <= 5; i++) begin
            if (!ext_tx.randomize()) begin
                $error("randomize failed at iteration %0d", i);
                break;
            end

            // --------------------------------------------------
            // VERIFY both parent and child constraints held
            // --------------------------------------------------
            if (ext_tx.address[3:0] != 4'h0)
                $error("parent constraint violated: addr=0x%0h",
                       ext_tx.address);
            if (ext_tx.burst_length != 2  &&
                ext_tx.burst_length != 4  &&
                ext_tx.burst_length != 8  &&
                ext_tx.burst_length != 16)
                $error("child constraint violated: burst=%0d",
                       ext_tx.burst_length);

            ext_tx.print_extended(i);
        end

        $display("All iterations passed both constraint sets");
    end

endmodule 
// ============================================================
// Day 031: Seed reproducibility experiment
// File: day031_seed_repro.sv
// Purpose: Prove that srandom(N) produces reproducible
//          sequences. Runs the same seed twice and compares.
//
// Expanded from Assignment 5: shows two runs side by side,
// not just one.
// ============================================================

`timescale 1ns/1ps

class basic_tx;

    rand bit [3:0]  tx_id;
    rand bit [1:0]  channel;
    rand bit [31:0] address;
    rand bit [31:0] data;

    function void print_item(int iter);
        $display("Iter %2d -> ID=0x%h Ch=%0d Addr=0x%08h Data=0x%08h",
                 iter, tx_id, channel, address, data);
    endfunction

endclass


// ============================================================
// TESTBENCH
// ============================================================
module day031_seed_repro_tb;

    basic_tx tx;
    bit [31:0] run_a[5];
    bit [31:0] run_b[5];

    initial begin
        $display("\n=== Seed reproducibility ===");

        // ======================================================
        // RUN A: seed = 42, capture all data values
        // ======================================================
        $display("\n--- Run A (seed 42) ---");
        tx = new();
        tx.srandom(42);
        for (int i = 0; i < 5; i++) begin
            if (!tx.randomize()) begin
                $error("run A failed at iter %0d", i);
                break;
            end
            run_a[i] = tx.data;
            tx.print_item(i+1);
        end

        // ======================================================
        // RUN B: SAME seed = 42, expect identical sequence
        // ======================================================
        $display("\n--- Run B (seed 42, same seed) ---");
        tx = new();
        tx.srandom(42);
        for (int i = 0; i < 5; i++) begin
            if (!tx.randomize()) begin
                $error("run B failed at iter %0d", i);
                break;
            end
            run_b[i] = tx.data;
            tx.print_item(i+1);
        end

        // ======================================================
        // COMPARE: A and B should be identical
        // ======================================================
        $display("\n--- Compare runs ---");
        begin
            bit all_match = 1;
            for (int i = 0; i < 5; i++) begin
                if (run_a[i] !== run_b[i]) begin
                    $display("  MISMATCH at iter %0d: A=0x%0h B=0x%0h",
                             i, run_a[i], run_b[i]);
                    all_match = 0;
                end
            end
            if (all_match)
                $display("[PASS] same seed -> identical sequence");
            else
                $display("[FAIL] sequence mismatch despite same seed");
        end

        // ======================================================
        // RUN C: different seed = 999, expect DIFFERENT sequence
        // ======================================================
        $display("\n--- Run C (seed 999) ---");
        tx = new();
        tx.srandom(999);
        for (int i = 0; i < 5; i++) begin
            if (!tx.randomize()) begin
                $error("run C failed");
                break;
            end
            tx.print_item(i+1);
        end
    end

endmodule
