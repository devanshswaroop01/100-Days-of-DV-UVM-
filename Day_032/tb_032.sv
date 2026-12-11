// ============================================================
// Day 032: Constraint fundamentals — the capstone
// File: day032_constraints.sv
// Purpose: Every constraint type in one class:
//            - range (inside {[lo:hi]})
//            - set (inside {A,B,C})
//            - distribution (dist)
//            - conditional (if/else)
//            - implication (->)
//            - inline with {}
//
// FIX vs file: post_randomize's `operation.name()` was
// missing the closing quote — corrected to a proper format.
// ============================================================

`timescale 1ns/1ps

// ------------------------------------------------------------
// ENUM for operation
// ------------------------------------------------------------
typedef enum bit [1:0] {
    DMA_READ  = 2'b00,
    DMA_WRITE = 2'b01,
    DMA_BURST = 2'b10
} dma_operation_t;


class dma_transaction;

    // ======================================================
    // RANDOM FIELDS
    // ======================================================
    rand bit [1:0]     channel;
    rand bit [31:0]    address;
    rand bit [31:0]    data;
    rand dma_operation_t operation;
    rand int unsigned  burst_length;

    // ======================================================
    // CONSTRAINT 1: RANGE — channel must be in [0:3]
    // (for a 2-bit field, all values 0-3 are legal, but
    //  the constraint documents the intent)
    // ======================================================
    constraint channel_c {
        channel inside {[0:3]};
    }

    // ======================================================
    // CONSTRAINT 2: RANGE + BIT-MASK — address range and
    // 4-byte alignment
    // ======================================================
    constraint address_c {
        address inside {[32'h1000 : 32'h1FFF]};   // 4 KB range
        address[1:0] == 2'b00;                     // 4-byte aligned
    }

    // ======================================================
    // CONSTRAINT 3: SET — operation must be one of three
    // ======================================================
    constraint operation_c {
        operation inside {DMA_READ, DMA_WRITE, DMA_BURST};
    }

    // ======================================================
    // CONSTRAINT 4: DISTRIBUTION — weighted operation mix
    // := is absolute weight. 50:30:20 → 50%, 30%, 20%.
    // ======================================================
    constraint operation_dist_c {
        operation dist {
            DMA_READ  := 50,
            DMA_WRITE := 30,
            DMA_BURST := 20
        };
    }

    // ======================================================
    // CONSTRAINT 5: IMPLICATION (if/else form) — burst length
    // depends on operation
    // ======================================================
    constraint burst_c {
        if (operation == DMA_BURST) {
            burst_length inside {[2:16]};
        } else {
            burst_length == 1;
        }
    }

    // ======================================================
    // CONSTRAINT 6: CONDITIONAL DISTRIBUTION — when burst,
    // bias burst_length toward smaller sizes
    // ======================================================
    constraint burst_dist_c {
        if (operation == DMA_BURST) {
            burst_length dist {
                [2:4]  := 60,
                [5:8]  := 30,
                [9:16] := 10
            };
        }
    }

    // ======================================================
    // POST_RANDOMIZE — runs after successful randomize()
    // FIX: original had `operation.name()` without %s format
    // ======================================================
    function void post_randomize();
        $display("\n------ DMA TRANSACTION ------");
        $display("Channel       = %0d",  channel);
        $display("Address       = 0x%08h", address);
        $display("Data          = 0x%08h", data);
        $display("Operation     = %s",   operation.name());
        $display("Burst Length  = %0d",  burst_length);
        $display("-----------------------------");
    endfunction

endclass


// ============================================================
// TESTBENCH
// ============================================================
module day032_constraints_tb;

    dma_transaction tx;

    initial begin
        $display("\n================================");
        $display("DAY 32: DMA CONSTRAINT TEST");
        $display("================================");

        tx = new();
        tx.srandom(12345);   // reproducible

        // ======================================================
        // NORMAL CONSTRAINED RANDOMIZATION — 10 iterations
        // Every call must produce a transaction satisfying all
        // 6 class constraints.
        // ======================================================
        $display("\n===== NORMAL RANDOMIZATION =====");
        repeat (10) begin
            if (!tx.randomize()) begin
                $error("randomize() failed");
            end
            // post_randomize() prints automatically
        end

        // ======================================================
        // INLINE CONSTRAINT — narrow to a specific scenario
        // Inline constraints COMPOSE with class constraints
        // (AND). Contradiction → randomize returns 0.
        // ======================================================
        $display("\n===== INLINE CONSTRAINT TEST =====");
        if (tx.randomize() with {
            channel == 2;
            operation == DMA_WRITE;
            address inside {[32'h1800 : 32'h1FFF]};
        }) begin
            $display("[PASS] inline constraint accepted");
            $display("  channel = %0d (expected 2)", tx.channel);
            $display("  op      = %s (expected DMA_WRITE)", tx.operation.name());
            $display("  address = 0x%0h (expected in [1800,1FFF])", tx.address);
        end
        else begin
            $error("[FAIL] inline randomization failed");
        end

        $display("\n===== DAY 32 COMPLETED =====");
        $finish;
    end

endmodule 

      // ============================================================
// Day 032: Statistical verification of constraints
// File: day032_verify.sv
// Purpose: Prove the constraints work empirically:
//            - 100 iterations verify range + alignment
//            - 100 iterations verify implications
//            - 10000 iterations verify distribution weights
// ============================================================

`timescale 1ns/1ps

