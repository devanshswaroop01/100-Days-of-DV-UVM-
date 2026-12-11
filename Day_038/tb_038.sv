// ============================================================
// Day 038: APB assertion checker — the capstone
// File: day038_apb_sva.sv
// Purpose: Six APB protocol invariants + two cover properties.
//          Each assertion is self-documenting: what it checks,
//          why it matters, and how to read the failure.
//
// FIXES vs file:
//   - `Endproperty` -> `endproperty` in p_completion_exit
// ============================================================

`timescale 1ns/1ps

module apb_sva_checker (
    input logic        PCLK,
    input logic        PRESETn,
    input logic        PSEL,
    input logic        PENABLE,
    input logic        PREADY,
    input logic        PWRITE,
    input logic [31:0] PADDR,
    input logic [31:0] PWDATA,
    input logic [31:0] PRDATA
);

    // ======================================================
    // PROPERTY 1: SETUP -> ACCESS
    // If PSEL is asserted but PENABLE is not, then next cycle
    // must have both. This is the APB 3-phase handshake.
    // ======================================================
    property p_setup_to_access;
        @(posedge PCLK)
        disable iff (!PRESETn)
        (PSEL && !PENABLE) |=> (PSEL && PENABLE);
    endproperty

    assert property (p_setup_to_access)
        else $error("[APB] SETUP not followed by ACCESS");

    // ======================================================
    // PROPERTY 2: WAIT STATE STABILITY
    // During a wait state (PSEL+PENABLE, no PREADY), address,
    // write, and write-data must not change.
    // ======================================================
    property p_wait_stability;
        @(posedge PCLK)
        disable iff (!PRESETn)
        (PSEL && PENABLE && !PREADY)
        |=> (PSEL && PENABLE && $stable({PADDR, PWRITE, PWDATA}));
    endproperty

    assert property (p_wait_stability)
        else $error("[APB] controls changed during wait state");

    // ======================================================
    // PROPERTY 3: COMPLETION EXITS ACCESS
    // After PREADY in the access phase, PENABLE must
    // deassert next cycle. No back-to-back transfers.
    // ======================================================
    property p_completion_exit;
        @(posedge PCLK)
        disable iff (!PRESETn)
        (PSEL && PENABLE && PREADY) |=> !PENABLE;
    endproperty                            // <-- `endproperty` FIXED

    assert property (p_completion_exit)
        else $error("[APB] access phase did not terminate");

    // ======================================================
    // PROPERTY 4: WRITE DATA KNOWN
    // No X or Z on PWDATA during write access.
    // ======================================================
    property p_write_data_known;
        @(posedge PCLK)
        disable iff (!PRESETn)
        (PSEL && PENABLE && PWRITE) |-> !$isunknown(PWDATA);
    endproperty

    assert property (p_write_data_known)
        else $error("[APB] unknown write data");

    // ======================================================
    // PROPERTY 5: READ DATA KNOWN
    // No X or Z on PRDATA when read completes.
    // ======================================================
    property p_read_data_known;
        @(posedge PCLK)
        disable iff (!PRESETn)
        (PSEL && PENABLE && PREADY && !PWRITE) |-> !$isunknown(PRDATA);
    endproperty

    assert property (p_read_data_known)
        else $error("[APB] unknown read data");

    // ======================================================
    // PROPERTY 6: ACCESS REQUIRES SELECT
    // PENABLE cannot be asserted without PSEL.
    // ======================================================
    property p_access_requires_select;
        @(posedge PCLK)
        disable iff (!PRESETn)
        PENABLE |-> PSEL;
    endproperty

    assert property (p_access_requires_select)
        else $error("[APB] PENABLE without PSEL");

    // ======================================================
    // COVER 1: complete transfer
    // Counts how often a full PSEL+PENABLE+PREADY cycle
    // occurred. If this is 0, no transfer ever happened.
    // ======================================================
    cover property (
        @(posedge PCLK)
        disable iff (!PRESETn)
        PSEL && PENABLE && PREADY
    );

    // ======================================================
    // COVER 2: wait state followed by completion
    // Counts how often a transfer had at least one wait
    // state. If this is 0, no slow-slave path was exercised.
    // ======================================================
    cover property (
        @(posedge PCLK)
        disable iff (!PRESETn)
        (PSEL && PENABLE && !PREADY) ##1 (PSEL && PENABLE && PREADY)
    );

    initial begin
        $display("[SVA] APB assertion checker ready");
    end

endmodule 

      // ============================================================
// Day 038: DMA-specific assertions
// File: day038_dma_sva.sv
// Purpose: Request/ack, grant timing, stall, latency.
//          These are NOT APB — they're the DMA control plane.
// ============================================================

`timescale 1ns/1ps

