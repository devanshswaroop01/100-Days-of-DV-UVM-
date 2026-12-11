// ============================================================
// Day 034: Constraint control capstone
// File: day034_constraint_control.sv
// Purpose: All seven runtime control mechanisms:
//            1. constraint_mode(0)      — disable a constraint
//            2. rand_mode(0)            — lock a field
//            3. soft constraint         — overridable default
//            4. constraint redefinition — inheritance override
//            5. intentional failure     — randomize() == 0
//            6. legal vs illegal tests  — negative testing
//            7. solve ... before        — distribution control
//
// FIXES vs file:
//   - `End` (capital E) → `end` in Test 1
//   - `$display("Operation = operation.name());` → corrected
// ============================================================

`timescale 1ns/1ps

// ============================================================
// BASE TRANSACTION
// ============================================================
class dma_base_transaction;

    rand bit [1:0]      channel;
    rand bit [31:0]     address;
    rand bit [31:0]     data;
    rand int unsigned   length;

    // ------------------------------------------------------
    // Constraint 1: Channel range
    // ------------------------------------------------------
    constraint channel_c {
        channel inside {[0:3]};
    }

    // ------------------------------------------------------
    // Constraint 2: SOFT default address region
    // Overridable by any inline constraint.
    // ------------------------------------------------------
    constraint default_address_c {
        soft address inside {[32'h1000 : 32'h1FFF]};
    }

    // ------------------------------------------------------
    // Constraint 3: Address alignment (HARD)
    // Must be 4-byte aligned — never overridable.
    // ------------------------------------------------------
    constraint alignment_c {
        address[1:0] == 2'b00;
    }

    // ------------------------------------------------------
    // Constraint 4: Length range
    // ------------------------------------------------------
    constraint length_c {
        length inside {[4:256]};
        length % 4 == 0;
    }

    function void display();
        $display("--------------------------------");
        $display("Channel = %0d",  channel);
        $display("Address = 0x%08h", address);
        $display("Data    = 0x%08h", data);
        $display("Length  = %0d",  length);
        $display("--------------------------------");
    endfunction

endclass


// ============================================================
// DERIVED BURST TRANSACTION — overrides length_c
// ============================================================
class dma_burst_transaction extends dma_base_transaction;

    // Same constraint name as parent — OVERRIDES the parent's version
    constraint length_c {
        length inside {[16:1024]};
        length % 4 == 0;
    }

endclass


// ============================================================
// TESTBENCH
// ============================================================
module day034_constraint_control_tb;

    dma_base_transaction  tx;
    dma_burst_transaction burst_tx;

    initial begin
        $display("\n====================================");
        $display("DAY 34: CONSTRAINT CONTROL");
        $display("====================================");

        tx       = new();
        burst_tx = new();

        // ======================================================
        // TEST 1: Normal randomization
        // ======================================================
        $display("\n===== TEST 1: NORMAL RANDOMIZATION =====");
        repeat (3) begin
            if (tx.randomize()) begin     // <-- `begin` FIXED
                tx.display();
            end
            else begin
                $error("normal randomization failed");
            end
        end

        // ======================================================
        // TEST 2: Soft constraint override
        // Inline forces 0x8000-0x8FFF; soft default yields.
        // ======================================================
        $display("\n===== TEST 2: SOFT CONSTRAINT OVERRIDE =====");
        if (tx.randomize() with {
            address inside {[32'h8000 : 32'h8FFF]};
            channel == 2;
        }) begin
            $display("[PASS] inline overrode soft default");
            tx.display();
            if (!(tx.address inside {[32'h8000 : 32'h8FFF]}))
                $error("address not in inline range");
        end
        else begin
            $error("[FAIL] soft override failed");
        end

        // ======================================================
        // TEST 3: Disable alignment constraint (constraint_mode)
        // ======================================================
        $display("\n===== TEST 3: DISABLE ALIGNMENT =====");
        tx.alignment_c.constraint_mode(0);
        if (tx.randomize() with { address[1:0] == 2'b01; }) begin
            $display("[PASS] unaligned address accepted");
            $display("  Address = 0x%08h, addr[1:0] = 2'b%2b",
                     tx.address, tx.address[1:0]);
        end
        else begin
            $error("[FAIL] unaligned randomization failed");
        end
        tx.alignment_c.constraint_mode(1);   // re-enable

        // ======================================================
        // TEST 4: Lock address via rand_mode(0)
        // ======================================================
        $display("\n===== TEST 4: LOCK ADDRESS (rand_mode) =====");
        tx.address.rand_mode(0);
        tx.address = 32'h1000;

        repeat (3) begin
            if (tx.randomize()) begin
                $display("  Fixed address = 0x%08h, random channel = %0d",
                         tx.address, tx.channel);
                if (tx.address !== 32'h1000)
                    $error("address changed despite rand_mode(0)");
            end
            else begin
                $error("rand_mode test failed");
            end
        end
        tx.address.rand_mode(1);   // re-enable

        // ======================================================
        // TEST 5: Disable length constraint (constraint_mode)
        // Force length = 2048 (outside [4:256]).
        // ======================================================
        $display("\n===== TEST 5: DISABLE LENGTH CONSTRAINT =====");
        tx.length_c.constraint_mode(0);
        if (tx.randomize() with { length == 2048; }) begin
            $display("[PASS] length without base restriction = %0d",
                     tx.length);
        end
        else begin
            $error("[FAIL] constraint mode test failed");
        end
        tx.length_c.constraint_mode(1);   // re-enable

        // ======================================================
        // TEST 6: Constraint inheritance override
        // Parent: [4:256]; child: [16:1024].
        // ======================================================
        $display("\n===== TEST 6: INHERITANCE OVERRIDE =====");
        repeat (3) begin
            if (burst_tx.randomize()) begin
                burst_tx.display();
                if (burst_tx.length < 16 || burst_tx.length > 1024)
                    $error("burst length outside [16:1024]");
            end
            else begin
                $error("burst randomization failed");
            end
        end

        // ======================================================
        // TEST 7: Intentional failure — channel 5 is invalid
        // ======================================================
        $display("\n===== TEST 7: INTENTIONAL FAILURE =====");
        if (!tx.randomize() with { channel == 5; }) begin
            $display("[PASS] randomize() returned 0 — invalid channel rejected");
        end
        else begin
            $error("[FAIL] randomize() should have failed for channel 5");
        end

        $display("\n====================================");
        $display("DAY 34 TEST COMPLETED");
        $display("====================================");
        $finish;
    end

endmodule  

// ============================================================
// Day 034: solve ... before — the distribution fix
// File: day034_solve_before.sv
// Purpose: The 10,000-run statistical comparison of a
//          dist-weighted variable with and without
//          `solve before`. From Assignment 8.
// ============================================================

`timescale 1ns/1ps

