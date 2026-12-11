// ============================================================
// Day 029 — File 1 of 6: dma_types_pkg.sv
// Purpose: The root package. Defines every type, parameter,
//          and enum used by the rest of the project.
//
// Compile FIRST — everything else imports from here.
// ============================================================

package dma_types_pkg;

    // ------------------------------------------------------
    // PARAMETERS — global widths
    // ------------------------------------------------------
    parameter int DATA_WIDTH   = 32;
    parameter int ADDR_WIDTH   = 32;
    parameter int NUM_CHANNELS = 4;

    // ------------------------------------------------------
    // TYPEDEFS — named widths
    // ------------------------------------------------------
    typedef bit [DATA_WIDTH-1:0] dma_data_t;
    typedef bit [ADDR_WIDTH-1:0] dma_addr_t;
    typedef bit [1:0]            dma_channel_t;

    // ------------------------------------------------------
    // ENUM: operation type
    // ------------------------------------------------------
    typedef enum logic [1:0] {
        DMA_READ  = 2'b00,
        DMA_WRITE = 2'b01,
        DMA_BURST = 2'b10
    } dma_operation_t;

    // ------------------------------------------------------
    // ENUM: status
    // ------------------------------------------------------
    typedef enum logic [1:0] {
        DMA_IDLE, DMA_ACTIVE,
        DMA_COMPLETE, DMA_ERROR
    } dma_status_t;

    // ------------------------------------------------------
    // PACKED STRUCT: the on-the-wire packet
    // ------------------------------------------------------
    typedef struct packed {
        dma_operation_t operation;
        dma_channel_t   channel;
        dma_addr_t      address;
        dma_data_t      data;
    } dma_packet_t;

endpackage : dma_types_pkg

// ============================================================
// Day 029 — File 2 of 6: dma_transaction_pkg.sv
// Purpose: The transaction class. Depends on dma_types_pkg.
//          Adds rand fields + constraints (from Assignment 2)
//          for UVM-style randomization.
//
// Compile SECOND.
// ============================================================

package dma_transaction_pkg;

    // ------------------------------------------------------
    // Import types from the root package
    // ------------------------------------------------------
    import dma_types_pkg::*;

    class dma_transaction;

        // --------------------------------------------------
        // FIELDS — rand for future randomization
        // --------------------------------------------------
        rand int unsigned  id;
        rand dma_channel_t channel;
        rand dma_addr_t    address;
        rand dma_data_t    data;
        rand dma_operation_t operation;

        // --------------------------------------------------
        // CONSTRAINTS — enforce valid transactions
        // (from Assignment 2's transaction_pkg)
        // --------------------------------------------------
        constraint c_system_limits {
            channel   <  NUM_CHANNELS;
            address[1:0] == 2'b00;        // 4-byte aligned
            operation inside {DMA_READ, DMA_WRITE, DMA_BURST};
        }

        // --------------------------------------------------
        // CONSTRUCTOR
        // --------------------------------------------------
        function new(
            int unsigned   i,
            dma_channel_t  ch,
            dma_addr_t     addr,
            dma_data_t     d,
            dma_operation_t op
        );
            id        = i;
            channel   = ch;
            address   = addr;
            data      = d;
            operation = op;
        endfunction

        // --------------------------------------------------
        // DISPLAY
        // --------------------------------------------------
        function void display();
            $display("--------------------------------");
            $display("ID        = %0d", id);
            $display("Channel   = %0d", channel);
            $display("Address   = 0x%0h", address);
            $display("Data      = 0x%0h", data);
            $display("Operation = %s", operation.name());
            $display("--------------------------------");
        endfunction

        // --------------------------------------------------
        // CONVERT to packed packet
        // --------------------------------------------------
        function dma_packet_t get_packet();
            dma_packet_t packet;
            packet.operation = operation;
            packet.channel   = channel;
            packet.address   = address;
            packet.data      = data;
            return packet;
        endfunction

    endclass

endpackage : dma_transaction_pkg



// ============================================================
// Day 029 — File 3 of 6: dma_util_pkg.sv
// Purpose: Stateless helper functions. Depends on dma_types_pkg.
//          The alignment check uses `%` (from Assignment 3)
//          for arbitrary alignment values.
//
// Compile THIRD.
// ============================================================

