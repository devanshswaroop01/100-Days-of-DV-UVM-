// ============================================================================
// Day 69 — UVM RAL Sequences and Register Verification
// ============================================================================
// Core lesson: RAL has BUILT-IN sequences for common register tests, and
// you can write CUSTOM uvm_reg_sequence classes for application-specific tests.
//
// Built-in sequences (subclass to name them):
//   uvm_reg_hw_reset_seq   — verify reset values
//   uvm_reg_access_seq     — write 1/0, read back, verify
//   uvm_reg_bit_bash_seq   — walking 1s/0s per bit
//
// Custom sequences extend uvm_reg_sequence, which:
//   - has a `model` handle (uvm_reg_block)
//   - uses start(null) — RAL map's set_sequencer provides the sequencer
//   - lets you call reg.write/read(...) directly
//
// Test order (matters):
//   1. reset_seq    — verify reset values
//   2. smoke_seq    — write + read all registers
//   3. field_seq    — field-level: 8 modes, reserved bits
//   4. STATUS protection
//   5. mirror_seq   — UVM_CHECK against DUT
//   6. access_seq   — 1/0 pattern
//   7. bitbash_seq  — walking 1s/0s
//   8. invalid addr — PSLVERR
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

// ---------------------------------------------------------------------------
// Interfaces + APB infrastructure (shared with Day 68)
// ---------------------------------------------------------------------------
interface apb_if(input logic PCLK);
    logic        PRESETn, PSEL, PENABLE, PWRITE;
    logic [31:0] PADDR, PWDATA, PRDATA;
    logic        PREADY, PSLVERR;

    clocking drv_cb @(negedge PCLK);
        output PSEL, PENABLE, PWRITE, PADDR, PWDATA;
        input  PREADY, PRDATA, PSLVERR;
    endclocking
    clocking mon_cb @(posedge PCLK);
        input PRESETn, PSEL, PENABLE, PWRITE, PADDR, PWDATA,
              PRDATA, PREADY, PSLVERR;
    endclocking
endinterface