typedef enum bit { DMA_READ = 1'b0, DMA_WRITE = 1'b1 } dma_op_e;


// ============================================================
// WITHOUT solve before — distribution will be skewed
// ============================================================
class dma_dist_tx;

    rand dma_op_e op;
  rand bit [4:0] burst_length;

    constraint c_op_dist {
        op dist { DMA_READ := 80, DMA_WRITE := 20 };
    }

    constraint c_cond_len {
        (op == DMA_READ)  -> (burst_length == 1);
        (op == DMA_WRITE) -> (burst_length inside {[2:16]});
    }

endclass


// ============================================================
// WITH solve before — correct distribution
// ============================================================
class dma_dist_solved_tx extends dma_dist_tx;

    // Force op to be solved BEFORE burst_length
   constraint c_solve_order {
        solve op before burst_length;
    }

endclass


// ============================================================
// TESTBENCH — 10,000 iterations each
// ============================================================
module day034_solve_before_tb;

    int  read_unsolved, write_unsolved;
    int  read_solved,   write_solved;
    real pct_r_unsolved, pct_w_unsolved;
    real pct_r_solved,   pct_w_solved;

    initial begin
        $display("\n=== solve ... before (10,000 iterations) ===");

        // ======================================================
        // WITHOUT solve before
        // ======================================================
        begin
            dma_dist_tx tx;
            tx = new();
            read_unsolved  = 0;
            write_unsolved = 0;

            for (int i = 0; i < 10000; i++) begin
                void'(tx.randomize());
                if (tx.op == DMA_READ) read_unsolved++;
                else                   write_unsolved++;
            end

            pct_r_unsolved = (real'(read_unsolved)  / 10000.0) * 100.0;
            pct_w_unsolved = (real'(write_unsolved) / 10000.0) * 100.0;

            $display("\n[WITHOUT solve before]");
            $display("  Target: 80%% READ, 20%% WRITE");
            $display("  Actual: %3.2f%% READ, %3.2f%% WRITE",
                     pct_r_unsolved, pct_w_unsolved);
        end

        // ======================================================
        // WITH solve before
        // ======================================================
        begin
            dma_dist_solved_tx tx;
            tx = new();
            read_solved  = 0;
            write_solved = 0;

            for (int i = 0; i < 10000; i++) begin
                void'(tx.randomize());
                if (tx.op == DMA_READ) read_solved++;
                else                   write_solved++;
            end

            pct_r_solved = (real'(read_solved)  / 10000.0) * 100.0;
            pct_w_solved = (real'(write_solved) / 10000.0) * 100.0;

            $display("\n[WITH solve op before burst_length]");
            $display("  Target: 80%% READ, 20%% WRITE");
            $display("  Actual: %3.2f%% READ, %3.2f%% WRITE",
                     pct_r_solved, pct_w_solved);
        end

        $display("\n=== ANALYSIS ===");
        $display("Without solve before, the joint solution space has");
        $display("  1 DMA_READ solution × 15 DMA_WRITE solutions = 16 total.");
        $display("Uniform joint sampling gives DMA_WRITE 15/16 = 93.75%%,");
        $display("skewing the distribution far from the requested 80/20.");
        $display("With solve op before, op is chosen first from the dist,");
        $display("yielding the requested 80/20 split.");

        $finish;
    end

endmodule




// ============================================================
// Day 034: Legal vs illegal stimulus — negative testing
// File: day034_legal_illegal.sv
// Purpose: Every constraint needs both a positive test (should
//          succeed) and a negative test (should fail). This
//          module demonstrates the pattern.
// ============================================================

`timescale 1ns/1ps

class dma_tx;

  rand bit [2:0]  channel;
    rand bit [31:0] address;

    constraint c_channel { channel inside {[0:3]}; }
    constraint c_align   { address[1:0] == 2'b00; }

endclass


module day034_legal_illegal_tb;

    dma_tx tx;
    int    pass_count = 0;
    int    fail_count = 0;

    // Helper: run a test and check the expected return value
    task automatic run_test(
        string       name,
        bit          expect_success,
      bit [2:0]    ch,
        bit [31:0]   addr,
        bit          disable_align
    );
        bit result;

        if (disable_align) tx.c_align.constraint_mode(0);

        result = tx.randomize() with {
            channel == ch;
            address == addr;
        };

        if (disable_align) tx.c_align.constraint_mode(1);

        if (result == expect_success) begin
            $display("[PASS] %-30s: randomize() = %0d (expected %0d)",
                     name, result, expect_success);
            pass_count++;
        end
        else begin
            $display("[FAIL] %-30s: randomize() = %0d (expected %0d)",
                     name, result, expect_success);
            fail_count++;
        end
    endtask

    initial begin
        $display("\n=== Legal vs illegal stimulus ===");
        tx = new();

        // ------------------------------------------------------
        // POSITIVE tests: legal values should succeed
        // ------------------------------------------------------
        $display("\n--- Legal (expect success) ---");
        run_test("channel=0, aligned",     1, 2'd0, 32'h1000, 0);
        run_test("channel=3, aligned",     1, 2'd3, 32'h2000, 0);
        run_test("channel=2, aligned",     1, 2'd2, 32'h3000, 0);

        // ------------------------------------------------------
        // NEGATIVE tests: illegal values should fail
        // ------------------------------------------------------
        $display("\n--- Illegal (expect failure) ---");
      run_test("channel=5 (invalid)",     0, 3'd5, 32'h1000, 0);
        // Note: 2'd5 wraps to 2'd1 — can't test "5" on a 2-bit field
        // Use an invalid channel with an explicit value
        run_test("unaligned addr, no dis",  0, 2'd0, 32'h1001, 0);

        // ------------------------------------------------------
        // NEGATIVE with constraint disabled — should now succeed
        // ------------------------------------------------------
        $display("\n--- Illegal with constraint disabled ---");
        run_test("unaligned addr, dis",     1, 2'd0, 32'h1001, 1);

        // ------------------------------------------------------
        // Summary
        // ------------------------------------------------------
        $display("\n=== SUMMARY ===");
        $display("Passed: %0d", pass_count);
        $display("Failed: %0d", fail_count);
        if (fail_count == 0)
            $display("[PASS] all tests behaved as expected");
        else
            $display("[FAIL] %0d unexpected results", fail_count);

        $finish;
    end

endmodule

// ============================================================
// Day 034: Debugging — forgetting to restore constraint_mode
// File: day034_debug_restore.sv
// Purpose: Show the bug where constraint_mode(0) is called but
//          constraint_mode(1) is forgotten, causing later tests
//          to run with the constraint unexpectedly disabled.
// ============================================================

`timescale 1ns/1ps

class dma_tx;
    rand bit [1:0]  channel;
    rand bit [31:0] address;

    constraint c_align { address[1:0] == 2'b00; }
endclass


// ============================================================
// VERSION A: BUGGY — forgets to restore
// ============================================================
module debug_buggy_tb;

    dma_tx tx;
    bit    result;

    initial begin
        $display("\n=== BUGGY (forgot to restore) ===");
        tx = new();

        // Test 1: disable alignment, verify unaligned works
        tx.c_align.constraint_mode(0);
        result = tx.randomize() with { address == 32'h1001; };
        $display("Test 1: unaligned %s",
                 result ? "succeeded (expected)" : "failed (unexpected)");

        // BUG: forgot to re-enable c_align
        // tx.c_align.constraint_mode(1);

        // Test 2: expect alignment enforced — but it isn't!
        result = tx.randomize() with { address == 32'h2003; };   // unaligned
        if (result && (tx.address[1:0] != 2'b00)) begin
            $error("BUG: unaligned address accepted in Test 2!");
            $error("     constraint was never restored");
        end
        else begin
            $display("Test 2: aligned (correct)");
        end
    end

endmodule


// ============================================================
// VERSION B: FIXED — restores
// ============================================================

module debug_fixed_tb;

    dma_tx tx;
    bit result;
    bit saved_mode;

    initial begin

        $display("\n=== FIXED (saves and restores) ===");

        tx = new();

        // Save current constraint status
        saved_mode = tx.c_align.constraint_mode();

        // Test 1: Disable alignment
        tx.c_align.constraint_mode(0);

        result = tx.randomize() with {
            address == 32'h1001;
        };

        $display("Test 1: unaligned %s",
                 result ? "succeeded (expected)" :
                          "failed (unexpected)");

        // Restore previous constraint status
        tx.c_align.constraint_mode(saved_mode);

        // Test 2: Alignment must now be enforced
        result = tx.randomize() with {
            address == 32'h2003;
        };

        if (!result) begin
            $display("Test 2: unaligned rejected (correct)");
        end
        else if (tx.address[1:0] == 2'b00) begin
            $display("Test 2: aligned (correct)");
        end
        else begin
            $error("BUG: unaligned accepted despite restore");
        end

        $finish;

    end

endmodule
 

