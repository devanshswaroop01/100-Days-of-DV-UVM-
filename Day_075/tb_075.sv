// ============================================================================
// Day 75 — Advanced Protocol Checkers: Valid/Ready, APB, and FIFO
// ============================================================================
// Core lesson: SVA protocol checkers are bound to the DUT non-invasively,
// and their failures are polled by a UVM reporter.
//
// Protocol checker vs scoreboard:
//   PROTOCOL CHECKER (this file): verifies the CONTROL PLANE —
//     - valid/ready handshake rules (stall stability, known values)
//     - APB phase transitions (setup → access → wait → complete)
//     - FIFO flag correctness (full/empty match occupancy model)
//     These are SVA assertions, bound to the DUT non-invasively.
//     They catch HANDSHAKE VIOLATIONS, not data corruption.
//
//   SCOREBOARD (NOT in this file): verifies the DATA PLANE —
//     - expected transaction == actual transaction
//     - payload bytes match
//     - ordering / duplicates / drops
//     These are UVM components with analysis imports.
//     They catch DATA CORRUPTION.
//
// A complete env has BOTH. This file is the protocol-checker half.
// Days 71-73 cover the scoreboard half.
//
// Fault injection (plusargs):
//   +FAULT=none          — clean regression, expects 0 failures
//   +FAULT=rv_stab       — mutate rv data during stall → p_valid_stable
//   +FAULT=apb_stab      — mutate APB addr during wait → p_wait_state_stability
//   +FAULT=fifo_full     — write when full → p_no_write_when_full
//   +FAULT=fifo_empty    — read when empty → p_no_read_when_empty
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

// ---------------------------------------------------------------------------
// Interfaces (with per-assertion failure counters)
// ---------------------------------------------------------------------------
interface valid_ready_if #(parameter int DATA_WIDTH = 32)(input logic clk);
    logic                  reset_n;
    logic                  valid;
    logic                  ready;
    logic [DATA_WIDTH-1:0] data;

    int unsigned fail_stability;
    int unsigned fail_unknown;
endinterface

interface apb_if(input logic PCLK);
    logic        PRESETn;
    logic        PSEL, PENABLE, PREADY;
    logic        PWRITE;
    logic [31:0] PADDR, PWDATA, PRDATA;
    logic        PSLVERR;

    int unsigned fail_enable_select;
    int unsigned fail_setup_access;
    int unsigned fail_wait_stability;
    int unsigned fail_unknown;
endinterface

interface fifo_if #(parameter int DATA_WIDTH = 32)(input logic clk);
    logic                  reset_n;
    logic                  wr_en, rd_en;
    logic                  full, empty;
    logic [DATA_WIDTH-1:0] wr_data, rd_data;

    int unsigned fail_write_full;
    int unsigned fail_read_empty;
    int unsigned fail_full_flag;
    int unsigned fail_empty_flag;
    int unsigned fail_unknown;
endinterface


// ===========================================================================
// VALID/READY CHECKER
// ===========================================================================
module valid_ready_checker #(parameter int DATA_WIDTH = 32)(valid_ready_if bus);
    wire transfer = bus.valid && bus.ready;

    property p_valid_stable;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        (bus.valid && !bus.ready) |=> (bus.valid && $stable(bus.data));
    endproperty
    a_valid_stable: assert property (p_valid_stable) else begin
        bus.fail_stability++;
        $error("[VALID_READY] VALID or DATA changed during stall");
    end

 property p_signals_known;
    @(posedge bus.clk) disable iff (!bus.reset_n)
    !$isunknown({bus.valid, bus.ready}) &&
    (!bus.valid || !$isunknown(bus.data));
