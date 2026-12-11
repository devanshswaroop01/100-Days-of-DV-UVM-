// ============================================================
// Day 028: Enums + packed struct — the capstone
// File: day028_dma_channel_model.sv
// Purpose: Three enums (state, mode, op), one packed struct,
//          an array of channels. Demonstrates .name() and the
//          full method set from Assignment 2.
// ============================================================

`timescale 1ns/1ps

module day028_dma_channel_model;

    // ------------------------------------------------------
    // ENUM 1: channel state (4 states, 2-bit base)
    // ------------------------------------------------------
    typedef enum logic [1:0] {
        CH_IDLE    = 2'b00,
        CH_REQUEST = 2'b01,
        CH_ACTIVE  = 2'b10,
        CH_DONE    = 2'b11
    } dma_channel_state_t;

    // ------------------------------------------------------
    // ENUM 2: arbitration mode (3 modes, 2-bit base)
    // ------------------------------------------------------
    typedef enum logic [1:0] {
        FIXED_PRIORITY = 2'b00,
        ROUND_ROBIN    = 2'b01,
        ADAPTIVE       = 2'b10
    } arbitration_mode_t;

    // ------------------------------------------------------
    // ENUM 3: operation type (3 ops, 2-bit base)
    // ------------------------------------------------------
    typedef enum logic [1:0] {
        DMA_READ  = 2'b00,
        DMA_WRITE = 2'b01,
        DMA_BURST = 2'b10
    } dma_operation_t;

    // ------------------------------------------------------
    // PACKED STRUCT: one channel descriptor
    // Enum fields occupy their base-type width (2 bits each).
    // Total: 2 + 32 + 16 + 2 + 1 = 53 bits
    // ------------------------------------------------------
    typedef struct packed {
        dma_channel_state_t state;
        logic [31:0]        address;
        logic [15:0]        transfer_count;
      logic [1:0]         priority1;
        logic               request;
    } dma_channel_t;

    // ------------------------------------------------------
    // VARIABLES
    // ------------------------------------------------------
    dma_channel_t       channels[4];
    arbitration_mode_t  arb_mode;
    dma_operation_t     operation;
   dma_channel_state_t s;
    initial begin
        // ------------------------------------------------------
        // 1. Enum variables + .name()
        // ------------------------------------------------------
        arb_mode  = ROUND_ROBIN;
        operation = DMA_WRITE;

        $display("===== DMA CONFIGURATION =====");
        $display("Arbitration = %s", arb_mode.name());
        $display("Operation   = %s", operation.name());

        // ------------------------------------------------------
        // 2. Initialize all 4 channels
        // ------------------------------------------------------
        foreach (channels[i]) begin
            channels[i].state          = CH_IDLE;
            channels[i].address        = 32'h1000 + (i * 32'h100);
            channels[i].transfer_count = 16;
          channels[i].priority1       = i;
            channels[i].request        = 0;
        end

        // ------------------------------------------------------
        // 3. Simulate some state transitions
        // ------------------------------------------------------
        channels[0].state   = CH_REQUEST;
        channels[0].request = 1;
        channels[2].state   = CH_REQUEST;
        channels[2].request = 1;

        // Grant channel 2
        channels[2].state   = CH_ACTIVE;
        channels[2].request = 0;

        // ------------------------------------------------------
        // 4. Display all channels using .name() for readable states
        // ------------------------------------------------------
        $display("\n===== CHANNEL STATUS =====");
        foreach (channels[i]) begin
            $display("--------------------------------");
            $display("Channel       = %0d", i);
            $display("State         = %s", channels[i].state.name());
            $display("Address       = 0x%0h", channels[i].address);
            $display("Transfer Count= %0d", channels[i].transfer_count);
          $display("Priority      = %0d", channels[i].priority1);
            $display("Request       = %0b", channels[i].request);
        end

        // ------------------------------------------------------
        // 5. Enum methods (from Assignment 2 — merged)
        // ------------------------------------------------------
        $display("\n===== ENUM METHOD DEMO (state) =====");
        channels[2].state = CH_DONE;

        $display("Current:     %s", channels[2].state.name());
        $display("First:       %s (%0d)",
                 channels[2].state.first().name(),
                 channels[2].state.first());
        $display("Last:        %s (%0d)",
                 channels[2].state.last().name(),
                 channels[2].state.last());
        $display("Next:        %s", channels[2].state.next().name());
        $display("Prev:        %s", channels[2].state.prev().name());
        $display("Total items: %0d", channels[2].state.num());

        // ------------------------------------------------------
        // 6. Full enum iteration (from Assignment 2)
        // .first() to seed, then .next() through all values
        // ------------------------------------------------------
        $display("\n===== ITERATE ALL STATES =====");
     
        s = s.first();
        for (int i = 0; i < s.num(); i++) begin
            $display("  %0d -> %s", i, s.name());
            s = s.next();
        end
    end

endmodule 

// ============================================================
// Day 028: FSM with enum states — the canonical RTL pattern
// File: day028_dma_fsm.sv
// Purpose: A 6-state DMA controller with enum states, using
//          the two-block FSM style from Day 009.
// ============================================================

`timescale 1ns/1ps

