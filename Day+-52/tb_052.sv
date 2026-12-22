// ============================================================================
// Day 52 — Blocking and Non-Blocking TLM Interfaces
// ============================================================================
// Core lesson: ONE uvm_put_imp + uvm_get_imp pair exposes SIX methods:
//
//   PUT side:
//     put()      — BLOCKING. Waits until the queue has space.
//     try_put()  — NON-BLOCKING. Returns 1 (success) or 0 (full).
//     can_put()  — STATUS. Returns 1 if a put would succeed now.
//
//   GET side:
//     get()      — BLOCKING. Waits until an item is available.
//     try_get()  — NON-BLOCKING. Returns 1 (success) or 0 (empty).
//     can_get()  — STATUS. Returns 1 if a get would succeed now.
//
// Producer/consumer pattern:
//   if (can_put()) try_put(t); else blocking_put(t);
//   if (can_get()) try_get(t); else blocking_get(t);
//
// Blocking behavior is only visible with $time on every provider log.
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"
import uvm_pkg::*;

// ---------------------------------------------------------------------------
// Transaction (static ID for accounting)
// ---------------------------------------------------------------------------
class dma_txn extends uvm_sequence_item;
    static int      next_id = 1;
    int             txn_id;
    rand bit [1:0]  channel;
    rand bit [31:0] src_addr;
    rand bit [31:0] dst_addr;
    rand bit [7:0]  length;

    constraint c_length { length inside {[1:64]}; }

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
        return $sformatf("[ID:%0d] CH:%0d SRC:0x%08h DST:0x%08h LEN:%0d",
                         txn_id, channel, src_addr, dst_addr, length);
    endfunction
endclass


// ---------------------------------------------------------------------------
// Provider — all six blocking/non-blocking methods
// ---------------------------------------------------------------------------
class dma_tlm_provider extends uvm_component;
    `uvm_component_utils(dma_tlm_provider)

    uvm_put_imp #(dma_txn, dma_tlm_provider) put_imp;
    uvm_get_imp #(dma_txn, dma_tlm_provider) get_imp;

    localparam int MAX_DEPTH = 2;
    mailbox #(dma_txn) q;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        put_imp = new("put_imp", this);
        get_imp = new("get_imp", this);
        q = new(MAX_DEPTH);
    endfunction

    function bit can_put();
        return (q.num() < MAX_DEPTH);
    endfunction

    function bit try_put(dma_txn tr);
        bit status;
        status = q.try_put(tr);
        if (status)
            `uvm_info("PROVIDER", $sformatf("@%0t try_put OK  q=%0d %s",
                      $time, q.num(), tr.convert2string()), UVM_MEDIUM)
        else
            `uvm_info("PROVIDER", $sformatf("@%0t try_put FAIL q=full %s",
                      $time, tr.convert2string()), UVM_MEDIUM)
        return status;
    endfunction

    task put(dma_txn tr);
        if (!can_put())
            `uvm_info("PROVIDER", $sformatf("@%0t put() BLOCKS %s",
                      $time, tr.convert2string()), UVM_MEDIUM)
        q.put(tr);
        `uvm_info("PROVIDER", $sformatf("@%0t put() OK    q=%0d %s",
                  $time, q.num(), tr.convert2string()), UVM_MEDIUM)
    endtask

    function bit can_get();
        return (q.num() > 0);
    endfunction

    function bit try_get(output dma_txn tr);
        bit status;
        status = q.try_get(tr);
        if (status)
            `uvm_info("PROVIDER", $sformatf("@%0t try_get OK  q=%0d %s",
                      $time, q.num(), tr.convert2string()), UVM_MEDIUM)
        else begin
            tr = null;
            `uvm_info("PROVIDER", $sformatf("@%0t try_get FAIL q=empty", $time),
                      UVM_MEDIUM)
        end
        return status;
    endfunction

    task get(output dma_txn tr);
        if (!can_get())
            `uvm_info("PROVIDER", $sformatf("@%0t get() BLOCKS", $time), UVM_MEDIUM)
        q.get(tr);
        `uvm_info("PROVIDER", $sformatf("@%0t get() OK    q=%0d %s",
                  $time, q.num(), tr.convert2string()), UVM_MEDIUM)
    endtask
endclass


// ---------------------------------------------------------------------------
// Producer — decision tree: try_put → try_put → try_put → blocking put
// ---------------------------------------------------------------------------
class dma_producer extends uvm_component;
    `uvm_component_utils(dma_producer)
    uvm_put_port #(dma_txn) put_port;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        put_port = new("put_port", this);
    endfunction

    task run_phase(uvm_phase phase);
        dma_txn tr;
        bit status;
        phase.raise_objection(this);
        `uvm_info("PRODUCER", $sformatf("@%0t START", $time), UVM_LOW)

        // TX1: try_put (queue empty → succeeds)
        tr = dma_txn::type_id::create("tr1");
        if (!tr.randomize()) `uvm_fatal("RAND", "tr1")
        status = put_port.try_put(tr);
        `uvm_info("PRODUCER", $sformatf("@%0t TX1 try_put -> %0d %s",
                  $time, status, tr.convert2string()), UVM_LOW)

        // TX2: try_put (queue has 1 slot → succeeds)
        tr = dma_txn::type_id::create("tr2");
        if (!tr.randomize()) `uvm_fatal("RAND", "tr2")
        status = put_port.try_put(tr);
        `uvm_info("PRODUCER", $sformatf("@%0t TX2 try_put -> %0d %s",
                  $time, status, tr.convert2string()), UVM_LOW)

        // TX3: queue full → try_put fails, then blocking put waits
        tr = dma_txn::type_id::create("tr3");
        if (!tr.randomize()) `uvm_fatal("RAND", "tr3")
        status = put_port.try_put(tr);
        `uvm_info("PRODUCER", $sformatf("@%0t TX3 try_put -> %0d (expected fail)",
                  $time, status), UVM_LOW)
        `uvm_info("PRODUCER", $sformatf("@%0t TX3 blocking put...", $time), UVM_LOW)
        put_port.put(tr);
        `uvm_info("PRODUCER", $sformatf("@%0t TX3 blocking put done", $time), UVM_LOW)

        `uvm_info("PRODUCER", $sformatf("@%0t DONE", $time), UVM_LOW)
        phase.drop_objection(this);
    endtask
