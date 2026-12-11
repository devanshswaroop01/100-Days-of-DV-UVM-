// ============================================================
// Day 035: randcase + two-level generation
// File: day035_randcase_generator.sv
// Purpose: The main capstone — randcase scenario selection
//          followed by constrained randomize. This is the
//          two-level generation pattern that UVM sequences use.
//
// FIXES vs file:
//   - none (capstone was correct)
// ============================================================

`timescale 1ns/1ps

typedef enum bit [1:0] {
    DMA_READ  = 2'b00,
    DMA_WRITE = 2'b01,
    DMA_BURST = 2'b10
} dma_operation_t;


// ============================================================
// DMA TRANSACTION
// ============================================================
class dma_transaction;

    rand bit [1:0]       channel;
    rand bit [31:0]      address;
    rand bit [31:0]      data;
    rand dma_operation_t operation;
    rand int unsigned    burst_length;

    // Derived — NOT rand
    int unsigned byte_count;

    constraint channel_c   { channel inside {[0:3]}; }
    constraint address_c   { address inside {[32'h1000 : 32'h1FFF]};
                             address[1:0] == 2'b00; }
    constraint operation_c { operation inside {DMA_READ, DMA_WRITE, DMA_BURST}; }
    constraint burst_c {
        if (operation == DMA_BURST) burst_length inside {[2:16]};
        else                        burst_length == 1;
    }

    // ------------------------------------------------------
    // POST_RANDOMIZE — compute byte_count from burst_length
    // ------------------------------------------------------
    function void post_randomize();
        byte_count = burst_length * 4;   // 1 word = 4 bytes
    endfunction

    function void display();
        $display("------------------------------------");
        $display("Channel      = %0d",  channel);
        $display("Operation    = %s",   operation.name());
        $display("Address      = 0x%08h", address);
        $display("Data         = 0x%08h", data);
        $display("Burst Length = %0d",  burst_length);
        $display("Byte Count   = %0d",  byte_count);
        $display("------------------------------------");
    endfunction

endclass


// ============================================================
// GENERATOR — two-level: randcase + randomize_with
// ============================================================
class dma_generator;

    dma_transaction tx;
    int unsigned    generated_count;

    function new();
        tx = new();
        tx.srandom(12345);
        generated_count = 0;
    endfunction

    // ------------------------------------------------------
    // ONE TRANSACTION
    // Level 1: randcase picks the scenario (weighted).
    // Level 2: randomize_with generates parameters for that
    //          scenario.
    // ------------------------------------------------------
    task automatic generate_transaction();
        dma_operation_t selected_op;

        // Level 1: weighted scenario selection
        randcase
            50: selected_op = DMA_READ;
            30: selected_op = DMA_WRITE;
            20: selected_op = DMA_BURST;
        endcase

        $display("\n[GEN] selected %s", selected_op.name());

        // Level 2: constrained randomization within the scenario
        if (tx.randomize() with { operation == selected_op; }) begin
            generated_count++;
            tx.display();
        end
        else begin
            $error("[GEN] randomization failed for %s", selected_op.name());
        end
    endtask

    // ------------------------------------------------------
    // BATCH
    // ------------------------------------------------------
    task automatic generate_batch(int unsigned count);
        repeat (count) generate_transaction();

        $display("\n================================");
        $display("TOTAL GENERATED = %0d", generated_count);
        $display("================================");
    endtask

endclass


// ============================================================
// TESTBENCH
// ============================================================
module day035_randcase_generator_tb;

    dma_generator generator;

    initial begin
        $display("\n************************************");
        $display("DAY 35: randcase GENERATOR");
        $display("************************************");

        generator = new();
        generator.generate_batch(10);

        $display("\nDAY 35 COMPLETED");
        $finish;
    end

endmodule



// ============================================================
// Day 035: std::randomize() — procedural variable randomization
// File: day035_std_randomize.sv
// Purpose: Randomize local variables that aren't class rand
//          fields. This is for testbench glue code, not UVM
//          transactions.
// ============================================================

`timescale 1ns/1ps

