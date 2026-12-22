// Code your design here
// ============================================================================
// Day 56 — Custom UVM TLM Communication Components
// ============================================================================
// Core lesson: build a custom component that simultaneously implements
//   - uvm_put_imp  (producer pushes into it)
//   - uvm_get_imp  (consumer pulls from it)
//   - uvm_analysis_port (broadcasts ACCEPTED transactions to observers)
//
// Why broadcast from a buffer?
//   The buffer is the last point before consumption. Anything it accepts
//   has passed the producer's checks (and the filter, in this file).
//   A downstream collector sees exactly what was accepted, at the time
//   it was accepted — a MONITOR-LIKE observation point.
//
// Extensions over the base:
//   - Configurable depth via uvm_config_db (exercise 3)
//   - Filter: only broadcast length >= 32 (exercise 4)
//   - Producer: try_put with blocking fallback (exercise 1)
//   - Consumer: try_get loop with empty tracking (exercise 2)
//   - Collector: per-channel counters (exercise 5)
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package day56_custom_tlm_pkg;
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
    // 2. Custom DMA Buffer — put_imp + get_imp + analysis_port
    // -----------------------------------------------------------------------
    class dma_custom_buffer extends uvm_component;
        `uvm_component_utils(dma_custom_buffer)

        // Configurable depth (exercise 3)
        int unsigned depth = 2;

        uvm_put_imp #(dma_transaction, dma_custom_buffer) put_imp;
        uvm_get_imp #(dma_transaction, dma_custom_buffer) get_imp;

        // Broadcast ACCEPTED transactions (observation point)
        uvm_analysis_port #(dma_transaction) analysis_port;

        dma_transaction transaction_queue[$];
        int unsigned total_puts, total_gets;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            put_imp = new("put_imp", this);
            get_imp = new("get_imp", this);
            analysis_port = new("analysis_port", this);
            total_puts = 0;
            total_gets = 0;

            // Exercise 3: configurable depth
            if (!uvm_config_db #(int unsigned)::get(this, "", "depth", depth))
                `uvm_info("BUFFER", $sformatf("default depth = %0d", depth), UVM_LOW)
            else
                `uvm_info("BUFFER", $sformatf("configured depth = %0d", depth), UVM_LOW)
        endfunction

        // PUT interface
        task put(input dma_transaction tr);
            while (!try_put(tr)) #1ns;
        endtask

        function bit try_put(input dma_transaction tr);
            if (!can_put()) return 0;
            transaction_queue.push_back(tr);
            total_puts++;
            `uvm_info("BUFFER", $sformatf("put ID=%0d q=%0d/%0d",
                      tr.txn_id, transaction_queue.size(), depth), UVM_MEDIUM)

            // Exercise 4: filter — only broadcast length >= 32
            if (tr.length >= 32)
                analysis_port.write(tr);
            else
                `uvm_info("BUFFER", $sformatf("filtered ID=%0d (LEN=%0d < 32)",
                          tr.txn_id, tr.length), UVM_MEDIUM)
            return 1;
        endfunction

        function bit can_put();
            return (transaction_queue.size() < depth);
        endfunction

        // GET interface
        task get(output dma_transaction tr);
            tr = null;
            while (!try_get(tr)) #1ns;
        endtask

        function bit try_get(output dma_transaction tr);
            tr = null;
            if (!can_get()) return 0;
            tr = transaction_queue.pop_front();
            total_gets++;
            `uvm_info("BUFFER", $sformatf("get ID=%0d q=%0d/%0d",
                      tr.txn_id, transaction_queue.size(), depth), UVM_MEDIUM)
            return 1;
        endfunction

        function bit can_get();
            return (transaction_queue.size() > 0);
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("BUFFER_REPORT",
                $sformatf("depth=%0d puts=%0d gets=%0d remaining=%0d",
                          depth, total_puts, total_gets, transaction_queue.size()), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 3. Collector — per-channel counters (exercise 5)
    // -----------------------------------------------------------------------
    class dma_analysis_collector extends uvm_component;
        `uvm_component_utils(dma_analysis_collector)

        uvm_analysis_imp #(dma_transaction, dma_analysis_collector) analysis_imp;
        int unsigned observed_count;
        int unsigned channel_counts[4];

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            analysis_imp = new("analysis_imp", this);
            observed_count = 0;
            foreach (channel_counts[i]) channel_counts[i] = 0;
        endfunction

        function void write(dma_transaction tr);   // must be function
            observed_count++;
            if (tr.channel < 4) channel_counts[tr.channel]++;
            `uvm_info("COLLECTOR", $sformatf("observed: %s",
                      tr.convert2string()), UVM_MEDIUM)
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("COLLECTOR_REPORT",
                $sformatf("observed=%0d CH0=%0d CH1=%0d CH2=%0d CH3=%0d",
                          observed_count,
                          channel_counts[0], channel_counts[1],
                          channel_counts[2], channel_counts[3]), UVM_NONE)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 4. Producer — try_put with blocking fallback (exercise 1)
    // -----------------------------------------------------------------------
    class dma_producer extends uvm_component;
        `uvm_component_utils(dma_producer)
        uvm_put_port #(dma_transaction) put_port;
        int unsigned produced_count, success_puts, failed_puts;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            put_port = new("put_port", this);
            produced_count = 0;
            success_puts   = 0;
            failed_puts    = 0;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            `uvm_info("PRODUCER", "start (try_put mode)", UVM_MEDIUM)
            for (int i = 0; i < 6; i++) begin
                #5ns;
                tr = dma_transaction::type_id::create($sformatf("tr_%0d", i));
                tr.txn_id   = i;
                tr.channel  = i % 4;
                tr.src_addr = 32'h1000_0000 + (i * 32'h100);
                tr.dst_addr = 32'h2000_0000 + (i * 32'h100);
                tr.length   = (i + 1) * 16;   // i=0 → 16 (filtered), i≥1 → ≥32

                if (put_port.try_put(tr)) begin
                    success_puts++;
                    `uvm_info("PRODUCER", $sformatf("[try_put OK] %s",
                              tr.convert2string()), UVM_MEDIUM)
                end else begin
                    failed_puts++;
                    `uvm_info("PRODUCER", $sformatf("[try_put FULL] falling back to put: %s",
                              tr.convert2string()), UVM_LOW)
                    put_port.put(tr);   // blocking fallback
                    success_puts++;
                end
                produced_count++;
            end
            `uvm_info("PRODUCER", $sformatf("done: total=%0d success=%0d failed=%0d",
                      produced_count, success_puts, failed_puts), UVM_LOW)
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 5. Consumer — try_get loop with empty tracking (exercise 2)
    // -----------------------------------------------------------------------
    class dma_consumer extends uvm_component;
        `uvm_component_utils(dma_consumer)
        uvm_get_port #(dma_transaction) get_port;
        int unsigned consumed_count, empty_checks;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            get_port = new("get_port", this);
            consumed_count = 0;
            empty_checks   = 0;
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction tr;
            `uvm_info("CONSUMER", "start", UVM_MEDIUM)
            #20ns;   // let buffer fill

            repeat (6) begin
                while (!get_port.try_get(tr)) begin
                    empty_checks++;
                    `uvm_info("CONSUMER", "[try_get EMPTY]", UVM_LOW)
                    #5ns;
                end
                consumed_count++;
                `uvm_info("CONSUMER", $sformatf("got: %s",
                          tr.convert2string()), UVM_MEDIUM)
                #5ns;
            end
            `uvm_info("CONSUMER", $sformatf("done: consumed=%0d empty_checks=%0d",
                      consumed_count, empty_checks), UVM_LOW)
        endtask
    endclass


    // -----------------------------------------------------------------------
    // 6. Environment
    // -----------------------------------------------------------------------
    class dma_custom_tlm_env extends uvm_env;
        `uvm_component_utils(dma_custom_tlm_env)
        dma_custom_buffer      buffer;
        dma_producer           producer;
        dma_consumer           consumer;
        dma_analysis_collector collector;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            // Exercise 3: set buffer depth
            uvm_config_db #(int unsigned)::set(this, "buffer", "depth", 2);
            buffer    = dma_custom_buffer::type_id::create("buffer", this);
            producer  = dma_producer::type_id::create("producer", this);
            consumer  = dma_consumer::type_id::create("consumer", this);
            collector = dma_analysis_collector::type_id::create("collector", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            producer.put_port.connect(buffer.put_imp);
            consumer.get_port.connect(buffer.get_imp);
            buffer.analysis_port.connect(collector.analysis_imp);
            `uvm_info("ENV", "custom TLM connections complete", UVM_LOW)
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 7. Test
    // -----------------------------------------------------------------------
    class dma_custom_tlm_test extends uvm_test;
        `uvm_component_utils(dma_custom_tlm_test)
        dma_custom_tlm_env env;

        function new(string name = "dma_custom_tlm_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_custom_tlm_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            phase.raise_objection(this);
            `uvm_info("TEST", "Day 56 custom TLM test started", UVM_LOW)
            #120ns;
            `uvm_info("TEST", "Day 56 custom TLM test completed", UVM_LOW)
            phase.drop_objection(this);
        endtask
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import day56_custom_tlm_pkg::*;
    initial begin
        run_test("dma_custom_tlm_test");
    end
endmodule
