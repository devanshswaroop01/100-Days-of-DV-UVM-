

// ============================================================================
// Day 42 — UVM Transactions, Factory, Copy/Clone/Compare,
//           Field Automation
// ============================================================================
// Base: dma_uvm_pkg with dma_transaction + dma_debug_transaction
// All 5 assignments integrated into a single testbench:
//   1. Extended fields (priority, interrupt_enable)
//   2. Copy + mismatch detection
//   3. Clone + independence verification
//   4. Factory override to a new derived type
//   5. UVM_NOCOMPARE on monitor_timestamp
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"


// ============================================================================
// PACKAGE
// ============================================================================
package dma_uvm_pkg;
    import uvm_pkg::*;

    // ------------------------------------------------------------------------
    // DMA operation enum
    // ------------------------------------------------------------------------
    typedef enum bit [1:0] {
        DMA_READ  = 2'b00,
        DMA_WRITE = 2'b01,
        DMA_BURST = 2'b10
    } dma_operation_e;


    // ========================================================================
    // BASE DMA TRANSACTION
    // ========================================================================
    class dma_transaction extends uvm_sequence_item;
        rand dma_operation_e operation;
        rand bit [1:0]        channel;
        rand bit [31:0]       src_addr;
        rand bit [31:0]       dst_addr;
        rand bit [15:0]       length;
        rand bit [7:0]        transaction_id;
        rand bit [3:0]        burst_len;

        // ---- Assignment 1: Extended fields ----
      rand bit [3:0]        priority1;
        rand bit              interrupt_enable;

        // ---- Assignment 5: Timestamp (EXCLUDED from compare) ----
        int                   monitor_timestamp;   // NOT rand — set by monitor

      byte unsigned payload[]; 

        // ---- Constraints ----
        constraint channel_c {
            channel inside {[0:3]};
        }
        constraint address_c {
            src_addr inside {[32'h1000:32'hFFFF]};
            dst_addr inside {[32'h1000:32'hFFFF]};
        }
        constraint length_c {
            length inside {[1:256]};
        }
        constraint burst_c {
            if (operation == DMA_BURST)
                burst_len inside {[2:8]};
            else
                burst_len == 1;
        }
        // Assignment 1: Constraint on new field
        constraint priority_c {
            priority1 inside {[0:15]};
        }

        // ---- Factory registration + field automation ----
        `uvm_object_utils_begin(dma_transaction)
            `uvm_field_enum(dma_operation_e, operation,        UVM_DEFAULT)
            `uvm_field_int(channel,                            UVM_DEFAULT)
            `uvm_field_int(src_addr,                           UVM_DEFAULT)
            `uvm_field_int(dst_addr,                           UVM_DEFAULT)
            `uvm_field_int(length,                             UVM_DEFAULT)
            `uvm_field_int(transaction_id,                     UVM_DEFAULT)
            `uvm_field_int(burst_len,                          UVM_DEFAULT)
        	`uvm_field_int(priority1,                           UVM_DEFAULT)  // Assign 1
            `uvm_field_int(interrupt_enable,                   UVM_DEFAULT)  // Assign 1
            `uvm_field_int(monitor_timestamp,                  UVM_NOCOMPARE)// Assign 5
            `uvm_field_array_int(payload,                      UVM_DEFAULT)
        `uvm_object_utils_end

        function new(string name = "dma_transaction");
            super.new(name);
        endfunction

        function string convert2string();
            return $sformatf(
                "ID=%0d OP=%s CH=%0d SRC=%08h DST=%08h LEN=%0d BURST=%0d PRI=%0d INT=%0b TS=%0d",
                transaction_id, operation.name(), channel,
                src_addr, dst_addr, length, burst_len,
                priority1, interrupt_enable, monitor_timestamp
            );
        endfunction
    endclass


    // ========================================================================
    // DERIVED DEBUG TRANSACTION (from base file)
    // ========================================================================
    class dma_debug_transaction extends dma_transaction;
        int debug_tag;

        `uvm_object_utils_begin(dma_debug_transaction)
            `uvm_field_int(debug_tag, UVM_DEFAULT)
        `uvm_object_utils_end

        function new(string name = "dma_debug_transaction");
            super.new(name);
        endfunction
    endclass


    // ========================================================================
    // Assignment 4: dma_extended_transaction (new derived type for override test)
    // ========================================================================
    class dma_extended_transaction extends dma_transaction;
        int debug_counter;

        `uvm_object_utils_begin(dma_extended_transaction)
            `uvm_field_int(debug_counter, UVM_DEFAULT)
        `uvm_object_utils_end

        function new(string name = "dma_extended_transaction");
            super.new(name);
        endfunction
    endclass


    // ========================================================================
    // TEST — All 5 assignments integrated
    // ========================================================================
    class dma_transaction_test extends uvm_test;
        `uvm_component_utils(dma_transaction_test)

        function new(string name = "dma_transaction_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction         tx1, tx2, tx_clone;
            dma_transaction         overridden_tx;
            dma_debug_transaction   debug_tx;
            uvm_object              cloned_object;

            // Assignment 2 vars
            dma_transaction         copy_src, copy_dst;

            // Assignment 3 vars
            dma_transaction         clone_orig, clone_obj;
            bit [1:0]               orig_channel;

            // Assignment 5 vars
            dma_transaction         cmp_base, cmp_ts;

            phase.raise_objection(this);

            // ================================================================
            // BASE: create, randomize, payload, print
            // ================================================================
            `uvm_info("DAY42", "===== 1. Create + Randomize + Print =====", UVM_LOW)
            tx1 = dma_transaction::type_id::create("tx1");
            if (!tx1.randomize())
                `uvm_fatal("RAND", "Transaction randomization failed")

            tx1.payload = new[4];
            tx1.payload[0] = 8'h11;
            tx1.payload[1] = 8'h22;
            tx1.payload[2] = 8'h33;
            tx1.payload[3] = 8'h44;

            tx1.print();
            `uvm_info("SPRINT", tx1.sprint(), UVM_LOW)
            `uvm_info("STRING", tx1.convert2string(), UVM_LOW)

            // ================================================================
            // BASE: copy + compare
            // ================================================================
            `uvm_info("DAY42", "===== 2. Copy + Compare =====", UVM_LOW)
            tx2 = dma_transaction::type_id::create("tx2");
            tx2.copy(tx1);
            if (tx1.compare(tx2))
                `uvm_info("COPY", "COPY PASSED", UVM_LOW)
            else
                `uvm_error("COPY", "COPY FAILED")

            // ================================================================
            // BASE: clone + compare
            // ================================================================
            `uvm_info("DAY42", "===== 3. Clone + Compare =====", UVM_LOW)
            cloned_object = tx1.clone();
            if (!$cast(tx_clone, cloned_object))
                `uvm_fatal("CLONE", "Clone cast failed")
            if (tx1.compare(tx_clone))
                `uvm_info("CLONE", "CLONE PASSED", UVM_LOW)
            else
                `uvm_error("CLONE", "CLONE FAILED")

            // ================================================================
            // BASE: compare mismatch
            // ================================================================
            `uvm_info("DAY42", "===== 4. Compare Mismatch Detection =====", UVM_LOW)
            tx2.length = tx2.length + 1;
            if (!tx1.compare(tx2))
                `uvm_info("COMPARE", "Expected mismatch detected", UVM_LOW)
            else
                `uvm_error("COMPARE", "Mismatch was not detected")

            // ================================================================
            // Assignment 2: Copy + mismatch detection (focused test)
            // ================================================================
            `uvm_info("DAY42", "===== A2. Copy + Mismatch (dst_addr) =====", UVM_LOW)
            copy_src = dma_transaction::type_id::create("copy_src");
            if (!copy_src.randomize())
                `uvm_fatal("RAND", "Copy src randomize failed")

            copy_dst = dma_transaction::type_id::create("copy_dst");
            copy_dst.copy(copy_src);

            if (copy_src.compare(copy_dst))
                `uvm_info("A2", "First comparison passed (copy matches)", UVM_LOW)
            else
                `uvm_error("A2", "First comparison failed unexpectedly")

            copy_dst.dst_addr = copy_dst.dst_addr + 32'h10;
            if (!copy_src.compare(copy_dst))
                `uvm_info("A2", "Mismatch detected as expected after dst_addr change", UVM_LOW)
            else
                `uvm_error("A2", "Modified dst_addr not detected")

            // ================================================================
            // Assignment 3: Clone independence
            // ================================================================
            `uvm_info("DAY42", "===== A3. Clone Independence =====", UVM_LOW)
            clone_orig = dma_transaction::type_id::create("clone_orig");
            if (!clone_orig.randomize())
                `uvm_fatal("RAND", "Clone orig randomize failed")

            orig_channel = clone_orig.channel;

            // FIXED: null check before cast
            if (!$cast(clone_obj, clone_orig.clone()))
                `uvm_fatal("A3", "Clone cast failed")

            // Modify clone's channel — must NOT affect original
            clone_obj.channel = (orig_channel == 2'b11) ? 2'b00 : (orig_channel + 1);

            if (clone_orig.channel == orig_channel)
                `uvm_info("A3", "Original unaffected by clone modification", UVM_LOW)
            else
                `uvm_error("A3", "Original channel changed! Clone is not independent")

            if (!clone_orig.compare(clone_obj))
                `uvm_info("A3", "Comparison correctly detected channel difference", UVM_LOW)
            else
                `uvm_error("A3", "Comparison missed channel mismatch")

            // ================================================================
            // BASE: Factory override (dma_transaction → dma_debug_transaction)
            // ================================================================
            `uvm_info("DAY42", "===== 5. Factory Override (debug) =====", UVM_LOW)
            dma_transaction::type_id::set_type_override(
                dma_debug_transaction::get_type()
            );

            overridden_tx = dma_transaction::type_id::create("overridden_tx");
            if ($cast(debug_tx, overridden_tx)) begin
                debug_tx.debug_tag = 100;
                `uvm_info("FACTORY", $sformatf("Override PASSED: debug_tag=%0d",
                          debug_tx.debug_tag), UVM_LOW)
            end else begin
                `uvm_error("FACTORY", "Factory override FAILED")
            end

            // ================================================================
            // Assignment 4: Factory override to a DIFFERENT derived type
            //               (dma_extended_transaction)
            // ================================================================
            // Note: the debug override above is now active. We need to
            // clear it or use a different override mechanism. Use
            // set_inst_override (path-specific) or re-override.
            `uvm_info("DAY42", "===== A4. Override to dma_extended_transaction =====", UVM_LOW)

            // Re-override to extended (last override wins for subsequent create)
            dma_transaction::type_id::set_type_override(
                dma_extended_transaction::get_type()
            );

            begin
                dma_extended_transaction ext_tx;
                dma_transaction          base_handle;

                base_handle = dma_transaction::type_id::create("base_handle");
                if ($cast(ext_tx, base_handle)) begin
                    ext_tx.debug_counter = 999;
                    `uvm_info("A4", $sformatf("Extended override PASSED: counter=%0d",
                              ext_tx.debug_counter), UVM_LOW)
                end else begin
                    `uvm_error("A4", "Extended override FAILED")
                end
            end

            // ================================================================
            // Assignment 5: UVM_NOCOMPARE — timestamp difference must NOT
            //               trigger compare failure
            // ================================================================
            `uvm_info("DAY42", "===== A5. UVM_NOCOMPARE (timestamp) =====", UVM_LOW)
            cmp_base = dma_transaction::type_id::create("cmp_base");
            if (!cmp_base.randomize())
                `uvm_fatal("RAND", "cmp_base randomize failed")

            cmp_ts = dma_transaction::type_id::create("cmp_ts");
            cmp_ts.copy(cmp_base);

            // Modify ONLY the timestamp — should NOT affect compare()
            cmp_ts.monitor_timestamp = cmp_base.monitor_timestamp + 5000;

            if (cmp_base.compare(cmp_ts))
                `uvm_info("A5", "PASS: compare succeeded despite timestamp difference (UVM_NOCOMPARE honored)", UVM_LOW)
            else
                `uvm_error("A5", "FAIL: compare failed on timestamp (UVM_NOCOMPARE ignored)")

            // Sanity check: modify a COMPARED field — should fail
            cmp_ts.length = cmp_ts.length + 1;
            if (!cmp_base.compare(cmp_ts))
                `uvm_info("A5", "PASS: compare correctly detected length difference", UVM_LOW)
            else
                `uvm_error("A5", "FAIL: compare missed length difference")

            phase.drop_objection(this);
        endtask

    endclass

endpackage


// ============================================================================
// TOP MODULE
// ============================================================================
module tb_top;
    import uvm_pkg::*;
    import dma_uvm_pkg::*;

    initial begin
        run_test("dma_transaction_test");
    end
endmodule  


