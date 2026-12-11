
`timescale 1ns/1ps
`include "uvm_macros.svh"

package dma_types_pkg;
    typedef enum bit [1:0] {
        DMA_READ  = 2'b00,
        DMA_WRITE = 2'b01,
        DMA_BURST = 2'b10
    } dma_operation_e;
endpackage


interface dma_if(input logic clk);

    import dma_types_pkg::*;

    logic rst_n;
    logic req;

    dma_operation_e operation;
    logic [1:0]  channel;
    logic [31:0] src_addr, dst_addr, result;
    logic [15:0] length;
    logic [7:0]  transaction_id;
    logic [3:0]  burst_len;

    logic ack, done;

    clocking drv_cb @(negedge clk);
        default input #1step output #0;

        output req, operation, channel;
        output src_addr, dst_addr, length;
        output transaction_id, burst_len;

        input ack, done, result;
    endclocking

    clocking mon_cb @(posedge clk);
        default input #1step;

        input req, operation, channel;
        input src_addr, dst_addr, length;
        input transaction_id, burst_len;
        input ack, done, result;
    endclocking

    modport DRIVER (
        clocking drv_cb,
        input rst_n
    );

    modport MONITOR (
        clocking mon_cb,
        input rst_n
    );

    modport DUT (
        input clk, rst_n, req, operation, channel,
              src_addr, dst_addr, length,
              transaction_id, burst_len,
        output ack, done, result
    );

endinterface


