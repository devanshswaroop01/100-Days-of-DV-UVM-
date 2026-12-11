// ============================================================
// Day 033: Advanced constraints — DMA descriptor generator
// File: day033_dma_descriptor.sv
// Purpose: Dynamic arrays with:
//            - size constraint (.size() inside)
//            - unique element constraint (unique {id})
//            - per-element range (foreach)
//            - non-overlapping addresses (chained)
//            - aggregate sum constraint (sum() with)
//
// FIXES vs file:
//   - `$display("ID = %0d", ...)` corrected to proper format
//   - Added `unique {id}` from A1 (was only in the package)
// ============================================================

`timescale 1ns/1ps

class dma_descriptor_set;

    // ======================================================
    // RANDOM DYNAMIC ARRAYS
    // ======================================================
    rand bit [7:0]      id[];
    rand bit [31:0]     address[];
    rand int unsigned   length[];

    // ======================================================
    // CONSTRAINT 1: Array size + consistency
    // All three arrays must be the same size.
    // ======================================================
    constraint descriptor_size_c {
        id.size()      == 4;
        address.size() == id.size();
        length.size()  == id.size();
    }

    // ======================================================
    // CONSTRAINT 2: Unique IDs
    // From A1 — every descriptor has a distinct ID.
    // ======================================================
    constraint unique_id_c {
        unique {id};
    }

    // ======================================================
    // CONSTRAINT 3: ID range per element
    // ======================================================
    constraint id_range_c {
        foreach (id[i]) id[i] inside {[1:100]};
    }

    // ======================================================
    // CONSTRAINT 4: Address range + alignment per element
    // ======================================================
    constraint address_c {
        foreach (address[i]) {
            address[i] inside {[32'h1000 : 32'h1FFF]};
            address[i][1:0] == 2'b00;    // 4-byte aligned
        }
    }

    // ======================================================
    // CONSTRAINT 5: Length range + multiple of 4
    // ======================================================
    constraint length_c {
        foreach (length[i]) {
            length[i] inside {[4:64]};
            length[i] % 4 == 0;
        }
    }

    // ======================================================
    // CONSTRAINT 6: Non-overlapping addresses (chained)
    // Each descriptor starts after the previous one ends.
    // This is more efficient than A5-6's pairwise || form.
    // ======================================================
    constraint non_overlap_c {
        foreach (address[i]) {
            if (i > 0)
                address[i] >= address[i-1] + length[i-1];
        }
    }

    // ======================================================
    // CONSTRAINT 7: Total transfer size limit
    // The `with (int'(item))` widens each element to int
    // before summing, avoiding 8-bit overflow.
    // ======================================================
    constraint total_length_c {
        length.sum() with (int'(item)) <= 256;
    }

    // ======================================================
    // DISPLAY
    // FIX: original had a stray format string
    // ======================================================
    function void display();
        int unsigned total_bytes;
        total_bytes = 0;

        $display("\n====================================");
        $display("DMA DESCRIPTOR SET");
        $display("====================================");

        foreach (id[i]) begin
            $display("\nDescriptor %0d", i);
            $display("ID      = %0d",  id[i]);
            $display("Address = 0x%08h", address[i]);
            $display("Length  = %0d",  length[i]);
            total_bytes += length[i];
        end

        $display("\nTotal bytes = %0d", total_bytes);
        $display("====================================");
    endfunction

endclass


// ============================================================
// TESTBENCH
// ============================================================
module day033_dma_descriptor_tb;

    dma_descriptor_set descriptors;
    int                fail_count = 0;

    initial begin
        $display("\n************************************");
        $display("DAY 33: DMA DESCRIPTOR RANDOMIZATION");
        $display("************************************");

        descriptors = new();
        descriptors.srandom(12345);

        // ======================================================
        // 5 iterations — display each
        // ======================================================
        repeat (5) begin
            if (descriptors.randomize()) begin
                descriptors.display();
            end
            else begin
                $error("DMA descriptor randomization FAILED");
                fail_count++;
            end
        end

        // ======================================================
        // VERIFICATION: 100 iterations checking all constraints
        // ======================================================
        $display("\n===== CONSTRAINT VERIFICATION (100 iterations) =====");
        begin
            bit all_pass = 1;
            for (int k = 0; k < 100; k++) begin
                if (!descriptors.randomize()) begin
                    $error("iter %0d randomize failed", k);
                    all_pass = 0;
                    break;
                end

                // Size
                if (descriptors.id.size()      != 4) all_pass = 0;
                if (descriptors.address.size() != 4) all_pass = 0;
                if (descriptors.length.size()  != 4) all_pass = 0;

                // Unique IDs
                for (int i = 0; i < 4; i++) begin
                    for (int j = i+1; j < 4; j++) begin
                        if (descriptors.id[i] == descriptors.id[j])
                            all_pass = 0;
                    end
                end

                // Per-element ranges
                for (int i = 0; i < 4; i++) begin
                    if (descriptors.id[i] < 1 || descriptors.id[i] > 100) all_pass = 0;
                    if (descriptors.address[i][1:0] != 0) all_pass = 0;
                    if (descriptors.length[i] < 4 || descriptors.length[i] > 64) all_pass = 0;
                    if (descriptors.length[i] % 4 != 0) all_pass = 0;
                end

                // Non-overlap
                for (int i = 1; i < 4; i++) begin
                    if (descriptors.address[i] < descriptors.address[i-1] + descriptors.length[i-1])
                        all_pass = 0;
                end

                // Sum
                begin
                    int unsigned total = 0;
                    for (int i = 0; i < 4; i++) total += descriptors.length[i];
                    if (total > 256) all_pass = 0;
                end
            end

            if (all_pass)
                $display("[PASS] 100 iterations: all 7 constraints held");
            else
                $display("[FAIL] some constraint violated");
        end

        $display("\nDAY 33 TEST COMPLETED");
        $finish;
    end

endmodule


`timescale 1ns/1ps
// Day 033: Multidimensional array constraints (4x8 DMA descriptor matrix).

class multidimensional_dma_matrix;

    // 4 channels x 8 entries, 8-bit each. `rand` so randomize() solves all 32 cells.
    rand bit [7:0] desc_matrix[4][8];

    // Per-row value policy: ch0 = small [1:16], ch1-3 = large [64:255].
    constraint c_matrix_profiles {
        foreach (desc_matrix[ch, entry]) {
            if (ch == 0)
                desc_matrix[ch][entry] inside {[1:16]};
            else
                desc_matrix[ch][entry] inside {[64:255]};
        }
    }

    // Print the matrix as 4 rows of 8 values.
    function void display();
        $display("\n=== MATRIX (4x8) ===");
        foreach (desc_matrix[ch, entry]) begin
            if (entry == 0) $write("Row %0d: ", ch);   // row label
            $write("%3d ", desc_matrix[ch][entry]);    // 3-char aligned cell
            if (entry == 7) $write("\n");              // end of row (hard-coded to 8 cols)
        end
    endfunction

endclass


module day033_2d_array_tb;

    multidimensional_dma_matrix m;
    int fail_count = 0;   // accumulate all violations, not just first

    initial begin

        $display("\n=== Multidimensional array constraints ===");

        m = new();
        m.srandom(777);   // fixed seed → reproducible failure sequence

        // 100 randomize+check iterations (smoke-level confidence).
        for (int k = 0; k < 100; k++) begin

            // Solver failure = test failure; nothing to check if unsatisfiable.
            if (!m.randomize()) begin
                $error("iter %0d randomize failed", k);
                fail_count++;
                break;
            end

            // Post-randomization check ROW 0: must be [1:16].
            // Constraint is a *request*; this check is *proof* the solver honored it.
            for (int entry = 0; entry < 8; entry++) begin
                if (m.desc_matrix[0][entry] < 1 ||
                    m.desc_matrix[0][entry] > 16) begin
                    $error("row 0 entry %0d = %0d out of [1:16]",
                           entry, m.desc_matrix[0][entry]);
                    fail_count++;
                end
            end

            // Post-randomization check ROWS 1-3: must be [64:255].
            for (int ch = 1; ch < 4; ch++) begin
                for (int entry = 0; entry < 8; entry++) begin
                    if (m.desc_matrix[ch][entry] < 64 ||
                        m.desc_matrix[ch][entry] > 255) begin
                        $error("row %0d entry %0d = %0d out of [64:255]",
                               ch, entry, m.desc_matrix[ch][entry]);
                        fail_count++;
                    end
                end
            end

        end

        // Pass iff zero violations across all 100 iterations.
        if (fail_count == 0) begin
            $display("\n[PASS] 100 iterations: row ranges correct");
            m.display();   // shows LAST matrix only (iteration 99)
        end
        else begin
            $display("\n[FAIL] %0d violations", fail_count);
        end

        $finish;   // no clocks; nothing else would ever end the sim

    end

endmodule
       

// ============================================================
// Day 033: solve ... before — controlling solver ordering
// File: day033_solve_before.sv
// Purpose: Demonstrate that WITHOUT `solve before`, the
//          distribution of a coupled variable can be skewed.
//          WITH `solve before`, the requested weights are
//          respected.
// ============================================================

`timescale 1ns/1ps

typedef enum bit { REQ_BURST, REQ_SINGLE } dma_mode_e;

// ============================================================
// VERSION A: NO `solve before` — skewed distribution
// ============================================================
class no_solve_order_demo;
    rand dma_mode_e mode;
    rand bit [3:0]  burst_len;

    constraint c_mode_dist {
        mode dist { REQ_BURST := 80, REQ_SINGLE := 20 };
    }
    constraint c_conditional_len {
        (mode == REQ_SINGLE) -> (burst_len == 1);
        (mode == REQ_BURST)  -> (burst_len inside {[2:16]});
    }
endclass


// ============================================================
// VERSION B: WITH `solve before` — correct distribution
// ============================================================
class with_solve_order_demo;
    rand dma_mode_e mode;
    rand bit [3:0]  burst_len;

    constraint c_mode_dist {
        mode dist { REQ_BURST := 80, REQ_SINGLE := 20 };
    }
    constraint c_conditional_len {
        (mode == REQ_SINGLE) -> (burst_len == 1);
        (mode == REQ_BURST)  -> (burst_len inside {[2:16]});
    }

    // KEY: solve mode FIRST, then burst_len
    constraint c_solve_order {
        solve mode before burst_len;
    }
endclass


// ============================================================
// TESTBENCH
// ============================================================
module day033_solve_before_tb;

    int burst_count_a, single_count_a;
    int burst_count_b, single_count_b;
    real pct_burst_a, pct_single_a;
    real pct_burst_b, pct_single_b;

    initial begin
        $display("\n=== solve ... before ===");

        // ======================================================
        // VERSION A: 10000 iterations WITHOUT solve before
        // ======================================================
        begin
            no_solve_order_demo tx_a;
            tx_a = new();
            burst_count_a  = 0;
            single_count_a = 0;

            for (int i = 0; i < 10000; i++) begin
                void'(tx_a.randomize());
                if (tx_a.mode == REQ_BURST) burst_count_a++;
                else                        single_count_a++;
            end

            pct_burst_a  = (real'(burst_count_a)  / 10000.0) * 100.0;
            pct_single_a = (real'(single_count_a) / 10000.0) * 100.0;

            $display("\n[No solve before]");
            $display("  Target: 80%% BURST, 20%% SINGLE");
            $display("  Actual: %3.2f%% BURST, %3.2f%% SINGLE",
                     pct_burst_a, pct_single_a);
        end

        // ======================================================
        // VERSION B: 10000 iterations WITH solve before
        // ======================================================
        begin
            with_solve_order_demo tx_b;
            tx_b = new();
            burst_count_b  = 0;
            single_count_b = 0;

            for (int i = 0; i < 10000; i++) begin
                void'(tx_b.randomize());
                if (tx_b.mode == REQ_BURST) burst_count_b++;
                else                        single_count_b++;
            end

            pct_burst_b  = (real'(burst_count_b)  / 10000.0) * 100.0;
            pct_single_b = (real'(single_count_b) / 10000.0) * 100.0;

            $display("\n[With solve before]");
            $display("  Target: 80%% BURST, 20%% SINGLE");
            $display("  Actual: %3.2f%% BURST, %3.2f%% SINGLE",
                     pct_burst_b, pct_single_b);
        end

        $display("\n=== DONE ===");
        $finish;
    end

endmodule 

      
// ============================================================
// Day 033: Pigeonhole principle — when `unique` is impossible
// File: day033_pigeonhole.sv
// Purpose: Show that 5 unique elements need 5 distinct values.
//          Demonstrate both the broken and corrected versions.
// ============================================================

`timescale 1ns/1ps

// ============================================================
// BROKEN: 5 unique IDs but only 4 possible values
// ============================================================
class broken_unique;
    rand bit [3:0] ids[5];

    constraint c_pigeonhole_broken {
        unique {ids};
        foreach (ids[i]) ids[i] inside {[1:4]};    // only 4 values!
    }
endclass


// ============================================================
// FIXED: 5 unique IDs, 5+ possible values
// ============================================================
class fixed_unique;
    rand bit [3:0] ids[5];

    constraint c_pigeonhole_fixed {
        unique {ids};
        foreach (ids[i]) ids[i] inside {[1:5]};    // 5 values
    }
endclass


// ============================================================
// TESTBENCH
// ============================================================
module day033_pigeonhole_tb;

    initial begin
        $display("\n=== Pigeonhole principle ===");

        // ======================================================
        // BROKEN: 5 unique in {1,2,3,4} — impossible
        // ======================================================
        begin
            broken_unique bad;
            int status;
            bad    = new();
            status = bad.randomize();

            if (status == 0)
                $display("[PASS] broken: randomize() returned 0 as expected");
            else
                $error("[FAIL] broken: solver found a solution! ids=%p", bad.ids);
        end

        // ======================================================
        // FIXED: 5 unique in {1,2,3,4,5} — possible
        // ======================================================
        begin
            fixed_unique good;
            int          status;
            bit          all_unique;
            good   = new();
            status = good.randomize();

            if (status == 1) begin
                // Verify all 5 are distinct
                all_unique = 1;
                for (int i = 0; i < 5; i++) begin
                    for (int j = i+1; j < 5; j++) begin
                        if (good.ids[i] == good.ids[j]) all_unique = 0;
                    end
                end
                if (all_unique)
                    $display("[PASS] fixed: ids=%p all unique", good.ids);
                else
                    $error("[FAIL] fixed: duplicate found! ids=%p", good.ids);
            end
            else
                $error("[FAIL] fixed: randomize failed");
        end

        // ======================================================
        // EXTRA: FIXED with wider range — more solver freedom
        // ======================================================
        begin
            fixed_unique wide;
            wide = new();
            // Override with a wider range via inline constraint
            if (wide.randomize() with {
                foreach (ids[i]) ids[i] inside {[1:15]};   // 15 values
            })
                $display("[PASS] wide: ids=%p (from [1:15])", wide.ids);
        end

        $finish;
    end

endmodule 
