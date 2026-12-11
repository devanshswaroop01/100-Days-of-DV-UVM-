
`timescale 1ns/1ps

// ============================================================
// DAY 036 - COMPLETE UVM DMA VERIFICATION ENVIRONMENT
// Single-file implementation
//
// Components:
//   1. DMA interface
//   2. Behavioral DMA DUT model
//   3. Transaction
//   4. Sequencer and sequence
//   5. Driver
//   6. Monitor
//   7. Scoreboard
//   8. Coverage collector
//   9. Environment and test
// ============================================================


// ============================================================
// 1. DMA INTERFACE
// ============================================================

interface dma_if(input logic clk);

    logic rst_n;

    // Request channel
    logic        req_valid;
    logic        req_ready;
    logic [1:0]  op;
    logic [15:0] addr;
    logic [1:0]  channel_id;
    logic [7:0]  id;
    logic [4:0]  burst_length;
    logic [31:0] wdata [0:15];

    // Response channel
    logic        rsp_valid;
    logic [7:0]  rsp_id;
    logic [4:0]  rsp_length;
    logic [31:0] rdata [0:15];

endinterface


// ============================================================
// 2. BEHAVIORAL DMA DUT MODEL
// ============================================================

module dma_model(dma_if bus);

    logic [31:0] memory [0:16383];

    integer base_addr;

    assign bus.req_ready = ~bus.rsp_valid;

    always_ff @(posedge bus.clk) begin

        if (!bus.rst_n) begin

            bus.rsp_valid  <= 1'b0;
            bus.rsp_id     <= '0;
            bus.rsp_length <= '0;

            for (int i = 0; i < 16384; i++)
                memory[i] <= 32'h0000_0000;

            for (int i = 0; i < 16; i++)
                bus.rdata[i] <= '0;

        end
        else begin

            // Clear previous response
            if (bus.rsp_valid)
                bus.rsp_valid <= 1'b0;

            // Accept a new request
            if (bus.req_valid && bus.req_ready) begin

                base_addr = bus.addr >> 2;

                bus.rsp_id     <= bus.id;
                bus.rsp_length <= bus.burst_length;
                bus.rsp_valid  <= 1'b1;

                case (bus.op)

                    // DMA_READ
                    2'b00: begin
                        for (int i = 0; i < 16; i++) begin
                            if (i < bus.burst_length)
                                bus.rdata[i] <= memory[base_addr+i];
                        end
                    end

                    // DMA_WRITE
                    2'b01: begin
                        memory[base_addr] <= bus.wdata[0];
                    end

                    // DMA_BURST
                    2'b10: begin
                        for (int i = 0; i < 16; i++) begin
                            if (i < bus.burst_length)
                                memory[base_addr+i] <= bus.wdata[i];
                        end
                    end

                    // DMA_BURST_READ
                    2'b11: begin
                        for (int i = 0; i < 16; i++) begin
                            if (i < bus.burst_length)
                                bus.rdata[i] <= memory[base_addr+i];
                        end
                    end

                endcase
            end
        end
    end

endmodule


// ============================================================
// 3. UVM VERIFICATION PACKAGE
// ============================================================

package dma_verification_pkg;

    import uvm_pkg::*;
    `include "uvm_macros.svh"


    // --------------------------------------------------------
    // DMA OPERATION ENUM
    // --------------------------------------------------------

    typedef enum bit [1:0] {
        DMA_READ       = 2'b00,
        DMA_WRITE      = 2'b01,
        DMA_BURST      = 2'b10,
        DMA_BURST_READ = 2'b11
    } dma_op_e;


    // ========================================================
    // 4. SEQUENCE ITEM
    // ========================================================

    class dma_item extends uvm_sequence_item;

        rand bit [15:0] addr;
        rand dma_op_e   op;
        rand bit [1:0]  channel_id;

        // 8-bit ID: supports 256 unique transaction IDs
        rand bit [7:0]  id;

        // 5 bits: represents 1 through 16
        rand bit [4:0]  burst_length;

        rand bit [31:0] wdata[];
        bit      [31:0] rdata[];


        constraint c_address {
            addr inside {[16'h0100:16'h3F00]};
            addr[1:0] == 2'b00;
        }

        constraint c_burst_length {

            if (op == DMA_READ || op == DMA_WRITE)
                burst_length == 1;

            else
                burst_length inside {[2:16]};
        }

        constraint c_payload_size {
            wdata.size() == burst_length;
        }


        `uvm_object_utils_begin(dma_item)
            `uvm_field_int(addr, UVM_DEFAULT)
            `uvm_field_enum(dma_op_e, op, UVM_DEFAULT)
            `uvm_field_int(channel_id, UVM_DEFAULT)
            `uvm_field_int(id, UVM_DEFAULT)
            `uvm_field_int(burst_length, UVM_DEFAULT)
            `uvm_field_array_int(wdata, UVM_DEFAULT)
            `uvm_field_array_int(rdata, UVM_DEFAULT)
        `uvm_object_utils_end


        function new(string name = "dma_item");
            super.new(name);
        endfunction


        function void post_randomize();

            rdata = new[burst_length];

            foreach (rdata[i])
                rdata[i] = '0;

        endfunction

    endclass


    // ========================================================
    // 5. SEQUENCER
    // ========================================================

    class dma_sequencer extends uvm_sequencer #(dma_item);

        `uvm_component_utils(dma_sequencer)

        function new(string name = "dma_sequencer",
                     uvm_component parent = null);

            super.new(name, parent);

        endfunction

    endclass


    // ========================================================
    // 6. STIMULUS SEQUENCE
    // ========================================================

    class dma_stimulus_sequence extends uvm_sequence #(dma_item);

        `uvm_object_utils(dma_stimulus_sequence)

        function new(string name = "dma_stimulus_sequence");
            super.new(name);
        endfunction


        virtual task body();

            dma_item item;

            // -----------------------------------------------
            // 20 random transactions
            // IDs: 0 through 19
            // -----------------------------------------------

            for (int i = 0; i < 20; i++) begin

                item = dma_item::type_id::create(
                    $sformatf("item_%0d", i)
                );

                start_item(item);

                if (!item.randomize() with {
                    id == i;
                    op inside {DMA_READ, DMA_WRITE, DMA_BURST};
                })
                    `uvm_fatal("RAND", "Random transaction failed")

                finish_item(item);

            end


            // -----------------------------------------------
            // Directed read-after-write test
            // -----------------------------------------------

            // Write
            item = dma_item::type_id::create("raw_write");

            start_item(item);

            if (!item.randomize() with {
                id == 8'd20;
                op == DMA_WRITE;
                addr == 16'h0200;
                channel_id == 0;
                burst_length == 1;
                wdata[0] == 32'h55AA_1234;
            })
                `uvm_fatal("RAND", "RAW write failed")

            finish_item(item);


            // Read back
            item = dma_item::type_id::create("raw_read");

            start_item(item);

            if (!item.randomize() with {
                id == 8'd21;
                op == DMA_READ;
                addr == 16'h0200;
                channel_id == 0;
                burst_length == 1;
            })
                `uvm_fatal("RAND", "RAW read failed")

            finish_item(item);


            // -----------------------------------------------
            // Directed burst-read test
            // -----------------------------------------------

            item = dma_item::type_id::create("burst_read");

            start_item(item);

            if (!item.randomize() with {
                id == 8'd22;
                op == DMA_BURST_READ;
                addr == 16'h0300;
                channel_id == 1;
                burst_length == 4;
            })
                `uvm_fatal("RAND", "Burst read failed")

            finish_item(item);

        endtask

    endclass


    // ========================================================
    // 7. DRIVER
    // ========================================================

    class dma_driver extends uvm_driver #(dma_item);

        `uvm_component_utils(dma_driver)

        virtual dma_if vif;

        // Expected transaction analysis port
        uvm_analysis_port #(dma_item) expected_ap;


        function new(string name = "dma_driver",
                     uvm_component parent = null);

            super.new(name, parent);

            expected_ap = new("expected_ap", this);

        endfunction


        virtual function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            if (!uvm_config_db#(virtual dma_if)::get(
                    this, "", "vif", vif))
                `uvm_fatal("NOVIF", "Virtual interface not found")

        endfunction


        virtual task run_phase(uvm_phase phase);

            dma_item cloned;

            wait (vif.rst_n === 1'b1);

            forever begin

                seq_item_port.get_next_item(req);

                // Clone the sequence item for reference checking
                if (!$cast(cloned, req.clone()))
                    `uvm_fatal("CAST", "Transaction clone failed")

                // Publish expected transaction
                expected_ap.write(cloned);


                // Drive request on falling edge
                @(negedge vif.clk);

                vif.req_valid   = 1'b1;
                vif.op           = req.op;
                vif.addr         = req.addr;
                vif.channel_id   = req.channel_id;
                vif.id           = req.id;
                vif.burst_length = req.burst_length;

                for (int i = 0; i < 16; i++) begin

                    if (i < req.wdata.size())
                        vif.wdata[i] = req.wdata[i];
                    else
                        vif.wdata[i] = '0;

                end


                // Wait until request is accepted
                do begin
                    @(posedge vif.clk);
                end while (!vif.req_ready);


                // Wait for DUT response
                do begin
                    @(posedge vif.clk);
                end while (!vif.rsp_valid);


                // Deassert request
                @(negedge vif.clk);

                vif.req_valid = 1'b0;

                seq_item_port.item_done();

            end

        endtask

    endclass


    // ========================================================
    // 8. MONITOR
    // ========================================================

    class dma_monitor extends uvm_component;

        `uvm_component_utils(dma_monitor)

        virtual dma_if vif;

        uvm_analysis_port #(dma_item) actual_ap;


        function new(string name = "dma_monitor",
                     uvm_component parent = null);

            super.new(name, parent);

            actual_ap = new("actual_ap", this);

        endfunction


        virtual function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            if (!uvm_config_db#(virtual dma_if)::get(
                    this, "", "vif", vif))
                `uvm_fatal("NOVIF", "Virtual interface not found")

        endfunction


        virtual task run_phase(uvm_phase phase);

            dma_item tr;

            wait (vif.rst_n === 1'b1);

            forever begin

                // Observe an accepted request
                @(posedge vif.clk);

                if (vif.req_valid && vif.req_ready) begin

                    tr = dma_item::type_id::create("monitored_item");

                    tr.id           = vif.id;
                    tr.op           = dma_op_e'(vif.op);
                    tr.addr         = vif.addr;
                    tr.channel_id   = vif.channel_id;
                    tr.burst_length = vif.burst_length;

                    tr.wdata = new[tr.burst_length];
                    tr.rdata = new[tr.burst_length];

                    for (int i = 0; i < tr.burst_length; i++) begin
                        tr.wdata[i] = vif.wdata[i];
                        tr.rdata[i] = '0;
                    end


                    // Wait for corresponding DUT response
                    do begin
                        @(posedge vif.clk);
                    end while (!vif.rsp_valid);


                    // Capture actual read data
                    for (int i = 0; i < tr.burst_length; i++)
                        tr.rdata[i] = vif.rdata[i];


                    // Publish observed transaction
                    actual_ap.write(tr);

                end

            end

        endtask

    endclass


    // ========================================================
    // 9. SCOREBOARD
    // ========================================================

    `uvm_analysis_imp_decl(_expected)
    `uvm_analysis_imp_decl(_actual)


    class dma_scoreboard extends uvm_scoreboard;

        `uvm_component_utils(dma_scoreboard)

        uvm_analysis_imp_expected #(dma_item, dma_scoreboard) exp_imp;
        uvm_analysis_imp_actual   #(dma_item, dma_scoreboard) act_imp;


        dma_item expected_cache[int unsigned];
        dma_item actual_cache[int unsigned];

        // Reference memory
        bit [31:0] reference_memory[bit [15:0]];

        int correct_matches;
        int mismatch_failures;


        function new(string name = "dma_scoreboard",
                     uvm_component parent = null);

            super.new(name, parent);

            exp_imp = new("exp_imp", this);
            act_imp = new("act_imp", this);

            correct_matches = 0;
            mismatch_failures = 0;

        endfunction


        // ----------------------------------------------------
        // EXPECTED TRANSACTION
        // ----------------------------------------------------

        virtual function void write_expected(dma_item item);

            dma_item cloned;
            int unsigned id;

            if (!$cast(cloned, item.clone()))
                `uvm_fatal("CAST", "Expected clone failed")

            id = cloned.id;


            // Update reference memory for writes
            if (cloned.op == DMA_WRITE ||
                cloned.op == DMA_BURST) begin

                for (int i = 0; i < cloned.burst_length; i++) begin

                    reference_memory[
                        cloned.addr + (i * 4)
                    ] = cloned.wdata[i];

                end

            end

            // Predict read data
            else begin

                for (int i = 0; i < cloned.burst_length; i++) begin

                    bit [15:0] word_addr;

                    word_addr = cloned.addr + (i * 4);

                    if (reference_memory.exists(word_addr))
                        cloned.rdata[i] = reference_memory[word_addr];
                    else
                        cloned.rdata[i] = 32'h0000_0000;

                end

            end


            expected_cache[id] = cloned;

            reconcile(id);

        endfunction


        // ----------------------------------------------------
        // ACTUAL TRANSACTION
        // ----------------------------------------------------

        virtual function void write_actual(dma_item item);

            dma_item cloned;
            int unsigned id;

            if (!$cast(cloned, item.clone()))
                `uvm_fatal("CAST", "Actual clone failed")

            id = cloned.id;

            actual_cache[id] = cloned;

            reconcile(id);

        endfunction


        // ----------------------------------------------------
        // COMPARE EXPECTED VS ACTUAL
        // ----------------------------------------------------

        local function void reconcile(int unsigned id);

            dma_item exp;
            dma_item act;

            // Local mismatch flag: reset for every comparison
            bit mismatch;

            if (!(expected_cache.exists(id) &&
                  actual_cache.exists(id)))
                return;


            exp = expected_cache[id];
            act = actual_cache[id];

            mismatch = 0;


            // Compare transaction metadata
            if (exp.id !== act.id ||
                exp.op !== act.op ||
                exp.addr !== act.addr ||
                exp.channel_id !== act.channel_id ||
                exp.burst_length !== act.burst_length)
                mismatch = 1;


            // Compare payload sizes
            if (exp.wdata.size() != act.wdata.size())
                mismatch = 1;

            if (exp.rdata.size() != act.rdata.size())
                mismatch = 1;


            // Compare write payload
            if (exp.op == DMA_WRITE || exp.op == DMA_BURST) begin

                if (exp.wdata.size() == act.wdata.size()) begin

                    foreach (exp.wdata[i]) begin

                        if (exp.wdata[i] !== act.wdata[i])
                            mismatch = 1;

                    end

                end

            end

            // Compare read response data
            else begin

                if (exp.rdata.size() == act.rdata.size()) begin

                    foreach (exp.rdata[i]) begin

                        if (exp.rdata[i] !== act.rdata[i])
                            mismatch = 1;

                    end

                end

            end


            // Report result
            if (mismatch) begin

                mismatch_failures++;

                `uvm_error("SB_FAIL",
                    $sformatf("ID %0d mismatch", id))

            end
            else begin

                correct_matches++;

                `uvm_info("SB_PASS",
                    $sformatf("ID %0d matched successfully", id),
                    UVM_LOW)

            end


            // Remove completed transactions
            expected_cache.delete(id);
            actual_cache.delete(id);

        endfunction


        // ----------------------------------------------------
        // FINAL REPORT
        // ----------------------------------------------------

        virtual function void report_phase(uvm_phase phase);

            super.report_phase(phase);

            `uvm_info("SCOREBOARD",
                $sformatf(
                    "MATCHES = %0d | MISMATCHES = %0d",
                    correct_matches,
                    mismatch_failures
                ),
                UVM_LOW)

        endfunction

    endclass


    // ========================================================
    // 10. COVERAGE COLLECTOR
    // ========================================================

    class dma_coverage_collector extends uvm_subscriber #(dma_item);

        `uvm_component_utils(dma_coverage_collector)

        dma_item sample_item;


        covergroup dma_cg;

            option.per_instance = 1;

            cp_channel: coverpoint sample_item.channel_id {
                bins channels[] = {[0:3]};
            }

            cp_operation: coverpoint sample_item.op {
                bins operations[] = {
                    DMA_READ,
                    DMA_WRITE,
                    DMA_BURST,
                    DMA_BURST_READ
                };
            }

            cp_burst_length: coverpoint sample_item.burst_length {
                bins short_burst = {[1:4]};
                bins medium_burst = {[5:8]};
                bins long_burst = {[9:16]};
            }

            operation_channel_cross:
                cross cp_operation, cp_channel;

        endgroup


        function new(string name = "dma_coverage_collector",
                     uvm_component parent = null);

            super.new(name, parent);

            dma_cg = new();

        endfunction


        virtual function void write(dma_item t);

            sample_item = t;

            dma_cg.sample();

        endfunction


        function real get_coverage_percentage();

            return dma_cg.get_inst_coverage();

        endfunction

    endclass


    // ========================================================
    // 11. ENVIRONMENT
    // ========================================================

    class dma_environment extends uvm_env;

        `uvm_component_utils(dma_environment)

        dma_sequencer          sqr;
        dma_driver             drv;
        dma_monitor            mon;
        dma_scoreboard         sb;
        dma_coverage_collector cov;


        function new(string name = "dma_environment",
                     uvm_component parent = null);

            super.new(name, parent);

        endfunction


        virtual function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            sqr = dma_sequencer::type_id::create("sqr", this);
            drv = dma_driver::type_id::create("drv", this);
            mon = dma_monitor::type_id::create("mon", this);
            sb  = dma_scoreboard::type_id::create("sb", this);

            cov = dma_coverage_collector::type_id::create("cov", this);

        endfunction


        virtual function void connect_phase(uvm_phase phase);

            super.connect_phase(phase);

            // Sequencer to driver
            drv.seq_item_port.connect(sqr.seq_item_export);

            // Expected path
            drv.expected_ap.connect(sb.exp_imp);

            // Actual path
            mon.actual_ap.connect(sb.act_imp);

            // Coverage path
            mon.actual_ap.connect(cov.analysis_export);

        endfunction

    endclass


    // ========================================================
    // 12. REGRESSION TEST
    // ========================================================

    class dma_master_regression_test extends uvm_test;

        `uvm_component_utils(dma_master_regression_test)

        dma_environment env;


        function new(string name = "dma_master_regression_test",
                     uvm_component parent = null);

            super.new(name, parent);

        endfunction


        virtual function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            env = dma_environment::type_id::create("env", this);

        endfunction


        virtual task run_phase(uvm_phase phase);

            dma_stimulus_sequence seq;

            phase.raise_objection(this);

            seq = dma_stimulus_sequence::type_id::create("seq");

            seq.start(env.sqr);

            // Driver completes each item only after its response.
            // Allow monitor/scoreboard processing to settle.
            #2;

            if (env.sb.correct_matches != 23) begin

                `uvm_error("TEST",
                    $sformatf(
                        "Expected 23 matches, got %0d",
                        env.sb.correct_matches
                    ))

            end

            if (env.sb.mismatch_failures != 0) begin

                `uvm_error("TEST",
                    $sformatf(
                        "Found %0d mismatches",
                        env.sb.mismatch_failures
                    ))

            end

            `uvm_info("TEST_DONE",
                $sformatf(
                    "Matches=%0d Mismatches=%0d Coverage=%0.2f%%",
                    env.sb.correct_matches,
                    env.sb.mismatch_failures,
                    env.cov.get_coverage_percentage()
                ),
                UVM_LOW)


            phase.drop_objection(this);

        endtask

    endclass

endpackage : dma_verification_pkg


// ============================================================
// 13. TOP MODULE
// ============================================================

module top;

    import uvm_pkg::*;
    import dma_verification_pkg::*;

    bit clk = 0;

    always #5 clk = ~clk;

    dma_if bus(clk);

    // Behavioral DUT
    dma_model dut(bus);


    // Reset and interface initialization
    initial begin

        bus.rst_n     = 1'b0;
        bus.req_valid = 1'b0;

        bus.op           = '0;
        bus.addr         = '0;
        bus.channel_id   = '0;
        bus.id           = '0;
        bus.burst_length = '0;

        for (int i = 0; i < 16; i++)
            bus.wdata[i] = '0;

        #30;

        bus.rst_n = 1'b1;

    end


    // Start UVM
    initial begin

        uvm_config_db#(virtual dma_if)::set(
            null,
            "*",
            "vif",
            bus
        );

        run_test("dma_master_regression_test");

    end

endmodule