endclass


// ---------------------------------------------------------------------------
// Consumer — decision tree: try_get → blocking get → blocking get
// ---------------------------------------------------------------------------
class dma_consumer extends uvm_component;
    `uvm_component_utils(dma_consumer)
    uvm_get_port #(dma_txn) get_port;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        get_port = new("get_port", this);
    endfunction

    task run_phase(uvm_phase phase);
        dma_txn tr;
        bit status;
        phase.raise_objection(this);

        #10ns;   // let producer fill the queue first
        `uvm_info("CONSUMER", $sformatf("@%0t START (queue pre-filled)", $time), UVM_LOW)

        // Non-blocking get (queue has 2 → succeeds)
        status = get_port.try_get(tr);
        `uvm_info("CONSUMER", $sformatf("@%0t try_get -> %0d %s",
                  $time, status, tr.convert2string()), UVM_LOW)

        // Blocking get (queue has 1 → succeeds)
        get_port.get(tr);
        `uvm_info("CONSUMER", $sformatf("@%0t get() %s",
                  $time, tr.convert2string()), UVM_LOW)

        // Blocking get (queue empty → blocks until producer's put)
        `uvm_info("CONSUMER", $sformatf("@%0t next get() will block", $time), UVM_LOW)
        get_port.get(tr);
        `uvm_info("CONSUMER", $sformatf("@%0t get() %s",
                  $time, tr.convert2string()), UVM_LOW)

        `uvm_info("CONSUMER", $sformatf("@%0t DONE", $time), UVM_LOW)
        phase.drop_objection(this);
    endtask
endclass


// ---------------------------------------------------------------------------
// Environment
// ---------------------------------------------------------------------------
class dma_tlm_env extends uvm_env;
    `uvm_component_utils(dma_tlm_env)
    dma_tlm_provider provider;
    dma_producer     producer;
    dma_consumer     consumer;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        provider = dma_tlm_provider::type_id::create("provider", this);
        producer = dma_producer::type_id::create("producer", this);
        consumer = dma_consumer::type_id::create("consumer", this);
    endfunction

    function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        producer.put_port.connect(provider.put_imp);
        consumer.get_port.connect(provider.get_imp);
    endfunction
endclass


// ---------------------------------------------------------------------------
// Test + Top
// ---------------------------------------------------------------------------
class dma_tlm_test extends uvm_test;
    `uvm_component_utils(dma_tlm_test)
    dma_tlm_env env;
    function new(string name = "dma_tlm_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction
    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        env = dma_tlm_env::type_id::create("env", this);
    endfunction
endclass

module tb_top;
    import uvm_pkg::*;
    initial begin
        run_test("dma_tlm_test");
    end
endmodule