package dma_uvm_pkg;

    import uvm_pkg::*;
    import dma_types_pkg::*;

    // ============================================================
    // 1. TRANSACTION
    // ============================================================

    class dma_transaction extends uvm_sequence_item;

        rand dma_operation_e operation;
        rand bit [1:0] channel;
        rand bit [31:0] src_addr, dst_addr;
        rand bit [15:0] length;
        rand bit [3:0] burst_len;

        bit [7:0] transaction_id;
        logic [31:0] result;

        constraint channel_c {
            channel inside {[0:3]};
        }

        constraint address_c {
            src_addr inside {[32'h1000:32'hFFFF]};
            dst_addr inside {[32'h1000:32'hFFFF]};
        }

        constraint length_c {
            length inside {[1:16]};
        }

        constraint burst_c {
            if (operation == DMA_BURST)
                burst_len inside {[2:8]};
            else
                burst_len == 1;
        }

        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_enum(dma_operation_e, operation, UVM_DEFAULT)
            `uvm_field_int(channel, UVM_DEFAULT)
            `uvm_field_int(src_addr, UVM_DEFAULT)
            `uvm_field_int(dst_addr, UVM_DEFAULT)
            `uvm_field_int(length, UVM_DEFAULT)
            `uvm_field_int(burst_len, UVM_DEFAULT)
            `uvm_field_int(transaction_id, UVM_DEFAULT)
            `uvm_field_int(result, UVM_DEFAULT)
        `uvm_object_utils_end

        function new(string name = "dma_transaction");
            super.new(name);
        endfunction

        function string convert2string();
            return $sformatf(
                "ID=%0d OP=%s CH=%0d SRC=%08h DST=%08h LEN=%0d BURST=%0d RES=%08h",
                transaction_id, operation.name(), channel,
                src_addr, dst_addr, length, burst_len, result
            );
        endfunction

    endclass


    // ============================================================
    // 2. AGENT CONFIGURATION
    // ============================================================

    class dma_agent_config extends uvm_object;

        `uvm_object_utils(dma_agent_config)

        virtual dma_if.DRIVER drv_vif;
        virtual dma_if.MONITOR mon_vif;

        uvm_active_passive_enum is_active = UVM_ACTIVE;

        int timeout_cycles = 100;

        bit coverage_enable = 1;
        bit debug_enable = 0;

        function new(string name = "dma_agent_config");
            super.new(name);
        endfunction

    endclass


    // ============================================================
    // 3. NORMAL SEQUENCE: 12 DIRECTED + 8 RANDOM
    // ============================================================

    class dma_sequence extends uvm_sequence #(dma_transaction);

        `uvm_object_utils(dma_sequence)

        int directed_count = 12;
        int random_count = 8;

        function new(string name = "dma_sequence");
            super.new(name);
        endfunction

        task body();

            dma_transaction req;
            dma_operation_e selected_op;
            int id = 0;

            `uvm_info("DMA_SEQUENCE",
                      "Starting directed transactions",
                      UVM_LOW)

            // 3 operations x 4 channels = 12 transactions

            for (int op_idx = 0; op_idx < 3; op_idx++) begin

                case (op_idx)
                    0: selected_op = DMA_READ;
                    1: selected_op = DMA_WRITE;
                    2: selected_op = DMA_BURST;
                endcase

                for (int ch = 0; ch < 4; ch++) begin

                    req = dma_transaction::type_id::create("req");

                    start_item(req);

                    if (!req.randomize() with {
                        operation == local::selected_op;
                        channel == local::ch;
                    })
                        `uvm_fatal("RAND",
                                   "Directed randomization failed")

                    case (ch)
                        0: req.length = 2;
                        1: req.length = 6;
                        2: req.length = 12;
                        3: req.length = 4;
                    endcase

                    if (selected_op == DMA_BURST)
                        req.burst_len = (ch < 2) ? 2 : 6;
                    else
                        req.burst_len = 1;

                    req.transaction_id = id++;

                    finish_item(req);

                end
            end

            // 8 random transactions

            `uvm_info("DMA_SEQUENCE",
                      "Starting random transactions",
                      UVM_LOW)

            for (int i = 0; i < random_count; i++) begin

                req = dma_transaction::type_id::create("req");

                start_item(req);

                if (!req.randomize())
                    `uvm_fatal("RAND",
                               "Random transaction generation failed")

                req.transaction_id = id++;

                finish_item(req);

            end

            `uvm_info("DMA_SEQUENCE",
                      $sformatf("Generated %0d transactions", id),
                      UVM_LOW)

        endtask

    endclass


    // ============================================================
    // 4. CORRUPT-ID SEQUENCE
    // ============================================================

    class dma_corrupt_id_sequence extends uvm_sequence #(dma_transaction);

        `uvm_object_utils(dma_corrupt_id_sequence)

        function new(string name = "dma_corrupt_id_sequence");
            super.new(name);
        endfunction

        task body();

            dma_transaction req;
            int id = 0;

            repeat (4) begin

                req = dma_transaction::type_id::create("req");

                start_item(req);

                if (!req.randomize())
                    `uvm_fatal("RAND",
                               "Corrupt-ID sequence randomization failed")

                // Original expected IDs: 0, 1, 2, 3.
                // Driver corrupts only the DUT-side ID.

                req.transaction_id = id++;

                finish_item(req);

            end

        endtask

    endclass


    // ============================================================
    // 5. RESET TEST SEQUENCE
    // ============================================================

    class dma_reset_sequence extends uvm_sequence #(dma_transaction);

        `uvm_object_utils(dma_reset_sequence)

        function new(string name = "dma_reset_sequence");
            super.new(name);
        endfunction

        task body();

            dma_transaction req;

            // First transaction: short transfer, expected to complete.

            req = dma_transaction::type_id::create("first_tx");

            start_item(req);

            if (!req.randomize() with {
                operation == DMA_READ;
                channel == 0;
                length == 2;
                burst_len == 1;
            })
                `uvm_fatal("RAND", "First reset transaction failed")

            req.transaction_id = 0;

            finish_item(req);

            // Second transaction: long transfer, interrupted by reset.

            req = dma_transaction::type_id::create("second_tx");

            start_item(req);

            if (!req.randomize() with {
                operation == DMA_WRITE;
                channel == 1;
                length == 16;
                burst_len == 1;
            })
                `uvm_fatal("RAND", "Second reset transaction failed")

            req.transaction_id = 1;

            finish_item(req);

        endtask

    endclass


    // ============================================================
    // 6. SEQUENCER
    // ============================================================

    class dma_sequencer extends uvm_sequencer #(dma_transaction);

        `uvm_component_utils(dma_sequencer)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

    endclass


    // ============================================================
    // 7. DRIVER
    // ============================================================

    class dma_driver extends uvm_driver #(dma_transaction);

        `uvm_component_utils(dma_driver)

        virtual dma_if.DRIVER vif;

        dma_agent_config cfg;

        uvm_analysis_port #(dma_transaction) expected_ap;

        int driven_count = 0;

        // Enabled only by the negative corrupt-ID test.
        bit corrupt_id_enable = 0;

        function new(string name, uvm_component parent);

            super.new(name, parent);

            expected_ap = new("expected_ap", this);

        endfunction


        function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            if (!uvm_config_db#(dma_agent_config)::get(
                this, "", "cfg", cfg
            ))
                `uvm_fatal("CFG", "Driver configuration missing")

            vif = cfg.drv_vif;

            if (vif == null)
                `uvm_fatal("CFG", "Driver virtual interface is null")

        endfunction


        task drive_idle();

            vif.drv_cb.req <= 0;
            vif.drv_cb.operation <= DMA_READ;
            vif.drv_cb.channel <= 0;
            vif.drv_cb.src_addr <= 0;
            vif.drv_cb.dst_addr <= 0;
            vif.drv_cb.length <= 0;
            vif.drv_cb.transaction_id <= 0;
            vif.drv_cb.burst_len <= 0;

        endtask


        virtual task drive_transfer(dma_transaction req);

            dma_transaction expected_tx;
            uvm_object cloned;

            int cycles = 0;

            bit accepted = 0;
            bit completed = 0;

            // Preserve original transaction for scoreboard.

            cloned = req.clone();

            if (!$cast(expected_tx, cloned))
                `uvm_fatal("CLONE", "Transaction cloning failed")


            // Drive request fields.

            vif.drv_cb.operation <= req.operation;
            vif.drv_cb.channel <= req.channel;
            vif.drv_cb.src_addr <= req.src_addr;
            vif.drv_cb.dst_addr <= req.dst_addr;
            vif.drv_cb.length <= req.length;

            // Corrupt only the DUT-side transaction ID.

            if (corrupt_id_enable)
                vif.drv_cb.transaction_id <=
                    req.transaction_id ^ 8'h50;
            else
                vif.drv_cb.transaction_id <= req.transaction_id;

            vif.drv_cb.burst_len <= req.burst_len;

            vif.drv_cb.req <= 1;


            // Wait for ACK.

            while (!accepted && cycles < cfg.timeout_cycles) begin

                @(vif.drv_cb);

                cycles++;

                if (vif.rst_n !== 1'b1) begin
                    `uvm_warning("RESET",
                                 "Reset during ACK phase")
                    vif.drv_cb.req <= 0;
                    return;
                end

                if (vif.drv_cb.ack === 1'b1)
                    accepted = 1;

            end

            if (!accepted)
                `uvm_fatal("ACK_TIMEOUT", "ACK timeout")


            // Deassert request after acceptance.

            vif.drv_cb.req <= 0;


            // Wait for DONE.

            cycles = 0;

            while (!completed && cycles < cfg.timeout_cycles) begin

                @(vif.drv_cb);

                cycles++;

                if (vif.rst_n !== 1'b1) begin
                    `uvm_warning("RESET",
                                 "Reset during DONE phase")
                    return;
                end

                if (vif.drv_cb.done === 1'b1)
                    completed = 1;

            end

            if (!completed)
                `uvm_fatal("DONE_TIMEOUT", "DONE timeout")


            // Publish expected transaction only after successful DONE.
            // Reset-aborted transfers are not added to the scoreboard.

            expected_ap.write(expected_tx);

            driven_count++;

            `uvm_info("DRIVER",
                      $sformatf("Completed ID=%0d", req.transaction_id),
                      UVM_LOW)

        endtask


        task run_phase(uvm_phase phase);

            dma_transaction req;

            drive_idle();

            do begin
                @(vif.drv_cb);
            end while (vif.rst_n !== 1'b1);

            forever begin

                seq_item_port.get_next_item(req);

                drive_transfer(req);

                seq_item_port.item_done();

            end

        endtask


        function void report_phase(uvm_phase phase);

            super.report_phase(phase);

            `uvm_info("DRIVER_REPORT",
                      $sformatf("Transactions driven=%0d",
                                driven_count),
                      UVM_LOW)

        endfunction

    endclass


    // ============================================================
    // 8. DEBUG DRIVER
    // ============================================================

    class dma_debug_driver extends dma_driver;

        `uvm_component_utils(dma_debug_driver)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task drive_transfer(dma_transaction req);

            `uvm_info("DEBUG_DRV",
                      $sformatf("Starting ID=%0d",
                                req.transaction_id),
                      UVM_LOW)

            super.drive_transfer(req);

            `uvm_info("DEBUG_DRV",
                      $sformatf("Finished ID=%0d",
                                req.transaction_id),
                      UVM_LOW)

        endtask

    endclass


    // ============================================================
    // 9. MONITOR
    // ============================================================

    class dma_monitor extends uvm_monitor;

        `uvm_component_utils(dma_monitor)

        virtual dma_if.MONITOR vif;

        dma_agent_config cfg;

        uvm_analysis_port #(dma_transaction) actual_ap;

        int observed_count = 0;

        function new(string name, uvm_component parent);

            super.new(name, parent);

            actual_ap = new("actual_ap", this);

        endfunction


        function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            if (!uvm_config_db#(dma_agent_config)::get(
                this, "", "cfg", cfg
            ))
                `uvm_fatal("CFG", "Monitor configuration missing")

            vif = cfg.mon_vif;

            if (vif == null)
                `uvm_fatal("CFG", "Monitor virtual interface is null")

        endfunction


        task run_phase(uvm_phase phase);

            dma_transaction observed_tx;

            bit pending = 0;

            forever begin

                @(vif.mon_cb);

                if (vif.rst_n !== 1'b1) begin
                    pending = 0;
                    continue;
                end

                // IMPORTANT:
                // Do not require req && ack here.
                // Driver may deassert req before this monitor samples ACK.

                if (!pending && vif.mon_cb.ack === 1'b1) begin

                    observed_tx =
                        dma_transaction::type_id::create("observed_tx");

                    observed_tx.operation =
                        vif.mon_cb.operation;

                    observed_tx.channel =
                        vif.mon_cb.channel;

                    observed_tx.src_addr =
                        vif.mon_cb.src_addr;

                    observed_tx.dst_addr =
                        vif.mon_cb.dst_addr;

                    observed_tx.length =
                        vif.mon_cb.length;

                    observed_tx.transaction_id =
                        vif.mon_cb.transaction_id;

                    observed_tx.burst_len =
                        vif.mon_cb.burst_len;

                    pending = 1;

                end


                if (pending && vif.mon_cb.done === 1'b1) begin

                    observed_tx.result = vif.mon_cb.result;

                    observed_count++;

                    actual_ap.write(observed_tx);

                    `uvm_info("MONITOR",
                              $sformatf("Observed ID=%0d",
                                        observed_tx.transaction_id),
                              UVM_LOW)

                    pending = 0;

                end

            end

        endtask


        function void report_phase(uvm_phase phase);

            super.report_phase(phase);

            `uvm_info("MONITOR_REPORT",
                      $sformatf("Transactions observed=%0d",
                                observed_count),
                      UVM_LOW)

        endfunction

    endclass


    // ============================================================
    // 10. REFERENCE MODEL
    // ============================================================

    class dma_reference_model extends uvm_object;

        `uvm_object_utils(dma_reference_model)

        bit [31:0] mem[bit [31:0]];

        function new(string name = "dma_reference_model");
            super.new(name);
        endfunction


        function void predict(
            dma_transaction tx,
            output logic [31:0] expected
        );

            case (tx.operation)

                DMA_WRITE:
                    mem[tx.dst_addr] =
                        tx.src_addr ^ {28'b0, tx.burst_len};

                DMA_READ:
                    if (!mem.exists(tx.src_addr))
                        mem[tx.src_addr] = 32'hDEAD_BEEF;

                DMA_BURST:
                    for (int i = 0; i < tx.burst_len; i++)
                        mem[tx.dst_addr + i*4] = tx.src_addr + i;

            endcase

            // Must match the DUT result calculation.

            expected = tx.src_addr
                     ^ tx.dst_addr
                     ^ {16'b0, tx.length}
                     ^ {30'b0, tx.channel}
                     ^ {30'b0, tx.operation}
                     ^ {28'b0, tx.burst_len};

        endfunction

    endclass


    // ============================================================
    // 11. SCOREBOARD
    // ============================================================

    class dma_scoreboard extends uvm_scoreboard;

        `uvm_component_utils(dma_scoreboard)

        uvm_tlm_analysis_fifo #(dma_transaction) expected_fifo;
        uvm_tlm_analysis_fifo #(dma_transaction) actual_fifo;

        dma_reference_model ref_model;

        dma_transaction expected_pending[bit [7:0]];
        dma_transaction actual_pending[bit [7:0]];

        int matched_count = 0;
        int mismatch_count = 0;

        // Used only by the intentional corrupt-ID negative test.
        bit allow_unmatched = 0;


        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction


        function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            expected_fifo = new("expected_fifo", this);
            actual_fifo = new("actual_fifo", this);

            ref_model =
                dma_reference_model::type_id::create("ref_model");

        endfunction


        function void compare_transaction(
            dma_transaction exp,
            dma_transaction act
        );

            logic [31:0] predicted;

            bit ok = 1;

            ref_model.predict(exp, predicted);

            if (exp.operation !== act.operation ||
                exp.channel !== act.channel ||
                exp.src_addr !== act.src_addr ||
                exp.dst_addr !== act.dst_addr ||
                exp.length !== act.length ||
                exp.burst_len !== act.burst_len) begin

                ok = 0;

                `uvm_error("SCOREBOARD", "Transaction field mismatch")

            end

            if (act.result !== predicted) begin

                ok = 0;

                `uvm_error("SCOREBOARD",
                    $sformatf(
                        "ID=%0d Expected=%08h Actual=%08h",
                        exp.transaction_id, predicted, act.result
                    ))

            end

            matched_count++;

            if (!ok)
                mismatch_count++;

        endfunction


        function void try_match(bit [7:0] id);

            if (expected_pending.exists(id) &&
                actual_pending.exists(id)) begin

                compare_transaction(
                    expected_pending[id],
                    actual_pending[id]
                );

                expected_pending.delete(id);
                actual_pending.delete(id);

            end

        endfunction


        task collect_expected();

            dma_transaction tx;

            forever begin

                expected_fifo.get(tx);

                if (expected_pending.exists(tx.transaction_id)) begin

                    `uvm_error("SCOREBOARD",
                               "Duplicate expected transaction ID")

                end
                else begin

                    expected_pending[tx.transaction_id] = tx;

                    try_match(tx.transaction_id);

                end

            end

        endtask


        task collect_actual();

            dma_transaction tx;

            forever begin

                actual_fifo.get(tx);

                if (actual_pending.exists(tx.transaction_id)) begin

                    `uvm_error("SCOREBOARD",
                               "Duplicate actual transaction ID")

                end
                else begin

                    actual_pending[tx.transaction_id] = tx;

                    try_match(tx.transaction_id);

                end

            end

        endtask


        task run_phase(uvm_phase phase);

            fork
                collect_expected();
                collect_actual();
            join

        endtask


        function void report_phase(uvm_phase phase);

            super.report_phase(phase);

            `uvm_info("SCOREBOARD_REPORT",
                $sformatf(
                    "Matched=%0d Mismatches=%0d Expected_pending=%0d Actual_pending=%0d",
                    matched_count,
                    mismatch_count,
                    expected_pending.num(),
                    actual_pending.num()
                ),
                UVM_LOW
            )

            if (expected_pending.num() != 0 ||
                actual_pending.num() != 0) begin

                if (allow_unmatched) begin

                    `uvm_info("SCOREBOARD_REPORT",
                              "Unmatched IDs detected as expected by negative test",
                              UVM_LOW)

                end
                else begin

                    `uvm_error("SCOREBOARD_REPORT",
                               "Unmatched transactions remain")

                end

            end

        endfunction

    endclass


    // ============================================================
    // 12. FUNCTIONAL COVERAGE
    // ============================================================

    class dma_coverage extends uvm_subscriber #(dma_transaction);

        `uvm_component_utils(dma_coverage)

        int sample_count = 0;

        covergroup dma_cg with function sample(
            dma_operation_e op,
            bit [1:0] ch,
            bit [3:0] burst,
            bit [15:0] len
        );

            option.per_instance = 1;

            cp_operation: coverpoint op {
                bins read = {DMA_READ};
                bins write = {DMA_WRITE};
                bins burst = {DMA_BURST};
            }

            cp_channel: coverpoint ch {
                bins ch0 = {0};
                bins ch1 = {1};
                bins ch2 = {2};
                bins ch3 = {3};
            }

            cp_length: coverpoint len {
                bins short_ = {[1:4]};
                bins medium_ = {[5:8]};
                bins long_ = {[9:16]};
            }

            cp_burst: coverpoint burst {
                bins non_burst = {1};
                bins short_burst = {[2:4]};
                bins long_burst = {[5:8]};
            }

            operation_channel_cross:
                cross cp_operation, cp_channel;

        endgroup


        covergroup arb_cg with function sample(bit [1:0] ch);

            option.per_instance = 1;

            cp_arb_ch: coverpoint ch {
                bins channel[] = {[0:3]};
            }

        endgroup


        function new(string name, uvm_component parent);

            super.new(name, parent);

            dma_cg = new();
            arb_cg = new();

        endfunction


        function void write(dma_transaction tx);

            if (tx == null)
                return;

            sample_count++;

            dma_cg.sample(
                tx.operation,
                tx.channel,
                tx.burst_len,
                tx.length
            );

            arb_cg.sample(tx.channel);

        endfunction


        function void report_phase(uvm_phase phase);

            super.report_phase(phase);

            `uvm_info("COVERAGE_REPORT",
                $sformatf(
                    "Samples=%0d Functional=%0.2f%% Arbitration=%0.2f%%",
                    sample_count,
                    dma_cg.get_inst_coverage(),
                    arb_cg.get_inst_coverage()
                ),
                UVM_LOW
            )

        endfunction

    endclass


    // ============================================================
    // 13. AGENT
    // ============================================================

    class dma_agent extends uvm_agent;

        `uvm_component_utils(dma_agent)

        dma_agent_config cfg;

        dma_sequencer seqr;
        dma_driver drv;
        dma_monitor mon;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction


        function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            if (!uvm_config_db#(dma_agent_config)::get(
                this, "", "cfg", cfg
            ))
                `uvm_fatal("CFG", "Agent configuration missing")

            uvm_config_db#(dma_agent_config)::set(
                this, "mon", "cfg", cfg
            );

            if (cfg.is_active == UVM_ACTIVE) begin

                uvm_config_db#(dma_agent_config)::set(
                    this, "drv", "cfg", cfg
                );

                seqr = dma_sequencer::type_id::create("seqr", this);

                drv = dma_driver::type_id::create("drv", this);

            end

            mon = dma_monitor::type_id::create("mon", this);

        endfunction


        function void connect_phase(uvm_phase phase);

            super.connect_phase(phase);

            if (cfg.is_active == UVM_ACTIVE)
                drv.seq_item_port.connect(seqr.seq_item_export);

        endfunction

    endclass


    // ============================================================
    // 14. ENVIRONMENT: DUAL AGENT
    // ============================================================

    class dma_env extends uvm_env;

        `uvm_component_utils(dma_env)

        dma_agent agent;
        dma_agent agent_b;

        dma_scoreboard scoreboard;
        dma_coverage coverage;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction


        function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            agent = dma_agent::type_id::create("agent", this);

            agent_b = dma_agent::type_id::create("agent_b", this);

            scoreboard =
                dma_scoreboard::type_id::create("scoreboard", this);

            coverage =
                dma_coverage::type_id::create("coverage", this);

        endfunction


        function void connect_phase(uvm_phase phase);

            super.connect_phase(phase);

            agent.drv.expected_ap.connect(
                scoreboard.expected_fifo.analysis_export
            );

            agent.mon.actual_ap.connect(
                scoreboard.actual_fifo.analysis_export
            );

            agent.mon.actual_ap.connect(
                coverage.analysis_export
            );

            // agent_b is passive and observes the same physical interface.
            // Do not connect its duplicate stream to the same coverage
            // collector, otherwise coverage samples would be duplicated.

        endfunction

    endclass


    // ============================================================
    // 15. BASE TEST
    // ============================================================

    class dma_test extends uvm_test;

        `uvm_component_utils(dma_test)

        dma_env env;

        dma_agent_config cfg, cfg_b;

        int expected_count = 20;

        function new(
            string name = "dma_test",
            uvm_component parent = null
        );

            super.new(name, parent);

        endfunction


        function void build_phase(uvm_phase phase);

            virtual dma_if.DRIVER drv_vif;
            virtual dma_if.MONITOR mon_vif;

            super.build_phase(phase);

            if (!uvm_config_db#(virtual dma_if.DRIVER)::get(
                this, "", "drv_vif", drv_vif
            ))
                `uvm_fatal("CFG", "Driver VIF not found")

            if (!uvm_config_db#(virtual dma_if.MONITOR)::get(
                this, "", "mon_vif", mon_vif
            ))
                `uvm_fatal("CFG", "Monitor VIF not found")


            cfg = dma_agent_config::type_id::create("cfg");

            cfg.drv_vif = drv_vif;
            cfg.mon_vif = mon_vif;

            cfg.is_active = UVM_ACTIVE;
            cfg.timeout_cycles = 100;

            cfg.coverage_enable = 1;
            cfg.debug_enable = 1;


            cfg_b = dma_agent_config::type_id::create("cfg_b");

            cfg_b.drv_vif = drv_vif;
            cfg_b.mon_vif = mon_vif;

            cfg_b.is_active = UVM_PASSIVE;
            cfg_b.timeout_cycles = 100;


            uvm_config_db#(dma_agent_config)::set(
                this, "env.agent", "cfg", cfg
            );

            uvm_config_db#(dma_agent_config)::set(
                this, "env.agent_b", "cfg", cfg_b
            );


            // Global driver override.
            dma_driver::type_id::set_type_override(
                dma_debug_driver::get_type()
            );

            env = dma_env::type_id::create("env", this);

        endfunction


        function void start_of_simulation_phase(uvm_phase phase);

            super.start_of_simulation_phase(phase);

            uvm_top.set_report_verbosity_level(UVM_MEDIUM);

            env.agent.drv.set_report_verbosity_level(UVM_HIGH);

            env.agent.drv.set_report_id_verbosity(
                "DMA_DRIVER", UVM_HIGH
            );

            set_report_severity_action(
                UVM_ERROR, UVM_DISPLAY | UVM_COUNT
            );

            uvm_report_server::get_server().set_max_quit_count(10);

        endfunction


        task run_phase(uvm_phase phase);

            dma_sequence seq;

            phase.raise_objection(this);

            seq = dma_sequence::type_id::create("seq");

            seq.start(env.agent.seqr);


            // Watchdog: wait for all expected scoreboard matches.

            fork

                begin

                    wait (env.scoreboard.matched_count == expected_count);

                    `uvm_info("DMA_TEST",
                              "All expected transactions matched",
                              UVM_LOW)

                end

                begin

                    #50000ns;

                    if (env.scoreboard.matched_count != expected_count)
                        `uvm_fatal(
                            "WATCHDOG",
                            $sformatf(
                                "Expected %0d matches, received %0d",
                                expected_count,
                                env.scoreboard.matched_count
                            )
                        )

                end

            join_any

            disable fork;

            phase.drop_objection(this);

        endtask


        function void report_phase(uvm_phase phase);

            uvm_report_server server;

            super.report_phase(phase);

            server = uvm_report_server::get_server();

            `uvm_info("FINAL_REPORT",
                      "============= DMA REGRESSION SUMMARY =============",
                      UVM_LOW)

            `uvm_info("FINAL_REPORT",
                      $sformatf("Driven       = %0d",
                                env.agent.drv.driven_count),
                      UVM_LOW)

            `uvm_info("FINAL_REPORT",
                      $sformatf("Observed     = %0d",
                                env.agent.mon.observed_count),
                      UVM_LOW)

            `uvm_info("FINAL_REPORT",
                      $sformatf("Matched      = %0d",
                                env.scoreboard.matched_count),
                      UVM_LOW)

            `uvm_info("FINAL_REPORT",
                      $sformatf("Mismatches   = %0d",
                                env.scoreboard.mismatch_count),
                      UVM_LOW)

            `uvm_info("FINAL_REPORT",
                      $sformatf("Coverage     = %0.2f%%",
                                env.coverage.dma_cg.get_inst_coverage()),
                      UVM_LOW)

            `uvm_info("FINAL_REPORT",
                      $sformatf("UVM errors   = %0d",
                                server.get_severity_count(UVM_ERROR)),
                      UVM_LOW)

            `uvm_info("FINAL_REPORT",
                      $sformatf("UVM warnings = %0d",
                                server.get_severity_count(UVM_WARNING)),
                      UVM_LOW)

            `uvm_info("FINAL_REPORT",
                      "==================================================",
                      UVM_LOW)


            if (env.scoreboard.matched_count != expected_count ||
                env.scoreboard.mismatch_count != 0 ||
                server.get_severity_count(UVM_ERROR) != 0) begin

                `uvm_error("FINAL_REPORT", "REGRESSION: FAIL")

            end
            else begin

                `uvm_info("FINAL_REPORT", "REGRESSION: PASS", UVM_LOW)

            end

        endfunction

    endclass


    // ============================================================
    // 16. CORRUPT-ID NEGATIVE TEST
    // ============================================================

    class dma_corrupt_id_test extends dma_test;

        `uvm_component_utils(dma_corrupt_id_test)

        function new(
            string name = "dma_corrupt_id_test",
            uvm_component parent = null
        );

            super.new(name, parent);

            expected_count = 4;

        endfunction


        task run_phase(uvm_phase phase);

            dma_corrupt_id_sequence seq;

            phase.raise_objection(this);

            // Enable driver-side ID corruption.
            env.agent.drv.corrupt_id_enable = 1;

            // Permit unmatched entries for this intentional negative test.
            env.scoreboard.allow_unmatched = 1;

            seq = dma_corrupt_id_sequence::type_id::create("seq");

            seq.start(env.agent.seqr);

            // Allow analysis FIFOs and scoreboard workers to drain.
            #100ns;

            phase.drop_objection(this);

        endtask


        // Do not call dma_test.report_phase here:
        // that phase expects successful matches and zero unmatched entries.

        function void report_phase(uvm_phase phase);

            `uvm_info("CORRUPT_ID_REPORT",
                      "============= CORRUPT ID TEST =============",
                      UVM_LOW)

            `uvm_info("CORRUPT_ID_REPORT",
                      $sformatf("Matched=%0d",
                                env.scoreboard.matched_count),
                      UVM_LOW)

            `uvm_info("CORRUPT_ID_REPORT",
                      $sformatf("Expected pending=%0d",
                                env.scoreboard.expected_pending.num()),
                      UVM_LOW)

            `uvm_info("CORRUPT_ID_REPORT",
                      $sformatf("Actual pending=%0d",
                                env.scoreboard.actual_pending.num()),
                      UVM_LOW)


            if (env.scoreboard.matched_count == 0 &&
                env.scoreboard.mismatch_count == 0 &&
                env.scoreboard.expected_pending.num() == 4 &&
                env.scoreboard.actual_pending.num() == 4) begin

                `uvm_info("CORRUPT_ID_REPORT",
                          "CORRUPT-ID TEST: PASS - all four corrupted IDs detected",
                          UVM_LOW)

            end
            else begin

                `uvm_error("CORRUPT_ID_REPORT",
                           "CORRUPT-ID TEST: FAIL")

            end

        endfunction

    endclass


    // ============================================================
    // 17. RESET-DURING-TRANSFER TEST
    // ============================================================

    class dma_reset_test extends dma_test;

        `uvm_component_utils(dma_reset_test)

        virtual dma_if vif_h;

        function new(
            string name = "dma_reset_test",
            uvm_component parent = null
        );

            super.new(name, parent);

            // First transfer completes; second is reset-aborted.
            expected_count = 1;

        endfunction


        function void build_phase(uvm_phase phase);

            super.build_phase(phase);

            if (!uvm_config_db#(virtual dma_if)::get(
                this, "", "top_vif", vif_h
            ))
                `uvm_fatal("CFG", "Reset test requires top_vif")

        endfunction


        task run_phase(uvm_phase phase);

            dma_reset_sequence seq;

            phase.raise_objection(this);

            seq = dma_reset_sequence::type_id::create("seq");

            fork

                begin

                    seq.start(env.agent.seqr);

                end

                begin

                    // Wait for first transfer to finish.

                    wait (env.agent.drv.driven_count == 1);

                    // Wait for second request to become active.

                    wait (vif_h.req === 1'b1);

                    // Allow the second transfer to be accepted and
                    // remain in progress before asserting reset.

                    repeat (2) @(posedge vif_h.clk);

                    `uvm_info("RESET_INJ",
                              "Asserting reset during second transfer",
                              UVM_LOW)

                    vif_h.rst_n = 0;

                    #20ns;

                    vif_h.rst_n = 1;

                    `uvm_info("RESET_INJ",
                              "Reset released",
                              UVM_LOW)

                end

            join

            // Allow scoreboard processing to complete.

            #100ns;

            phase.drop_objection(this);

        endtask

    endclass


    // ============================================================
    // 18. INSTANCE OVERRIDE TEST
    // ============================================================

    class dma_inst_override_test extends dma_test;

        `uvm_component_utils(dma_inst_override_test)

        function new(
            string name = "dma_inst_override_test",
            uvm_component parent = null
        );

            super.new(name, parent);

        endfunction


        function void build_phase(uvm_phase phase);

            // Instance override must be installed before env creation.

            dma_driver::type_id::set_inst_override(
                dma_debug_driver::get_type(),
                "env.agent.drv"
            );

            super.build_phase(phase);

            uvm_factory::get().print();

        endfunction

    endclass

endpackage


// ================================================================
// 19. DUT
// ================================================================

module dma_dut(dma_if.DUT bus);

    logic busy;
    integer remaining_cycles;

    logic [31:0] result_reg;

    always_ff @(posedge bus.clk or negedge bus.rst_n) begin

        if (!bus.rst_n) begin

            busy <= 0;
            remaining_cycles <= 0;
            result_reg <= 0;

            bus.ack <= 0;
            bus.done <= 0;
            bus.result <= 0;

        end
        else begin

            bus.ack <= 0;
            bus.done <= 0;

            if (!busy) begin

                if (bus.req) begin

                    busy <= 1;

                    bus.ack <= 1;

                    remaining_cycles <=
                        (bus.length == 0) ? 1 : bus.length;

                    result_reg <=
                        bus.src_addr
                        ^ bus.dst_addr
                        ^ {16'b0, bus.length}
                        ^ {30'b0, bus.channel}
                        ^ {30'b0, bus.operation}
                        ^ {28'b0, bus.burst_len};

                end

            end
            else begin

                if (remaining_cycles <= 1) begin

                    busy <= 0;

                    remaining_cycles <= 0;

                    bus.done <= 1;

                    bus.result <= result_reg;

                end
                else begin

                    remaining_cycles <= remaining_cycles - 1;

                end

            end

        end

    end

endmodule


// ================================================================
// 20. TOP
// ================================================================

module tb_top;

    import uvm_pkg::*;
    import dma_uvm_pkg::*;

    logic clk;

    dma_if dma_vif(clk);

    initial begin

        clk = 0;

        forever #5ns clk = ~clk;

    end


    initial begin

        dma_vif.rst_n = 0;

        repeat (5) @(posedge clk);

        dma_vif.rst_n = 1;

    end


    dma_dut dut(dma_vif);


    initial begin

        uvm_config_db#(virtual dma_if.DRIVER)::set(
            null,
            "uvm_test_top",
            "drv_vif",
            dma_vif
        );

        uvm_config_db#(virtual dma_if.MONITOR)::set(
            null,
            "uvm_test_top",
            "mon_vif",
            dma_vif
        );

        uvm_config_db#(virtual dma_if)::set(
            null,
            "uvm_test_top",
            "top_vif",
            dma_vif
        );

    //  run_test("dma_test");
    //  run_test("dma_corrupt_id_test");
    //  run_test("dma_reset_test");
      run_test("dma_inst_override_test");

    end

endmodule