package dma_ral_pkg;
    import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // APB transaction / sequencer / driver / monitor / agent
    // -----------------------------------------------------------------------
    class apb_transaction extends uvm_sequence_item;
        rand bit [31:0] addr;
        rand bit [31:0] data;
        rand bit        write;
        bit             slverr;
        `uvm_object_utils_begin(apb_transaction)
            `uvm_field_int(addr,   UVM_ALL_ON)
            `uvm_field_int(data,   UVM_ALL_ON)
            `uvm_field_int(write,  UVM_ALL_ON)
            `uvm_field_int(slverr, UVM_ALL_ON)
        `uvm_object_utils_end
        function new(string name = "apb_transaction"); super.new(name); endfunction
    endclass

    class apb_sequencer extends uvm_sequencer #(apb_transaction);
        `uvm_component_utils(apb_sequencer)
        function new(string name, uvm_component parent); super.new(name, parent); endfunction
    endclass

    class apb_driver extends uvm_driver #(apb_transaction);
        `uvm_component_utils(apb_driver)
        virtual apb_if vif;
        function new(string name, uvm_component parent); super.new(name, parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual apb_if)::get(this, "", "vif", vif))
                `uvm_fatal("APB_DRV", "vif missing")
        endfunction
        task run_phase(uvm_phase phase);
            apb_transaction tr;
            vif.drv_cb.PSEL <= 0; vif.drv_cb.PENABLE <= 0;
            vif.drv_cb.PWRITE <= 0; vif.drv_cb.PADDR <= 0; vif.drv_cb.PWDATA <= 0;
            wait (vif.PRESETn === 1);
            forever begin
                seq_item_port.get_next_item(tr);
                @(vif.drv_cb);
                vif.drv_cb.PSEL <= 1; vif.drv_cb.PENABLE <= 0;
                vif.drv_cb.PWRITE <= tr.write;
                vif.drv_cb.PADDR <= tr.addr; vif.drv_cb.PWDATA <= tr.data;
                @(vif.drv_cb);
                vif.drv_cb.PENABLE <= 1;
                do @(posedge vif.PCLK); while (vif.PREADY !== 1);
                if (!tr.write) tr.data = vif.PRDATA;
                tr.slverr = vif.PSLVERR;
                @(vif.drv_cb);
                vif.drv_cb.PSEL <= 0; vif.drv_cb.PENABLE <= 0;
                seq_item_port.item_done();
            end
        endtask
    endclass

    class apb_monitor extends uvm_component;
        `uvm_component_utils(apb_monitor)
        virtual apb_if vif;
        uvm_analysis_port #(apb_transaction) ap;
        function new(string name, uvm_component parent);
            super.new(name, parent);
            ap = new("ap", this);
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual apb_if)::get(this, "", "vif", vif))
                `uvm_fatal("APB_MON", "vif missing")
        endfunction
        task run_phase(uvm_phase phase);
            apb_transaction tr;
            forever begin
                @(vif.mon_cb);
                if (vif.mon_cb.PRESETn !== 1) continue;
                if (vif.mon_cb.PSEL === 1 && vif.mon_cb.PENABLE === 1 &&
                    vif.mon_cb.PREADY === 1) begin
                    tr = apb_transaction::type_id::create("tr");
                    tr.addr   = vif.mon_cb.PADDR;
                    tr.write  = vif.mon_cb.PWRITE;
                    tr.slverr = vif.mon_cb.PSLVERR;
                    tr.data   = tr.write ? vif.mon_cb.PWDATA : vif.mon_cb.PRDATA;
                    ap.write(tr);
                end
            end
        endtask
    endclass

    class apb_agent extends uvm_agent;
        `uvm_component_utils(apb_agent)
        virtual apb_if vif;
        apb_sequencer sequencer;
        apb_driver    driver;
        apb_monitor   monitor;
        function new(string name, uvm_component parent); super.new(name, parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual apb_if)::get(this, "", "vif", vif))
                `uvm_fatal("APB_AGENT", "vif missing")
            monitor = apb_monitor::type_id::create("monitor", this);
            uvm_config_db#(virtual apb_if)::set(this, "monitor", "vif", vif);
            if (is_active == UVM_ACTIVE) begin
                sequencer = apb_sequencer::type_id::create("sequencer", this);
                driver    = apb_driver::type_id::create("driver", this);
                uvm_config_db#(virtual apb_if)::set(this, "driver", "vif", vif);
            end
        endfunction
        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            if (is_active == UVM_ACTIVE)
                driver.seq_item_port.connect(sequencer.seq_item_export);
        endfunction
    endclass

    // -----------------------------------------------------------------------
    // RAL adapter
    // -----------------------------------------------------------------------
    class dma_apb_adapter extends uvm_reg_adapter;
        `uvm_object_utils(dma_apb_adapter)
        function new(string name = "dma_apb_adapter");
            super.new(name);
            supports_byte_enable = 0;
            provides_responses   = 0;
        endfunction
        virtual function uvm_sequence_item reg2bus(const ref uvm_reg_bus_op rw);
            apb_transaction tr = apb_transaction::type_id::create("tr");
            tr.addr = rw.addr; tr.data = rw.data;
            tr.write = (rw.kind == UVM_WRITE);
            return tr;
        endfunction
        virtual function void bus2reg(uvm_sequence_item bus_item, ref uvm_reg_bus_op rw);
            apb_transaction tr;
            if (!$cast(tr, bus_item))
                `uvm_fatal("APB_ADAPTER", "cast failed")
            rw.addr = tr.addr; rw.data = tr.data;
            rw.kind = tr.write ? UVM_WRITE : UVM_READ;
            rw.byte_en = '1;
            rw.status = tr.slverr ? UVM_NOT_OK : UVM_IS_OK;
        endfunction
    endclass

    // -----------------------------------------------------------------------
    // Register model (6 registers, base 0x4000_0000)
    // -----------------------------------------------------------------------
    class dma_control_reg extends uvm_reg;
        `uvm_object_utils(dma_control_reg)
        rand uvm_reg_field enable, irq_enable, mode, priority1;
             uvm_reg_field reserved;
        function new(string name = "dma_control_reg");
            super.new(name, 32, UVM_NO_COVERAGE);
        endfunction
        virtual function void build();
            enable     = uvm_reg_field::type_id::create("enable");
            irq_enable = uvm_reg_field::type_id::create("irq_enable");
            mode       = uvm_reg_field::type_id::create("mode");
            priority1   = uvm_reg_field::type_id::create("priority");
            reserved   = uvm_reg_field::type_id::create("reserved");
            enable.configure(    this, 1,  0, "RW", 0, 0, 1, 1, 0);
            irq_enable.configure(this, 1,  1, "RW", 0, 0, 1, 1, 0);
            mode.configure(      this, 3,  2, "RW", 0, 0, 1, 1, 0);
            priority1.configure(  this, 4,  5, "RW", 0, 0, 1, 1, 0);
            reserved.configure(  this, 23, 9, "RO", 0, 0, 1, 0, 0);
        endfunction
    endclass

    class dma_status_reg extends uvm_reg;
        `uvm_object_utils(dma_status_reg)
        uvm_reg_field busy, done, error, reserved;
        function new(string name = "dma_status_reg"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
        virtual function void build();
            busy     = uvm_reg_field::type_id::create("busy");
            done     = uvm_reg_field::type_id::create("done");
            error    = uvm_reg_field::type_id::create("error");
            reserved = uvm_reg_field::type_id::create("reserved");
            busy.configure(    this, 1,  0, "RO", 1, 0, 1, 0, 0);
            done.configure(    this, 1,  1, "RO", 1, 0, 1, 0, 0);
            error.configure(   this, 1,  2, "RO", 1, 0, 1, 0, 0);
            reserved.configure(this, 29, 3, "RO", 0, 0, 1, 0, 0);
        endfunction
    endclass

    class dma_src_addr_reg extends uvm_reg;
        `uvm_object_utils(dma_src_addr_reg)
        rand uvm_reg_field src_addr;
        function new(string name = "dma_src_addr_reg"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
        virtual function void build();
            src_addr = uvm_reg_field::type_id::create("src_addr");
            src_addr.configure(this, 32, 0, "RW", 0, 0, 1, 1, 0);
        endfunction
    endclass

    class dma_dst_addr_reg extends uvm_reg;
        `uvm_object_utils(dma_dst_addr_reg)
        rand uvm_reg_field dst_addr;
        function new(string name = "dma_dst_addr_reg"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
        virtual function void build();
            dst_addr = uvm_reg_field::type_id::create("dst_addr");
            dst_addr.configure(this, 32, 0, "RW", 0, 0, 1, 1, 0);
        endfunction
    endclass

    class dma_length_reg extends uvm_reg;
        `uvm_object_utils(dma_length_reg)
        rand uvm_reg_field length;
             uvm_reg_field reserved;
        function new(string name = "dma_length_reg"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
        virtual function void build();
            length   = uvm_reg_field::type_id::create("length");
            reserved = uvm_reg_field::type_id::create("reserved");
            length.configure(  this, 16, 0,  "RW", 0, 0, 1, 1, 0);
            reserved.configure(this, 16, 16, "RO", 0, 0, 1, 0, 0);
        endfunction
    endclass

    class dma_intr_status_reg extends uvm_reg;
        `uvm_object_utils(dma_intr_status_reg)
        uvm_reg_field transfer_done_irq, transfer_err_irq, reserved;
        function new(string name = "dma_intr_status_reg"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
        virtual function void build();
            transfer_done_irq = uvm_reg_field::type_id::create("transfer_done_irq");
            transfer_err_irq  = uvm_reg_field::type_id::create("transfer_err_irq");
            reserved          = uvm_reg_field::type_id::create("reserved");
            transfer_done_irq.configure(this, 1,  0, "RO", 1, 0, 1, 0, 0);
            transfer_err_irq.configure( this, 1,  1, "RO", 1, 0, 1, 0, 0);
            reserved.configure(         this, 30, 2, "RO", 0, 0, 1, 0, 0);
        endfunction
    endclass

    class dma_reg_block extends uvm_reg_block;
        `uvm_object_utils(dma_reg_block)
        rand dma_control_reg     control_reg;
             dma_status_reg      status_reg;
        rand dma_src_addr_reg    src_addr_reg;
        rand dma_dst_addr_reg    dst_addr_reg;
        rand dma_length_reg      length_reg;
             dma_intr_status_reg intr_status_reg;
        uvm_reg_map default_map;
        function new(string name = "dma_reg_block"); super.new(name, UVM_NO_COVERAGE); endfunction
        virtual function void build();
            default_map = create_map("default_map", 32'h4000_0000, 4, UVM_LITTLE_ENDIAN);
            control_reg = dma_control_reg::type_id::create("control_reg");
            control_reg.configure(this); control_reg.build();
            status_reg = dma_status_reg::type_id::create("status_reg");
            status_reg.configure(this); status_reg.build();
            src_addr_reg = dma_src_addr_reg::type_id::create("src_addr_reg");
            src_addr_reg.configure(this); src_addr_reg.build();
            dst_addr_reg = dma_dst_addr_reg::type_id::create("dst_addr_reg");
            dst_addr_reg.configure(this); dst_addr_reg.build();
            length_reg = dma_length_reg::type_id::create("length_reg");
            length_reg.configure(this); length_reg.build();
            intr_status_reg = dma_intr_status_reg::type_id::create("intr_status_reg");
            intr_status_reg.configure(this); intr_status_reg.build();
            default_map.add_reg(control_reg,     'h00, "RW");
            default_map.add_reg(status_reg,      'h04, "RO");
            default_map.add_reg(src_addr_reg,    'h08, "RW");
            default_map.add_reg(dst_addr_reg,    'h0C, "RW");
            default_map.add_reg(length_reg,      'h10, "RW");
            default_map.add_reg(intr_status_reg, 'h14, "RO");
        endfunction
    endclass

    // -----------------------------------------------------------------------
    // Environment
    // -----------------------------------------------------------------------
    class dma_env extends uvm_env;
        `uvm_component_utils(dma_env)
        apb_agent apb_agt;
        dma_reg_block reg_model;
        dma_apb_adapter adapter;
        uvm_reg_predictor #(apb_transaction) predictor;

        function new(string name, uvm_component parent); super.new(name, parent); endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            apb_agt = apb_agent::type_id::create("apb_agent", this);
            reg_model = dma_reg_block::type_id::create("reg_model");
            reg_model.build(); reg_model.lock_model();
            adapter = dma_apb_adapter::type_id::create("adapter");
            predictor = uvm_reg_predictor #(apb_transaction)::type_id::create("predictor", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            reg_model.default_map.set_sequencer(apb_agt.sequencer, adapter);
            reg_model.default_map.set_auto_predict(0);
            predictor.map     = reg_model.default_map;
            predictor.adapter = adapter;
            apb_agt.monitor.ap.connect(predictor.bus_in);
        endfunction
    endclass

endpackage


// ===========================================================================
// Day 69 package: sequences + test
// ===========================================================================
package dma_ral_day69_pkg;
    import uvm_pkg::*;
    import dma_ral_pkg::*;

    // -----------------------------------------------------------------------
    // Custom sequences
    // -----------------------------------------------------------------------
    // Why uvm_reg_sequence instead of uvm_sequence?
    //   - uvm_reg_sequence has a `model` handle (uvm_reg_block)
    //   - start(null) — no sequencer needed; the RAL map's set_sequencer
    //     provides it automatically
    //   - You can call reg.write/read(...) directly — RAL handles the adapter,
    //     driver, and predictor
    class dma_reg_smoke_seq extends uvm_reg_sequence;
        `uvm_object_utils(dma_reg_smoke_seq)
        dma_reg_block model;
        uvm_status_e status;
        uvm_reg_data_t read_data;

        function new(string name = "dma_reg_smoke_seq"); super.new(name); endfunction

        task body();
            `uvm_info("SMOKE_SEQ", "Starting DMA register smoke test", UVM_LOW)

            model.control_reg.write(status, 32'h0000_0003, UVM_FRONTDOOR, model.default_map);
            check_status("CONTROL WRITE");

            model.src_addr_reg.write(status, 32'h1000_0000, UVM_FRONTDOOR, model.default_map);
            check_status("SRC_ADDR WRITE");

            model.dst_addr_reg.write(status, 32'h2000_0000, UVM_FRONTDOOR, model.default_map);
            check_status("DST_ADDR WRITE");

            model.length_reg.write(status, 32'h0000_0040, UVM_FRONTDOOR, model.default_map);
            check_status("LENGTH WRITE");

            model.control_reg.read(status, read_data, UVM_FRONTDOOR, model.default_map);
            check_status("CONTROL READ");
            check_value("CONTROL", read_data, 32'h0000_0003);

            model.src_addr_reg.read(status, read_data, UVM_FRONTDOOR, model.default_map);
            check_status("SRC_ADDR READ");
            check_value("SRC_ADDR", read_data, 32'h1000_0000);

            model.dst_addr_reg.read(status, read_data, UVM_FRONTDOOR, model.default_map);
            check_status("DST_ADDR READ");
            check_value("DST_ADDR", read_data, 32'h2000_0000);

            model.length_reg.read(status, read_data, UVM_FRONTDOOR, model.default_map);
            check_status("LENGTH READ");
            check_value("LENGTH", read_data, 32'h0000_0040);
        endtask

        task check_status(string operation);
            if (status != UVM_IS_OK)
                `uvm_fatal("SMOKE_SEQ", $sformatf("%s failed", operation))
        endtask

        task check_value(string name, uvm_reg_data_t actual, uvm_reg_data_t expected);
            if (actual !== expected)
                `uvm_error("SMOKE_SEQ", $sformatf("%s mismatch exp=%08h act=%08h",
                           name, expected, actual))
            else
                `uvm_info("SMOKE_SEQ", $sformatf("%s PASS value=%08h", name, actual), UVM_LOW)
        endtask
    endclass

    // Field-level: 8 modes + reserved bits
    class dma_field_seq extends uvm_reg_sequence;
        `uvm_object_utils(dma_field_seq)
        dma_reg_block model;
        uvm_status_e status;
        uvm_reg_data_t read_data;

        function new(string name = "dma_field_seq"); super.new(name); endfunction

        task body();
            // ENABLE
            model.control_reg.enable.write(status, 1, UVM_FRONTDOOR, model.default_map);
            check_status("ENABLE WRITE");
            model.control_reg.enable.read(status, read_data, UVM_FRONTDOOR, model.default_map);
            check_status("ENABLE READ");
            if (read_data !== 1) `uvm_error("FIELD_SEQ", "ENABLE mismatch")

            // IRQ_ENABLE
            model.control_reg.irq_enable.write(status, 1, UVM_FRONTDOOR, model.default_map);
            check_status("IRQ WRITE");
            model.control_reg.irq_enable.read(status, read_data, UVM_FRONTDOOR, model.default_map);
            check_status("IRQ READ");
            if (read_data !== 1) `uvm_error("FIELD_SEQ", "IRQ mismatch")

            // MODE: all 8 encodings (3 bits)
            for (int m = 0; m < 8; m++) begin
                model.control_reg.mode.write(status, m, UVM_FRONTDOOR, model.default_map);
                check_status($sformatf("MODE WRITE m=%0d", m));
                model.control_reg.mode.read(status, read_data, UVM_FRONTDOOR, model.default_map);
                check_status($sformatf("MODE READ m=%0d", m));
                if (read_data !== m)
                    `uvm_error("FIELD_SEQ", $sformatf("MODE mismatch m=%0d", m))
                else
                    `uvm_info("FIELD_SEQ", $sformatf("MODE %0d verified", m), UVM_LOW)
            end

            // Reserved bits [31:9] write-protection
            `uvm_info("FIELD_SEQ", "Testing reserved bits [31:9] write-protection", UVM_LOW)
            model.control_reg.write(status, 32'hFFFF_FE00, UVM_FRONTDOOR, model.default_map);
            model.control_reg.read(status, read_data, UVM_FRONTDOOR, model.default_map);
            if ((read_data & 32'hFFFF_FE00) !== 32'h0)
                `uvm_error("FIELD_SEQ", "Reserved bits were modified")
            else
                `uvm_info("FIELD_SEQ", "Reserved bits remained RO", UVM_LOW)
        endtask

        task check_status(string operation);
            if (status != UVM_IS_OK)
                `uvm_fatal("FIELD_SEQ", $sformatf("%s failed", operation))
        endtask
    endclass

    // Custom mirror-check sequence
    class dma_mirror_check_seq extends uvm_reg_sequence;
        `uvm_object_utils(dma_mirror_check_seq)
        dma_reg_block model;
        uvm_status_e status;

        function new(string name = "dma_mirror_check_seq"); super.new(name); endfunction

        task body();
            uvm_reg regs[$];
            `uvm_info("MIRROR_SEQ", "Starting mirror checks", UVM_LOW)
            model.get_registers(regs);
            foreach (regs[i]) begin
                regs[i].mirror(status, UVM_CHECK, UVM_FRONTDOOR);
                if (status != UVM_IS_OK)
                    `uvm_error("MIRROR_SEQ",
                        $sformatf("mirror failed for %s", regs[i].get_name()))
            end
        endtask
    endclass

    // Built-in subclassed sequences
    class dma_reset_seq   extends uvm_reg_hw_reset_seq;
        `uvm_object_utils(dma_reset_seq)
        function new(string name = "dma_reset_seq"); super.new(name); endfunction
    endclass

    class dma_access_seq  extends uvm_reg_access_seq;
        `uvm_object_utils(dma_access_seq)
        function new(string name = "dma_access_seq"); super.new(name); endfunction
    endclass

    class dma_bitbash_seq extends uvm_reg_bit_bash_seq;
        `uvm_object_utils(dma_bitbash_seq)
        function new(string name = "dma_bitbash_seq"); super.new(name); endfunction
    endclass

    // Invalid-address sequence (raw APB)
    class dma_invalid_addr_seq extends uvm_sequence #(apb_transaction);
        `uvm_object_utils(dma_invalid_addr_seq)
        function new(string name = "dma_invalid_addr_seq"); super.new(name); endfunction

        task body();
            apb_transaction tr = apb_transaction::type_id::create("tr");
            start_item(tr);
            tr.write = 1;
            tr.addr  = 32'h4000_0050;   // unmapped offset
            tr.data  = 32'hDEAD_BEEF;
            finish_item(tr);

            if (tr.slverr)
                `uvm_info("INV_ADDR", "PSLVERR asserted as expected", UVM_LOW)
            else
                `uvm_error("INV_ADDR", "PSLVERR NOT asserted for invalid address")
        endtask
    endclass

    // -----------------------------------------------------------------------
    // Test
    // -----------------------------------------------------------------------
    class dma_ral_day69_test extends uvm_test;
        `uvm_component_utils(dma_ral_day69_test)
        dma_env env;

        function new(string name = "dma_ral_day69_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_reset_seq        reset_seq;
            dma_reg_smoke_seq    smoke_seq;
            dma_field_seq        field_seq;
            dma_mirror_check_seq mirror_seq;
            dma_access_seq       access_seq;
            dma_bitbash_seq      bitbash_seq;
            dma_invalid_addr_seq inv_seq;

            phase.raise_objection(this, "Day 69 RAL suite");

            wait (env.apb_agt.vif.PRESETn === 1'b1);
            env.reg_model.reset();

            // 1. Reset
            reset_seq = dma_reset_seq::type_id::create("reset_seq");
            reset_seq.model = env.reg_model;
            reset_seq.start(null);

            // 2. Smoke
            smoke_seq = dma_reg_smoke_seq::type_id::create("smoke_seq");
            smoke_seq.model = env.reg_model;
            smoke_seq.start(null);

            // 3. Field-level
            field_seq = dma_field_seq::type_id::create("field_seq");
            field_seq.model = env.reg_model;
            field_seq.start(null);

            // 3b. STATUS write-protection
            begin
                uvm_status_e status;
                uvm_reg_data_t st_val;
                `uvm_info("DAY69", "Verifying STATUS write-protection", UVM_LOW)
                env.reg_model.status_reg.write(status, 32'hFFFF_FFFF, UVM_FRONTDOOR, env.reg_model.default_map);
                env.reg_model.status_reg.read(status, st_val, UVM_FRONTDOOR, env.reg_model.default_map);
                if (st_val !== 32'h0)
                    `uvm_error("DAY69", "STATUS was modified!")
                else
                    `uvm_info("DAY69", "STATUS remained unchanged", UVM_LOW)
            end

            // 4. Mirror check
            mirror_seq = dma_mirror_check_seq::type_id::create("mirror_seq");
            mirror_seq.model = env.reg_model;
            mirror_seq.start(null);

            // 5. Access
            access_seq = dma_access_seq::type_id::create("access_seq");
            access_seq.model = env.reg_model;
            access_seq.start(null);

            // 6. Bit-bash
            bitbash_seq = dma_bitbash_seq::type_id::create("bitbash_seq");
            bitbash_seq.model = env.reg_model;
            bitbash_seq.start(null);

            // 7. Invalid-address (PSLVERR)
            inv_seq = dma_invalid_addr_seq::type_id::create("inv_seq");
            inv_seq.start(env.apb_agt.sequencer);

            `uvm_info("DAY69", "All RAL sequences completed", UVM_LOW)
            phase.drop_objection(this, "done");
        endtask
    endclass

endpackage


// ---------------------------------------------------------------------------
// Top-level with APB slave (with wait states + PSLVERR)
// ---------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import dma_ral_pkg::*;
    import dma_ral_day69_pkg::*;

    logic PCLK = 0;
    always #5 PCLK = ~PCLK;

    apb_if apb(PCLK);

    logic [31:0] regs [0:5];
    integer i;
    logic [1:0] wait_cnt;

    wire [31:0] offset = (apb.PADDR >= 32'h4000_0000) ?
                         (apb.PADDR - 32'h4000_0000) : 32'hFFFF_FFFF;

    always_ff @(posedge PCLK or negedge apb.PRESETn) begin
        if (!apb.PRESETn) wait_cnt <= 0;
        else if (apb.PSEL && !apb.PENABLE) wait_cnt <= 2;
        else if (wait_cnt > 0) wait_cnt <= wait_cnt - 1;
    end

    assign apb.PREADY  = (wait_cnt == 0);
    assign apb.PSLVERR = apb.PSEL && (offset > 32'h14);

    always_comb begin
        apb.PRDATA = 32'h0;
        if (offset <= 32'h14 && apb.PADDR[1:0] == 2'b00)
            apb.PRDATA = regs[offset[4:2]];
    end

 
always_ff @(posedge PCLK or negedge apb.PRESETn) begin

    if (!apb.PRESETn) begin

        // Reset all six registers
        for (i = 0; i <= 5; i++)
            regs[i] <= 32'h0000_0000;

    end

    else if (apb.PSEL && apb.PENABLE &&
             apb.PREADY && apb.PWRITE && !apb.PSLVERR) begin

        case (offset)

            // CONTROL: bits [8:0] writable, [31:9] reserved
            32'h00:
                regs[0] <= apb.PWDATA & 32'h0000_01FF;

            // STATUS: read-only
            32'h04:
                regs[1] <= regs[1];

            // SOURCE ADDRESS: all 32 bits writable
            32'h08:
                regs[2] <= apb.PWDATA;

            // DESTINATION ADDRESS: all 32 bits writable
            32'h0C:
                regs[3] <= apb.PWDATA;

            // LENGTH: bits [15:0] writable, [31:16] reserved
            32'h10:
                regs[4] <= apb.PWDATA & 32'h0000_FFFF;

            // INTERRUPT STATUS: read-only
            32'h14:
                regs[5] <= regs[5];

            default:
                // Invalid addresses are handled through PSLVERR.
                // No register update.
                ;

        endcase
    end
end


    initial begin
        apb.PRESETn = 0;
        repeat (4) @(negedge PCLK);
        apb.PRESETn = 1;
    end

    initial begin
        uvm_config_db#(virtual apb_if)::set(null,
            "uvm_test_top.env.apb_agent", "vif", apb);
        run_test("dma_ral_day69_test");
    end
endmodule
