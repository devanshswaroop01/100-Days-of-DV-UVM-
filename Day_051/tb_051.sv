// ============================================================================
// Day 51 — UVM TLM Fundamentals: Ports, Exports, and Implementations
// ============================================================================
// Core lesson: four TLM connection patterns, one per concept.
//
//   A. Blocking PUT   : port → imp              (direct, 1-to-1)
//   B. Blocking GET   : port → imp              (pull, 1-to-1)
//   C. Analysis fanout: port → 3 subscribers   (broadcast, 1-to-many)
//   D. TLM FIFO       : producer → FIFO → consumer (decoupled)
//   E. Export path    : port → export → imp     (hierarchical)
//
// Rules:
//   - port initiates; export forwards; imp implements.
//   - analysis_port.write() is non-blocking and fans out to all connected subs.
//   - put/get are blocking, 1-to-1.
//   - uvm_tlm_fifo(size) decouples producer and consumer timing.
//     size=0 → unbounded; size>0 → bounded (put blocks when full).
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"
import uvm_pkg::*;

// ---------------------------------------------------------------------------
// Transaction (shared by all demos)
// ---------------------------------------------------------------------------
class dma_txn extends uvm_sequence_item;
    rand bit [2:0]       channel;
    rand bit [31:0]      src_addr;
    rand bit [31:0]      dst_addr;
    rand int unsigned    length;

    `uvm_object_utils_begin(dma_txn)
        `uvm_field_int(channel,  UVM_ALL_ON)
        `uvm_field_int(src_addr, UVM_ALL_ON)
        `uvm_field_int(dst_addr, UVM_ALL_ON)
        `uvm_field_int(length,   UVM_ALL_ON)
    `uvm_object_utils_end

    function new(string name = "dma_txn");
        super.new(name);
    endfunction

    function string convert2string();
        return $sformatf("CH:%0d SRC:0x%08h DST:0x%08h LEN:%0d",
                         channel, src_addr, dst_addr, length);
    endfunction
endclass


// ===========================================================================
// A. BLOCKING PUT — port → imp
// ===========================================================================
class put_producer extends uvm_component;
    `uvm_component_utils(put_producer)
    uvm_blocking_put_port #(dma_txn) put_port;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        put_port = new("put_port", this);
    endfunction

    task run_phase(uvm_phase phase);
        dma_txn txn;
        phase.raise_objection(this);
        repeat (2) begin
            txn = dma_txn::type_id::create("txn");
            if (!txn.randomize() with { length inside {[4:64]}; })
                `uvm_fatal("RAND", "put_producer randomize failed")
            `uvm_info("PUT_PROD", $sformatf("@%0t put: %s",
                      $time, txn.convert2string()), UVM_LOW)
            put_port.put(txn);    // blocks until consumer's put() returns
        end
        phase.drop_objection(this);
    endtask
endclass

class put_consumer extends uvm_component;
    `uvm_component_utils(put_consumer)
    uvm_blocking_put_imp #(dma_txn, put_consumer) put_imp;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        put_imp = new("put_imp", this);
    endfunction

    task put(dma_txn txn);
        #10ns;
        `uvm_info("PUT_CONS", $sformatf("@%0t consumed: %s",
                  $time, txn.convert2string()), UVM_LOW)
    endtask
endclass


// ===========================================================================
// B. BLOCKING GET — port → imp
// ===========================================================================
class get_provider extends uvm_component;
    `uvm_component_utils(get_provider)
    uvm_blocking_get_imp #(dma_txn, get_provider) get_imp;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        get_imp = new("get_imp", this);
    endfunction

    task get(output dma_txn txn);
        #15ns;
        txn = dma_txn::type_id::create("txn");
        if (!txn.randomize() with { channel == 1; length == 16; })
            `uvm_fatal("RAND", "get_provider randomize failed")
        `uvm_info("GET_PROV", $sformatf("@%0t provided: %s",
                  $time, txn.convert2string()), UVM_LOW)
    endtask
endclass

class get_requester extends uvm_component;
    `uvm_component_utils(get_requester)
    uvm_blocking_get_port #(dma_txn) get_port;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        get_port = new("get_port", this);
    endfunction

    task run_phase(uvm_phase phase);
        dma_txn txn;
        phase.raise_objection(this);
        repeat (2) begin
            get_port.get(txn);
            `uvm_info("GET_REQ", $sformatf("@%0t received: %s",
                      $time, txn.convert2string()), UVM_LOW)
        end
        phase.drop_objection(this);
    endtask
endclass


