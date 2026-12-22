// ============================================================================
// Day 58 — UVM Callbacks: Registration, Execution, and Error Injection
// ============================================================================
// Core lesson: inject behavior into a component WITHOUT subclassing it.
//   - Driver has 2 hook points: `uvm_do_callbacks(pre_transaction(tr))` and
//     `uvm_do_callbacks(post_transaction(tr))`
//   - Test registers callbacks on the driver from outside
//   - Multiple callbacks run at each hook, in registration order
//   - Each callback has an `enabled` flag; can be disabled individually
//   - `uvm_callbacks #(...)::delete(driver, cb)` removes a callback at runtime
//
// Why callbacks instead of subclassing?
//   - Subclassing requires factory override + hierarchy changes — invasive
//   - Callbacks let the TEST inject behavior into a DRIVER at runtime,
//     without the driver knowing about the test
//   - Error injection, protocol checking, coverage, perf monitoring all use this
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package day58_callback_pkg;
    import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // 1. Transaction
    // -----------------------------------------------------------------------
    class dma_transaction extends uvm_sequence_item;
        int unsigned txn_id;
        bit [1:0]    channel;
        bit [31:0]   src_addr, dst_addr;
        int unsigned length;
        bit          transfer_error;

        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_int(txn_id,         UVM_ALL_ON)
            `uvm_field_int(channel,        UVM_ALL_ON)
            `uvm_field_int(src_addr,       UVM_ALL_ON)
            `uvm_field_int(dst_addr,       UVM_ALL_ON)
            `uvm_field_int(length,         UVM_ALL_ON)
            `uvm_field_int(transfer_error, UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "dma_transaction");
            super.new(name);
        endfunction

        function string convert2string();
            return $sformatf("ID=%0d CH=%0d SRC=0x%08h DST=0x%08h LEN=%0d ERR=%0b",
                             txn_id, channel, src_addr, dst_addr, length, transfer_error);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 2. Base callback — enabled flag (exercise 6)
    // -----------------------------------------------------------------------
    typedef class dma_callback_driver;

    class dma_driver_callback extends uvm_callback;
        `uvm_object_utils(dma_driver_callback)
        bit enabled;

        function new(string name = "dma_driver_callback");
            super.new(name);
            enabled = 1;
        endfunction

        virtual task pre_transaction(dma_transaction tr);
        endtask

        virtual task post_transaction(dma_transaction tr);
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 3. Driver — 2 hook points, no knowledge of callbacks
    // -----------------------------------------------------------------------
    class dma_callback_driver extends uvm_component;
        `uvm_component_utils(dma_callback_driver)

        // Why callbacks instead of subclassing?
        //   Callbacks let the TEST inject behavior into this DRIVER at runtime,
        //   without the driver knowing about the test. The driver just calls
        //   `uvm_do_callbacks(...)` at its hook points; any registered callback
        //   runs. Multiple callbacks can be registered; each can be disabled.
        `uvm_register_cb(dma_callback_driver, dma_driver_callback)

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
            `uvm_info("DRIVER", "started", UVM_MEDIUM)
            for (int i = 0; i < 5; i++) begin
                #10ns;
                tr = dma_transaction::type_id::create($sformatf("tr_%0d", i));
                tr.txn_id = i; tr.channel = i % 4;
                tr.src_addr = 32'h1000_0000 + i*32'h100;
                tr.dst_addr = 32'h2000_0000 + i*32'h100;
                tr.length = (i + 1) * 16;
                tr.transfer_error = 0;

                // HOOK 1 — pre-transaction
                `uvm_do_callbacks(dma_callback_driver, dma_driver_callback, pre_transaction(tr))

                `uvm_info("DRIVER", $sformatf("publish: %s",
                          tr.convert2string()), UVM_MEDIUM)
                analysis_port.write(tr);
                generated_count++;

                // HOOK 2 — post-transaction
                `uvm_do_callbacks(dma_callback_driver, dma_driver_callback, post_transaction(tr))
            end
            `uvm_info("DRIVER", $sformatf("done: generated=%0d", generated_count), UVM_LOW)
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 4. Error injection callback — exercises 1, 2
    // -----------------------------------------------------------------------
    class dma_error_injection_callback extends dma_driver_callback;
        `uvm_object_utils(dma_error_injection_callback)
        int unsigned injection_count;

        function new(string name = "dma_error_injection_callback");
            super.new(name);
            injection_count = 0;
        endfunction

        virtual task pre_transaction(dma_transaction tr);
            if (!enabled) return;
            // Ex1: IDs 1 and 3; Ex2: only channel 2
            if ((tr.txn_id == 1 || tr.txn_id == 3) && tr.channel == 2) begin
                tr.transfer_error = 1;
                injection_count++;
                `uvm_warning("ERROR_INJ", $sformatf("injected ID=%0d CH=%0d",
                              tr.txn_id, tr.channel))
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 5. Delay callback — exercise 3
    // -----------------------------------------------------------------------
    class dma_delay_callback extends dma_driver_callback;
        `uvm_object_utils(dma_delay_callback)

        function new(string name = "dma_delay_callback");
            super.new(name);
        endfunction

        virtual task pre_transaction(dma_transaction tr);
            if (!enabled) return;
            #5ns;   // callbacks are tasks — they can consume time
            `uvm_info("DELAY_CB", $sformatf("delayed ID=%0d by 5ns", tr.txn_id), UVM_MEDIUM)
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 6. Address modification callback — exercise 4
    // -----------------------------------------------------------------------
    class dma_address_modification_callback extends dma_driver_callback;
        `uvm_object_utils(dma_address_modification_callback)

        function new(string name = "dma_address_modification_callback");
            super.new(name);
        endfunction

        virtual task pre_transaction(dma_transaction tr);
            if (!enabled) return;
            if (tr.txn_id == 4) begin
                tr.dst_addr = 32'hDEAD_BEEF;
                `uvm_info("ADDR_CB", $sformatf("ID=4 dst -> 0x%08h", tr.dst_addr), UVM_LOW)
            end
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 7. Performance callback — exercise 7
    // -----------------------------------------------------------------------
    class dma_performance_callback extends dma_driver_callback;
        `uvm_object_utils(dma_performance_callback)
        int unsigned channel_counts[4];

        function new(string name = "dma_performance_callback");
            super.new(name);
            foreach (channel_counts[i]) channel_counts[i] = 0;
        endfunction

        virtual task post_transaction(dma_transaction tr);
            if (!enabled) return;
            if (tr.channel < 4) channel_counts[tr.channel]++;
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 8. Logging callback — used by exercise 5 (delete demo)
    // -----------------------------------------------------------------------
    class dma_logging_callback extends dma_driver_callback;
        `uvm_object_utils(dma_logging_callback)
        int unsigned pre_count, post_count;

        function new(string name = "dma_logging_callback");
            super.new(name);
            pre_count = 0;
            post_count = 0;
        endfunction

        virtual task pre_transaction(dma_transaction tr);
            if (!enabled) return;
            pre_count++;
            `uvm_info("LOG_CB", $sformatf("PRE ID=%0d", tr.txn_id), UVM_MEDIUM)
        endtask

        virtual task post_transaction(dma_transaction tr);
            if (!enabled) return;
            post_count++;
            `uvm_info("LOG_CB", $sformatf("POST ID=%0d ERR=%0b", tr.txn_id, tr.transfer_error), UVM_MEDIUM)
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 9. Collector
    // -----------------------------------------------------------------------
    class dma_collector extends uvm_component;
        `uvm_component_utils(dma_collector)
        uvm_analysis_imp #(dma_transaction, dma_collector) analysis_imp;
        int unsigned received_count, error_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            analysis_imp = new("analysis_imp", this);
            received_count = 0; error_count = 0;
        endfunction

        function void write(dma_transaction tr);
            received_count++;
            if (tr.transfer_error) error_count++;
            `uvm_info("COLLECTOR", $sformatf("recv: %s",
                      tr.convert2string()), UVM_MEDIUM)
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("COLLECTOR_REPORT",
                $sformatf("received=%0d errors=%0d",
                          received_count, error_count), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 10. Environment
    // -----------------------------------------------------------------------
    class dma_callback_env extends uvm_env;
        `uvm_component_utils(dma_callback_env)
        dma_callback_driver driver;
        dma_collector       collector;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            driver    = dma_callback_driver::type_id::create("driver", this);
            collector = dma_collector::type_id::create("collector", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            driver.analysis_port.connect(collector.analysis_imp);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 11. Test — exercises 5, 6 demonstrated observably
    // -----------------------------------------------------------------------
    class dma_callback_test extends uvm_test;
        `uvm_component_utils(dma_callback_test)

        dma_callback_env                 env;
        dma_error_injection_callback     error_cb;
        dma_delay_callback               delay_cb;
        dma_address_modification_callback addr_cb;
        dma_performance_callback         perf_cb;
        dma_logging_callback             logging_cb;

        function new(string name = "dma_callback_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction
function void build_phase(uvm_phase phase);
    super.build_phase(phase);

    env = dma_callback_env::type_id::create("env", this);

    // Create callbacks
    error_cb   = dma_error_injection_callback::type_id::create("error_cb");
    delay_cb   = dma_delay_callback::type_id::create("delay_cb");
    addr_cb    = dma_address_modification_callback::type_id::create("addr_cb");
    perf_cb    = dma_performance_callback::type_id::create("perf_cb");
    logging_cb = dma_logging_callback::type_id::create("logging_cb");

    // Disable delay callback
    delay_cb.enabled = 0;
endfunction


function void end_of_elaboration_phase(uvm_phase phase);
    super.end_of_elaboration_phase(phase);

    // Driver has now been constructed.
    if (env == null || env.driver == null)
        `uvm_fatal("CALLBACK", "Driver handle is null")

    // Register callbacks
    uvm_callbacks #(dma_callback_driver, dma_driver_callback)::add(
        env.driver, error_cb);

    uvm_callbacks #(dma_callback_driver, dma_driver_callback)::add(
        env.driver, delay_cb);

    uvm_callbacks #(dma_callback_driver, dma_driver_callback)::add(
        env.driver, addr_cb);

    uvm_callbacks #(dma_callback_driver, dma_driver_callback)::add(
        env.driver, perf_cb);

    uvm_callbacks #(dma_callback_driver, dma_driver_callback)::add(
        env.driver, logging_cb);

    `uvm_info("TEST", "All five callbacks registered successfully", UVM_LOW)
endfunction


        task run_phase(uvm_phase phase);
            phase.raise_objection(this);
            `uvm_info("TEST", "started", UVM_LOW)

            // Let first 2 transactions run, then delete logging_cb (Ex5)
            #25ns;
            `uvm_info("TEST", "Ex5: deleting logging_cb — it should stop firing from now", UVM_LOW)
            uvm_callbacks #(dma_callback_driver, dma_driver_callback)::delete(env.driver, logging_cb);

            #75ns;   // let remaining 3 transactions run
            `uvm_info("TEST", "completed", UVM_LOW)
            phase.drop_objection(this);
        endtask

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("REPORT",
                $sformatf("Ex1/2: error injections=%0d (expect 1 — ID=1 CH=2; ID=3 CH=3, so only ID=1 CH=2 fires)",
                          error_cb.injection_count), UVM_NONE)
            `uvm_info("REPORT",
                $sformatf("Ex3: delay_cb disabled — no DELAY_CB logs expected"), UVM_NONE)
            `uvm_info("REPORT",
                $sformatf("Ex4: addr_cb should have modified ID=4 dst to 0xDEADBEEF"), UVM_NONE)
            `uvm_info("REPORT",
                $sformatf("Ex5: logging_cb pre_count=%0d post_count=%0d (expect 2 each — deleted after 2nd tx)",
                          logging_cb.pre_count, logging_cb.post_count), UVM_NONE)
            `uvm_info("REPORT",
                $sformatf("Ex7: perf channel_counts CH0=%0d CH1=%0d CH2=%0d CH3=%0d",
                          perf_cb.channel_counts[0], perf_cb.channel_counts[1],
                          perf_cb.channel_counts[2], perf_cb.channel_counts[3]), UVM_NONE)
        endfunction
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import day58_callback_pkg::*;
    initial begin
        run_test("dma_callback_test");
    end
endmodule
