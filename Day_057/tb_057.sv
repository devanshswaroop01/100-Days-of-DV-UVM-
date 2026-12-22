// ============================================================================
// Day 57 — Transaction Cloning, Copying, and Object Ownership
// ============================================================================
// Core lesson: UVM's default copy() is SHALLOW. Nested objects share
// handles unless do_copy() explicitly copy()s them. This file shows:
//   - handle assignment (alias)  → SHARED object
//   - copy() / clone()          → INDEPENDENT object (with do_copy override)
//   - do_compare()              → deep comparison (with nested objects)
//   - scoreboard reference queue → WHY cloning matters (snapshot)
//
// Two nested objects (exercise 4) + dynamic payload (exercise 5) prove
// do_copy/do_compare must handle ALL nested fields, not just scalars.
// ============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package day57_copy_pkg;
    import uvm_pkg::*;

    // -----------------------------------------------------------------------
    // 1. Nested metadata object 1 — burst metadata
    // -----------------------------------------------------------------------
    class dma_metadata extends uvm_object;
        int unsigned burst_id;
        string       description;

        `uvm_object_utils(dma_metadata)

        function new(string name = "dma_metadata");
            super.new(name);
        endfunction

        virtual function void do_copy(uvm_object rhs);
            dma_metadata rhs_meta;
            if (!$cast(rhs_meta, rhs))
                `uvm_fatal("META_COPY", "Cannot copy incompatible metadata")
            super.do_copy(rhs);
            burst_id    = rhs_meta.burst_id;
            description = rhs_meta.description;
        endfunction

        virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer);
            dma_metadata rhs_meta;
            bit result;
            if (!$cast(rhs_meta, rhs)) return 0;
            result = super.do_compare(rhs, comparer);
            result &= (burst_id    == rhs_meta.burst_id);
            result &= (description == rhs_meta.description);
            return result;
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 2. Nested metadata object 2 — QoS metadata (exercise 4)
    // -----------------------------------------------------------------------
    class dma_qos_metadata extends uvm_object;
        bit [3:0]    priority_level;
        int unsigned deadline_ns;

        `uvm_object_utils(dma_qos_metadata)

        function new(string name = "dma_qos_metadata");
            super.new(name);
        endfunction

        virtual function void do_copy(uvm_object rhs);
            dma_qos_metadata rhs_qos;
            if (!$cast(rhs_qos, rhs))
                `uvm_fatal("QOS_COPY", "Cannot copy incompatible QoS metadata")
            super.do_copy(rhs);
            priority_level = rhs_qos.priority_level;
            deadline_ns    = rhs_qos.deadline_ns;
        endfunction

        virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer);
            dma_qos_metadata rhs_qos;
            bit result;
            if (!$cast(rhs_qos, rhs)) return 0;
            result = super.do_compare(rhs, comparer);
            result &= (priority_level == rhs_qos.priority_level);
            result &= (deadline_ns    == rhs_qos.deadline_ns);
            return result;
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 3. Transaction — two nested objects + dynamic payload
    // -----------------------------------------------------------------------
    class dma_transaction extends uvm_sequence_item;
        int unsigned txn_id;
        bit [1:0]    channel;
        bit [31:0]   src_addr, dst_addr;
        int unsigned length;
        bit          transfer_error;

        dma_metadata     metadata;
        dma_qos_metadata qos_metadata;    // exercise 4
        byte             payload[];       // exercise 5

        `uvm_object_utils(dma_transaction)

        function new(string name = "dma_transaction");
            super.new(name);
        endfunction

        virtual function void do_copy(uvm_object rhs);
            dma_transaction rhs_tr;
            if (!$cast(rhs_tr, rhs))
                `uvm_fatal("DMA_COPY", "Cannot copy incompatible transaction")
            super.do_copy(rhs);

            // Scalars
            txn_id         = rhs_tr.txn_id;
            channel        = rhs_tr.channel;
            src_addr       = rhs_tr.src_addr;
            dst_addr       = rhs_tr.dst_addr;
            length         = rhs_tr.length;
            transfer_error = rhs_tr.transfer_error;

            // Nested metadata 1
            if (rhs_tr.metadata == null) metadata = null;
            else begin
                if (metadata == null) metadata = dma_metadata::type_id::create("metadata");
                metadata.copy(rhs_tr.metadata);
            end

            // Nested metadata 2 (exercise 4)
            if (rhs_tr.qos_metadata == null) qos_metadata = null;
            else begin
                if (qos_metadata == null) qos_metadata = dma_qos_metadata::type_id::create("qos_metadata");
                qos_metadata.copy(rhs_tr.qos_metadata);
            end

            // Dynamic payload (exercise 5)
            if (rhs_tr.payload.size() == 0) payload = new[0];
            else begin
                payload = new[rhs_tr.payload.size()];
                payload = rhs_tr.payload;    // SV array assignment copies contents
            end
        endfunction

        virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer);
            dma_transaction rhs_tr;
            bit result;
            if (!$cast(rhs_tr, rhs)) return 0;
            result = super.do_compare(rhs, comparer);

            result &= (txn_id         == rhs_tr.txn_id);
            result &= (channel        == rhs_tr.channel);
            result &= (src_addr       == rhs_tr.src_addr);
            result &= (dst_addr       == rhs_tr.dst_addr);
            result &= (length         == rhs_tr.length);
            result &= (transfer_error == rhs_tr.transfer_error);

            // Nested metadata 1
            if (metadata != null && rhs_tr.metadata != null)
                result &= metadata.compare(rhs_tr.metadata, comparer);
            else if (metadata != rhs_tr.metadata)    // exactly one null → fail
                result = 0;

            // Nested metadata 2
            if (qos_metadata != null && rhs_tr.qos_metadata != null)
                result &= qos_metadata.compare(rhs_tr.qos_metadata, comparer);
            else if (qos_metadata != rhs_tr.qos_metadata)
                result = 0;

            // Dynamic payload
            if (payload.size() != rhs_tr.payload.size()) result = 0;
            else foreach (payload[i])
                if (payload[i] != rhs_tr.payload[i]) result = 0;

            return result;
        endfunction

        function string convert2string();
            return $sformatf("ID=%0d CH=%0d SRC=0x%08h DST=0x%08h LEN=%0d ERR=%0b PAYLOAD_SIZE=%0d",
                             txn_id, channel, src_addr, dst_addr, length,
                             transfer_error, payload.size());
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 4. Scoreboard — reference queues with clones (exercise 7)
    // -----------------------------------------------------------------------
    class dma_scoreboard extends uvm_component;
        `uvm_component_utils(dma_scoreboard)

        uvm_analysis_imp #(dma_transaction, dma_scoreboard) analysis_imp;
        dma_transaction expected_queue[$];
        dma_transaction actual_queue[$];

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            analysis_imp = new("analysis_imp", this);
        endfunction

        // Clone on add — prevents the caller's later mutation from
        // corrupting the reference
        function void add_expected(dma_transaction tr);
            dma_transaction exp_clone;
            if (!$cast(exp_clone, tr.clone()))
                `uvm_fatal("SCB", "Failed to clone expected")
            expected_queue.push_back(exp_clone);
        endfunction

        // Clone on write — same reason
        function void write(dma_transaction tr);
            dma_transaction act_clone;
            if (!$cast(act_clone, tr.clone()))
                `uvm_fatal("SCB", "Failed to clone actual")
            actual_queue.push_back(act_clone);
        endfunction

        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            `uvm_info("SCB", $sformatf("expected=%0d actual=%0d",
                      expected_queue.size(), actual_queue.size()), UVM_LOW)
            if (expected_queue.size() == actual_queue.size() && expected_queue.size() > 0) begin
                dma_transaction exp = expected_queue.pop_front();
                dma_transaction act = actual_queue.pop_front();
                if (exp.compare(act))
                    `uvm_info("SCB", "PASS: expected and actual match", UVM_LOW)
                else
                    `uvm_error("SCB", "FAIL: expected and actual mismatch")
            end
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 5. Environment
    // -----------------------------------------------------------------------
    class dma_copy_env extends uvm_env;
        `uvm_component_utils(dma_copy_env)
        dma_scoreboard scoreboard;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            scoreboard = dma_scoreboard::type_id::create("scoreboard", this);
        endfunction
    endclass


    // -----------------------------------------------------------------------
    // 6. Test — exercises 1,2,3,6 compact + 4,5,7
    // -----------------------------------------------------------------------
    class dma_copy_test extends uvm_test;
        `uvm_component_utils(dma_copy_test)
        dma_copy_env env;

        function new(string name = "dma_copy_test", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = dma_copy_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            dma_transaction original, alias_tr, copied_tr, cloned_tr;
            phase.raise_objection(this);
            `uvm_info("TEST", "Day 57 copy/clone/ownership test started", UVM_LOW)

            // --- setup ---
            original = dma_transaction::type_id::create("original");
            original.txn_id = 101; original.channel = 2; original.length = 32;

            original.metadata = dma_metadata::type_id::create("metadata");
            original.metadata.burst_id = 10;
            original.metadata.description = "Primary Burst";

            original.qos_metadata = dma_qos_metadata::type_id::create("qos_metadata");
            original.qos_metadata.priority_level = 4'h8;
            original.qos_metadata.deadline_ns = 500;

            original.payload = new[4];
            original.payload = '{8'hAA, 8'hBB, 8'hCC, 8'hDD};

            // --- Ex1: handle alias = shared object ---
            alias_tr = original;
            alias_tr.txn_id = 202;
            if (original.txn_id == 202)
                `uvm_info("EX1", "PASS: alias shares object", UVM_LOW)
            else
                `uvm_error("EX1", "FAIL: alias did not share object")
            original.txn_id = 101;

            // --- Ex2: copy + deep copy independence ---
            copied_tr = dma_transaction::type_id::create("copied_tr");
            copied_tr.copy(original);
            copied_tr.metadata.burst_id = 99;
            if (original.metadata.burst_id == 10)
                `uvm_info("EX2", "PASS: copy() isolates nested metadata", UVM_LOW)
            else
                `uvm_error("EX2", "FAIL: copy() leaked metadata change")

            // --- Ex3: clone independence ---
            if (!$cast(cloned_tr, original.clone()))
                `uvm_fatal("EX3", "clone failed")
            cloned_tr.qos_metadata.deadline_ns = 999;
            if (original.qos_metadata.deadline_ns == 500)
                `uvm_info("EX3", "PASS: clone() isolates QoS metadata", UVM_LOW)
            else
                `uvm_error("EX3", "FAIL: clone() shared QoS metadata")

            // --- Ex6: compare pass + fail ---
            copied_tr.copy(original);
            if (copied_tr.compare(original))
                `uvm_info("EX6a", "PASS: identical objects compare equal", UVM_LOW)
            else
                `uvm_error("EX6a", "FAIL: identical objects did not compare equal")

            copied_tr.payload[0] = 8'hFF;
            if (!copied_tr.compare(original))
                `uvm_info("EX6b", "PASS: modified payload detected", UVM_LOW)
            else
                `uvm_error("EX6b", "FAIL: compare missed payload change")

            // --- Ex7: scoreboard reference queue ---
            env.scoreboard.add_expected(original);
            env.scoreboard.write(original);
            // Mutate original AFTER add/write — the scoreboard's clones must
            // be unaffected
            original.txn_id = 999;
            original.metadata.burst_id = 999;

            #20ns;
            `uvm_info("TEST", "Day 57 copy/clone/ownership test completed", UVM_LOW)
            phase.drop_objection(this);
        endtask
    endclass

endpackage


module tb_top;
    import uvm_pkg::*;
    import day57_copy_pkg::*;
    initial begin
        run_test("dma_copy_test");
    end
endmodule