module day035_std_randomize_tb;

    // ------------------------------------------------------
    // Module-level variables (not rand class fields)
    // ------------------------------------------------------
    bit [1:0]  raw_channel;
    bit [31:0] raw_address;
    bit [31:0] raw_data;

    int        status;

    initial begin
        $display("\n=== std::randomize() ===");

        // ======================================================
        // Randomize three local variables with inline constraints
        // ======================================================
        status = std::randomize(raw_channel, raw_address, raw_data) with {
            raw_channel inside {[0:3]};
            raw_address inside {[32'h1000 : 32'h1FFF]};
            raw_address[1:0] == 2'b00;
        };

        if (status == 1) begin
            $display("[PASS] std::randomize succeeded");
            $display("  channel = %0d", raw_channel);
            $display("  address = 0x%08h", raw_address);
            $display("  data    = 0x%08h", raw_data);
        end
        else begin
            $error("[FAIL] std::randomize failed");
        end

        // ======================================================
        // Repeat 5 times to show variety
        // ======================================================
        $display("\n=== 5 iterations ===");
        repeat (5) begin
            status = std::randomize(raw_channel, raw_address) with {
                raw_channel inside {[0:3]};
                raw_address inside {[32'h1000 : 32'h1FFF]};
            };
            if (status == 1)
                $display("  ch=%0d addr=0x%08h",
                         raw_channel, raw_address);
        end

        // ======================================================
        // FAILURE: unsatisfiable constraints
        // ======================================================
        $display("\n=== Unsatisfiable constraint ===");
        status = std::randomize(raw_channel, raw_address) with {
            raw_channel inside {[0:3]};
            raw_channel == 5;       // contradicts [0:3]
        };
        if (status == 0)
            $display("[PASS] std::randomize returned 0 (contradiction)");
        else
            $error("[FAIL] should have failed");

        $finish;
    end

endmodule 



// ============================================================
// Day 035: RNG state snapshot and replay
// File: day035_randstate.sv
// Purpose: Capture the RNG state, run randomize, restore,
//          and prove the sequence is identical.
//
// This is the mechanism for reproducing regression failures.
//
// NOTE on type: get_randstate() returns process_status in
// standard SV. Some simulators also accept string. Use
// process_status for portability.
// ============================================================

`timescale 1ns/1ps

class dma_tx;

    rand bit [1:0]  channel;
    rand bit [31:0] address;
    rand bit [31:0] data;
    rand int        length;

    constraint c {
        channel inside {[0:3]};
        address inside {[32'h1000 : 32'h1FFF]};
        address[1:0] == 2'b00;
        length inside {[1:16]};
    }

endclass


module day035_randstate_tb;

    dma_tx         tx;
    string rng_snapshot;

    initial begin
        $display("\n=== get_randstate / set_randstate ===");

        tx = new();

        // ======================================================
        // STEP 1: Capture RNG state BEFORE the run we want to replay
        // ======================================================
        rng_snapshot = tx.get_randstate();

        // ======================================================
        // STEP 2: Run 1 — randomize with the snapshot's state
        // ======================================================
        $display("\n--- Run 1 ---");
        repeat (3) begin
            void'(tx.randomize());
            $display("  ch=%0d addr=0x%08h data=0x%08h len=%0d",
                     tx.channel, tx.address, tx.data, tx.length);
        end
        $display("Run 1 complete.");

        // ======================================================
        // STEP 3: Restore RNG state to before Run 1
        // ======================================================
        tx.set_randstate(rng_snapshot);
        $display("\n--- Restored RNG state ---");

        // ======================================================
        // STEP 4: Run 2 — MUST produce identical values as Run 1
        // ======================================================
        $display("\n--- Run 2 (should match Run 1) ---");
        repeat (3) begin
            void'(tx.randomize());
            $display("  ch=%0d addr=0x%08h data=0x%08h len=%0d",
                     tx.channel, tx.address, tx.data, tx.length);
        end

        $display("\n[PASS] if Run 1 and Run 2 are identical");
        $finish;
    end

endmodule  

 // ============================================================
// Day 035: randcase statistical profiling
// File: day035_randcase_stats.sv
// Purpose: Prove that randcase's weights produce the expected
//          distribution over many iterations. From Assignment 4.
// ============================================================

`timescale 1ns/1ps

module day035_randcase_stats_tb;

    int  read_cnt,  write_cnt,  burst_cnt;
    real pct_r, pct_w, pct_b;

    initial begin
        $display("\n=== randcase statistical profiling ===");

        read_cnt  = 0;
        write_cnt = 0;
        burst_cnt = 0;

        // ======================================================
        // 10,000 randcase iterations with 50/30/20 weights
        // ======================================================
        for (int i = 0; i < 10000; i++) begin
            randcase
                50: read_cnt++;
                30: write_cnt++;
                20: burst_cnt++;
            endcase
        end

        pct_r = (real'(read_cnt)  / 10000.0) * 100.0;
        pct_w = (real'(write_cnt) / 10000.0) * 100.0;
        pct_b = (real'(burst_cnt) / 10000.0) * 100.0;

        $display("\nTarget:  READ=50%% WRITE=30%% BURST=20%%");
        $display("Actual:  READ=%3.2f%% WRITE=%3.2f%% BURST=%3.2f%%",
                 pct_r, pct_w, pct_b);

        // ------------------------------------------------------
        // Verify within ±2% (10000 samples → std dev ~0.5%)
        // ------------------------------------------------------
        if (pct_r > 48 && pct_r < 52 &&
            pct_w > 28 && pct_w < 32 &&
            pct_b > 18 && pct_b < 22)
            $display("[PASS] randcase distribution within ±2%%");
        else
            $display("[WARN] distribution outside expected range");

        $finish;
    end

endmodule 