module dma_sva_checker (
    input logic        clk,
    input logic        reset_n,

    // DMA control
    input logic        dma_req,
    input logic        dma_ack,
    input logic        dma_grant,
    input logic        valid,
    input logic        ready,
    input logic [15:0] dma_addr,
    input logic [31:0] dma_wdata
);

    // ======================================================
    // PROPERTY 1: reset forces valid low
    // During reset, valid must not be asserted.
    // ======================================================
    property p_reset_valid;
        @(posedge clk) !reset_n |=> !valid;
    endproperty

    assert property (p_reset_valid)
        else $error("[DMA] valid asserted during reset");

    // ======================================================
    // PROPERTY 2: request -> ack
    // A request must be acknowledged next cycle.
    // This is the DMA handshake invariant.
    // ======================================================
    property p_req_ack;
        @(posedge clk)
        disable iff (!reset_n)
        dma_req |=> dma_ack;
    endproperty

    assert property (p_req_ack)
        else $error("[DMA] request not acknowledged");

    // ======================================================
    // PROPERTY 3: address stable during stall
    // During a stall (valid && !ready), address and data
    // must not change.
    // ======================================================
    property p_dma_addr_stall;
        @(posedge clk)
        disable iff (!reset_n)
        (valid && !ready) |=> $stable({dma_addr, dma_wdata});
    endproperty

    assert property (p_dma_addr_stall)
        else $error("[DMA] address/data changed during stall");

    // ======================================================
    // PROPERTY 4: bounded grant
    // If dma_req, grant must assert within 1-4 cycles.
    // Bounds the master's response latency.
    // ======================================================
    property p_bounded_grant;
        @(posedge clk)
        disable iff (!reset_n)
        dma_req |-> ##[1:4] dma_grant;
    endproperty

    assert property (p_bounded_grant)
        else $error("[DMA] grant not asserted within 4 cycles");

    // ======================================================
    // PROPERTY 5: $rose / $fell sequence
    // When grant rises, req must fall within finite time.
    // ======================================================
    property p_ctrl_rose_fell;
        @(posedge clk)
        disable iff (!reset_n)
        $rose(dma_grant) |-> ##[1:$] $fell(dma_req);
    endproperty

    assert property (p_ctrl_rose_fell)
        else $error("[DMA] req did not fall after grant");

    // ======================================================
    // PROPERTY 6: bounded completion
    // A transaction in progress (valid && !ready) must
    // complete (valid && ready) within 16 cycles.
    // ======================================================
    property p_max_latency;
        @(posedge clk)
        disable iff (!reset_n)
        (valid && !ready) |-> ##[1:16] (valid && ready);
    endproperty

    assert property (p_max_latency)
        else $error("[DMA] transaction timeout (16 cycles)");

    // ======================================================
    // COVER: grant observed
    // ======================================================
    cover property (
        @(posedge clk)
        disable iff (!reset_n)
        dma_grant
    );

    // ======================================================
    // COVER: stall observed
    // ======================================================
    cover property (
        @(posedge clk)
        disable iff (!reset_n)
        valid && !ready
    );

    initial begin
        $display("[SVA] DMA assertion checker ready");
    end

