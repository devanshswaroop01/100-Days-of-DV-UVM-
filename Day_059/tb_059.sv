// ============================================================================
// Day 59 — Advanced UVM Phases, Objections, Drain Time, and Timeouts
// ============================================================================
// Core lesson: objections control when the run phase ends.
//   - Every component that calls raise_objection(this) becomes an "owner"
//   - The phase ends when ALL owners have dropped
//   - set_drain_time(owner, N) applies to that owner: after it drops,
//     wait N ns before the phase can end
//   - set_timeout(T) is a hard cap: if the phase hasn't ended by T,
//     UVM issues a fatal error
//   - phase_ready_to_end() fires when the objection count hits 0 — you can
//     raise a NEW objection to extend the phase
//
// Four objection owners in this file:
//   driver     — generates 5 transactions
//   monitor    — observes 5 transactions
//   checker    — event-driven sync, waits for 5 transaction_completed events
//   scoreboard — verifies 5 transactions
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package day59_objection_pkg;
    import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // 1. Transaction
    // -----------------------------------------------------------------------
    class dma_transaction extends uvm_sequence_item;
        int unsigned txn_id;
        bit [1:0]    channel;
        bit [31:0]   src_addr, dst_addr;
        int unsigned length;

        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_int(txn_id,   UVM_ALL_ON)
            `uvm_field_int(channel,  UVM_ALL_ON)
            `uvm_field_int(src_addr, UVM_ALL_ON)
            `uvm_field_int(dst_addr, UVM_ALL_ON)
            `uvm_field_int(length,   UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_transaction");
            super.new(name);
        endfunction

        function string convert2string();
            return $sformatf("ID=%0d CH=%0d SRC=0x%08h DST=0x%08h LEN=%0d",
                             txn_id, channel, src_addr, dst_addr, length);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 2. Driver — objection owner #1
    // -----------------------------------------------------------------------
    class dma_driver extends uvm_component;
        `uvm_component_utils(dma_driver)
        uvm_analysis_port #(dma_transaction) analysis_port;
        int unsigned generated_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            analysis_port = new("analysis_port", this);
            generated_count = 0;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            phase.raise_objection(this, "driver generating 5 transactions");
            `uvm_info("DRIVER", "started", UVM_MEDIUM)
            for (int i = 0; i < 5; i++) begin
                #10ns;
                tr = dma_transaction::type_id::create($sformatf("tr_%0d", i));
                tr.txn_id = i; tr.channel = i % 4;
                tr.src_addr = 32'h1000_0000 + i*32'h100;
                tr.dst_addr = 32'h2000_0000 + i*32'h100;
                tr.length = (i + 1) * 16;
                `uvm_info("DRIVER", $sformatf("publish: %s",
                          tr.convert2string()), UVM_MEDIUM)
                analysis_port.write(tr);
                generated_count++;
            end
            `uvm_info("DRIVER", $sformatf("done: generated=%0d", generated_count), UVM_LOW)
            phase.drop_objection(this, "driver done");
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 3. Monitor — objection owner #2 (exercise 1)
    // -----------------------------------------------------------------------
    class dma_independent_monitor extends uvm_component;
        `uvm_component_utils(dma_independent_monitor)
        uvm_analysis_imp #(dma_transaction, dma_independent_monitor) analysis_imp;
        int unsigned observed_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            analysis_imp = new("analysis_imp", this);
            observed_count = 0;
        endfunction

        function void write(dma_transaction tr);
            observed_count++;
            `uvm_info("MONITOR", $sformatf("observed ID=%0d", tr.txn_id), UVM_MEDIUM)
        endfunction

        task run_phase(uvm_phase phase);
            phase.raise_objection(this, "monitor observing 5 transactions");
            wait (observed_count == 5);
            `uvm_info("MONITOR", "observed 5, dropping", UVM_LOW)
            phase.drop_objection(this, "monitor done");
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 4. Checker — objection owner #3, event-driven sync (exercise 4),
    //    phase_ready_to_end extension (exercise 5)
    // -----------------------------------------------------------------------
    class dma_checker extends uvm_component;
        `uvm_component_utils(dma_checker)
        uvm_analysis_imp #(dma_transaction, dma_checker) analysis_imp;
        int unsigned received_count, error_count;
        event transaction_completed_event;   // exercise 4
        bit phase_extended_once;             // exercise 5 guard

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            analysis_imp = new("analysis_imp", this);
            received_count = 0; error_count = 0;
            phase_extended_once = 0;
        endfunction

        function void write(dma_transaction tr);
            received_count++;
            `uvm_info("CHECKER", $sformatf("recv: %s", tr.convert2string()), UVM_MEDIUM)
            if (tr.length == 0) begin
                error_count++;
                `uvm_error("CHECKER", "zero-length transfer")
            end
            if (tr.src_addr == tr.dst_addr) begin
                error_count++;
                `uvm_error("CHECKER", "src == dst")
            end
            -> transaction_completed_event;   // exercise 4
        endfunction

        // Exercise 5: extend run phase if it's about to end prematurely.
        // phase_ready_to_end() fires when the objection count hits 0.
        // Raising a new objection RESTARTS the phase. The `#30ns` is
        // arbitrary — it gives the driver time to finish if the phase
        // ended early. The `phase_extended_once` guard prevents an
        // infinite extension loop.
        virtual function void phase_ready_to_end(uvm_phase phase);
            if (phase.get_name() == "run") begin
                if (received_count < 5 && !phase_extended_once) begin
                    phase_extended_once = 1;
                    phase.raise_objection(this, "extending run phase");
                    `uvm_warning("CHECKER", "run phase ended prematurely — extending")
                    fork
                        begin
                            #30ns;
                            phase.drop_objection(this, "extension done");
                        end
                    join_none
                end
            end
        endfunction

        task run_phase(uvm_phase phase);
            phase.raise_objection(this, "checker waiting for 5 events");
            `uvm_info("CHECKER", "started", UVM_MEDIUM)
            // Exercise 4: event-driven sync instead of polling received_count
            repeat (5) @(transaction_completed_event);
            `uvm_info("CHECKER", "5 events received, done", UVM_LOW)
            phase.drop_objection(this, "checker done");
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("CHECKER_REPORT",
                $sformatf("received=%0d errors=%0d", received_count, error_count), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 5. Scoreboard — objection owner #4 (exercise 6)
    // -----------------------------------------------------------------------
    class dma_scoreboard extends uvm_component;
        `uvm_component_utils(dma_scoreboard)
        uvm_analysis_imp #(dma_transaction, dma_scoreboard) analysis_imp;
        int unsigned matched_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            analysis_imp = new("analysis_imp", this);
            matched_count = 0;
        endfunction

        function void write(dma_transaction tr);
            matched_count++;
            `uvm_info("SCOREBOARD", $sformatf("verified ID=%0d", tr.txn_id), UVM_MEDIUM)
        endfunction

        task run_phase(uvm_phase phase);
            phase.raise_objection(this, "scoreboard verifying 5");
            wait (matched_count == 5);
            `uvm_info("SCOREBOARD", "5 verified, done", UVM_LOW)
            phase.drop_objection(this, "scoreboard done");
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 6. Environment
    // -----------------------------------------------------------------------
    class dma_objection_env extends uvm_env;
        `uvm_component_utils(dma_objection_env)
        dma_driver                driver;
        dma_independent_monitor   monitor;
        dma_checker               checker;
        dma_scoreboard            scoreboard;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            driver     = dma_driver::type_id::create("driver", this);
            monitor    = dma_independent_monitor::type_id::create("monitor", this);
            checker    = dma_checker::type_id::create("checker", this);
            scoreboard = dma_scoreboard::type_id::create("scoreboard", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            driver.analysis_port.connect(monitor.analysis_imp);
            driver.analysis_port.connect(checker.analysis_imp);
            driver.analysis_port.connect(scoreboard.analysis_imp);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 7. Test — drain time + timeout + objection owner #5
    // -----------------------------------------------------------------------
    class dma_objection_test extends uvm_test;
        `uvm_component_utils(dma_objection_test)
        dma_objection_env env;

        function new(string name = "dma_objection_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_objection_env::type_id::create("env", this);
            // Hard timeout: if the phase hasn't ended by 200ns, UVM fatals
            uvm_root::get().set_timeout(200ns, 1);
            `uvm_info("TEST", "timeout=200ns", UVM_LOW)
        endfunction

        task run_phase(uvm_phase phase);
            phase.raise_objection(this, "test controlling overall sim");

            // How objections work:
            //   - Every component that calls raise_objection(this) is an owner
            //   - The phase ends when ALL owners have called drop_objection
            //   - set_drain_time(owner, N) applies to THIS owner's drop:
            //     after this owner drops, wait N ns before the phase can end
            //   - The drain gives monitor/checker/scoreboard time to finish
            //     processing the last transaction
            //   - set_timeout(T) is a HARD cap: if the phase hasn't ended by T,
            //     UVM issues a fatal error
            phase.get_objection().set_drain_time(this, 20ns);
            `uvm_info("TEST", "started; drain=20ns", UVM_LOW)

            wait (env.checker.received_count == 5);
            #5ns;
            `uvm_info("TEST", "all expected transactions received", UVM_LOW)
            phase.drop_objection(this, "test done");
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("TEST_REPORT",
                $sformatf("driver=%0d monitor=%0d checker=%0d scoreboard=%0d",
                          env.driver.generated_count,
                          env.monitor.observed_count,
                          env.checker.received_count,
                          env.scoreboard.matched_count), UVM_NONE)
        endfunction
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import day59_objection_pkg::*;
    initial begin
        run_test("dma_objection_test");
    end
endmodule
