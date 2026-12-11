// ============================================================
// Day 039: Synchronous FIFO with embedded SVA
// File: sync_fifo_sva.sv
// Purpose: A counter-based FIFO with 7 invariants asserted
//          inside the RTL. Each assertion checks a fundamental
//          FIFO property.
//
// FIXES vs file:
//   - none in the RTL module (was correct)
// ============================================================

`timescale 1ns/1ps

module sync_fifo_sva #(
    parameter int WIDTH = 8,
    parameter int DEPTH = 4,
    parameter int PTR_W = $clog2(DEPTH),
    parameter int CNT_W = $clog2(DEPTH + 1)
)(
    input  logic             clk,
    input  logic             reset_n,
    input  logic             wr_en,
    input  logic             rd_en,
    input  logic [WIDTH-1:0] data_in,
    output logic [WIDTH-1:0] data_out,
    output logic             full,
    output logic             empty,
    output logic [CNT_W-1:0] count
);

    // ======================================================
    // INTERNAL STORAGE
    // ======================================================
    logic [WIDTH-1:0] memory [0:DEPTH-1];
    logic [PTR_W-1:0] wr_ptr;
    logic [PTR_W-1:0] rd_ptr;

    // Accepted-operation flags
    logic wr_fire;
    logic rd_fire;

    assign full    = (count == DEPTH);
    assign empty   = (count == 0);
    assign wr_fire = wr_en && !full;
    assign rd_fire = rd_en && !empty;

    // ======================================================
    // POINTER UPDATE
    // ======================================================
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
        end
        else begin
            if (wr_fire) begin
                if (wr_ptr == DEPTH-1) wr_ptr <= '0;
                else                   wr_ptr <= wr_ptr + 1'b1;
            end
            if (rd_fire) begin
                if (rd_ptr == DEPTH-1) rd_ptr <= '0;
                else                   rd_ptr <= rd_ptr + 1'b1;
            end
        end
    end

    // ======================================================
    // MEMORY WRITE
    // ======================================================
    always_ff @(posedge clk) begin
        if (reset_n && wr_fire)
            memory[wr_ptr] <= data_in;
    end

    // ======================================================
    // READ DATA
    // ======================================================
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)       data_out <= '0;
        else if (rd_fire)   data_out <= memory[rd_ptr];
    end

    // ======================================================
    // OCCUPANCY COUNTER
    // ======================================================
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            count <= '0;
        else begin
            case ({wr_fire, rd_fire})
                2'b10:   count <= count + 1'b1;
                2'b01:   count <= count - 1'b1;
                default: count <= count;    // no-op or simultaneous R+W
            endcase
        end
    end

    // ======================================================
    // ASSERTION 1: EMPTY FLAG
    // empty must always equal (count == 0)
    // ======================================================
    property p_empty_correct;
        @(posedge clk)
        disable iff (!reset_n)
        empty == (count == 0);
    endproperty

    assert property (p_empty_correct)
        else $error("[FIFO] EMPTY flag incorrect (count=%0d)", count);

    // ======================================================
    // ASSERTION 2: FULL FLAG
    // full must always equal (count == DEPTH)
    // ======================================================
    property p_full_correct;
        @(posedge clk)
        disable iff (!reset_n)
        full == (count == DEPTH);
    endproperty

    assert property (p_full_correct)
        else $error("[FIFO] FULL flag incorrect (count=%0d)", count);

    // ======================================================
    // ASSERTION 3: COUNT RANGE
    // count must never exceed DEPTH
    // ======================================================
    property p_count_range;
        @(posedge clk)
        disable iff (!reset_n)
        count <= DEPTH;
    endproperty

    assert property (p_count_range)
        else $error("[FIFO] count overflow (count=%0d)", count);

    // ======================================================
    // ASSERTION 4: REJECT WRITE WHEN FULL
    // A write attempted when full must not advance wr_ptr
    // ======================================================
    property p_reject_write_when_full;
        @(posedge clk)
        disable iff (!reset_n)
        (wr_en && full) |=> $stable(wr_ptr);
    endproperty

    assert property (p_reject_write_when_full)
        else $error("[FIFO] wr_ptr advanced while full");

    // ======================================================
    // ASSERTION 5: REJECT READ WHEN EMPTY
    // A read attempted when empty must not advance rd_ptr
    // ======================================================
    property p_reject_read_when_empty;
        @(posedge clk)
        disable iff (!reset_n)
        (rd_en && empty) |=> $stable(rd_ptr);
    endproperty

    assert property (p_reject_read_when_empty)
        else $error("[FIFO] rd_ptr advanced while empty");

    // ======================================================
    // ASSERTION 6: SIMULTANEOUS OP PRESERVES COUNT
    // write + read in same cycle -> count stays the same
    // ======================================================
    property p_simultaneous_count;
        @(posedge clk)
        disable iff (!reset_n)
        (wr_fire && rd_fire) |=> $stable(count);
    endproperty

    assert property (p_simultaneous_count)
        else $error("[FIFO] count changed on simultaneous R+W");

    // ======================================================
    // ASSERTION 7: IDLE PRESERVES COUNT
    // no operation -> count stays the same
    // ======================================================
    property p_idle_count;
        @(posedge clk)
        disable iff (!reset_n)
        (!wr_fire && !rd_fire) |=> $stable(count);
    endproperty

    assert property (p_idle_count)
        else $error("[FIFO] count changed without operation");

    // ======================================================
    // COVERAGE: interesting FIFO states
    // ======================================================
    cover property (@(posedge clk) disable iff (!reset_n) full);
    cover property (@(posedge clk) disable iff (!reset_n) empty);
    cover property (@(posedge clk) disable iff (!reset_n) wr_fire && rd_fire);

endmodule 
      
      
      // ============================================================
// Day 039: FIFO assertion testbench
// File: day39_fifo_sva_tb.sv
// Purpose: Drive the FIFO through every interesting state:
//          fill to full, attempt write, read, simultaneous,
//          drain to empty, attempt read. Every cover fires;
//          every assertion remains live.
//
// FIXES vs file:
//   - `logic [7:0] data_in` -> added `;`
//   - `repeat(4) begi` -> `begin`
//   - `.empty(empty)` -> added `,` before `.count(count)`
// ============================================================

`timescale 1ns/1ps

