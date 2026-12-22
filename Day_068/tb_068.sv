// ============================================================================
// Day 68 — UVM RAL Adapter, Predictor, and Frontdoor Access
// ============================================================================
// Core lesson: connect RAL to a real bus (APB) via an adapter, and keep the
// mirror accurate with an explicit predictor.
//
// Three pieces:
//   1. Adapter (dma_apb_adapter): reg2bus + bus2reg
//      - reg2bus: uvm_reg_bus_op → apb_transaction
//      - bus2reg: apb_transaction → uvm_reg_bus_op
//   2. Predictor (uvm_reg_predictor #(apb_transaction)):
//      - observes monitor's analysis port
//      - updates mirror from every observed transaction
//   3. Frontdoor access: reg.write/read(... UVM_FRONTDOOR, map)
//      - goes through the sequencer + adapter + driver
//
// Why set_auto_predict(0) + explicit predictor?
//   - Auto-predict (1): mirror updates only for RAL-initiated reg.write/read.
//     External writes (e.g., from another bus master) leave the mirror stale.
//   - Explicit predictor (0): a uvm_reg_predictor observes EVERY bus
//     transaction via the monitor's analysis port and updates the mirror.
//     External writes are captured.
//
// APB slave extensions:
//   - Wait states (wait_counter → PREADY deasserted 2 cycles)
//   - PSLVERR for addresses > 0x14 from base
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