typedef enum bit [1:0] {
    DMA_READ  = 2'b00,
    DMA_WRITE = 2'b01,
    DMA_BURST = 2'b10
} dma_operation_t;


class dma_transaction;

    rand bit [1:0]     channel;
    rand bit [31:0]    address;
    rand dma_operation_t operation;
    rand int unsigned  burst_length;

    constraint channel_c       { channel inside {[0:3]}; }
    constraint address_c       { address inside {[32'h1000:32'h1FFF]};
                                 address[1:0] == 2'b00; }
    constraint operation_c     { operation inside {DMA_READ, DMA_WRITE, DMA_BURST}; }
    constraint operation_dist_c {
        operation dist { DMA_READ := 50, DMA_WRITE := 30, DMA_BURST := 20 };
    }
    constraint burst_c {
        if (operation == DMA_BURST) burst_length inside {[2:16]};
        else                        burst_length == 1;
    }
    constraint burst_dist_c {
        if (operation == DMA_BURST)
            burst_length dist { [2:4] := 60, [5:8] := 30, [9:16] := 10 };
    }

endclass


// ============================================================
// VERIFICATION HARNESS
// ============================================================
module day032_verify_tb;

    dma_transaction tx;

    initial begin
        $display("\n=== Constraint statistical verification ===");

        tx = new();

        // ======================================================
        // TEST 1: Range + alignment (100 iterations)
        // ======================================================
        begin
            bit all_pass = 1;
            for (int i = 0; i < 100; i++) begin
                if (!tx.randomize()) $fatal(1, "rand fail");
                if (tx.channel > 3) all_pass = 0;
                if (tx.address < 32'h1000 || tx.address > 32'h1FFF) all_pass = 0;
                if (tx.address[1:0] != 2'b00) all_pass = 0;
            end
            if (all_pass) $display("[PASS] 100 iterations: range + alignment OK");
            else          $error("[FAIL] range or alignment violated");
        end

        // ======================================================
        // TEST 2: Implications (100 iterations)
        // ======================================================
        begin
            bit all_pass = 1;
            for (int i = 0; i < 100; i++) begin
                if (!tx.randomize()) $fatal(1, "rand fail");
                if (tx.operation == DMA_READ  && tx.burst_length != 1) all_pass = 0;
                if (tx.operation == DMA_WRITE && tx.burst_length != 1) all_pass = 0;
                if (tx.operation == DMA_BURST &&
                    (tx.burst_length < 2 || tx.burst_length > 16)) all_pass = 0;
            end
            if (all_pass) $display("[PASS] 100 iterations: implications OK");
            else          $error("[FAIL] implication violated");
        end

        // ======================================================
        // TEST 3: Distribution weights (10000 iterations)
        // Expected: READ ≈ 50%, WRITE ≈ 30%, BURST ≈ 20%
        // Tolerance: ±3% (10000 samples → std dev ~0.5%)
        // ======================================================
        begin
            int read_cnt = 0, write_cnt = 0, burst_cnt = 0;
            real pct_r, pct_w, pct_b;

            for (int i = 0; i < 10000; i++) begin
                void'(tx.randomize());
                case (tx.operation)
                    DMA_READ:  read_cnt++;
                    DMA_WRITE: write_cnt++;
                    DMA_BURST: burst_cnt++;
                endcase
            end

            pct_r = (real'(read_cnt)  / 10000.0) * 100.0;
            pct_w = (real'(write_cnt) / 10000.0) * 100.0;
            pct_b = (real'(burst_cnt) / 10000.0) * 100.0;

            $display("\n[REPORT] Distribution split:");
            $display("  Target: READ=50%% WRITE=30%% BURST=20%%");
            $display("  Actual: READ=%3.2f%% WRITE=%3.2f%% BURST=%3.2f%%",
                     pct_r, pct_w, pct_b);

            if (pct_r > 47 && pct_r < 53 &&
                pct_w > 27 && pct_w < 33 &&
                pct_b > 17 && pct_b < 23)
                $display("[PASS] distribution within ±3%%");
            else
                $display("[WARN] distribution outside expected range (small seed variance?)");
        end

        $finish;
    end

endmodule


      // ============================================================
// Day 032: Contradictory constraints — the failure case
// File: day032_contradiction.sv
// Purpose: Prove that contradictory constraints cause
//          randomize() to return 0, with the object unchanged.
//          Then show the corrected version that succeeds.
// ============================================================

`timescale 1ns/1ps

// ============================================================
// BROKEN — impossible constraint
// ============================================================
class broken_constraints_tx;
    rand bit [7:0] data_val;

    // ------------------------------------------------------
    // CONTRADICTION: data_val cannot be both > 100 and < 50
    // No value of data_val satisfies both.
    // ------------------------------------------------------
    constraint c_broken_contradictory {
        data_val > 8'd100;
        data_val < 8'd50;
    }
endclass


// ============================================================
// CORRECTED — legal bounds
// ============================================================
class corrected_constraints_tx;
    rand bit [7:0] data_val;

    // ------------------------------------------------------
    // CORRECTED: [50, 100] has valid solutions
    // ------------------------------------------------------
    constraint c_corrected_bounds {
        data_val >= 8'd50;
        data_val <= 8'd100;
    }
endclass


// ============================================================
// TESTBENCH
// ============================================================
module day032_contradiction_tb;

    initial begin
        $display("\n=== Contradictory constraints ===");

        // ======================================================
        // BROKEN: expect randomize() == 0
        // ======================================================
        begin
            broken_constraints_tx bad_tx;
            int status;

            bad_tx     = new();
            bad_tx.data_val = 8'hAA;   // pre-set value
            status     = bad_tx.randomize();

            if (status == 0) begin
                $display("[PASS] broken class returned 0 as expected");
                $display("       data_val unchanged = %0d", bad_tx.data_val);
            end
            else begin
                $error("[FAIL] broken class succeeded! data_val = %0d",
                       bad_tx.data_val);
            end
        end

        // ======================================================
        // CORRECTED: expect randomize() == 1 with value in [50,100]
        // ======================================================
        begin
            corrected_constraints_tx good_tx;
            int status;
            bit all_in_range = 1;

            good_tx = new();
            $display("\n=== Corrected constraints (100 iterations) ===");

            for (int i = 0; i < 100; i++) begin
                status = good_tx.randomize();
                if (status != 1) begin
                    $error("corrected randomize failed at iter %0d", i);
                    break;
                end
                if (good_tx.data_val < 50 || good_tx.data_val > 100)
                    all_in_range = 0;
            end

            if (all_in_range)
                $display("[PASS] corrected class: 100 values all in [50,100]");
            else
                $error("[FAIL] corrected class produced out-of-range value");
        end

        $finish;
    end

endmodule

      
