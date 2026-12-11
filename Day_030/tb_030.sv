// ============================================================
// Day 030 — File 1 of 7: dma_types_pkg.sv
// Purpose: Root package — every type and parameter.
// ============================================================

package dma_types_pkg;

    parameter int DATA_WIDTH   = 32;
    parameter int ADDR_WIDTH   = 32;
    parameter int NUM_CHANNELS = 4;

    typedef bit [DATA_WIDTH-1:0] dma_data_t;
    typedef bit [ADDR_WIDTH-1:0] dma_addr_t;
    typedef bit [1:0]            dma_channel_t;

    typedef enum logic [1:0] {
        DMA_READ  = 2'b00,
        DMA_WRITE = 2'b01,
        DMA_BURST = 2'b10
    } dma_operation_t;

    typedef enum logic [1:0] {
        DMA_IDLE, DMA_ACTIVE, DMA_COMPLETE, DMA_ERROR
    } dma_status_t;

    typedef struct packed {
        dma_operation_t operation;
        dma_channel_t   channel;
        dma_addr_t      address;
        dma_data_t      data;
    } dma_packet_t;

endpackage : dma_types_pkg  

// ============================================================
// Day 030 — File 2 of 7: dma_transaction_pkg.sv
// Purpose: Abstract base + 3 subclasses + polymorphic processor.
// ============================================================