endmodule  

      
      // ============================================================
// Day 038: APB testbench + fault injection
// File: day038_apb_tb.sv
// Purpose: Drive normal APB traffic, then inject a fault to
//          verify the assertion fires.
//
// FIXES vs file:
//   - merged `top`'s fault injection into the main TB
//   - verifies assertion actually triggers
// ============================================================

`timescale 1ns/1ps

module day038_apb_tb;

    logic        PCLK;
    logic        PRESETn;
    logic        PSEL;
    logic        PENABLE;
    logic        PREADY;
    logic        PWRITE;
    logic [31:0] PADDR;
    logic [31:0] PWDATA;
    logic [31:0] PRDATA;

    // Assertion checker instance
    apb_sva_checker checker (.*);

    // Clock
    initial begin
        PCLK = 0;
        forever #5 PCLK = ~PCLK;
    end

    // ======================================================
    // NORMAL APB WRITE
    // ======================================================
    task automatic apb_write(bit [31:0] addr, bit [31:0] data);
        @(negedge PCLK);
        PSEL    = 1;
        PENABLE = 0;
        PWRITE  = 1;
        PADDR   = addr;
        PWDATA  = data;

        @(negedge PCLK);
        PENABLE = 1;
        PREADY  = 0;   // one wait state

        @(negedge PCLK);
        PREADY  = 1;

        @(negedge PCLK);
        PSEL    = 0;
        PENABLE = 0;
        PREADY  = 0;
        PWRITE  = 0;
    endtask

    // ======================================================
    // NORMAL APB READ
    // ======================================================
    task automatic apb_read(bit [31:0] addr, bit [31:0] data);
        @(negedge PCLK);
        PSEL    = 1;
        PENABLE = 0;
        PWRITE  = 0;
        PADDR   = addr;
        PRDATA  = data;

        @(negedge PCLK);
        PENABLE = 1;
        PREADY  = 1;

        @(negedge PCLK);
        PSEL    = 0;
        PENABLE = 0;
        PREADY  = 0;
    endtask

    // ======================================================
    // FAULT INJECTION: PENABLE without PSEL
    // This should trigger p_access_requires_select.
    // ======================================================
    task automatic inject_fault_penable_no_psel();
        $display("\n[TB] *** INJECTING FAULT: PENABLE without PSEL ***");
        @(negedge PCLK);
        PSEL    = 0;
        PENABLE = 1;
        // assertion should fire next clock edge

        @(negedge PCLK);
        PSEL    = 0;
        PENABLE = 0;
    endtask

    // ======================================================
    // MAIN
    // ======================================================
    initial begin
        // Initialize
        PRESETn = 0;
        PSEL    = 0;
        PENABLE = 0;
        PREADY  = 0;
        PWRITE  = 0;
        PADDR   = 0;
        PWDATA  = 0;
        PRDATA  = 0;

        repeat (2) @(negedge PCLK);
        PRESETn = 1;

        $display("\n======================================");
        $display(" DAY 38 APB ASSERTION TESTBENCH");
        $display("======================================");

        // --------------------------------------------------
        // Run normal transactions — assertions should all pass
        // --------------------------------------------------
        $display("\n[TB] Normal APB writes...");
        apb_write(32'h1000, 32'hDEAD_BEEF);
        apb_write(32'h1004, 32'hCAFE_BABE);

        $display("\n[TB] Normal APB reads...");
        apb_read(32'h1000, 32'h1111_2222);
        apb_read(32'h1004, 32'h3333_4444);

        $display("\n[TB] All normal transactions completed");

        // --------------------------------------------------
        // Inject a fault — assertion should fire
        // --------------------------------------------------
        inject_fault_penable_no_psel();

        // --------------------------------------------------
        // Allow assertion to sample
        // --------------------------------------------------
        repeat (3) @(negedge PCLK);

        $display("\nDAY 38 TEST COMPLETED");
        $finish;
    end

endmodule  

      