// ---------------------------------------------------------------------------
// APB interface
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
    // 1. APB transaction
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

        function new(string name = "apb_transaction");
            super.new(name);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 2. APB sequencer / driver / monitor / agent
    // -----------------------------------------------------------------------
    class apb_sequencer extends uvm_sequencer #(apb_transaction);
        `uvm_component_utils(apb_sequencer)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass

    class apb_driver extends uvm_driver #(apb_transaction);
    `uvm_component_utils(apb_driver)
    virtual apb_if vif;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual apb_if)::get(this, "", "vif", vif))
            `uvm_fatal("APB_DRV", "vif missing")
    endfunction

    task run_phase(uvm_phase phase);
        apb_transaction tr;
        int state_phase;

        vif.drv_cb.PSEL <= 0; vif.drv_cb.PENABLE <= 0;
        vif.drv_cb.PWRITE <= 0; vif.drv_cb.PADDR <= 0; vif.drv_cb.PWDATA <= 0;
        wait (vif.PRESETn === 1);

        forever begin
            seq_item_port.get_next_item(tr);

            // ------------------------------------------------------------------
            // SETUP PHASE (cycle 1 of APB transfer)
            // ------------------------------------------------------------------
            @(vif.drv_cb);
            vif.drv_cb.PSEL <= 1; vif.drv_cb.PENABLE <= 0;
            vif.drv_cb.PWRITE <= tr.write;
            vif.drv_cb.PADDR <= tr.addr; vif.drv_cb.PWDATA <= tr.data;

            `uvm_info("APB_DRV",
                $sformatf(
                    "[SETUP]  t=%0t  PSEL=1 PENABLE=0 PWRITE=%0d  PADDR=0x%08h  PWDATA=0x%08h  (byte0=0x%02h byte1=0x%02h byte2=0x%02h byte3=0x%02h)",
                    $time, tr.write, tr.addr, tr.data,
                    tr.data[7:0], tr.data[15:8], tr.data[23:16], tr.data[31:24]),
                UVM_MEDIUM)

            // ------------------------------------------------------------------
            // ACCESS PHASE (cycle 2 of APB transfer)
            // ------------------------------------------------------------------
            @(vif.drv_cb);
            vif.drv_cb.PENABLE <= 1;

            `uvm_info("APB_DRV",
                $sformatf(
                    "[ACCESS] t=%0t  PSEL=1 PENABLE=1 PWRITE=%0d  PADDR=0x%08h  PWDATA=0x%08h",
                    $time, tr.write, tr.addr, tr.data),
                UVM_MEDIUM)

            // ------------------------------------------------------------------
            // WAIT STATES — each cycle prints ready status
            // ------------------------------------------------------------------
            state_phase = 0;
            do begin
                @(posedge vif.PCLK);
                state_phase++;
                `uvm_info("APB_DRV",
                    $sformatf("[WAIT=%0d] t=%0t  PREADY=%0b PSLVERR=%0b  PRDATA=0x%08h",
                        state_phase, $time, vif.PREADY, vif.PSLVERR, vif.PRDATA),
                    UVM_MEDIUM)
            end while (vif.PREADY !== 1);

            // ------------------------------------------------------------------
            // CAPTURE RESPONSE
            // ------------------------------------------------------------------
            if (!tr.write) tr.data = vif.PRDATA;
            tr.slverr = vif.PSLVERR;

            `uvm_info("APB_DRV",
                $sformatf(
                    "[DONE]   t=%0t  READ-DATA=0x%08h  SLVERR=%0b  (byte0=0x%02h byte1=0x%02h byte2=0x%02h byte3=0x%02h)",
                    $time, tr.data, tr.slverr,
                    tr.data[7:0], tr.data[15:8], tr.data[23:16], tr.data[31:24]),
                UVM_MEDIUM)

            // ------------------------------------------------------------------
            // RETURN TO IDLE
            // ------------------------------------------------------------------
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
    int unsigned txn_count = 0;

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
                txn_count++;

                // Byte-by-byte breakdown
                `uvm_info("APB_MON",
                    $sformatf(
                        {"\n=== APB MONITOR Txn #%0d @ %0t ===\n",
                         "  ADDR   = 0x%08h  (offset 0x%02h)\n",
                         "  WRITE  = %0d  (%s)\n",
                         "  DATA   = 0x%08h  ->  [3]=0x%02h [2]=0x%02h [1]=0x%02h [0]=0x%02h\n",
                         "  SLVERR = %0b"},
                        txn_count, $time,
                        tr.addr, tr.addr[7:0],
                        tr.write, tr.write ? "WRITE" : "READ",
                        tr.data,
                        tr.data[31:24], tr.data[23:16], tr.data[15:8], tr.data[7:0],
                        tr.slverr),
                    UVM_MEDIUM)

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

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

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
    // 3. RAL adapter
    // -----------------------------------------------------------------------
    class dma_apb_adapter extends uvm_reg_adapter;
        `uvm_object_utils(dma_apb_adapter)

        function new(string name = "dma_apb_adapter");
            super.new(name);
            supports_byte_enable = 0;
            provides_responses   = 0;
        endfunction

        virtual function uvm_sequence_item reg2bus(const ref uvm_reg_bus_op rw);
            apb_transaction tr;
            tr = apb_transaction::type_id::create("tr");
            tr.addr  = rw.addr;
            tr.data  = rw.data;
            tr.write = (rw.kind == UVM_WRITE);
            return tr;
        endfunction

        virtual function void bus2reg(uvm_sequence_item bus_item, ref uvm_reg_bus_op rw);
            apb_transaction tr;
            if (!$cast(tr, bus_item))
                `uvm_fatal("APB_ADAPTER", "cast failed")
            rw.addr    = tr.addr;
            rw.data    = tr.data;
            rw.kind    = tr.write ? UVM_WRITE : UVM_READ;
            rw.byte_en = '1;
            rw.status  = tr.slverr ? UVM_NOT_OK : UVM_IS_OK;
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 4. Registers (priority field + intr_status at 0x14)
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
        function new(string name = "dma_status_reg");
            super.new(name, 32, UVM_NO_COVERAGE);
        endfunction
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
        function new(string name = "dma_src_addr_reg");
            super.new(name, 32, UVM_NO_COVERAGE);
        endfunction
        virtual function void build();
            src_addr = uvm_reg_field::type_id::create("src_addr");
            src_addr.configure(this, 32, 0, "RW", 0, 0, 1, 1, 0);
        endfunction
    endclass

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

    class dma_intr_status_reg extends uvm_reg;
        `uvm_object_utils(dma_intr_status_reg)
        uvm_reg_field transfer_done_irq, transfer_err_irq, reserved;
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


    // -----------------------------------------------------------------------
    // 5. Register block (base 0x4000_0000)
    // -----------------------------------------------------------------------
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
            default_map = create_map(
                "default_map",
                32'h4000_0000,
                4,
                UVM_LITTLE_ENDIAN
            );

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
    // 6. Environment — explicit predictor
    // -----------------------------------------------------------------------
    class dma_env extends uvm_env;
    `uvm_component_utils(dma_env)

    // APB agent handle
    apb_agent agent;

    // RAL components
    dma_reg_block reg_model;
    dma_apb_adapter adapter;
    uvm_reg_predictor #(apb_transaction) predictor;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);

        // Create APB agent
        agent = apb_agent::type_id::create("apb_agent", this);

        // Create and configure RAL model
        reg_model = dma_reg_block::type_id::create("reg_model");
        reg_model.build();
        reg_model.lock_model();

        // Create adapter and predictor
        adapter = dma_apb_adapter::type_id::create("adapter");

        predictor =
            uvm_reg_predictor #(apb_transaction)::type_id::create(
                "predictor", this
            );
    endfunction

    function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);

        // Connect RAL frontdoor to APB sequencer
        reg_model.default_map.set_sequencer(agent.sequencer, adapter);

        // Disable implicit prediction
        reg_model.default_map.set_auto_predict(0);

        // Configure explicit predictor
        predictor.map     = reg_model.default_map;
        predictor.adapter = adapter;

        // Connect APB monitor to predictor
        agent.monitor.ap.connect(predictor.bus_in);
    endfunction