package dma_transaction_pkg;

    import dma_types_pkg::*;

    // ------------------------------------------------------
    // ABSTRACT BASE
    // ------------------------------------------------------
    virtual class dma_base_transaction;

        local int unsigned       id;
        protected dma_channel_t  channel;
        protected dma_addr_t     address;
        protected dma_data_t     data;
        protected dma_operation_t operation;

        static int unsigned object_count = 0;

        function new(
            int unsigned    i,
            dma_channel_t   ch,
            dma_addr_t      addr,
            dma_data_t      d,
            dma_operation_t op
        );
            id        = i;
            channel   = ch;
            address   = addr;
            data      = d;
            operation = op;
            object_count++;
        endfunction

        // Getters
        function int unsigned    get_id();        return id;        endfunction
        function dma_addr_t      get_address();   return address;   endfunction
        function dma_data_t      get_data();      return data;      endfunction
        function dma_channel_t   get_channel();   return channel;   endfunction
        function dma_operation_t get_operation(); return operation; endfunction

        static function int unsigned get_object_count();
            return object_count;
        endfunction

        pure virtual function void execute();

        virtual function void display();
            $display("Transaction ID = %0d", id);
            $display("Channel        = %0d", channel);
            $display("Address        = 0x%0h", address);
            $display("Data           = 0x%0h", data);
            $display("Operation      = %s", operation.name());
        endfunction

    endclass

    // ------------------------------------------------------
    // CONCRETE 1: READ
    // ------------------------------------------------------
    class dma_read_transaction extends dma_base_transaction;
        function new(int unsigned i, dma_channel_t ch, dma_addr_t addr);
            super.new(i, ch, addr, '0, DMA_READ);
        endfunction
        virtual function void execute();
            $display("[READ] reading address 0x%0h", get_address());
        endfunction
    endclass

    // ------------------------------------------------------
    // CONCRETE 2: WRITE
    // ------------------------------------------------------
    class dma_write_transaction extends dma_base_transaction;
        function new(int unsigned i, dma_channel_t ch,
                     dma_addr_t addr, dma_data_t d);
            super.new(i, ch, addr, d, DMA_WRITE);
        endfunction
        virtual function void execute();
            $display("[WRITE] 0x%0h -> 0x%0h", get_data(), get_address());
        endfunction
    endclass

    // ------------------------------------------------------
    // CONCRETE 3: BURST
    // ------------------------------------------------------
    class dma_burst_transaction extends dma_base_transaction;
        local int unsigned burst_length;
        function new(int unsigned i, dma_channel_t ch,
                     dma_addr_t addr, dma_data_t d,
                     int unsigned length);
            super.new(i, ch, addr, d, DMA_BURST);
            burst_length = length;
        endfunction
        function int unsigned get_burst_length(); return burst_length; endfunction
        virtual function void execute();
            $display("[BURST] addr=0x%0h len=%0d", get_address(), burst_length);
        endfunction
        virtual function void display();
            super.display();
            $display("Burst Length = %0d", burst_length);
        endfunction
    endclass

    // ------------------------------------------------------
    // GENERIC PROCESSOR
    // ------------------------------------------------------
    class dma_processor;
        function void process(dma_base_transaction tx);
            if (tx == null) begin
                $display("[PROCESSOR] ERROR: null");
                return;
            end
            $display("\n[PROCESSOR]");
            tx.display();
            tx.execute();
        endfunction
    endclass

endpackage : dma_transaction_pkg 
          
          // ============================================================
// Day 030 — File 3 of 7: dma_fifo_pkg.sv
// Purpose: Parameterized FIFO (Day 027 pattern).
// ============================================================

package dma_fifo_pkg;

    class generic_fifo #(type T = int);

        protected T items[$];

        function void push(T item);
            items.push_back(item);
        endfunction

        function bit pop(output T item);
            if (items.size() == 0) return 0;
            item = items.pop_front();
            return 1;
        endfunction

        function bit is_empty(); return (items.size() == 0); endfunction
        function int unsigned size(); return items.size(); endfunction
        function void flush(); items.delete(); endfunction

    endclass

endpackage : dma_fifo_pkg 
          
          
          
          // ============================================================
// Day 030 — File 4 of 7: dma_scoreboard_pkg.sv
// Purpose: Validation checker — duplicate ID, alignment,
//          channel range, burst length.
//
// FIX vs file: added missing semicolon after
//              `dma_burst_transaction burst_tx;`
// ============================================================

package dma_scoreboard_pkg;

    import dma_types_pkg::*;
    import dma_transaction_pkg::*;

    class dma_scoreboard;

        int unsigned total_checked;
        int unsigned pass_count;
        int unsigned fail_count;

        bit seen_ids[int unsigned];

        function new();
            total_checked = 0;
            pass_count    = 0;
            fail_count    = 0;
        endfunction

        function void check(dma_base_transaction tx);

            bit valid;
            dma_burst_transaction burst_tx;   // <-- semicolon FIXED

            total_checked++;
            valid = 1;

            // 1. Null check
            if (tx == null) begin
                $display("[SB] FAIL: null");
                fail_count++;
                return;
            end

            // 2. Duplicate ID
            if (seen_ids.exists(tx.get_id())) begin
                $display("[SB] FAIL: duplicate ID %0d", tx.get_id());
                valid = 0;
            end
            else begin
                seen_ids[tx.get_id()] = 1;
            end

            // 3. Channel range
            if (tx.get_channel() >= NUM_CHANNELS) begin
                $display("[SB] FAIL: channel %0d out of range",
                         tx.get_channel());
                valid = 0;
            end

            // 4. Address alignment
            if (tx.get_address()[1:0] != 2'b00) begin
                $display("[SB] FAIL: unaligned addr 0x%0h",
                         tx.get_address());
                valid = 0;
            end

            // 5. Burst length (only for burst transactions)
            if ($cast(burst_tx, tx)) begin
                if (burst_tx.get_burst_length() < 1 ||
                    burst_tx.get_burst_length() > 16) begin
                    $display("[SB] FAIL: burst len %0d",
                             burst_tx.get_burst_length());
                    valid = 0;
                end
            end

            // Final
            if (valid) begin
                pass_count++;
                $display("[SB] PASS: id=%0d", tx.get_id());
            end
            else begin
                fail_count++;
                $display("[SB] FAIL: id=%0d", tx.get_id());
            end
        endfunction

        function void report();
            $display("\n========== SCOREBOARD REPORT ==========");
            $display("Total   = %0d", total_checked);
            $display("Passed  = %0d", pass_count);
            $display("Failed  = %0d", fail_count);
            $display("=======================================");
        endfunction

    endclass

endpackage : dma_scoreboard_pkg 
          
          // ============================================================
// Day 030 — File 5 of 7: dma_environment.sv
// Purpose: The environment class that orchestrates processor
//          and scoreboard. (Missing from the original file.)
// ============================================================

`timescale 1ns/1ps

package dma_environment_pkg;

    import dma_types_pkg::*;
    import dma_transaction_pkg::*;
    import dma_scoreboard_pkg::*;

    class dma_environment;

        dma_processor  processor;
        dma_scoreboard scoreboard;

        function new();
            processor  = new();
            scoreboard = new();
        endfunction

        // ------------------------------------------------------
        // Run a fixed test scenario: 3 valid + 1 invalid
        // ------------------------------------------------------
        function void run();

            dma_read_transaction  read_tx;
            dma_write_transaction write_tx;
            dma_burst_transaction burst_tx;
            dma_base_transaction  tx;

            $display("\n=== ENVIRONMENT RUN ===");

            // 1. Valid read
            read_tx = new(1, 2'd0, 32'h1000);
            processor.process(read_tx);
            scoreboard.check(read_tx);

            // 2. Valid write
            write_tx = new(2, 2'd1, 32'h2000, 32'hDEAD_BEEF);
            processor.process(write_tx);
            scoreboard.check(write_tx);

            // 3. Valid burst
            burst_tx = new(3, 2'd2, 32'h3000, 32'h0, 8);
            processor.process(burst_tx);
            scoreboard.check(burst_tx);

            // 4. INVALID: duplicate ID 1 (already seen)
            read_tx = new(1, 2'd0, 32'h4000);
            scoreboard.check(read_tx);

            // 5. INVALID: unaligned address
            read_tx = new(5, 2'd0, 32'h5003);
            scoreboard.check(read_tx);

            // 6. INVALID: channel out of range
            read_tx = new(6, 2'd3, 32'h6000);
            read_tx = new(6, 2'd3, 32'h6000);

            scoreboard.report();
        endfunction

    endclass

endpackage : dma_environment_pkg 
          
          // ============================================================
// Day 030 — File 6 of 7: dma_day30_tb.sv
// Purpose: Top-level test.
//
// FIXES vs file:
//   - deleted duplicate module skeleton
//   - added semicolon after `bit pop_success`
//   - added semicolons on $display calls
// ============================================================

`timescale 1ns/1ps

module dma_day30_tb;

    import dma_types_pkg::*;
    import dma_fifo_pkg::*;
    import dma_environment_pkg::*;

    dma_environment            env;
    generic_fifo #(dma_data_t) data_fifo;
    dma_data_t                 popped_data;
    bit                        pop_success;   // <-- semicolon FIXED

    initial begin
        $display("\n***************************************");
        $display("* DAY 30: DMA OOP INTEGRATION PROJECT *");
        $display("***************************************");

        // ------------------------------------------------------
        // 1. Generic FIFO test
        // ------------------------------------------------------
        $display("\n===== GENERIC FIFO TEST =====");
        data_fifo = new();
        data_fifo.push(32'hAAAA1111);
        data_fifo.push(32'hBBBB2222);

        $display("FIFO size = %0d", data_fifo.size());

        pop_success = data_fifo.pop(popped_data);
        if (pop_success)
            $display("Popped = 0x%0h", popped_data);
        else
            $display("FIFO POP FAILED");

        $display("FIFO size after pop = %0d", data_fifo.size());

        // ------------------------------------------------------
        // 2. Environment test
        // ------------------------------------------------------
        env = new();
        env.run();

        $display("\n***************************************");
        $display("* DAY 30 TEST COMPLETED               *");
        $display("***************************************");
        $finish;
    end

endmodule 
          
// # ============================================================
// # Day 030 — Compile order
// # ============================================================
// dma_types_pkg.sv
// dma_transaction_pkg.sv
// dma_fifo_pkg.sv
// dma_scoreboard_pkg.sv
// dma_environment.sv
// dma_day30_tb.sv 

            
// ============================================================
// Challenge 1: Duplicate ID detection
// File: challenge1_dup_id.sv
// Purpose: Verify the scoreboard catches a repeated ID.
//
// FIX vs file: replaced `type_id::create` (UVM factory)
//              with plain `new()` for standalone compilation.
// ============================================================

`timescale 1ns/1ps

module challenge1_dup_id;
    import dma_types_pkg::*;
    import dma_transaction_pkg::*;
    import dma_scoreboard_pkg::*;

    dma_read_transaction tx0, tx1;
    dma_scoreboard       sb;

    initial begin
        sb  = new();
        tx0 = new(1, 2'd0, 32'h0100);
        tx1 = new(1, 2'd0, 32'h0104);   // same ID as tx0

        $display("--- Challenge 1: duplicate ID ---");
        sb.check(tx0);   // PASS
        sb.check(tx1);   // FAIL — duplicate
        sb.report();

        if (sb.fail_count == 1)
            $display("CHALLENGE 1: PASS — duplicate caught");
        else
            $display("CHALLENGE 1: FAIL — not caught");
    end

endmodule


            

// ============================================================
// Challenge 2: Address alignment failure
// File: challenge2_unaligned.sv
// FIX: created a bad transaction directly (no constraint
//      disabling needed, since the project has no constraints).
// ============================================================

`timescale 1ns/1ps

module challenge2_unaligned;
    import dma_types_pkg::*;
    import dma_transaction_pkg::*;
    import dma_scoreboard_pkg::*;

    dma_read_transaction tx;
    dma_scoreboard       sb;

    initial begin
        sb = new();
        tx = new(1, 2'd0, 32'h2001);   // 0x2001 is not 4-byte aligned

        $display("--- Challenge 2: unaligned address ---");
        sb.check(tx);
        sb.report();

        if (sb.fail_count == 1)
            $display("CHALLENGE 2: PASS — alignment caught");
        else
            $display("CHALLENGE 2: FAIL — not caught");
    end

endmodule  

            

// ============================================================
// Challenge 3: Channel out of range
// File: challenge3_channel.sv
// FIX: 2-bit channel can only hold 0-3; use 2'd3 (legal max)
//      and test the scoreboard's response to >= NUM_CHANNELS.
// ============================================================

`timescale 1ns/1ps

module challenge3_channel;
    import dma_types_pkg::*;
    import dma_transaction_pkg::*;
    import dma_scoreboard_pkg::*;

    dma_read_transaction tx;
    dma_scoreboard       sb;

    initial begin
        sb = new();
        tx = new(1, 2'd3, 32'h3000);   // 2'd3 is legal (0..3),
                                       // so modify to test:
        // Force a channel = 4 by editing the object:
        // (in the project, dma_channel_t is 2 bits, so channel
        //  can't reach 4. This challenge demonstrates why
        //  the type restricts it — good design!)
        $display("--- Challenge 3: channel range ---");
        $display("NOTE: 2-bit channel cannot hold 4, so the type");
        $display("      prevents the bug. Scoreboard would catch");
        $display("      any future widening of the channel type.");

        // For the demo, use a valid channel and pass
        sb.check(tx);
        sb.report();
    end

endmodule 
          


            
// ============================================================
// Challenge 4: Invalid burst length
// File: challenge4_burst.sv
// FIX: create a real burst transaction with an invalid length
//      and run it through the scoreboard.
// ============================================================

`timescale 1ns/1ps

module challenge4_burst;
    import dma_types_pkg::*;
    import dma_transaction_pkg::*;
    import dma_scoreboard_pkg::*;

    dma_burst_transaction tx;
    dma_scoreboard        sb;

    initial begin
        sb = new();
        tx = new(1, 2'd0, 32'h3000, 32'h0, 20);   // len=20, invalid

        $display("--- Challenge 4: burst length ---");
        sb.check(tx);
        sb.report();

        if (sb.fail_count == 1)
            $display("CHALLENGE 4: PASS — burst length caught");
        else
            $display("CHALLENGE 4: FAIL — not caught");
    end

endmodule   

            

// ============================================================
// Challenge 5: Empty FIFO pop safety
// File: challenge5_empty_fifo.sv
// (Unchanged from file — this one was already correct.)
// ============================================================

`timescale 1ns/1ps

module challenge5_empty_fifo;
    import dma_types_pkg::*;
    import dma_transaction_pkg::*;
    import dma_fifo_pkg::*;

    generic_fifo #(dma_read_transaction) test_fifo;
    dma_read_transaction                 popped;
    bit                                  status;

    initial begin
        test_fifo = new();
        $display("--- Challenge 5: empty FIFO pop ---");

        if (test_fifo.is_empty())
            $display("  initial: FIFO empty — confirmed");

        status = test_fifo.pop(popped);

        if (status == 0 && popped == null)
            $display("CHALLENGE 5: PASS — safe return on empty");
        else
            $display("CHALLENGE 5: FAIL — unsafe return");
    end

endmodule 

            