module day39_fifo_sva_tb;

    logic       clk;
    logic       reset_n;
    logic       wr_en;
    logic       rd_en;
    logic [7:0] data_in;             // <-- `;` FIXED
    logic [7:0] data_out;
    logic       full;
    logic       empty;
    logic [2:0] count;

    // Clock
    initial begin
        clk = 0;
        forever #5 clk = ~clk;
    end

    // ======================================================
    // DUT
    // ======================================================
    sync_fifo_sva #(
        .WIDTH(8),
        .DEPTH(4)
    ) dut (
        .clk(clk),
        .reset_n(reset_n),
        .wr_en(wr_en),
        .rd_en(rd_en),
        .data_in(data_in),
        .data_out(data_out),
        .full(full),
        .empty(empty),
        .count(count)                // <-- `,` FIXED
    );

    // ======================================================
    // STIMULUS
    // ======================================================
    initial begin
        $display("\n======================================");
        $display(" DAY 39 FIFO ASSERTION TESTBENCH");
        $display("======================================");

        // Initialize
        reset_n = 0;
        wr_en   = 0;
        rd_en   = 0;
        data_in = 0;

        // Reset for 2 cycles
        repeat (2) @(negedge clk);
        reset_n = 1;

        // --------------------------------------------------
        // Fill FIFO to full
        // --------------------------------------------------
        repeat (4) begin              // <-- `begin` FIXED
            @(negedge clk);
            wr_en   = 1;
            rd_en   = 0;
            data_in = data_in + 8'h11;
            $display("[TB] WRITE 0x%02h", data_in);
        end

        @(negedge clk);
        wr_en = 0;
        $display("[TB] After fill: full=%0b count=%0d", full, count);

        // --------------------------------------------------
        // Attempt write while full — should be rejected
        // --------------------------------------------------
        @(negedge clk);
        wr_en   = 1;
        data_in = 8'hAA;
        $display("[TB] Attempt WRITE while full (should be rejected)");
        @(negedge clk);
        wr_en = 0;

        // --------------------------------------------------
        // Read two elements
        // --------------------------------------------------
        @(negedge clk);
        rd_en = 1;
        $display("[TB] Read x2");
        repeat (2) @(negedge clk);
        rd_en = 0;

        // --------------------------------------------------
        // Simultaneous read + write
        // --------------------------------------------------
        @(negedge clk);
        wr_en   = 1;
        rd_en   = 1;
        data_in = 8'h55;
        $display("[TB] Simultaneous R+W (count should not change)");
        @(negedge clk);
        wr_en = 0;
        rd_en = 0;

        // --------------------------------------------------
        // Drain to empty
        // --------------------------------------------------
        @(negedge clk);
        rd_en = 1;
        repeat (4) @(negedge clk);
        rd_en = 0;

        $display("[TB] After drain: full=%0b count=%0d", full, count);

        // --------------------------------------------------
        // Attempt read while empty — should be rejected
        // --------------------------------------------------
        @(negedge clk);
        rd_en = 1;
        $display("[TB] Attempt READ while empty (should be rejected)");
        @(negedge clk);
        rd_en = 0;

        // --------------------------------------------------
        // Let assertions settle
        // --------------------------------------------------
        repeat (2) @(negedge clk);

        $display("\nFINAL: count=%0d full=%0b empty=%0b",
                 count, full, empty);
        $display("\nDAY 39 TEST COMPLETED");
        $finish;
    end

endmodule  