endproperty
    a_signals_known: assert property (p_signals_known) else begin
        bus.fail_unknown++;
        $error("[VALID_READY] Unknown control or payload");
    end

    c_transfer: cover property (@(posedge bus.clk) disable iff (!bus.reset_n) transfer);
    c_backpressure: cover property (@(posedge bus.clk) disable iff (!bus.reset_n) bus.valid && !bus.ready);
    c_stall_then_accept: cover property (@(posedge bus.clk) disable iff (!bus.reset_n)
        (bus.valid && !bus.ready) ##1 (bus.valid && bus.ready));
endmodule


// ===========================================================================
// APB PROTOCOL CHECKER
// ===========================================================================
module apb_protocol_checker(apb_if bus);
    wire apb_setup    = bus.PSEL && !bus.PENABLE;
    wire apb_access   = bus.PSEL && bus.PENABLE;
    wire apb_complete = apb_access && bus.PREADY;

    property p_enable_requires_select;
        @(posedge bus.PCLK) disable iff (!bus.PRESETn)
        bus.PENABLE |-> bus.PSEL;
    endproperty
    a_enable_requires_select: assert property (p_enable_requires_select) else begin
        bus.fail_enable_select++;
        $error("[APB] PENABLE without PSEL");
    end

    property p_setup_to_access;
        @(posedge bus.PCLK) disable iff (!bus.PRESETn)
        apb_setup |=> (bus.PSEL && bus.PENABLE);
    endproperty
    a_setup_to_access: assert property (p_setup_to_access) else begin
        bus.fail_setup_access++;
        $error("[APB] Setup not followed by access");
    end

    property p_wait_state_stability;
        @(posedge bus.PCLK) disable iff (!bus.PRESETn)
        (bus.PSEL && bus.PENABLE && !bus.PREADY) |=>
        (bus.PSEL && bus.PENABLE && $stable({bus.PADDR, bus.PWRITE, bus.PWDATA}));
    endproperty
    a_wait_state_stability: assert property (p_wait_state_stability) else begin
        bus.fail_wait_stability++;
        $error("[APB] Control/address changed during wait state");
    end

    property p_apb_controls_known;
        @(posedge bus.PCLK) disable iff (!bus.PRESETn)
        !$isunknown({bus.PSEL, bus.PENABLE, bus.PREADY});
    endproperty
    a_apb_controls_known: assert property (p_apb_controls_known) else begin
        bus.fail_unknown++;
        $error("[APB] Unknown control signal");
    end

    property p_setup_payload_known;
        @(posedge bus.PCLK) disable iff (!bus.PRESETn)
        apb_setup |-> !$isunknown({bus.PADDR, bus.PWRITE});
    endproperty
    a_setup_payload_known: assert property (p_setup_payload_known) else begin
        bus.fail_unknown++;
        $error("[APB] Unknown address/control during setup");
    end

    c_apb_setup:           cover property (@(posedge bus.PCLK) disable iff (!bus.PRESETn) apb_setup);
    c_apb_completion:      cover property (@(posedge bus.PCLK) disable iff (!bus.PRESETn) apb_complete);
    c_apb_wait_state:      cover property (@(posedge bus.PCLK) disable iff (!bus.PRESETn)
        (bus.PSEL && bus.PENABLE && !bus.PREADY));
    c_wait_then_complete:  cover property (@(posedge bus.PCLK) disable iff (!bus.PRESETn)
        (bus.PSEL && bus.PENABLE && !bus.PREADY) ##1 (bus.PSEL && bus.PENABLE && bus.PREADY));
endmodule


// ===========================================================================
// FIFO PROTOCOL CHECKER (independent occupancy model)
// ===========================================================================
module fifo_protocol_checker #(parameter int DEPTH = 4, DATA_WIDTH = 32)(fifo_if bus);
    int unsigned model_count;

    wire write_fire = bus.wr_en && !bus.full;
    wire read_fire  = bus.rd_en && !bus.empty;

    always_ff @(posedge bus.clk or negedge bus.reset_n) begin
        if (!bus.reset_n) model_count <= 0;
        else case ({write_fire, read_fire})
            2'b10: if (model_count < DEPTH) model_count <= model_count + 1;
            2'b01: if (model_count > 0)     model_count <= model_count - 1;
            default: model_count <= model_count;
        endcase
    end

    property p_no_write_when_full;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        !(bus.wr_en && bus.full);
    endproperty
    a_no_write_when_full: assert property (p_no_write_when_full) else begin
        bus.fail_write_full++;
        $error("[FIFO] Write attempted while full");
    end

    property p_no_read_when_empty;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        !(bus.rd_en && bus.empty);
    endproperty
    a_no_read_when_empty: assert property (p_no_read_when_empty) else begin
        bus.fail_read_empty++;
        $error("[FIFO] Read attempted while empty");
    end

    property p_full_flag_consistency;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        bus.full == (model_count == DEPTH);
    endproperty
    a_full_flag_consistency: assert property (p_full_flag_consistency) else begin
        bus.fail_full_flag++;
        $error("[FIFO] FULL flag inconsistent with occupancy model");
    end

    property p_empty_flag_consistency;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        bus.empty == (model_count == 0);
    endproperty
    a_empty_flag_consistency: assert property (p_empty_flag_consistency) else begin
        bus.fail_empty_flag++;
        $error("[FIFO] EMPTY flag inconsistent with occupancy model");
    end

    property p_fifo_controls_known;
        @(posedge bus.clk) disable iff (!bus.reset_n)
        !$isunknown({bus.wr_en, bus.rd_en, bus.full, bus.empty});
    endproperty
    a_fifo_controls_known: assert property (p_fifo_controls_known) else begin
        bus.fail_unknown++;
        $error("[FIFO] Unknown FIFO control signal");
    end

    c_fifo_write:               cover property (@(posedge bus.clk) disable iff (!bus.reset_n) write_fire);
    c_fifo_read:                cover property (@(posedge bus.clk) disable iff (!bus.reset_n) read_fire);
    c_simultaneous_read_write:  cover property (@(posedge bus.clk) disable iff (!bus.reset_n) write_fire && read_fire);
    c_fifo_full:                cover property (@(posedge bus.clk) disable iff (!bus.reset_n) bus.full);
    c_fifo_empty:               cover property (@(posedge bus.clk) disable iff (!bus.reset_n) bus.empty);
    c_full_to_not_full:         cover property (@(posedge bus.clk) disable iff (!bus.reset_n) bus.full ##1 !bus.full);
endmodule


// ===========================================================================
// Training DUT (all 3 interfaces)
// ===========================================================================
module protocol_training_dut #(
    parameter int FIFO_DEPTH = 4,
    parameter int DATA_WIDTH = 32
)(
    valid_ready_if rv_bus,
    apb_if         apb_bus,
    fifo_if        fifo_bus
);
    // Valid/Ready: 1-cycle delayed ready
    always_ff @(posedge rv_bus.clk or negedge rv_bus.reset_n) begin
        if (!rv_bus.reset_n) rv_bus.ready <= 1'b0;
        else                rv_bus.ready <= rv_bus.valid;
    end

    // APB: 1-cycle wait state so p_wait_state_stability can fire
    logic apb_access_d1;
    always_ff @(posedge apb_bus.PCLK or negedge apb_bus.PRESETn) begin
        if (!apb_bus.PRESETn) begin
            apb_bus.PREADY  <= 1'b0;
            apb_bus.PRDATA  <= '0;
            apb_bus.PSLVERR <= 1'b0;
            apb_access_d1   <= 1'b0;
        end else begin
            apb_access_d1 <= apb_bus.PSEL && apb_bus.PENABLE;
            if (apb_bus.PSEL && apb_bus.PENABLE) begin
                apb_bus.PREADY  <= apb_access_d1;
                apb_bus.PRDATA  <= apb_bus.PWDATA ^ 32'hFFFF_0000;
                apb_bus.PSLVERR <= 1'b0;
            end else begin
                apb_bus.PREADY <= 1'b0;
            end
        end
    end

    // FIFO: simultaneous R/W returns HEAD, not write data
    int unsigned           fifo_count;
    logic [DATA_WIDTH-1:0] mem [0:FIFO_DEPTH-1];

    assign fifo_bus.full  = (fifo_count == FIFO_DEPTH);
    assign fifo_bus.empty = (fifo_count == 0);

    always_ff @(posedge fifo_bus.clk or negedge fifo_bus.reset_n) begin
        if (!fifo_bus.reset_n) begin
            fifo_count       <= 0;
            fifo_bus.rd_data <= '0;
        end else case ({fifo_bus.wr_en && !fifo_bus.full, fifo_bus.rd_en && !fifo_bus.empty})
            2'b10: begin
                mem[fifo_count % FIFO_DEPTH] <= fifo_bus.wr_data;
                fifo_count                   <= fifo_count + 1;
            end
            2'b01: begin
                fifo_bus.rd_data <= mem[fifo_count - 1];
                fifo_count       <= fifo_count - 1;
            end
            2'b11: begin
                fifo_bus.rd_data    <= mem[fifo_count - 1];
                mem[fifo_count - 1] <= fifo_bus.wr_data;
            end
            default: fifo_count <= fifo_count;
        endcase
    end
endmodule


// ===========================================================================
// UVM PACKAGE
// ===========================================================================
package protocol_uvm_pkg;
    import uvm_pkg::*;

    class protocol_reporter extends uvm_component;
        `uvm_component_utils(protocol_reporter)

        virtual valid_ready_if rv_vif;
        virtual apb_if         apb_vif;
        virtual fifo_if        fifo_vif;

        int unsigned prev_rv_stability, prev_rv_unknown;
        int unsigned prev_apb_enable_select, prev_apb_setup_access;
        int unsigned prev_apb_wait_stability, prev_apb_unknown;
        int unsigned prev_fifo_write_full, prev_fifo_read_empty;
        int unsigned prev_fifo_full_flag, prev_fifo_empty_flag, prev_fifo_unknown;
        int unsigned total_failures;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual valid_ready_if)::get(this, "", "rv_vif", rv_vif))
                `uvm_fatal("REPORTER", "valid_ready vif missing")
            if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", apb_vif))
                `uvm_fatal("REPORTER", "apb vif missing")
            if (!uvm_config_db#(virtual fifo_if)::get(this, "", "fifo_vif", fifo_vif))
                `uvm_fatal("REPORTER", "fifo vif missing")
            total_failures = 0;
        endfunction

        function automatic void report_counter(string name, int unsigned cur, ref int unsigned prev);
            int unsigned delta = cur - prev;
            if (delta != 0) begin
                total_failures += delta;
                `uvm_error("PROTOCOL_FAILURE", $sformatf("%s: %0d new violation(s)", name, delta))
            end
            prev = cur;
        endfunction

        task run_phase(uvm_phase phase);
            forever begin
                @(negedge rv_vif.clk);
                report_counter("VALID_READY_STABILITY", rv_vif.fail_stability, prev_rv_stability);
                report_counter("VALID_READY_UNKNOWN",   rv_vif.fail_unknown,   prev_rv_unknown);
                report_counter("APB_ENABLE_SELECT",     apb_vif.fail_enable_select,  prev_apb_enable_select);
                report_counter("APB_SETUP_ACCESS",      apb_vif.fail_setup_access,   prev_apb_setup_access);
                report_counter("APB_WAIT_STABILITY",    apb_vif.fail_wait_stability, prev_apb_wait_stability);
                report_counter("APB_UNKNOWN",           apb_vif.fail_unknown,        prev_apb_unknown);
                report_counter("FIFO_WRITE_WHEN_FULL",  fifo_vif.fail_write_full,  prev_fifo_write_full);
                report_counter("FIFO_READ_WHEN_EMPTY",  fifo_vif.fail_read_empty,  prev_fifo_read_empty);
                report_counter("FIFO_FULL_FLAG",        fifo_vif.fail_full_flag,   prev_fifo_full_flag);
                report_counter("FIFO_EMPTY_FLAG",       fifo_vif.fail_empty_flag,  prev_fifo_empty_flag);
                report_counter("FIFO_UNKNOWN",          fifo_vif.fail_unknown,     prev_fifo_unknown);
            end
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("REPORT", "========== PROTOCOL CHECKER REPORT ==========", UVM_NONE)
            `uvm_info("REPORT", $sformatf("RV stability: %0d", rv_vif.fail_stability), UVM_NONE)
            `uvm_info("REPORT", $sformatf("APB wait: %0d", apb_vif.fail_wait_stability), UVM_NONE)
            `uvm_info("REPORT", $sformatf("FIFO write-full: %0d", fifo_vif.fail_write_full), UVM_NONE)
            `uvm_info("REPORT", $sformatf("FIFO read-empty: %0d", fifo_vif.fail_read_empty), UVM_NONE)
            `uvm_info("REPORT", $sformatf("Total: %0d", total_failures), UVM_NONE)
            `uvm_info("REPORT", "=============================================", UVM_NONE)
        endfunction
    endclass

    class protocol_checker_test extends uvm_test;
        `uvm_component_utils(protocol_checker_test)
        protocol_reporter reporter;

        function new(string name = "protocol_checker_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            reporter = protocol_reporter::type_id::create("reporter", this);
        endfunction

        task run_phase(uvm_phase phase);
            string fault_mode = "none";
            phase.raise_objection(this);
            void'($value$plusargs("FAULT=%s", fault_mode));

            #500ns;
            @(negedge reporter.rv_vif.clk);

            if (fault_mode == "none") begin
                if (reporter.total_failures != 0)
                    `uvm_error("TEST", "Clean run failed: protocol checkers fired")
                else
                    `uvm_info("TEST", "Clean regression passed", UVM_LOW)
            end else begin
                if (reporter.total_failures == 0)
                    `uvm_error("TEST", $sformatf("Fault mode '%s' didn't fire", fault_mode))
                else
                    `uvm_info("TEST",
                        $sformatf("Fault mode '%s' caught with %0d errors",
                                  fault_mode, reporter.total_failures), UVM_LOW)
            end
            phase.drop_objection(this);
        endtask
    endclass
endpackage


// ===========================================================================
// TOP with fault injection
// ===========================================================================
module tb_top;
    import uvm_pkg::*;
    import protocol_uvm_pkg::*;

    localparam int FIFO_DEPTH = 4;
    localparam int DATA_WIDTH = 32;

    logic clk = 0;
    always #5 clk = ~clk;

    valid_ready_if #(.DATA_WIDTH(DATA_WIDTH)) rv_if(clk);
    apb_if                                    apb_bus(clk);
    fifo_if #(.DATA_WIDTH(DATA_WIDTH))        fifo_bus(clk);

    protocol_training_dut #(.FIFO_DEPTH(FIFO_DEPTH), .DATA_WIDTH(DATA_WIDTH))
        dut(.rv_bus(rv_if), .apb_bus(apb_bus), .fifo_bus(fifo_bus));

    string fault_mode = "none";

    initial begin
        void'($value$plusargs("FAULT=%s", fault_mode));

        rv_if.reset_n    = 0;
        apb_bus.PRESETn  = 0;
        fifo_bus.reset_n = 0;
        rv_if.valid          = 0;
        rv_if.data           = 0;
        rv_if.fail_stability = 0;
        rv_if.fail_unknown   = 0;
        apb_bus.PSEL                = 0;
        apb_bus.PENABLE             = 0;
        apb_bus.PWRITE              = 0;
        apb_bus.PADDR               = 0;
        apb_bus.PWDATA              = 0;
        apb_bus.fail_enable_select  = 0;
        apb_bus.fail_setup_access   = 0;
        apb_bus.fail_wait_stability = 0;
        apb_bus.fail_unknown        = 0;
        fifo_bus.wr_en           = 0;
        fifo_bus.rd_en           = 0;
        fifo_bus.wr_data         = 0;
        fifo_bus.fail_write_full = 0;
        fifo_bus.fail_read_empty = 0;
        fifo_bus.fail_full_flag  = 0;
        fifo_bus.fail_empty_flag = 0;
        fifo_bus.fail_unknown    = 0;

        repeat (4) @(negedge clk);
        rv_if.reset_n    = 1;
        apb_bus.PRESETn  = 1;
        fifo_bus.reset_n = 1;
    end

    // Valid/ready stimulus

initial begin
    wait (rv_if.reset_n === 1);

    // First transaction
    @(negedge clk);
    rv_if.valid = 1;
    rv_if.data  = 32'h1234_5678;

    repeat (2) @(negedge clk);

    if (fault_mode == "rv_stab")
        rv_if.data = 32'hDEAD_BEEF;

    // Keep VALID asserted until the handshake can complete
    @(negedge clk);
    rv_if.valid = 0;

    // Second transaction
    @(negedge clk);
    rv_if.valid = 1;
    rv_if.data  = 32'h8765_4321;

    // Allow delayed READY to become asserted and handshake to occur
    repeat (2) @(negedge clk);

    rv_if.valid = 0;
end

   // APB stimulus
initial begin
    wait (apb_bus.PRESETn === 1);

    // ------------------------------------------------
    // SETUP phase
    // ------------------------------------------------
    @(negedge clk);
    apb_bus.PSEL   = 1;
    apb_bus.PENABLE = 0;
    apb_bus.PWRITE = 1;
    apb_bus.PADDR  = 32'h08;
    apb_bus.PWDATA = 32'hABCD_1234;

    // ------------------------------------------------
    // ACCESS phase
    // ------------------------------------------------
    @(negedge clk);
    apb_bus.PENABLE = 1;

    // First ACCESS / wait-state cycle
    @(negedge clk);

    if (fault_mode == "apb_stab")
        apb_bus.PADDR = 32'h0C;

    // Keep ACCESS asserted through completion sampling
    @(negedge clk);

    // Do not deassert ACCESS yet
    @(negedge clk);

    // Return to IDLE after completion
    apb_bus.PSEL    = 0;
    apb_bus.PENABLE = 0;
end 
  

    // FIFO stimulus
initial begin
    wait (fifo_bus.reset_n === 1);

    // Fill FIFO
    for (int i = 0; i < FIFO_DEPTH; i++) begin
        @(negedge clk);
        fifo_bus.wr_en   = 1;
        fifo_bus.wr_data = 32'h1000 + i;
    end

    // Optional write-when-full fault injection
    if (fault_mode == "fifo_full") begin
        @(negedge clk);
        fifo_bus.wr_en   = 1;
        fifo_bus.wr_data = 32'h1FFF;
    end

    @(negedge clk);
    fifo_bus.wr_en = 0;

    // Read two entries
    repeat (2) begin
        @(negedge clk);
        fifo_bus.rd_en = 1;
    end

    @(negedge clk);
    fifo_bus.rd_en = 0;

    // Simultaneous read/write operation
    @(negedge clk);
    fifo_bus.wr_en   = 1;
    fifo_bus.rd_en   = 1;
    fifo_bus.wr_data = 32'hCAFE_1234;

    @(negedge clk);
    fifo_bus.wr_en = 0;
    fifo_bus.rd_en = 0;

    // Read the two remaining entries
    repeat (2) begin
        @(negedge clk);
        fifo_bus.rd_en = 1;
    end

    @(negedge clk);
    fifo_bus.rd_en = 0;

    // Optional read-when-empty fault injection
    if (fault_mode == "fifo_empty") begin
        @(negedge clk);
        fifo_bus.rd_en = 1;

        @(negedge clk);
        fifo_bus.rd_en = 0;
    end
end

    initial begin
        uvm_config_db#(virtual valid_ready_if)::set(null, "uvm_test_top.reporter", "rv_vif",   rv_if);
        uvm_config_db#(virtual apb_if)::set(null,         "uvm_test_top.reporter", "apb_vif",  apb_bus);
        uvm_config_db#(virtual fifo_if)::set(null,        "uvm_test_top.reporter", "fifo_vif", fifo_bus);
        run_test("protocol_checker_test");
    end

    initial begin
        #1000ns;
        $fatal(1, "Global watchdog expired");
    end
endmodule

bind protocol_training_dut valid_ready_checker #(.DATA_WIDTH(32)) u_rv_chk (.bus(rv_bus));
bind protocol_training_dut apb_protocol_checker u_apb_chk (.bus(apb_bus));
bind protocol_training_dut fifo_protocol_checker #(.DEPTH(4), .DATA_WIDTH(32)) u_fifo_chk (.bus(fifo_bus));
