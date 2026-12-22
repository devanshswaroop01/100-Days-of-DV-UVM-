// ============================================================================
// Day 67 — UVM Register Abstraction Layer (RAL) Fundamentals
// ============================================================================
// Model structure: block → map → registers → fields
// Day 67 scope: MODEL STRUCTURE ONLY (no bus access — that's Day 078).
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package day67_reg_pkg;
    import uvm_pkg::*;

    // ========================================================================
    // 1. CONTROL REGISTER — offset 0x00
    // ========================================================================
    // [0]     enable       RW   1b
    // [1]     irq_enable   RW   1b
    // [4:2]   mode         RW   3b
    // [8:5]   priority     RW   4b
    // [31:9]  reserved     RO   23b
    class dma_control_reg extends uvm_reg;
        `uvm_object_utils(dma_control_reg)

        rand uvm_reg_field enable;
        rand uvm_reg_field irq_enable;
        rand uvm_reg_field mode;
        rand uvm_reg_field priority1;   // `priority` is a SV keyword
             uvm_reg_field reserved;

        function new(string name = "dma_control_reg");
            super.new(name, 32, UVM_NO_COVERAGE);   // 32-bit register
        endfunction

        virtual function void build();
            enable     = uvm_reg_field::type_id::create("enable");
            irq_enable = uvm_reg_field::type_id::create("irq_enable");
            mode       = uvm_reg_field::type_id::create("mode");
            priority1  = uvm_reg_field::type_id::create("priority");
            reserved   = uvm_reg_field::type_id::create("reserved");

            // configure(parent, size, lsb, access, volatile,
            //           reset, has_reset, is_rand, indiv_access)
            enable.configure(    this, 1,  0, "RW", 0, 0, 1, 1, 0);
            irq_enable.configure(this, 1,  1, "RW", 0, 0, 1, 1, 0);
            mode.configure(      this, 3,  2, "RW", 0, 0, 1, 1, 0);
            priority1.configure( this, 4,  5, "RW", 0, 0, 1, 1, 0);
            reserved.configure(  this, 23, 9, "RO", 0, 0, 1, 0, 0);
        endfunction
    endclass

    // ========================================================================
    // 2. STATUS REGISTER — offset 0x04 (all RO, volatile)
    // ========================================================================
    // [0]     busy         RO   1b
    // [1]     done         RO   1b
    // [2]     error        RO   1b
    // [31:3]  reserved     RO   29b
    class dma_status_reg extends uvm_reg;
        `uvm_object_utils(dma_status_reg)

        uvm_reg_field busy, done, error, reserved;

        function new(string name = "dma_status_reg");
            super.new(name, 32, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            busy     = uvm_reg_field::type_id::create("busy");
            done     = uvm_reg_field::type_id::create("done");
            error    = uvm_reg_field::type_id::create("error");
            reserved = uvm_reg_field::type_id::create("reserved");

            // volatile=1 → hardware can change these; RAL won't trust mirror
            busy.configure(    this, 1,  0, "RO", 1, 0, 1, 0, 0);
            done.configure(    this, 1,  1, "RO", 1, 0, 1, 0, 0);
            error.configure(   this, 1,  2, "RO", 1, 0, 1, 0, 0);
            reserved.configure(this, 29, 3, "RO", 0, 0, 1, 0, 0);
        endfunction
    endclass

    // ========================================================================
    // 3. SOURCE ADDRESS REGISTER — offset 0x08 (32-bit RW)
    // ========================================================================
    class dma_src_addr_reg extends uvm_reg;
        `uvm_object_utils(dma_src_addr_reg)
        rand uvm_reg_field src_addr;

        function new(string name = "dma_src_addr_reg");
            super.new(name, 32, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            src_addr = uvm_reg_field::type_id::create("src_addr");
            src_addr.configure(this, 32, 0, "RW", 0, 0, 1, 1, 0);
        endfunction
    endclass

    // ========================================================================
    // 4. DESTINATION ADDRESS REGISTER — offset 0x0C (32-bit RW)
    // ========================================================================
    class dma_dst_addr_reg extends uvm_reg;
        `uvm_object_utils(dma_dst_addr_reg)
        rand uvm_reg_field dst_addr;

        function new(string name = "dma_dst_addr_reg");
            super.new(name, 32, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            dst_addr = uvm_reg_field::type_id::create("dst_addr");
            dst_addr.configure(this, 32, 0, "RW", 0, 0, 1, 1, 0);
        endfunction
    endclass

    // ========================================================================
    // 5. LENGTH REGISTER — offset 0x10
    // ========================================================================
    // [15:0]  length       RW   16b
    // [31:16] reserved     RO   16b
    class dma_length_reg extends uvm_reg;
        `uvm_object_utils(dma_length_reg)
        rand uvm_reg_field length;
             uvm_reg_field reserved;

        function new(string name = "dma_length_reg");
            super.new(name, 32, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            length   = uvm_reg_field::type_id::create("length");
            reserved = uvm_reg_field::type_id::create("reserved");

            length.configure(  this, 16, 0,  "RW", 0, 0, 1, 1, 0);
            reserved.configure(this, 16, 16, "RO", 0, 0, 1, 0, 0);
        endfunction
    endclass

    // ========================================================================
    // 6. INTERRUPT STATUS REGISTER — offset 0x14 (all RO, volatile)
    // ========================================================================
    // [0]     transfer_done_irq   RO   1b
    // [1]     transfer_err_irq    RO   1b
    // [31:2]  reserved            RO   30b
    class dma_intr_status_reg extends uvm_reg;
        `uvm_object_utils(dma_intr_status_reg)

        uvm_reg_field transfer_done_irq;
        uvm_reg_field transfer_err_irq;
        uvm_reg_field reserved;

        function new(string name = "dma_intr_status_reg");
            super.new(name, 32, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            transfer_done_irq = uvm_reg_field::type_id::create("transfer_done_irq");
            transfer_err_irq  = uvm_reg_field::type_id::create("transfer_err_irq");
            reserved          = uvm_reg_field::type_id::create("reserved");

            transfer_done_irq.configure(this, 1,  0, "RO", 1, 0, 1, 0, 0);
            transfer_err_irq.configure( this, 1,  1, "RO", 1, 0, 1, 0, 0);
            reserved.configure(         this, 30, 2, "RO", 0, 0, 1, 0, 0);
        endfunction
    endclass

    // ========================================================================
    // 7. DMA REGISTER BLOCK — base 0x4000_0000
    // ========================================================================
    class dma_reg_block extends uvm_reg_block;
        `uvm_object_utils(dma_reg_block)

        rand dma_control_reg     control_reg;
             dma_status_reg      status_reg;
        rand dma_src_addr_reg    src_addr_reg;
        rand dma_dst_addr_reg    dst_addr_reg;
        rand dma_length_reg      length_reg;
             dma_intr_status_reg intr_status_reg;

        uvm_reg_map default_map;

        function new(string name = "dma_reg_block");
            super.new(name, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            // create_map(name, base_addr, n_bytes, endianness)
            default_map = create_map(
                "default_map",
                32'h4000_0000,      // base address
                4,                  // 4 bytes = 32-bit register
                UVM_LITTLE_ENDIAN
            );

            // For each register: create → configure(parent) → build()
            control_reg = dma_control_reg::type_id::create("control_reg");
            control_reg.configure(this);
            control_reg.build();

            status_reg = dma_status_reg::type_id::create("status_reg");
            status_reg.configure(this);
            status_reg.build();

            src_addr_reg = dma_src_addr_reg::type_id::create("src_addr_reg");
            src_addr_reg.configure(this);
            src_addr_reg.build();

            dst_addr_reg = dma_dst_addr_reg::type_id::create("dst_addr_reg");
            dst_addr_reg.configure(this);
            dst_addr_reg.build();

            length_reg = dma_length_reg::type_id::create("length_reg");
            length_reg.configure(this);
            length_reg.build();

            intr_status_reg = dma_intr_status_reg::type_id::create("intr_status_reg");
            intr_status_reg.configure(this);
            intr_status_reg.build();

            // add_reg(register, byte_offset, default_access)
            default_map.add_reg(control_reg,     'h00, "RW");
            default_map.add_reg(status_reg,      'h04, "RO");
            default_map.add_reg(src_addr_reg,    'h08, "RW");
            default_map.add_reg(dst_addr_reg,    'h0C, "RW");
            default_map.add_reg(length_reg,      'h10, "RW");
            default_map.add_reg(intr_status_reg, 'h14, "RO");
        endfunction
    endclass

    // ========================================================================
    // 8. RAL TEST — build, lock, print
    // ========================================================================
    class dma_ral_test extends uvm_test;
        `uvm_component_utils(dma_ral_test)
        dma_reg_block reg_model;

        function new(string name = "dma_ral_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            reg_model = dma_reg_block::type_id::create("reg_model");
            reg_model.build();          // construct registers + map
            reg_model.lock_model();     // freeze structure
            `uvm_info("RAL", "DMA register model constructed + locked", UVM_LOW)
        endfunction

        task run_phase(uvm_phase phase);
            phase.raise_objection(this, "RAL structure test");
            reg_model.print();          // dump model structure
            phase.drop_objection(this, "done");
        endtask
    endclass

endpackage

module tb_top;
    import uvm_pkg::*;
    import day67_reg_pkg::*;
    initial run_test("dma_ral_test");
endmodule