package dma_util_pkg;

    import dma_types_pkg::*;

    // ------------------------------------------------------
    // Address alignment check — supports 4-byte, 8-byte, etc.
    // ------------------------------------------------------
    function automatic bit check_alignment(
        dma_addr_t address,
        int        alignment = 4
    );
        return (address % alignment) == 0;
    endfunction

    // ------------------------------------------------------
    // Population count
    // ------------------------------------------------------
    function automatic int unsigned calculate_ones(dma_data_t data);
        return $countones(data);
    endfunction

    // ------------------------------------------------------
    // Status printer
    // ------------------------------------------------------
    function automatic void print_status(dma_status_t status);
        $display("DMA STATUS = %s", status.name());
    endfunction

endpackage : dma_util_pkg 

// ============================================================
// Day 029 — File 4 of 6: dma_driver_model.sv
// Purpose: A module that imports the transaction package
//          and drives transactions.
//
// Compile FOURTH.
// ============================================================

module dma_driver_model;

    // ------------------------------------------------------
    // Import what this module needs — types + transaction
    // ------------------------------------------------------
    import dma_types_pkg::*;
    import dma_transaction_pkg::*;

    task automatic drive_transaction(dma_transaction tx);
        if (tx == null) begin
            $display("[DRIVER] ERROR: null transaction");
        end
        else begin
            $display("[DRIVER] processing transaction");
            tx.display();
        end
    endtask

endmodule 


// ============================================================
// Day 029 — File 5 of 6: dma_monitor_model.sv
// Purpose: A module that observes packets (packed structs) and
//          uses utility helpers.
//
// Compile FIFTH.
// ============================================================

module dma_monitor_model;

    import dma_types_pkg::*;
    import dma_util_pkg::*;

    task automatic report_packet(dma_packet_t packet);
        $display("[MONITOR] observed packet");
        $display("Operation = %s", packet.operation.name());
        $display("Channel   = %0d", packet.channel);
        $display("Address   = 0x%0h", packet.address);
        $display("Data      = 0x%0h", packet.data);
        $display("Aligned   = %0b", check_alignment(packet.address));
    endtask

endmodule 

// ============================================================
// Day 029 — File 6 of 6: dma_package_tb.sv
// Purpose: The testbench top — instantiates both models and
//          runs a transaction through them.
//
// Compile SIXTH (LAST).
// ============================================================

`timescale 1ns/1ps

module dma_package_tb;

    import dma_types_pkg::*;
    import dma_transaction_pkg::*;
    import dma_util_pkg::*;

    dma_transaction   tx;
    dma_packet_t      pkt;

    // Module instances
    dma_driver_model  driver();
    dma_monitor_model monitor();

    initial begin
        $display("===========================================");
        $display(" Day 029: multi-package DMA project");
        $display("===========================================");

        // ------------------------------------------------------
        // 1. Create a transaction
        // ------------------------------------------------------
        tx = new(1, 2'd1, 32'h1000, 32'hDEAD_BEEF, DMA_WRITE);

        // ------------------------------------------------------
        // 2. Drive it through the driver model
        // ------------------------------------------------------
        driver.drive_transaction(tx);

        // ------------------------------------------------------
        // 3. Convert to packed packet, send to monitor
        // ------------------------------------------------------
        pkt = tx.get_packet();
        monitor.report_packet(pkt);

        // ------------------------------------------------------
        // 4. Use utility functions directly
        // ------------------------------------------------------
        $display("\n[UTIL] ones in data = %0d", calculate_ones(tx.data));
        print_status(DMA_COMPLETE);

        // ------------------------------------------------------
        // 5. Randomize a new transaction (constraints apply)
        // ------------------------------------------------------
        $display("\n[RAND] randomizing a new transaction...");
        if (!tx.randomize()) begin
            $display("[RAND] FAILED — constraints unsatisfiable");
        end
        else begin
            tx.display();
        end
    end

endmodule 


// # ============================================================
// # Day 029 — Compile order for the DMA package project
// # filelist.f
// #
// # ORDER MATTERS. Each line depends on the lines above it.
// # ============================================================

// # 1. Root package — no dependencies
// dma_types_pkg.sv

// # 2. Transaction package — imports dma_types_pkg
// dma_transaction_pkg.sv

// # 3. Utility package — imports dma_types_pkg
// dma_util_pkg.sv

// # 4. Driver model — imports types + transaction
// dma_driver_model.sv

// # 5. Monitor model — imports types + utility
// dma_monitor_model.sv

// # 6. Testbench top — imports everything
// dma_package_tb.sv  