endclass

    // -----------------------------------------------------------------------
    // 7. Test — frontdoor write/read
    // -----------------------------------------------------------------------
    class dma_ral_test extends uvm_test;
        `uvm_component_utils(dma_ral_test)
        dma_env env;

        function new(string name = "dma_ral_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            uvm_status_e status;
            uvm_reg_data_t read_data;
            phase.raise_objection(this, "RAL frontdoor test");

            wait (env.agent.vif.PRESETn === 1'b1);
            env.reg_model.reset();

            // === FRONTDOOR WRITES ===
            env.reg_model.control_reg.write(status, 32'h0000_01A3, UVM_FRONTDOOR, env.reg_model.default_map);
            if (status != UVM_IS_OK) `uvm_error("RAL", "control write failed")

            env.reg_model.src_addr_reg.write(status, 32'h1000_0000, UVM_FRONTDOOR, env.reg_model.default_map);
            if (status != UVM_IS_OK) `uvm_error("RAL", "src_addr write failed")

            env.reg_model.dst_addr_reg.write(status, 32'h2000_0000, UVM_FRONTDOOR, env.reg_model.default_map);
            if (status != UVM_IS_OK) `uvm_error("RAL", "dst_addr write failed")

            env.reg_model.length_reg.write(status, 32'h0000_0040, UVM_FRONTDOOR, env.reg_model.default_map);
            if (status != UVM_IS_OK) `uvm_error("RAL", "length write failed")

            // === FRONTDOOR READS ===
            env.reg_model.control_reg.read(status, read_data, UVM_FRONTDOOR, env.reg_model.default_map);
            if (status != UVM_IS_OK) `uvm_error("RAL", "control read failed")
            if (read_data !== 32'h0000_01A3) `uvm_error("RAL", "control readback mismatch")
            else `uvm_info("RAL", "control readback PASS", UVM_LOW)

            env.reg_model.src_addr_reg.read(status, read_data, UVM_FRONTDOOR, env.reg_model.default_map);
            if (status != UVM_IS_OK) `uvm_error("RAL", "src_addr read failed")
            if (read_data !== 32'h1000_0000) `uvm_error("RAL", "src_addr mismatch")
            else `uvm_info("RAL", "src_addr readback PASS", UVM_LOW)

            env.reg_model.dst_addr_reg.read(status, read_data, UVM_FRONTDOOR, env.reg_model.default_map);
            if (status != UVM_IS_OK) `uvm_error("RAL", "dst_addr read failed")
            if (read_data !== 32'h2000_0000) `uvm_error("RAL", "dst_addr mismatch")
            else `uvm_info("RAL", "dst_addr readback PASS", UVM_LOW)

            env.reg_model.length_reg.read(status, read_data, UVM_FRONTDOOR, env.reg_model.default_map);
            if (status != UVM_IS_OK) `uvm_error("RAL", "length read failed")
            if (read_data !== 32'h0000_0040) `uvm_error("RAL", "length mismatch")
            else `uvm_info("RAL", "length readback PASS", UVM_LOW)

            phase.drop_objection(this, "done");
        endtask
    endclass

endpackage


// ---------------------------------------------------------------------------
// APB slave — with wait states and PSLVERR (fixed from base)
// ---------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import dma_ral_pkg::*;

    logic PCLK = 0;
    always #5 PCLK = ~PCLK;

    apb_if apb(PCLK);

    logic [31:0] regs [0:5];
    integer i;
    logic [1:0] wait_cnt;

    // FIX: guard PADDR underflow in PSLVERR and PRDATA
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
            for (i = 0; i <= 5; i++) regs[i] <= 32'h0;
        end else if (apb.PSEL && apb.PENABLE && apb.PREADY && apb.PWRITE && !apb.PSLVERR) begin
            if (offset != 32'h04 && offset != 32'h14)   // RO regs
                regs[offset[4:2]] <= apb.PWDATA;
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
        run_test("dma_ral_test");
    end
endmodule