// ===========================================================================
// C. ANALYSIS FANOUT — 1 port → 3 subscribers
// ===========================================================================
class fanout_monitor extends uvm_component;
    `uvm_component_utils(fanout_monitor)
    uvm_analysis_port #(dma_txn) ap;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        ap = new("ap", this);
    endfunction

    task run_phase(uvm_phase phase);
        dma_txn txn;
        phase.raise_objection(this);
        #5ns;
        txn = dma_txn::type_id::create("txn");
        if (!txn.randomize() with { src_addr != dst_addr; length == 32; })
            `uvm_fatal("RAND", "fanout_monitor randomize failed")
        `uvm_info("MON", $sformatf("@%0t broadcast: %s",
                  $time, txn.convert2string()), UVM_LOW)
        ap.write(txn);   // returns immediately; all 3 subscribers get it
        phase.drop_objection(this);
    endtask
endclass

class scb_sub extends uvm_subscriber #(dma_txn);
    `uvm_component_utils(scb_sub)
    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction
    function void write(dma_txn t);
        `uvm_info("SCB", $sformatf("checked: %s", t.convert2string()), UVM_LOW)
    endfunction
endclass

class cov_sub extends uvm_subscriber #(dma_txn);
    `uvm_component_utils(cov_sub)
    dma_txn item;
    covergroup dma_cg;
        cp_channel: coverpoint item.channel;
        cp_length:  coverpoint item.length {
            bins small_xfer = {[1:16]};
            bins large_xfer = {[17:256]};
        }
    endgroup
    function new(string name, uvm_component parent);
        super.new(name, parent);
        dma_cg = new();
    endfunction
    function void write(dma_txn t);
        item = t;
        dma_cg.sample();
        `uvm_info("COV", $sformatf("coverage: %.2f%%",
                  dma_cg.get_inst_coverage()), UVM_LOW)
    endfunction
endclass

class chk_sub extends uvm_subscriber #(dma_txn);
    `uvm_component_utils(chk_sub)
    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction
    function void write(dma_txn t);
        if (t.src_addr == t.dst_addr)
            `uvm_error("CHK", "src == dst")
        else if (t.length == 0)
            `uvm_error("CHK", "zero length")
        else
            `uvm_info("CHK", "protocol OK", UVM_LOW)
    endfunction
endclass


// ===========================================================================
// D. TLM FIFO — producer → FIFO → consumer (decoupled)
// ===========================================================================
class fifo_producer extends uvm_component;
    `uvm_component_utils(fifo_producer)
    uvm_blocking_put_port #(dma_txn) put_port;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        put_port = new("put_port", this);
    endfunction

    task run_phase(uvm_phase phase);
        dma_txn txn;
        phase.raise_objection(this);
        repeat (5) begin
            txn = dma_txn::type_id::create("txn");
            if (!txn.randomize())
                `uvm_fatal("RAND", "fifo_producer randomize failed")
            `uvm_info("FIFO_PROD", $sformatf("@%0t put: %s",
                      $time, txn.convert2string()), UVM_LOW)
            put_port.put(txn);   // returns immediately if FIFO has space
        end
        phase.drop_objection(this);
    endtask
endclass

class fifo_consumer extends uvm_component;
    `uvm_component_utils(fifo_consumer)
    uvm_blocking_get_port #(dma_txn) get_port;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        get_port = new("get_port", this);
    endfunction

    task run_phase(uvm_phase phase);
        dma_txn txn;
        forever begin
            get_port.get(txn);   // blocks until FIFO has an item
            #20ns;               // deliberately slow consumer
            `uvm_info("FIFO_CONS", $sformatf("@%0t get: %s",
                      $time, txn.convert2string()), UVM_LOW)
        end
    endtask
endclass


// ===========================================================================
// E. EXPORT PATH — port → export → imp (hierarchical)
// ===========================================================================
class put_consumer_wrapper extends uvm_component;
    `uvm_component_utils(put_consumer_wrapper)
    uvm_blocking_put_export #(dma_txn) put_export;
    put_consumer inner;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        put_export = new("put_export", this);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        inner = put_consumer::type_id::create("inner", this);
    endfunction

    function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        put_export.connect(inner.put_imp);   // export forwards to imp
    endfunction
endclass


// ===========================================================================
// ENV — wires all five demos
// ===========================================================================
class tlm_env extends uvm_env;
    `uvm_component_utils(tlm_env)

    // A. PUT
    put_producer         a_prod;
    put_consumer         a_cons;

    // B. GET
    get_requester        b_req;
    get_provider         b_prov;

    // C. ANALYSIS fanout
    fanout_monitor       c_mon;
    scb_sub              c_scb;
    cov_sub              c_cov;
    chk_sub              c_chk;

    // D. FIFO
    fifo_producer        d_prod;
    fifo_consumer        d_cons;
    uvm_tlm_fifo #(dma_txn) d_fifo;

    // E. EXPORT path
    put_producer         e_prod;
    put_consumer_wrapper e_wrap;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);

        // A
        a_prod = put_producer::type_id::create("a_prod", this);
        a_cons = put_consumer::type_id::create("a_cons", this);

        // B
        b_req  = get_requester::type_id::create("b_req",  this);
        b_prov = get_provider::type_id::create("b_prov", this);

        // C
        c_mon  = fanout_monitor::type_id::create("c_mon", this);
        c_scb  = scb_sub::type_id::create("c_scb", this);
        c_cov  = cov_sub::type_id::create("c_cov", this);
        c_chk  = chk_sub::type_id::create("c_chk", this);

        // D
        d_prod = fifo_producer::type_id::create("d_prod", this);
        d_cons = fifo_consumer::type_id::create("d_cons", this);
        d_fifo = new("d_fifo", this);

        // E
        e_prod = put_producer::type_id::create("e_prod", this);
        e_wrap = put_consumer_wrapper::type_id::create("e_wrap", this);
    endfunction

    function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        // A: direct port → imp
        a_prod.put_port.connect(a_cons.put_imp);
        // B: direct port → imp
        b_req.get_port.connect(b_prov.get_imp);
        // C: 1-to-3 broadcast
        c_mon.ap.connect(c_scb.analysis_export);
        c_mon.ap.connect(c_cov.analysis_export);
        c_mon.ap.connect(c_chk.analysis_export);
        // D: producer → FIFO → consumer
        d_prod.put_port.connect(d_fifo.put_export);
        d_cons.get_port.connect(d_fifo.get_export);
        // E: port → export → imp
        e_prod.put_port.connect(e_wrap.put_export);
    endfunction
endclass


// ===========================================================================
// TEST
// ===========================================================================
class tlm_test extends uvm_test;
    `uvm_component_utils(tlm_test)
    tlm_env env;

    function new(string name = "tlm_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        env = tlm_env::type_id::create("env", this);
    endfunction
endclass


// ===========================================================================
// TOP
// ===========================================================================
module tb_top;
    initial begin
        run_test("tlm_test");
    end
endmodule