module dma_fsm (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       dma_req,
    input  wire       bus_grant,
    input  wire       xfer_done,
    input  wire       error_condition,
    output reg  [1:0] bus_status
);

    // ------------------------------------------------------
    // ENUM: 6 states, 3-bit base (need 3 bits for 6 values)
    // ------------------------------------------------------
    typedef enum logic [2:0] {
        IDLE     = 3'b000,
        REQUEST  = 3'b001,
        GRANT    = 3'b010,
        TRANSFER = 3'b011,
        COMPLETE = 3'b100,
        ERROR    = 3'b101
    } dma_state_e;

    dma_state_e current_state, next_state;

    // ------------------------------------------------------
    // BLOCK 1: sequential state register
    // ------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) current_state <= IDLE;
        else        current_state <= next_state;
    end

    // ------------------------------------------------------
    // BLOCK 2: combinational next-state logic
    // unique case — runtime check that a state is always
    // matched (no silent X-propagation).
    // ------------------------------------------------------
    always_comb begin
        next_state = current_state;   // default: hold

        unique case (current_state)
            IDLE: begin
                if (dma_req) next_state = REQUEST;
            end
            REQUEST: begin
                if (error_condition)  next_state = ERROR;
                else if (bus_grant)   next_state = GRANT;
            end
            GRANT: begin
                if (error_condition)  next_state = ERROR;
                else                  next_state = TRANSFER;
            end
            TRANSFER: begin
                if (error_condition)  next_state = ERROR;
                else if (xfer_done)   next_state = COMPLETE;
            end
            COMPLETE: begin
                next_state = IDLE;
            end
            ERROR: begin
                if (!dma_req) next_state = IDLE;
            end
        endcase
    end

    // ------------------------------------------------------
    // Output — combinational from state
    // ------------------------------------------------------
    assign bus_status = (current_state == TRANSFER) ? 2'b11 : 2'b00;

endmodule 



// ============================================================
// Day 028: Packed header — enum in a bit-layout struct
// File: day028_packed_header.sv
// Purpose: Define a 50-bit protocol header using a packed
//          struct with an enum field. Show $bits, hex dump,
//          and the contiguous-memory property.
// ============================================================

