
`timescale 1ns/1ps
`include "fixture_fields.vh"

// Bounded, repeatable safety check.
//
// A fixed-seed LFSR drives every nondeterministic choice, so every run is
// bit-identical and re-runnable offline. The plant never assumes the handoff
// readback is timely: its delay is randomized over 0..8 cycles and, part of
// the time, withheld entirely so the piece must end by cancel or deadline.
// Independent monitor processes assert the safety invariants on EVERY clock
// rather than only at test milestones:
//
//   I1 the measurement station never samples a piece that has not completed a
//      granted handoff (no mining before takeover);
//   I2 the eight-record store can never be over-committed:
//      used + reservation 0 + reservation 1 <= 8 at every edge;
//   I3 a grant is only offered when the station is idle with guard closed and
//      no abort, and only the handoff clamp's own granted readback can launch;
//   I4 at least one clamp physically holds the piece across the transport;
//   I5 both the takeover branch and the cancel/timeout branch are reached.
//
// At the end every admitted work order is reconciled to exactly one formal
// final report, including pieces that never produced a measurement.
module tb_safety;
    localparam integer ITERATIONS = 24;
    localparam integer MAX_JOBS = 2 * ITERATIONS + 4;

    reg clk = 0;
    always #5 clk = !clk;
    reg reset_n = 0;

    reg recipe_valid = 0;
    reg [1:0] recipe_op = 0;
    reg [15:0] recipe_revision = 0;
    reg [2:0] recipe_count = 0;
    reg [1:0] recipe_row = 0;
    reg [`STEP_BITS-1:0] recipe_step = 0;
    wire recipe_ack;
    wire [2:0] recipe_status;
    reg cal_valid = 0;
    reg [1:0] cal_op = 0;
    reg [15:0] cal_revision = 0;
    reg [`CAL_BITS-1:0] cal_coefficients = 0;
    wire cal_ack;
    wire [2:0] cal_status;

    reg start_valid = 0;
    wire start_ready;
    reg [31:0] start_job = 0;
    reg [15:0] start_recipe_revision = 0;
    reg [15:0] start_cal_revision = 0;
    wire rejected;
    wire [2:0] rejection_code;
    wire busy;

    reg stage_valid = 0;
    wire stage_ready;
    reg [31:0] stage_job = 0;
    reg [15:0] stage_recipe_revision = 0;
    reg [15:0] stage_cal_revision = 0;
    reg [2:0] stage_clamp = 0;
    reg [15:0] stage_deadline = 0;
    wire stage_rejected;
    wire [2:0] stage_reject_code;
    reg cancel_valid = 0;
    wire cancel_ready;

    reg guard_closed = 1;
    reg abort_request = 0;

    // Two feedback channels. The pre-clamp answers immediately; the handoff
    // readback is scheduled with a randomized, possibly infinite delay.
    reg [2:0] pre_position = 0;
    reg [2:0] station_position = 0;
    reg handoff_force = 0;
    reg [2:0] handoff_force_mode = 0;
    integer handoff_delay = -1;
    reg [2:0] pending_mode = 0;
    reg withhold_readback = 0;
    wire pre_feedback_valid = 1'b1;
    wire [2:0] pre_feedback_mode = pre_position;
    wire feedback_valid = handoff_force || measure_drive_enable;
    wire [2:0] feedback_mode = handoff_force ? handoff_force_mode : station_position;

    wire drive_enable;
    wire [2:0] drive_mode;
    wire measure_drive_enable;
    wire sample_gate;
    wire [1:0] current_step;
    wire pre_drive_enable;
    wire [2:0] pre_drive_mode;
    wire handoff_drive_enable;
    wire [2:0] handoff_drive_mode;

    reg a_valid = 0;
    wire a_ready;
    reg [31:0] a_job = 0;
    reg [1:0] a_step = 0;
    reg [15:0] a_seq = 0;
    reg [11:0] a_raw = 0;
    reg a_fault = 0;
    reg b_valid = 0;
    wire b_ready;
    reg [31:0] b_job = 0;
    reg [1:0] b_step = 0;
    reg [15:0] b_seq = 0;
    reg [11:0] b_raw = 0;
    reg b_fault = 0;

    wire report_valid;
    reg report_ready = 0;
    wire [`REPORT_BITS-1:0] report_data;
    wire [3:0] report_pending;
    wire trace_available;
    wire [31:0] trace_job;
    wire [4:0] trace_count;
    wire [15:0] trace_dropped;
    reg trace_read_valid = 0;
    wire trace_read_ready;
    reg [31:0] trace_read_job = 0;
    reg [3:0] trace_read_index = 0;
    wire trace_reply_valid;
    reg trace_reply_ready = 0;
    wire [1:0] trace_reply_status;
    wire [79:0] trace_reply_data;

    wire [2:0] slot_state;
    wire [31:0] slot_job;
    wire grant_valid;
    wire [31:0] grant_job;
    reg term_read = 0;
    wire term_pending;
    wire [31:0] term_job;
    wire [3:0] term_reason;

    integer cycle_count = 0;

    integer takeover_count = 0;
    integer cancel_count = 0;
    integer timeout_count = 0;
    integer invariant_faults = 0;
    integer admitted_count = 0;
    reg [31:0] admitted [0:MAX_JOBS-1];
    reg [MAX_JOBS-1:0] reconciled = {MAX_JOBS{1'b0}};
    reg [MAX_JOBS-1:0] allowed_to_sample = {MAX_JOBS{1'b0}};

    // Fixed-seed 32-bit Galois LFSR: deterministic, re-runnable randomness.
    reg [31:0] lfsr = 32'h1ace_2b37;
    integer lfsr_bit;
    task next_random;
        begin
            lfsr_bit = lfsr[0];
            lfsr = lfsr >> 1;
            if (lfsr_bit)
                lfsr = lfsr ^ 32'hb400_0001;
        end
    endtask

    function integer rnd;
        input integer bound;
        begin
            next_random;
            rnd = bound <= 1 ? 0 : (lfsr % bound);
        end
    endfunction

    fixture_qualifier dut (.*);

    // ----- Continuous safety monitors (sampled just before each rising edge) -----
    reg [2:0] prev_slot_state;
    reg prev_grant;
    reg [31:0] taken_job;

    always @(posedge clk) begin
        if (reset_n) begin
            // I2: report memory can never exceed its eight physical entries,
            // counting every live reservation as a future entry.
            if (report_pending > 4'd8) begin
                $display("FAULT I2a: pending %0d exceeds depth at c=%0d", report_pending, cycle_count);
                invariant_faults = invariant_faults + 1;
            end
            if (dut.evidence.used + dut.evidence.reserved_0 + dut.evidence.reserved_1 > 4'd8) begin
                $display("FAULT I2b: over-committed store used=%0d r0=%0d r1=%0d at c=%0d",
                         dut.evidence.used, dut.evidence.reserved_0,
                         dut.evidence.reserved_1, cycle_count);
                invariant_faults = invariant_faults + 1;
            end

            // I1: the station never mines a piece that has not been handed over.
            // The gate may only arm for a legacy-started job or a piece whose
            // granted takeover was recognized (a launch pulse was emitted).
            if (sample_gate && !allowed_to_sample[dut.control.job % MAX_JOBS]) begin
                $display("FAULT I1: sampling job %0d that never completed a handoff at c=%0d",
                         dut.control.job, cycle_count);
                invariant_faults = invariant_faults + 1;
            end

            // I3: a grant needs an idle, safe station and must persist its
            // identity; a launch can only follow a grant.
            if (grant_valid && (!dut.control.run_idle || !guard_closed || abort_request)) begin
                $display("FAULT I3a: unsafe grant at c=%0d", cycle_count);
                invariant_faults = invariant_faults + 1;
            end
            if (dut.slot.launch_pulse && !prev_grant) begin
                $display("FAULT I3b: launch without a preceding grant at c=%0d", cycle_count);
                invariant_faults = invariant_faults + 1;
            end
            if (dut.slot.launch_pulse && prev_slot_state != `STAGE_HANDOVER) begin
                $display("FAULT I3c: launch from non-handover state %0d at c=%0d",
                         prev_slot_state, cycle_count);
                invariant_faults = invariant_faults + 1;
            end

            // I4: across the transport some clamp always holds the piece.
            if (slot_state == `STAGE_HANDOVER &&
                !(pre_drive_enable || handoff_drive_enable)) begin
                $display("FAULT I4: piece unclamped during handover at c=%0d", cycle_count);
                invariant_faults = invariant_faults + 1;
            end

            prev_slot_state <= slot_state;
            prev_grant <= grant_valid;
            if (dut.slot.launch_pulse) begin
                taken_job <= dut.slot.launch_job;
                allowed_to_sample[dut.slot.launch_job % MAX_JOBS] <= 1'b1;
            end
        end
    end

    // Randomized report back-pressure: long, unpredictable stalls.
    always @(negedge clk)
        if (reset_n) begin
            next_random;
            report_ready <= lfsr[3];
        end

    // Reconcile a formal final the instant it is consumed (reports are read
    // continuously by the randomized back-pressure, so no end-of-run drain can
    // be assumed). Each admitted job must get exactly one final.
    integer recon_index;
    always @(posedge clk) begin
        if (reset_n && report_valid && report_ready && report_data[`REPORT_FINAL]) begin
            for (recon_index = 0; recon_index < admitted_count; recon_index = recon_index + 1)
                if (admitted[recon_index] == report_data[`REPORT_JOB]) begin
                    if (reconciled[recon_index]) begin
                        $display("FAULT I6: duplicate final for job %0d at c=%0d",
                                 report_data[`REPORT_JOB], cycle_count);
                        invariant_faults = invariant_faults + 1;
                    end
                    reconciled[recon_index] <= 1'b1;
                end
        end
    end

    always @(negedge clk) begin
        pre_position <= pre_drive_enable ? pre_drive_mode : 3'd0;
        if (measure_drive_enable)
            station_position <= drive_mode;
        else
            station_position <= 3'd0;
        if (handoff_delay >= 0 && !withhold_readback) begin
            if (handoff_delay == 0) begin
                handoff_force <= 1;
                handoff_force_mode <= pending_mode;
                handoff_delay <= -1;
            end else
                handoff_delay <= handoff_delay - 1;
        end
        if (!handoff_drive_enable)
            handoff_force <= 0;
    end

    task tick;
        begin
            @(posedge clk);
            #1;
            cycle_count = cycle_count + 1;
        end
    endtask

    task check;
        input condition;
        input [8*128-1:0] info;
        begin
            if (condition !== 1'b1)
                $fatal(1, "cycle %0d: %0s", cycle_count, info);
        end
    endtask

    function [`STEP_BITS-1:0] step;
        input [2:0] mode;
        input [7:0] settle;
        input [15:0] deadline;
        input [7:0] streak;
        input [15:0] low_a;
        input [15:0] high_a;
        input [15:0] low_b;
        input [15:0] high_b;
        input [15:0] delta;
        input [7:0] skew;
        begin
            step = {skew, delta, high_b, low_b, high_a, low_a, streak, deadline, settle, mode};
        end
    endfunction

    task recipe_command;
        input [1:0] op;
        input [2:0] expected;
        begin
            recipe_op = op;
            recipe_valid = 1;
            tick;
            check(recipe_ack && recipe_status == expected, "recipe status");
            recipe_valid = 0;
        end
    endtask

    task cal_command;
        input [1:0] op;
        input [2:0] expected;
        begin
            cal_op = op;
            cal_valid = 1;
            tick;
            check(cal_ack && cal_status == expected, "cal status");
            cal_valid = 0;
        end
    endtask

    task install_recipe;
        input [15:0] revision;
        begin
            recipe_revision = revision;
            recipe_count = 1;
            recipe_command(`CONFIG_DRAFT, `CFG_OK);
            recipe_row = 0;
            recipe_step = step(2, 1, 40, 1, 20, 60, 20, 60, 4, 2);
            recipe_command(`CONFIG_WRITE, `CFG_OK);
            recipe_command(`CONFIG_APPLY, `CFG_OK);
        end
    endtask

    task install_cal;
        input [15:0] revision;
        begin
            cal_revision = revision;
            cal_coefficients = {12'd256, 13'd0, 12'd256, 13'd0};
            cal_command(`CONFIG_DRAFT, `CFG_OK);
            cal_command(`CONFIG_APPLY, `CFG_OK);
        end
    endtask

    task note_admitted;
        input [31:0] key;
        begin
            check(admitted_count < MAX_JOBS, "job table overflow");
            admitted[admitted_count] = key;
            admitted_count = admitted_count + 1;
        end
    endtask

    task start_legacy;
        input [31:0] key;
        integer waits;
        begin
            start_job = key;
            start_recipe_revision = 21;
            start_cal_revision = 31;
            start_valid = 1;
            waits = 0;
            #1;
            while (!start_ready && waits < 200) begin
                tick;
                waits = waits + 1;
                #1;
            end
            check(start_ready, "legacy start eventually accepted under back-pressure");
            tick;
            start_valid = 0;
            allowed_to_sample[key % MAX_JOBS] = 1'b1;
            note_admitted(key);
        end
    endtask

    task admit_stage_piece;
        input [31:0] key;
        input [15:0] deadline;
        input [2:0] clamp;
        integer waits;
        begin
            stage_job = key;
            stage_recipe_revision = 21;
            stage_cal_revision = 31;
            stage_clamp = clamp;
            stage_deadline = deadline;
            stage_valid = 1;
            waits = 0;
            #1;
            while (!stage_ready && waits < 200) begin
                tick;
                waits = waits + 1;
                #1;
            end
            check(stage_ready, "stage admission eventually accepted");
            tick;
            stage_valid = 0;
            check(!stage_rejected, "stage admission not rejected");
            note_admitted(key);
        end
    endtask

    task wait_committed;
        input [31:0] key;
        integer waits;
        begin
            waits = 0;
            while (slot_state != `STAGE_COMMITTED && waits < 32) begin
                tick;
                waits = waits + 1;
            end
            check(slot_state == `STAGE_COMMITTED && slot_job == key, "reached committed");
        end
    endtask

    task wait_gate_for;
        input [31:0] key;
        integer waits;
        begin
            waits = 0;
            while (!(sample_gate && dut.control.job == key) && waits < 80) begin
                tick;
                waits = waits + 1;
            end
            check(sample_gate && dut.control.job == key, "gate for expected job");
        end
    endtask

    task feed_pair;
        input [31:0] key;
        begin
            a_job = key; b_job = key;
            a_step = 0; b_step = 0;
            a_seq = 0; b_seq = 0;
            a_raw = 45; b_raw = 45;
            a_fault = 0; b_fault = 0;
            a_valid = 1; b_valid = 1;
            #1;
            check(a_ready && b_ready, "probe handshake");
            tick;
            a_valid = 0; b_valid = 0;
            tick;
        end
    endtask

    task wait_run_idle;
        integer waits;
        begin
            waits = 0;
            while (busy && waits < 120) begin
                tick;
                waits = waits + 1;
            end
            check(!busy, "run finished within bound");
        end
    endtask

    task wait_grant;
        input [31:0] key;
        integer waits;
        begin
            waits = 0;
            while (!(grant_valid && grant_job == key) && waits < 120) begin
                tick;
                waits = waits + 1;
            end
            check(grant_valid && grant_job == key, "grant observed");
        end
    endtask

    task wait_slot_idle;
        integer waits;
        begin
            waits = 0;
            while (slot_state != `STAGE_IDLE && waits < 120) begin
                tick;
                waits = waits + 1;
            end
            check(slot_state == `STAGE_IDLE, "slot returned idle");
        end
    endtask

    integer iter;
    integer fate;
    integer readback_delay;
    integer cancel_after;
    integer waits;
    integer j;
    reg [31:0] legacy_key;
    reg [31:0] stage_key;
    reg [15:0] deadline_choice;

    initial begin
        if ($test$plusargs("trace")) begin
            $dumpfile("build/safety.vcd");
            $dumpvars(1, tb_safety);
        end

        tick; tick;
        reset_n = 1;
        tick;
        install_recipe(21);
        install_cal(31);

        for (iter = 0; iter < ITERATIONS; iter = iter + 1) begin
            legacy_key = 1000 + iter * 2;
            stage_key = legacy_key + 1;
            fate = rnd(3); // 0 takeover, 1 cancel, 2 deadline timeout

            // Start a legacy run, then pre-admit the next piece while it is
            // still being measured.
            start_legacy(legacy_key);
            wait_gate_for(legacy_key);
            // A takeover-intended piece gets a deadline comfortably beyond the
            // longest randomized readback; a timeout-intended piece a short one.
            if (fate == 2)
                deadline_choice = 6 + rnd(6);
            else
                deadline_choice = 48 + rnd(16);
            admit_stage_piece(stage_key, deadline_choice, 3'd3);
            check(slot_state == `STAGE_QUEUED, "tentative admission only queues");
            wait_committed(stage_key);

            if (fate == 0) begin
                // Finish the legacy run; grant follows, then a randomly
                // delayed (or, rarely, withheld) handoff readback.
                feed_pair(legacy_key);
                wait_run_idle;
                wait_grant(stage_key);
                if (rnd(8) != 0) begin
                    readback_delay = rnd(9); // 0..8: no assumption of timeliness
                    withhold_readback = 1'b0;
                    handoff_delay = readback_delay;
                    pending_mode = 3;
                    wait_slot_idle;
                    takeover_count = takeover_count + 1;
                    wait_gate_for(stage_key);
                    feed_pair(stage_key);
                    wait_run_idle;
                end else begin
                    // Withhold the readback; the deadline must close it.
                    withhold_readback = 1'b1;
                    handoff_delay = -1;
                    waits = 0;
                    while (!term_pending && waits < 128) begin
                        tick;
                        waits = waits + 1;
                    end
                    check(term_pending && term_job == stage_key,
                          "withheld readback ends at the deadline");
                    timeout_count = timeout_count + 1;
                    term_read = 1;
                    tick;
                    term_read = 0;
                end
            end else if (fate == 1) begin
                // Operator cancel after a random number of waiting cycles,
                // always before any takeover can be recognized.
                cancel_after = rnd(4);
                for (waits = 0; waits < cancel_after; waits = waits + 1)
                    tick;
                check(cancel_ready, "cancel accepted while waiting");
                cancel_valid = 1;
                tick;
                cancel_valid = 0;
                check(term_pending && term_job == stage_key &&
                      term_reason == `RESULT_CANCEL, "identified cancel terminal");
                cancel_count = cancel_count + 1;
                // The legacy sampling path must not have been disturbed.
                feed_pair(legacy_key);
                wait_run_idle;
                term_read = 1;
                tick;
                term_read = 0;
            end else begin
                // Let the configured deadline expire while the legacy run
                // occupies the station; the host can already read the cause.
                waits = 0;
                while (!term_pending && waits < 128) begin
                    tick;
                    waits = waits + 1;
                end
                check(term_pending && term_job == stage_key &&
                      term_reason == `RESULT_TIMEOUT, "identified timeout terminal");
                timeout_count = timeout_count + 1;
                feed_pair(legacy_key);
                wait_run_idle;
                term_read = 1;
                tick;
                term_read = 0;
            end
            withhold_readback = 1'b0;
        end

        // Flush any reports the randomized reader still holds; the formal-final
        // reconciliation itself runs continuously in the clock monitor.
        report_ready = 1;
        waits = 0;
        while (report_valid && waits < 500) begin
            tick;
            waits = waits + 1;
        end

        check(report_pending == 0, "report store fully drained");
        for (j = 0; j < admitted_count; j = j + 1)
            if (!reconciled[j])
                $display("MISSING final job=%0d index=%0d", admitted[j], j);
        for (j = 0; j < admitted_count; j = j + 1)
            check(reconciled[j], "every admitted job received a formal final");

        // I5: both terminal branches were genuinely exercised.
        check(takeover_count >= 5, "takeover branch reached repeatedly");
        check(cancel_count + timeout_count >= 5, "cancel/timeout branch reached repeatedly");
        check(invariant_faults == 0, "no safety invariant was violated");

        $display("bounded safety passed: cycles=%0d jobs=%0d takeovers=%0d cancels=%0d timeouts=%0d",
                 cycle_count, admitted_count, takeover_count, cancel_count, timeout_count);
        $finish;
    end

    initial begin
        #2_000_000;
        $fatal(1, "safety watchdog expired");
    end
endmodule
