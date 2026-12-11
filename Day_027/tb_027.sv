// Code your testbench here
// or browse Examples
// ============================================================
// Day 027: Parameterized transaction class
// File: day027_generic_txn.sv
// Purpose: A single `transaction` class specialized for three
//          protocols: UART, APB, and DMA. Same class body; the
//          only differences are the type parameters.
//
// Note: UVM macros (`uvm_info` etc.) replaced with $display
// for standalone compilation. UVM integration is shown in the
// final inline comment.
// ============================================================

`timescale 1ns/1ps

package generic_transaction_pkg;

    // ------------------------------------------------------
    // PARAMETERIZED TRANSACTION
    // - T:        data payload type (bit vector, struct, class)
    // - ID_WIDTH: width of the transaction ID field
    // ------------------------------------------------------
    class transaction #(
        type T = bit [31:0],
        int  ID_WIDTH = 8
    );
        bit [ID_WIDTH-1:0] transaction_id;
        T                  data;

        function new(bit [ID_WIDTH-1:0] id, T d);
            this.transaction_id = id;
            this.data           = d;
        endfunction

        function bit [ID_WIDTH-1:0] get_id();   return transaction_id; endfunction
        function T                  get_data(); return data;           endfunction

        // --------------------------------------------------
        // DISPLAY — generic print
        // In UVM: `uvm_info(protocol_name, $sformatf(...), UVM_LOW)
        // --------------------------------------------------
        virtual function void display(string protocol_name = "Generic");
            $display("[%s] Tx ID: 0x%0h | Data: %p",
                     protocol_name, transaction_id, data);
        endfunction

    endclass : transaction


    // ------------------------------------------------------
    // TYPE SPECIALIZATIONS
    // `typedef` creates named aliases for parameterized types
    // ------------------------------------------------------
    typedef transaction #(bit [7:0],  4)   uart_transaction;   // narrow data, narrow ID
    typedef transaction #(bit [31:0], 32)  apb_transaction;    // wide data, wide ID

    // ------------------------------------------------------
    // STRUCT PAYLOAD — demonstrates T can be a struct
    // ------------------------------------------------------
    typedef struct packed {
        bit [31:0] src_addr;
        bit [31:0] dst_addr;
        bit [15:0] transfer_len;
    } dma_payload_t;

    typedef transaction #(dma_payload_t, 8) dma_transaction;

endpackage : generic_transaction_pkg