`timescale 1ns/1ps

module day028_packed_header;

    // ------------------------------------------------------
    // ENUM: operation code
    // ------------------------------------------------------
    typedef enum logic [1:0] {
        READ_OP  = 2'b00,
        WRITE_OP = 2'b01,
        FLUSH_OP = 2'b10
    } op_code_e;

    // ------------------------------------------------------
    // PACKED STRUCT: bit-contiguous header
    // Layout (MSB to LSB):
    //   [49:48] op       (2 bits)
    //   [47:44] chan_id  (4 bits)
    //   [43:12] addr     (32 bits)
    //   [11:0]  length   (12 bits)
    // Total = 2 + 4 + 32 + 12 = 50 bits
    // ------------------------------------------------------
    typedef struct packed {
        op_code_e   op;
        logic [3:0] chan_id;
        logic [31:0] addr;
        logic [11:0] length;
    } dma_header_t;

    dma_header_t header_packet;

    initial begin
        $display("=== Packed header ===");

        // ------------------------------------------------------
        // Fill the fields
        // ------------------------------------------------------
        header_packet.op      = WRITE_OP;
        header_packet.chan_id = 4'hA;
        header_packet.addr    = 32'h5555_AAAA;
        header_packet.length  = 12'd1024;

        // ------------------------------------------------------
        // Packed property: $bits = total contiguous bits
        // ------------------------------------------------------
        $display("Header width = %0d bits", $bits(header_packet));

        // ------------------------------------------------------
        // Packed property: cast to a raw vector
        // (only legal because the struct is `packed`)
        // ------------------------------------------------------
        $display("Raw value    = 0x%h", header_packet);

        // ------------------------------------------------------
        // Enum method still works on the packed field
        // ------------------------------------------------------
        $display("Op name      = %s", header_packet.op.name());
    end

endmodule 



// ============================================================
// Day 028: Functional coverage — enum coverpoints
// File: day028_coverage.sv
// Purpose: Introduce covergroups with enum bins. Track how
//          many of the enum values were exercised.
// ============================================================

`timescale 1ns/1ps

module day028_coverage;

    // ------------------------------------------------------
    // ENUM: DMA operations
    // ------------------------------------------------------
    typedef enum logic [1:0] {
        DMA_READ  = 2'b00,
        DMA_WRITE = 2'b01,
        DMA_ABORT = 2'b10
    } dma_op_e;

    dma_op_e sampled_op;

    // ------------------------------------------------------
    // COVERGROUP: one coverpoint, three bins (one per enum value)
    // ------------------------------------------------------
    covergroup dma_op_cg;
        option.per_instance = 1;

        cp_dma_operations: coverpoint sampled_op {
            bins verified_ops[] = {DMA_READ, DMA_WRITE, DMA_ABORT};
        }
    endgroup

    dma_op_cg cg;

    initial begin
        $display("=== Functional coverage ===");
        cg = new();

        // ------------------------------------------------------
        // Sample 4 transactions: read, write, read, abort
        // Each .sample() checks sampled_op against the bins.
        // ------------------------------------------------------
        sampled_op = DMA_READ;  cg.sample();   // hit READ
        sampled_op = DMA_WRITE; cg.sample();   // hit WRITE
        sampled_op = DMA_READ;  cg.sample();   // hit READ (duplicate)
        sampled_op = DMA_ABORT; cg.sample();   // hit ABORT

        // ------------------------------------------------------
        // get_inst_coverage() = (bins hit) / (total bins) * 100
        // 3 bins hit / 3 bins total = 100%
        // ------------------------------------------------------
        $display("Instance coverage = %0.2f%%", cg.get_inst_coverage());
    end

endmodule 

// ============================================================
// Day 028: Debugging — the correct enum assignment
// File: day028_debug_enum.sv
// Purpose: Show that assigning an enum variable should use
//          a named label, not a raw integer value. (The file
//          shows the correct form only — see inline notes for
//          what the buggy form would look like.)
// ============================================================

`timescale 1ns/1ps

module day028_debug_enum;

    typedef enum logic [1:0] {
        IDLE, ACTIVE, COMPLETE
    } state_t;

    state_t state;

    initial begin
        $display("=== Enum assignment ===");

        // ------------------------------------------------------
        // CORRECT: assign the named label
        // ------------------------------------------------------
        state = ACTIVE;
        $display("Correct (label):    %s", state.name());

        // ------------------------------------------------------
        // Legal but discouraged: assign the raw integer value
        // (The compiler accepts it, but the intent is lost.)
        // ------------------------------------------------------
        state = state_t'(2);   // static cast — explicit
        $display("With cast:          %s", state.name());

        // ------------------------------------------------------
        // ILLEGAL: direct integer assignment without cast
        // Uncomment to see the compile error:
        //   state = 2;   // compile error — integer to enum
        // ------------------------------------------------------

        // ------------------------------------------------------
        // DANGEROUS: cast to an invalid value
        // Uncomment to see the runtime issues:
        //   state = state_t'(7);   // cast to out-of-range value
        //   $display("%s", state.name());   // may print "state_t'(7)" or X
        // ------------------------------------------------------
    end

endmodule
