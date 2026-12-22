// ============================================================================
// Day 53 — UVM TLM FIFOs
// ============================================================================
// Core lesson: uvm_tlm_fifo is a bounded or unbounded queue with
// put/get/peek ports and size()/used()/is_empty()/is_full() introspection.
//
// Two FIFOs:
//   bounded_fifo   : size=4   → put() blocks when full
//   unbounded_fifo : size=0   → put() never blocks (infinite capacity)
//
// One producer, one consumer, one env with occupancy tracking + accounting.
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package dma_tlm_fifo_pkg;
import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // Transaction — static ID counter + convert2string for logging
    // -----------------------------------------------------------------------
    class dma_txn extends uvm_sequence_item;
        static int unsigned next_id = 1;
        int unsigned        txn_id;
        rand bit [2:0]      channel;
        rand bit [31:0]     src_addr, dst_addr;
        rand int unsigned   length;

        `uvm_object_utils_begin(dma_txn)
            `uvm_field_int(txn_id,   UVM_ALL_ON)
            `uvm_field_int(channel,  UVM_ALL_ON)
            `uvm_field_int(src_addr, UVM_ALL_ON)
            `uvm_field_int(dst_addr, UVM_ALL_ON)
            `uvm_field_int(length,   UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_txn");
            super.new(name);
            txn_id = next_id++;
        endfunction

        function string convert2string();
            return $sformatf("[ID:%0d | CH:%0d | SRC:0x%08h->DST:0x%08h | LEN:%0d]",
                             txn_id, channel, src_addr, dst_addr, length);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // Producer — drives bounded + unbounded FIFOs
    // -----------------------------------------------------------------------
    class dma_producer extends uvm_component;
        `uvm_component_utils(dma_producer)

        uvm_put_port #(dma_txn) put_port;       // bounded
        uvm_put_port #(dma_txn) unb_put_port;   // unbounded

        int unsigned inserted_ids[$];
        int unsigned unb_inserted_ids[$];
        int unsigned rejected_puts = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            put_port     = new("put_port",     this);
            unb_put_port = new("unb_put_port", this);
        endfunction

        function dma_txn make_txn();
            dma_txn t = dma_txn::type_id::create("t");
            if (!t.randomize() with { length inside {[8:64]}; })
                `uvm_fatal("RAND", "producer randomize failed")
            return t;
        endfunction

        task run_phase(uvm_phase phase);
            dma_txn t;
            phase.raise_objection(this);

            // ---- PART A: bounded FIFO (capacity 4) ----
            `uvm_info("PROD", "=== STEP 1: fill bounded FIFO (4 items) ===", UVM_LOW)
            repeat (4) begin
                t = make_txn();
                if (put_port.try_put(t)) begin
                    inserted_ids.push_back(t.txn_id);
                    `uvm_info("PROD", $sformatf("try_put OK: %s", t.convert2string()), UVM_LOW)
                end
            end

            `uvm_info("PROD", "=== STEP 2: FIFO-FULL, try_put fails ===", UVM_LOW)
            t = make_txn();
            if (!put_port.try_put(t)) begin
                rejected_puts++;
                `uvm_info("PROD", $sformatf("try_put FAIL as expected: %s", t.convert2string()), UVM_LOW)
            end

            `uvm_info("PROD", "=== STEP 3: FIFO-FULL, blocking put stalls ===", UVM_LOW)
            t = make_txn();
            `uvm_info("PROD", $sformatf("blocking put for %s (will stall)", t.convert2string()), UVM_LOW)
            put_port.put(t);   // blocks until consumer pops
            inserted_ids.push_back(t.txn_id);
            `uvm_info("PROD", $sformatf("blocking put UNBLOCKED: %s", t.convert2string()), UVM_LOW)

            // Delayed push to unblock consumer's blocking peek/get
            #30ns;
            `uvm_info("PROD", "=== STEP 6: push delayed item to unblock consumer ===", UVM_LOW)
            t = make_txn();
            put_port.put(t);
            inserted_ids.push_back(t.txn_id);
            `uvm_info("PROD", $sformatf("pushed delayed %s", t.convert2string()), UVM_LOW)

            // ---- PART B: unbounded FIFO (size=0) ----
            `uvm_info("PROD", "=== STEP 7: push 8 items into unbounded FIFO ===", UVM_LOW)
            repeat (8) begin
                t = make_txn();
                if (!unb_put_port.try_put(t))
                    `uvm_fatal("UNB", "unbounded try_put failed")
                unb_inserted_ids.push_back(t.txn_id);
            end
            `uvm_info("PROD", "8 items pushed to unbounded FIFO without blocking", UVM_LOW)

            phase.drop_objection(this);
        endtask
    endclass


    // -----------------------------------------------------------------------
    // Consumer — uses uvm_get_peek_port (get + peek + try_*)
    // -----------------------------------------------------------------------
    class dma_consumer extends uvm_component;
        `uvm_component_utils(dma_consumer)

        uvm_get_peek_port #(dma_txn) get_peek_port;       // bounded
        uvm_get_peek_port #(dma_txn) unb_get_peek_port;   // unbounded

        int unsigned removed_ids[$];
        int unsigned unb_removed_ids[$];
        int unsigned rejected_gets = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            get_peek_port     = new("get_peek_port",     this);
            unb_get_peek_port = new("unb_get_peek_port", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_txn t_peek, t_get;
            phase.raise_objection(this);

            // Let producer fill the bounded FIFO and stall on its 5th item
            #20ns;

            // try_peek — non-blocking, does not remove
            `uvm_info("CONS", "=== STEP 3: try_peek then blocking get ===", UVM_LOW)
            if (get_peek_port.try_peek(t_peek))
                `uvm_info("CONS", $sformatf("try_peek: %s", t_peek.convert2string()), UVM_LOW)

            // blocking get — pops head, unblocks producer
            get_peek_port.get(t_get);
            removed_ids.push_back(t_get.txn_id);
            `uvm_info("CONS", $sformatf("get: %s (peek match=%0b)",
                      t_get.convert2string(), t_peek.txn_id == t_get.txn_id), UVM_LOW)

            // Drain remaining with try_get
            #5ns;
            `uvm_info("CONS", "=== STEP 4: drain bounded FIFO with try_get ===", UVM_LOW)
            while (get_peek_port.try_get(t_get)) begin
                removed_ids.push_back(t_get.txn_id);
                `uvm_info("CONS", $sformatf("try_get: %s", t_get.convert2string()), UVM_LOW)
            end

            // FIFO-empty behavior
            `uvm_info("CONS", "=== STEP 5: FIFO-EMPTY, try_get/try_peek return null ===", UVM_LOW)
            if (!get_peek_port.try_get(t_get) && t_get == null)
                rejected_gets++;
            if (!get_peek_port.try_peek(t_peek) && t_peek == null)
                `uvm_info("CONS", "try_peek returned null as expected", UVM_LOW)

            // Blocking peek then get on empty FIFO
            `uvm_info("CONS", "=== STEP 6: blocking peek then get on EMPTY FIFO ===", UVM_LOW)
            get_peek_port.peek(t_peek);   // blocks until producer's #30ns push
            `uvm_info("CONS", $sformatf("blocking peek UNBLOCKED: %s", t_peek.convert2string()), UVM_LOW)
            get_peek_port.get(t_get);
            removed_ids.push_back(t_get.txn_id);
            `uvm_info("CONS", $sformatf("blocking get removed peeked: %s", t_get.convert2string()), UVM_LOW)

            // Drain unbounded FIFO
            #5ns;
            `uvm_info("CONS", "=== STEP 7: drain unbounded FIFO ===", UVM_LOW)
            while (unb_get_peek_port.try_get(t_get))
                unb_removed_ids.push_back(t_get.txn_id);
            `uvm_info("CONS", $sformatf("drained %0d from unbounded",
                      unb_removed_ids.size()), UVM_LOW)

            phase.drop_objection(this);
        endtask
    endclass


    // -----------------------------------------------------------------------
    // Environment — two FIFOs, occupancy timeline, accounting
    // -----------------------------------------------------------------------
    class dma_tlm_fifo_env extends uvm_env;
        `uvm_component_utils(dma_tlm_fifo_env)

        dma_producer           prod;
        dma_consumer           cons;
        uvm_tlm_fifo #(dma_txn) bounded_fifo;
        uvm_tlm_fifo #(dma_txn) unbounded_fifo;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            prod = dma_producer::type_id::create("prod", this);
            cons = dma_consumer::type_id::create("cons", this);
            // size=4 → bounded; size=0 → unbounded (infinite capacity)
            bounded_fifo   = new("bounded_fifo",   this, 4);
            unbounded_fifo = new("unbounded_fifo", this, 0);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            prod.put_port.connect(bounded_fifo.put_export);
            cons.get_peek_port.connect(bounded_fifo.get_peek_export);
            prod.unb_put_port.connect(unbounded_fifo.put_export);
            cons.unb_get_peek_port.connect(unbounded_fifo.get_peek_export);
        endfunction

        // Occupancy timeline — timestamps tied to producer/consumer delays:
        //   @1ns  : just after start, bounded FIFO filling
        //   @25ns : consumer has started (#20ns) and is draining
        //   @51ns : producer pushed delayed item at #30ns + #20ns consumer
        task run_phase(uvm_phase phase);
            `uvm_info("OCC", $sformatf("bounded   size()=%0d initial used()=%0d",
                      bounded_fifo.size(),   bounded_fifo.used()), UVM_LOW)
            `uvm_info("OCC", $sformatf("unbounded size()=%0d (0=infinite) initial used()=%0d",
                      unbounded_fifo.size(), unbounded_fifo.used()), UVM_LOW)

            #1ns;
            `uvm_info("OCC", $sformatf("@1ns  bounded used()=%0d/%0d is_full=%0b",
                      bounded_fifo.used(), bounded_fifo.size(),
                      bounded_fifo.is_full()), UVM_LOW)
            #24ns;   // @25ns
            `uvm_info("OCC", $sformatf("@25ns bounded used()=%0d/%0d is_empty=%0b",
                      bounded_fifo.used(), bounded_fifo.size(),
                      bounded_fifo.is_empty()), UVM_LOW)
            #26ns;   // @51ns
            `uvm_info("OCC", $sformatf("@51ns unbounded used()=%0d/%0d",
                      unbounded_fifo.used(), unbounded_fifo.size()), UVM_LOW)
        endtask

        // End-of-test accounting: inserted IDs == removed IDs, both FIFOs empty
        function void check_phase(uvm_phase phase);
            super.check_phase(phase);

            `uvm_info("ACCT", "================ TRANSACTION ACCOUNTING ================", UVM_LOW)
            `uvm_info("ACCT", $sformatf("bounded   inserted=%p removed=%p final used()=%0d",
                      prod.inserted_ids, cons.removed_ids, bounded_fifo.used()), UVM_LOW)
            `uvm_info("ACCT", $sformatf("bounded   rejects: try_put=%0d try_get=%0d",
                      prod.rejected_puts, cons.rejected_gets), UVM_LOW)
            `uvm_info("ACCT", $sformatf("unbounded inserted=%p removed=%p final used()=%0d",
                      prod.unb_inserted_ids, cons.unb_removed_ids, unbounded_fifo.used()), UVM_LOW)

            if (prod.inserted_ids != cons.removed_ids || bounded_fifo.used() != 0)
                `uvm_error("ACCT", "BOUNDED FIFO ACCOUNTING MISMATCH")
            else if (prod.unb_inserted_ids != cons.unb_removed_ids || unbounded_fifo.used() != 0)
                `uvm_error("ACCT", "UNBOUNDED FIFO ACCOUNTING MISMATCH")
            else
                `uvm_info("ACCT", "PASS: every accepted transaction received exactly once", UVM_LOW)

            `uvm_info("ACCT", "=======================================================", UVM_LOW)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // Test
    // -----------------------------------------------------------------------
    class dma_tlm_fifo_test extends uvm_test;
        `uvm_component_utils(dma_tlm_fifo_test)
        dma_tlm_fifo_env env;

        function new(string name = "dma_tlm_fifo_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_tlm_fifo_env::type_id::create("env", this);
        endfunction
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import dma_tlm_fifo_pkg::*;
    initial begin
        run_test("dma_tlm_fifo_test");
    end
endmodule