// ============================================================
// TESTBENCH
// ============================================================
module day027_generic_txn_tb;

    import generic_transaction_pkg::*;

    uart_transaction uart_tx;
    apb_transaction  apb_tx;
    dma_transaction  dma_tx;
    dma_payload_t    payload;

    initial begin
        $display("=== Generic transaction specializations ===");

        // ------------------------------------------------------
        // UART: 8-bit data, 4-bit ID
        // ------------------------------------------------------
        uart_tx = new(4'hA, 8'h55);
        uart_tx.display("UART");

        // ------------------------------------------------------
        // APB: 32-bit data, 32-bit ID
        // ------------------------------------------------------
        apb_tx = new(32'h0000_A000, 32'hDEAD_BEEF);
        apb_tx.display("APB");

        // ------------------------------------------------------
        // DMA: struct data, 8-bit ID
        // ------------------------------------------------------
        payload.src_addr     = 32'h1000_0000;
        payload.dst_addr     = 32'h2000_0000;
        payload.transfer_len = 16'd512;
        dma_tx = new(8'hFF, payload);
        dma_tx.display("DMA");
    end

endmodule

// Code your design here
// ============================================================
// Day 027: Parameterized FIFO — value types AND class handles
// File: day027_generic_fifo.sv
// Purpose: One FIFO class, instantiated with:
//            - bit [7:0]  (value type)
//            - bit [31:0] (value type)
//            - dma_transaction (class handle)
// The class body is identical; only the type parameter varies.
//
// Merged from Assignments 2 (value types) and 3 (class handles).
// ============================================================

`timescale 1ns/1ps

package generic_transaction_pkg;
    // Re-use the transaction class from Part 1 (abbreviated)
    class transaction #(type T = bit [31:0], int ID_WIDTH = 8);
        bit [ID_WIDTH-1:0] transaction_id;
        T                  data;
        function new(bit [ID_WIDTH-1:0] id, T d);
            transaction_id = id; data = d;
        endfunction
        function bit [ID_WIDTH-1:0] get_id(); return transaction_id; endfunction
    endclass

    typedef struct packed {
        bit [31:0] src_addr, dst_addr;
        bit [15:0] transfer_len;
    } dma_payload_t;

    typedef transaction #(dma_payload_t, 8) dma_transaction;
endpackage


// ============================================================
// PARAMETERIZED FIFO
// ============================================================
class generic_fifo #(type T = bit [31:0], int DEPTH = 16);

    // ------------------------------------------------------
    // STORAGE — a queue of T
    // For value types (int, struct), stores copies.
    // For class handles, stores handles (aliases).
    // ------------------------------------------------------
    protected T storage_queue[$];

    function bit is_full();  return (storage_queue.size() >= DEPTH); endfunction
    function bit is_empty(); return (storage_queue.size() == 0);     endfunction

    // ------------------------------------------------------
    // PUSH — append; reject if full (no overflow)
    // ------------------------------------------------------
    function bit push(T item);
        if (!is_full()) begin
            storage_queue.push_back(item);
            return 1;
        end
        $display("WARNING: FIFO full, push rejected");
        return 0;
    endfunction

    // ------------------------------------------------------
    // POP — remove front; reject if empty
    // ------------------------------------------------------
    function bit pop(output T item);
        if (!is_empty()) begin
            item = storage_queue.pop_front();
            return 1;
        end
        $display("WARNING: FIFO empty, pop rejected");
        return 0;
    endfunction

    function void flush(); storage_queue.delete(); endfunction

endclass


// ============================================================
// TESTBENCH
// ============================================================
module day027_generic_fifo_tb;

    import generic_transaction_pkg::*;

    // ------------------------------------------------------
    // Three FIFO instantiations with different type parameters
    // ------------------------------------------------------
    generic_fifo #(bit [7:0],        4) fifo_8bit;    // value type
    generic_fifo #(bit [31:0],       2) fifo_32bit;   // value type, depth 2
    generic_fifo #(dma_transaction,  5) handle_fifo;  // class handle

    bit [7:0]      data_out8;
    bit [31:0]     data_out32;
    dma_transaction tx_in, tx_out;
    dma_payload_t   p;

    initial begin
        $display("=== Parameterized FIFO ===");

        fifo_8bit    = new();
        fifo_32bit   = new();
        handle_fifo  = new();

        // ------------------------------------------------------
        // VALUE TYPE test — 8-bit FIFO
        // ------------------------------------------------------
        $display("\n--- 8-bit FIFO (value type) ---");
        void'(fifo_8bit.push(8'hAA));
        void'(fifo_8bit.push(8'hBB));
        void'(fifo_8bit.pop(data_out8));
        $display("Pop = 0x%2h (expected 0xAA)", data_out8);

        // ------------------------------------------------------
        // VALUE TYPE test — 32-bit FIFO with DEPTH=2 overflow
        // ------------------------------------------------------
        $display("\n--- 32-bit FIFO (depth 2, overflow test) ---");
        void'(fifo_32bit.push(32'h1111_1111));
        void'(fifo_32bit.push(32'h2222_2222));
        if (!fifo_32bit.push(32'h3333_3333))
            $display("PASS: overflow correctly rejected");

        // ------------------------------------------------------
        // CLASS HANDLE test — FIFO of transaction objects
        // ------------------------------------------------------
        $display("\n--- Handle FIFO (class type) ---");
        for (int i = 0; i < 5; i++) begin
            p.src_addr = 32'h1000 + i;
            tx_in = new(i, p);
            void'(handle_fifo.push(tx_in));
        end

        while (!handle_fifo.is_empty()) begin
            void'(handle_fifo.pop(tx_out));
            $display("Retrieved tx id = %0d", tx_out.get_id());
        end
    end

endmodule 

// ============================================================
// Day 027: Parameterized mailbox — producer/consumer
// File: day027_generic_mailbox.sv
// Purpose: A `mailbox #(dma_transaction)` demonstrates that
//          parameterized mailboxes are the UVM TLM primitive.
// ============================================================

`timescale 1ns/1ps

package generic_transaction_pkg;
    typedef struct packed {
        bit [31:0] src_addr, dst_addr;
        bit [15:0] transfer_len;
    } dma_payload_t;

    class transaction #(type T = bit [31:0], int ID_WIDTH = 8);
        bit [ID_WIDTH-1:0] transaction_id;
        T                  data;
        function new(bit [ID_WIDTH-1:0] id, T d);
            transaction_id = id; data = d;
        endfunction
        function bit [ID_WIDTH-1:0] get_id(); return transaction_id; endfunction
    endclass

    typedef transaction #(dma_payload_t, 8) dma_transaction;
endpackage


// ============================================================
// PRODUCER / CONSUMER with a PARAMETERIZED MAILBOX
// ============================================================
module day027_generic_mailbox_tb;

    import generic_transaction_pkg::*;

    // ------------------------------------------------------
    // Mailbox of dma_transaction handles
    // Type-checked at compile time — only dma_transaction
    // handles may be put/get.
    // ------------------------------------------------------
    mailbox #(dma_transaction) comm_box;

    dma_payload_t p;

    // ------------------------------------------------------
    // PRODUCER — 3 transactions, 10ns apart
    // ------------------------------------------------------
    task automatic producer();
        dma_transaction tx;
        for (int i = 1; i <= 3; i++) begin
            #10;
            p.transfer_len = i * 4;
            tx = new(i, p);
            $display("[PROD @ %0t] sending id=%0d", $time, i);
            comm_box.put(tx);
        end
    endtask

    // ------------------------------------------------------
    // CONSUMER — 3 gets
    // ------------------------------------------------------
    task automatic consumer();
        dma_transaction tx;
        for (int i = 1; i <= 3; i++) begin
            comm_box.get(tx);
            $display("[CONS @ %0t] received id=%0d",
                     $time, tx.get_id());
        end
    endtask

    initial begin
        $display("=== Parameterized mailbox ===");
        comm_box = new();

        fork
            producer();
            consumer();
        join
    end

endmodule 

// ============================================================
// Day 027: Parameterized scoreboard — the capstone
// File: day027_generic_scoreboard.sv
// Purpose: A type-generic scoreboard that matches expected vs
//          actual transactions by ID. Works for any value type.
//
// NOTE on `==` comparison:
//   For value types (bit, int, struct), `==` compares contents.
//   For CLASS HANDLES, `==` compares handle addresses, so two
//   different objects with identical fields would NOT match.
//   A real UVM scoreboard uses do_compare() for class types.
//   This example is correct for value types only.
// ============================================================

`timescale 1ns/1ps

class generic_scoreboard #(type T = bit [31:0]);

    // ------------------------------------------------------
    // PENDING POOLS keyed by transaction ID
    // ------------------------------------------------------
    protected T expected_pool[int];
    protected T actual_pool  [int];

    // ------------------------------------------------------
    // METRICS
    // ------------------------------------------------------
    int matched_count    = 0;
    int mismatch_count   = 0;
    int pending_expected = 0;

    // ------------------------------------------------------
    // write_expected — called by the monitor when a request
    // is issued
    // ------------------------------------------------------
    function void write_expected(int id, T tx);
        expected_pool[id] = tx;
        evaluate_match(id);
    endfunction

    // ------------------------------------------------------
    // write_actual — called by the monitor when a response
    // is captured
    // ------------------------------------------------------
    function void write_actual(int id, T tx);
        actual_pool[id] = tx;
        evaluate_match(id);
    endfunction

    // ------------------------------------------------------
    // evaluate_match — check if both sides arrived for this ID
    // Called whenever either side updates.
    // ------------------------------------------------------
    local function void evaluate_match(int id);
        if (expected_pool.exists(id) && actual_pool.exists(id)) begin

            // ----------------------------------------------
            // COMPARE
            // For value types: `==` works.
            // For class handles: would need do_compare().
            // ----------------------------------------------
            if (expected_pool[id] == actual_pool[id]) begin
                matched_count++;
                $display("[SB PASS] id=%0d match", id);
            end
            else begin
                mismatch_count++;
                $display("[SB FAIL] id=%0d expected=0x%0h actual=0x%0h",
                         id, expected_pool[id], actual_pool[id]);
            end

            // ----------------------------------------------
            // Remove both entries — they're accounted for
            // ----------------------------------------------
            expected_pool.delete(id);
            actual_pool.delete(id);
        end
    endfunction

    // ------------------------------------------------------
    // REPORT — call at end of test
    // ------------------------------------------------------
    function void report();
        pending_expected = expected_pool.num();

        $display("\n========== SCOREBOARD REPORT ==========");
        $display(" Matched:         %0d", matched_count);
        $display(" Mismatched:      %0d", mismatch_count);
        $display(" Pending expect:  %0d", pending_expected);
        $display(" Unexpected actual: %0d", actual_pool.num());

        if (mismatch_count > 0)
            $display("[FAIL] %0d mismatches", mismatch_count);
        else if (pending_expected > 0)
            $display("[FAIL] %0d expected items never arrived",
                     pending_expected);
        else if (actual_pool.num() > 0)
            $display("[FAIL] %0d unexpected actual items",
                     actual_pool.num());
        else
            $display("[PASS] All transactions matched");

        $display("=======================================\n");
    endfunction

endclass


// ============================================================
// TESTBENCH
// ============================================================
module day027_generic_scoreboard_tb;

    // ------------------------------------------------------
    // Scoreboard specialized for 32-bit values
    // ------------------------------------------------------
    generic_scoreboard #(bit [31:0]) sb;

    initial begin
        $display("=== Generic scoreboard ===");
        sb = new();

        // ------------------------------------------------------
        // Golden channel (expected)
        // ------------------------------------------------------
        sb.write_expected(1, 32'hA5A5_5555);
        sb.write_expected(2, 32'h1234_5678);

        // ------------------------------------------------------
        // Actual channel (from monitor)
        // ------------------------------------------------------
        sb.write_actual(1, 32'hA5A5_5555);   // match
        sb.write_actual(2, 32'h9999_9999);   // mismatch
        sb.write_actual(3, 32'hCCCC_CCCC);   // unexpected

        // ------------------------------------------------------
        // Report
        // ------------------------------------------------------
        sb.report();
    end

endmodule  

