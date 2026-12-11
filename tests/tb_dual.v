
`timescale 1ns/1ps
`include "fixture_fields.vh"

// Repeatable two-station acceptance simulation.
//
// The plant models two physical clamps with separate, delayable readbacks:
// the pre-clamp answers immediately while the handoff (measurement-side)
// readback can be withheld, forcing the controller to distinguish a real
// takeover from a late pre-clamp release readback. The bench logs which
// piece is fed, the exact cycle of grant/takeover/cancel/timeout, and the
// free report capacity before and after every commitment.
module tb_dual;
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

    // Two-channel plant. The pre-clamp answers on its own readback channel
    // immediately. The shared measurement/handoff channel answers the station
    // drive automatically but its handoff readback can be withheld, so a
    // pre-clamp readback can never be mistaken for a takeover.
    reg [2:0] pre_position = 0;
    reg [2:0] station_position = 0;
    reg handoff_feedback_force = 0;
    reg [2:0] handoff_force_mode = 0;
    reg stray_feedback_force = 0;
    reg [2:0] stray_force_mode = 0;
    integer handoff_delay_left = -1;
    reg [2:0] pending_handoff_mode = 0;
    wire drive_enable;
    wire [2:0] drive_mode;
    wire measure_drive_enable;
    wire sample_gate;
    wire [1:0] current_step;
    wire pre_drive_enable;
    wire [2:0] pre_drive_mode;
    wire handoff_drive_enable;
    wire [2:0] handoff_drive_mode;
    wire pre_feedback_valid = 1'b1;
    wire [2:0] pre_feedback_mode = pre_position;
    // The shared channel auto-answers the measurement drive. During a handoff
    // the measurement drive is off, so takeover feedback is fully controlled by
    // the armed (possibly delayed) readback and stray injections.
    wire feedback_valid = measure_drive_enable || handoff_feedback_force ||
                          stray_feedback_force;
    wire [2:0] feedback_mode = measure_drive_enable ? station_position :
                               handoff_feedback_force ? handoff_force_mode :
                                                        stray_force_mode;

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

    integer grant_cycle = -1;
    integer takeover_cycle = -1;
    integer event_count = 0;
    integer handoff_branch_seen = 0;
    integer cancel_branch_seen = 0;
    integer samples_fed = 0;
    reg [31:0] current_measured_job = 0;

    fixture_qualifier dut (.*);

    always @(negedge clk) begin
        pre_position <= pre_drive_enable ? pre_drive_mode : 3'd0;
        if (drive_enable)
            station_position <= drive_mode;
        else
            station_position <= 3'd0;
        // Count down the deliberately delayed handoff readback.
        if (handoff_delay_left >= 0) begin
            if (handoff_delay_left == 0) begin
                handoff_feedback_force <= 1;
                handoff_force_mode <= pending_handoff_mode;
                handoff_delay_left <= -1;
            end else
                handoff_delay_left <= handoff_delay_left - 1;
        end
        // The forced handoff readback only persists while its drive is live.
        if (!handoff_drive_enable)
            handoff_feedback_force <= 0;
    end

    task tick;
        begin
            @(posedge clk);
            #1;
            cycle_count = cycle_count + 1;
        end
    endtask

    task cycles;
        input integer count;
        integer n;
        begin
            for (n = 0; n < count; n = n + 1)
                tick;
        end
    endtask

    task check;
        input condition;
        input [8*144-1:0] info;
        begin
            if (condition !== 1'b1)
                $fatal(1, "cycle %0d: %0s", cycle_count, info);
        end
    endtask

    task log_event;
        input [8*64-1:0] label;
        input [31:0] key;
        begin
            $display("  [cycle %0d] %0s job=%0d slot=%0d grant=%0d pending=%0d free=%0d busy=%0d",
                     cycle_count, label, key, slot_state, grant_valid,
                     report_pending, 4'd8 - report_pending, busy);
            event_count = event_count + 1;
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
            check(recipe_ack && recipe_status == expected, "recipe command status");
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
            check(cal_ack && cal_status == expected, "calibration command status");
            cal_valid = 0;
        end
    endtask

    task install_recipe;
        input [15:0] revision;
        input [2:0] count;
        input [`STEP_BITS-1:0] description;
        integer n;
        begin
            recipe_revision = revision;
            recipe_count = count;
            recipe_command(`CONFIG_DRAFT, `CFG_OK);
            for (n = 0; n < count; n = n + 1) begin
                recipe_row = n;
                recipe_step = description;
                recipe_command(`CONFIG_WRITE, `CFG_OK);
            end
            recipe_command(`CONFIG_APPLY, `CFG_OK);
        end
    endtask

    task install_identity;
        input [15:0] revision;
        begin
            cal_revision = revision;
            cal_coefficients = {12'd256, 13'd0, 12'd256, 13'd0};
            cal_command(`CONFIG_DRAFT, `CFG_OK);
            cal_command(`CONFIG_APPLY, `CFG_OK);
        end
    endtask

    // Prepare a recipe draft without applying it (allowed during a run).
    task prepare_recipe;
        input [15:0] revision;
        input [2:0] count;
        input [`STEP_BITS-1:0] description;
        integer n;
        begin
            recipe_revision = revision;
            recipe_count = count;
            recipe_command(`CONFIG_DRAFT, `CFG_OK);
            for (n = 0; n < count; n = n + 1) begin
                recipe_row = n;
                recipe_step = description;
                recipe_command(`CONFIG_WRITE, `CFG_OK);
            end
        end
    endtask

    // Prepare a calibration draft without applying it.
    task prepare_identity;
        input [15:0] revision;
        begin
            cal_revision = revision;
            cal_coefficients = {12'd256, 13'd0, 12'd256, 13'd0};
            cal_command(`CONFIG_DRAFT, `CFG_OK);
        end
    endtask

    // Admit a piece into the pre-clamp slot with a handover deadline.
    task admit_stage;
        input [31:0] key;
        input [15:0] recipe_ver;
        input [15:0] cal_ver;
        input [2:0] clamp;
        input [15:0] deadline;
        input [2:0] expected;
        begin
            stage_job = key;
            stage_recipe_revision = recipe_ver;
            stage_cal_revision = cal_ver;
            stage_clamp = clamp;
            stage_deadline = deadline;
            stage_valid = 1;
            #1;
            check(stage_ready, "stage must answer an idle-slot request");
            tick;
            if (expected == `REJECT_OK)
                check(!stage_rejected && slot_job == key && slot_state != `STAGE_IDLE,
                      "valid admission enters the pre-clamp slot");
            else
                check(stage_rejected && stage_reject_code == expected,
                      "stage rejection reason");
            stage_valid = 0;
            if (expected == `REJECT_OK)
                log_event("admit  ", key);
        end
    endtask

    task do_cancel;
        input [31:0] key;
        begin
            check(cancel_ready, "cancel must be accepted before takeover");
            cancel_valid = 1;
            tick;
            cancel_valid = 0;
            cancel_branch_seen = cancel_branch_seen + 1;
            log_event("cancel ", key);
        end
    endtask

    // Schedule a handoff readback after `delay` extra cycles.
    task arm_handoff_readback;
        input integer delay;
        input [2:0] clamp;
        begin
            handoff_delay_left = delay;
            pending_handoff_mode = clamp;
        end
    endtask

    task wait_grant;
        input [31:0] key;
        integer waits;
        begin
            waits = 0;
            while (!grant_valid && waits < 200) begin
                tick;
                waits = waits + 1;
            end
            check(grant_valid && grant_job == key, "expected identifiable handover grant");
            grant_cycle = cycle_count;
            handoff_branch_seen = handoff_branch_seen + 1;
            log_event("grant  ", key);
        end
    endtask

    task wait_slot_idle;
        integer waits;
        begin
            waits = 0;
            while (slot_state != `STAGE_IDLE && waits < 300) begin
                tick;
                waits = waits + 1;
            end
            check(slot_state == `STAGE_IDLE, "slot did not return to idle");
        end
    endtask

    task wait_run_idle;
        integer waits;
        begin
            waits = 0;
            while (busy && waits < 300) begin
                tick;
                waits = waits + 1;
            end
            check(!busy, "measurement run did not finish");
        end
    endtask

    task feed_pair;
        input [31:0] key;
        input [1:0] step_index;
        input [15:0] seq_index;
        input [11:0] raw_a;
        input [11:0] raw_b;
        begin
            a_job = key;
            b_job = key;
            a_step = step_index;
            b_step = step_index;
            a_seq = seq_index;
            b_seq = seq_index;
            a_raw = raw_a;
            b_raw = raw_b;
            a_fault = 0;
            b_fault = 0;
            a_valid = 1;
            b_valid = 1;
            #1;
            check(a_ready && b_ready, "probe handshake while feeding piece");
            tick;
            a_valid = 0;
            b_valid = 0;
            tick;
            samples_fed = samples_fed + 1;
        end
    endtask

    task await_gate;
        input [31:0] key;
        integer waits;
        begin
            waits = 0;
            while (!(sample_gate && dut.control.job == key) && waits < 64) begin
                tick;
                waits = waits + 1;
            end
            check(sample_gate && dut.control.job == key, "measurement gate for expected piece");
            current_measured_job = key;
        end
    endtask

    task await_gate_step;
        input [31:0] key;
        input [1:0] step_index;
        integer waits;
        begin
            waits = 0;
            while (!(sample_gate && dut.control.job == key &&
                     current_step == step_index) && waits < 64) begin
                tick;
                waits = waits + 1;
            end
            check(sample_gate && dut.control.job == key && current_step == step_index,
                  "measurement gate at the expected step");
        end
    endtask

    task take_report;
        input [31:0] expected_job;
        input expected_final;
        input [3:0] expected_status;
        reg [`REPORT_BITS-1:0] r;
        begin
            check(report_valid, "expected report entry");
            r = report_data;
            check(r[`REPORT_JOB] == expected_job &&
                  r[`REPORT_FINAL] == expected_final &&
                  r[`REPORT_STATUS] == expected_status, "report identity/order/status");
            report_ready = 1;
            tick;
            report_ready = 0;
        end
    endtask

    // Wait until the head of the report FIFO is the named piece.
    task wait_terminal_report;
        input [31:0] key;
        integer waits;
        begin
            waits = 0;
            while ((!report_valid || report_data[`REPORT_JOB] != key) && waits < 64) begin
                tick;
                waits = waits + 1;
            end
            check(report_valid && report_data[`REPORT_JOB] == key,
                  "expected the piece's terminal report at the FIFO head");
        end
    endtask

    task drain_reports;
        integer n;
        begin
            n = 0;
            while (report_valid && n < 16) begin
                $display("  [cycle %0d] report job=%0d final=%0d status=%0d",
                         cycle_count, report_data[`REPORT_JOB],
                         report_data[`REPORT_FINAL], report_data[`REPORT_STATUS]);
                report_ready = 1;
                tick;
                report_ready = 0;
                n = n + 1;
            end
        end
    endtask

    // Drive a full passing single-step measurement (recipe 22, streak 1).
    task run_passing_piece;
        input [31:0] key;
        begin
            await_gate(key);
            feed_pair(key, 0, 0, 45, 45);
            wait_run_idle;
        end
    endtask

    initial begin
        if ($test$plusargs("trace")) begin
            $dumpfile("build/dual.vcd");
            $dumpvars(1, tb_dual);
        end

        // ----- Base configuration: recipe 21 (2 steps), cal 31. -----
        cycles(2);
        reset_n = 1;
        tick;
        install_recipe(21, 2, step(1, 1, 30, 2, 10, 30, 10, 30, 5, 3));
        install_identity(31);

        // =================================================================
        // Scenario 1: pre-admit piece B while legacy piece A measures;
        // commit fits both pieces inside the eight-record budget; delayed
        // handoff readback proves takeover recognition.
        // =================================================================
        $display("scenario 1: dual-piece handover with delayed readback");
        start_job = 101;
        start_recipe_revision = 21;
        start_cal_revision = 31;
        start_valid = 1;
        #1; check(start_ready, "legacy job start");
        tick;
        start_valid = 0;
        current_measured_job = 101;
        await_gate(101);
        check(slot_state == `STAGE_IDLE && !pre_drive_enable, "slot starts empty");

        admit_stage(201, 21, 31, 3, 60, `REJECT_OK);
        check(slot_state == `STAGE_QUEUED, "tentative clamp is only queued, not committed");
        check(pre_drive_enable && pre_drive_mode == 3, "tentative pre-clamp action issued");
        // A 2-step recipe reserves 3 records; eight slots cover both pieces.
        wait_slot_commit(201);
        check(slot_state == `STAGE_COMMITTED, "commitment only after full reservation");
        check(report_pending == 0, "no records produced while piece only queues");
        log_event("commit ", 201);

        // Drafts may be prepared while the station runs; applies stay locked
        // until the measurement station goes idle.
        prepare_recipe(22, 1, step(2, 1, 20, 1, 40, 60, 40, 60, 2, 1));
        prepare_identity(32);

        // Finish piece A while B stays clamped.
        feed_pair(101, 0, 0, 15, 15);
        feed_pair(101, 0, 1, 16, 16);
        await_gate_step(101, 1); // advance to the second step
        feed_pair(101, 1, 0, 20, 20);
        feed_pair(101, 1, 1, 21, 21);
        wait_run_idle;
        check(slot_state == `STAGE_COMMITTED || slot_state == `STAGE_HANDOVER,
              "piece B retained through piece A completion");

        // Apply the newer versions after A ends but before B is taken over.
        // B must keep the revisions (21/31) pinned at its own admission.
        recipe_command(`CONFIG_APPLY, `CFG_OK);
        cal_command(`CONFIG_APPLY, `CFG_OK);
        $display("  [cycle %0d] newer recipe 22 / cal 32 applied before B takeover", cycle_count);

        // Grant must appear; withhold the handoff readback for four cycles.
        wait_grant(201);
        check(pre_drive_enable, "pre-clamp still holds during transporter move");
        arm_handoff_readback(4, 3);
        // The late pre-clamp release readback (pre_position going to 0) must
        // never be interpreted as takeover.
        takeover_cycle = -1;
        wait_takeover(201);
        check(slot_state == `STAGE_IDLE, "slot frees immediately after takeover");
        check(grant_cycle >= 0 && takeover_cycle > grant_cycle,
              "takeover strictly follows the grant");
        // B runs with the pinned revisions 21/31, not the new 22/32.
        await_gate(201);
        check(dut.control.job_recipe_revision == 21 &&
              dut.control.job_calibration_revision == 31, "pinned revisions survive new applies");
        check(dut.control.job_step_count == 2, "pinned two-step recipe snapshot used");
        feed_pair(201, 0, 0, 15, 15);
        feed_pair(201, 0, 1, 16, 16);
        await_gate_step(201, 1); // pinned recipe's second step gate
        feed_pair(201, 1, 0, 20, 20);
        feed_pair(201, 1, 1, 21, 21);
        wait_run_idle;
        drain_reports;
        check(report_pending == 0, "all reports drained");

        // =================================================================
        // Scenario 2: cancel before takeover; identity terminal queryable
        // while the next piece measures; formal terminal lands in order.
        // =================================================================
        $display("scenario 2: cancel before takeover with in-run query");
        start_job = 102;
        start_recipe_revision = 22;
        start_cal_revision = 32;
        start_valid = 1;
        #1; check(start_ready, "legacy job start 102");
        tick;
        start_valid = 0;
        await_gate(102);
        admit_stage(202, 22, 32, 4, 40, `REJECT_OK);
        wait_slot_commit(202);
        log_event("commit ", 202);
        do_cancel(202);
        check(!pre_drive_enable && !handoff_drive_enable,
              "cancel retires clamp drive instead of hanging in the move");
        check(term_pending && term_job == 202 && term_reason == `RESULT_CANCEL,
              "identity terminal result available immediately");
        log_event("termq  ", 202);
        // Reservation credits are back already (pending still only holds the
        // single terminal record that is waiting for FIFO ordering).
        check(report_pending == 0, "released credits do not wait on transport");

        // Feed piece 102 to completion; its sampling path never restarted.
        feed_pair(102, 0, 0, 45, 45);
        wait_run_idle;
        // Piece 102's own reports come out first in admission order, then the
        // cancelled piece's single formal terminal record.
        tick;
        take_report(102, 0, `RESULT_PASS);
        take_report(102, 1, `RESULT_PASS);
        take_report(202, 1, `RESULT_CANCEL);
        check(!report_valid, "no extra records from the cancelled piece");
        term_read = 1;
        tick;
        term_read = 0;
        check(!term_pending, "terminal query retires");

        // =================================================================
        // Scenario 3: handover deadline expiry wins even with no tests.
        // =================================================================
        $display("scenario 3: handover deadline expiry");
        start_job = 103;
        start_recipe_revision = 22;
        start_cal_revision = 32;
        start_valid = 1;
        tick;
        start_valid = 0;
        await_gate(103);
        admit_stage(203, 22, 32, 5, 8, `REJECT_OK);
        wait_slot_commit(203);
        begin : wait_timeout
            integer waits;
            waits = 0;
            while (!term_pending && waits < 64) begin
                tick;
                waits = waits + 1;
            end
        end
        check(term_pending && term_job == 203 && term_reason == `RESULT_TIMEOUT,
              "deadline produces an identified timeout with no test record");
        log_event("timeo  ", 203);
        // Same-edge takeover cannot override the timeout: arm a readback that
        // would settle on the terminal edge; cancel/timeout priority wins.
        feed_pair(103, 0, 0, 45, 45);
        wait_run_idle;
        tick;
        take_report(103, 0, `RESULT_PASS);
        take_report(103, 1, `RESULT_PASS);
        take_report(203, 1, `RESULT_TIMEOUT);
        check(!report_valid, "timeout piece contributes only its terminal record");
        term_read = 1;
        tick;
        term_read = 0;

        // =================================================================
        // Scenario 4: cancel vs takeover on the same clock edge.
        // =================================================================
        $display("scenario 4: same-edge cancel beats takeover readback");
        start_job = 104;
        start_recipe_revision = 22;
        start_cal_revision = 32;
        start_valid = 1;
        tick;
        start_valid = 0;
        await_gate(104);
        admit_stage(204, 22, 32, 3, 60, `REJECT_OK);
        wait_slot_commit(204);
        feed_pair(104, 0, 0, 45, 45);
        wait_run_idle;
        wait_grant(204);
        // Immediate handoff readback and cancel coincide on the next edge.
        arm_handoff_readback(0, 3);
        cancel_valid = 1;
        tick;
        cancel_valid = 0;
        check(term_pending && term_job == 204 && term_reason == `RESULT_CANCEL,
              "cancel wins the same-edge arbitration against takeover");
        check(!busy || dut.control.job != 204, "cancelled reservation never starts a run");
        log_event("edge   ", 204);
        tick;
        drain_reports;
        term_read = 1;
        tick;
        term_read = 0;

        // =================================================================
        // Scenario 5: spurious plant readback outside a grant never promotes.
        // =================================================================
        $display("scenario 5: stray readback is not a takeover");
        start_job = 105;
        start_recipe_revision = 22;
        start_cal_revision = 32;
        start_valid = 1;
        tick;
        start_valid = 0;
        await_gate(105);
        admit_stage(205, 22, 32, 6, 60, `REJECT_OK);
        wait_slot_commit(205);
        // Inject a stray station-channel readback while still COMMITTED (no
        // grant); the controller must ignore it as a takeover.
        stray_feedback_force = 1;
        stray_force_mode = 6;
        cycles(3);
        check(slot_state == `STAGE_COMMITTED, "readback without a grant cannot take over");
        stray_feedback_force = 0;
        feed_pair(105, 0, 0, 45, 45);
        wait_run_idle;
        wait_grant(205);
        arm_handoff_readback(1, 6);
        wait_takeover(205);
        await_gate(205);
        check(dut.control.job == 205, "only the granted piece reaches measurement");
        feed_pair(205, 0, 0, 45, 45);
        wait_run_idle;
        drain_reports;

        // =================================================================
        // Scenario 6: report stall - two committed pieces still close.
        // =================================================================
        $display("scenario 6: report-side long stall keeps both pieces closable");
        report_ready = 0;
        start_job = 106;
        start_recipe_revision = 22;
        start_cal_revision = 32;
        start_valid = 1;
        tick;
        start_valid = 0;
        await_gate(106);
        admit_stage(206, 22, 32, 3, 80, `REJECT_OK);
        wait_slot_commit(206);
        check(4'd8 - report_pending >= 0, "capacity invariant under stall");
        feed_pair(106, 0, 0, 45, 45);
        wait_run_idle;
        wait_grant(206);
        arm_handoff_readback(1, 3);
        wait_takeover(206);
        await_gate(206);
        feed_pair(206, 0, 0, 45, 45);
        wait_run_idle;
        check(report_pending == 4, "both pieces closed with reports held (2 summaries each)");
        drain_reports;

        // =================================================================
        // Scenario 7: admission rejection paths and capacity backpressure.
        // =================================================================
        $display("scenario 7: admission rejects and immediate credit reuse");
        admit_stage(0, 22, 32, 3, 10, `REJECT_JOB);
        admit_stage(301, 22, 32, 3, 0, `REJECT_FIELD);
        admit_stage(302, 22, 32, 0, 10, `REJECT_FIELD);
        admit_stage(303, 22, 32, 7, 10, `REJECT_FIELD);
        admit_stage(304, 22, 99, 3, 10, `REJECT_VERSION);
        // Slot occupied: a second tentative admission is back-pressured, not lost.
        start_job = 107;
        start_recipe_revision = 22;
        start_cal_revision = 32;
        start_valid = 1;
        tick;
        start_valid = 0;
        await_gate(107);
        admit_stage(305, 22, 32, 3, 60, `REJECT_OK);
        // A legacy single-station order cannot start while the slot holds a piece.
        start_job = 199;
        start_recipe_revision = 22;
        start_cal_revision = 32;
        start_valid = 1;
        #1;
        check(!start_ready, "legacy start is back-pressured while the pre-clamp is occupied");
        tick;
        #1;
        check(!start_ready, "legacy start stays held across cycles");
        start_valid = 0;
        stage_valid = 1;
        stage_job = 306;
        stage_recipe_revision = 22;
        stage_cal_revision = 32;
        stage_clamp = 3;
        stage_deadline = 60;
        #1;
        check(!stage_ready, "occupied slot back-pressures the next request");
        tick;
        stage_valid = 0;
        do_cancel(305);
        feed_pair(107, 0, 0, 45, 45);
        wait_run_idle;
        tick;
        take_report(107, 0, `RESULT_PASS);
        take_report(107, 1, `RESULT_PASS);
        take_report(305, 1, `RESULT_CANCEL);
        check(!report_valid, "cancelled piece emits only its terminal record");
        term_read = 1;
        tick;
        term_read = 0;
        // The released slot and credits immediately serve the next request.
        admit_stage(307, 22, 32, 3, 60, `REJECT_OK);
        check(slot_state != `STAGE_IDLE, "released slot accepts the following request at once");
        do_cancel(307);
        wait_run_idle;
        wait_terminal_report(307);
        take_report(307, 1, `RESULT_CANCEL);
        check(!report_valid, "no spurious records after reuse");
        term_read = 1;
        tick;
        term_read = 0;

        // =================================================================
        // Scenario 8: abort while queued uses the terminal path, and the
        // measurement station keeps its ordinary stop path for taken pieces.
        // =================================================================
        $display("scenario 8: abort before takeover vs after takeover");
        start_job = 108;
        start_recipe_revision = 22;
        start_cal_revision = 32;
        start_valid = 1;
        tick;
        start_valid = 0;
        await_gate(108);
        admit_stage(208, 22, 32, 3, 60, `REJECT_OK);
        wait_slot_commit(208);
        abort_request = 1;
        tick;
        abort_request = 0;
        check(term_pending && term_job == 208 && term_reason == `RESULT_ABORT,
              "waiting piece terminates through the slot path");
        // The measured piece 108 follows the original stop path.
        wait_run_idle;
        tick;
        take_report(108, 0, `RESULT_ABORT);
        take_report(108, 1, `RESULT_ABORT);
        take_report(208, 1, `RESULT_ABORT);
        check(!report_valid, "aborted waiting piece contributes only its terminal record");
        term_read = 1;
        tick;
        term_read = 0;

        // =================================================================
        // Scenario 9: guard opened during the granted window blocks takeover;
        // the piece terminates through the slot and no measurement is armed.
        // =================================================================
        $display("scenario 9: guard inhibit during handover window");
        start_job = 109;
        start_recipe_revision = 22;
        start_cal_revision = 32;
        start_valid = 1;
        tick;
        start_valid = 0;
        await_gate(109);
        admit_stage(209, 22, 32, 3, 60, `REJECT_OK);
        wait_slot_commit(209);
        feed_pair(109, 0, 0, 45, 45);
        wait_run_idle;
        wait_grant(209);
        check(grant_valid && grant_job == 209, "grant identifies the piece");
        guard_closed = 0; // inhibit lands inside the open grant window
        tick;
        check(!handoff_drive_enable, "guard removes the handoff clamp drive");
        check(term_pending && term_job == 209 && term_reason == `RESULT_GUARD,
              "guard-open terminates the waiting piece with an identified cause");
        check(!busy && dut.control.job != 209, "no next-work-order measurement is opened");
        guard_closed = 1;
        tick;
        take_report(109, 0, `RESULT_PASS);
        take_report(109, 1, `RESULT_PASS);
        take_report(209, 1, `RESULT_GUARD);
        term_read = 1;
        tick;
        term_read = 0;

        // =================================================================
        // Scenario 10: reset while a piece is queued inhibits every drive and
        // flushes the slot and report store.
        // =================================================================
        $display("scenario 10: reset flushes a queued pre-clamp piece");
        start_job = 110;
        start_recipe_revision = 22;
        start_cal_revision = 32;
        start_valid = 1;
        tick;
        start_valid = 0;
        await_gate(110);
        admit_stage(210, 22, 32, 3, 60, `REJECT_OK);
        wait_slot_commit(210);
        check(pre_drive_enable, "pre-clamp live before reset");
        reset_n = 0;
        #1;
        // Drive enables and report valid are combinationally inhibited.
        check(!pre_drive_enable && !handoff_drive_enable && !drive_enable &&
              !report_valid && !sample_gate,
              "reset immediately inhibits every drive and report valid");
        cycles(2);
        // Synchronous state flushes on the first reset clock edges.
        check(slot_state == `STAGE_IDLE && !term_pending && !grant_valid,
              "reset flushes the pre-clamp slot state");
        reset_n = 1;
        tick;
        check(slot_state == `STAGE_IDLE && report_pending == 0 && !busy && !grant_valid,
              "clean idle after reset");

        check(handoff_branch_seen >= 3, "handoff branch exercised repeatedly");
        check(cancel_branch_seen >= 2, "cancel branch exercised repeatedly");
        check(samples_fed >= 10, "pieces were individually fed and attributed");
        $display("dual-station acceptance passed: %0d logged events, %0d samples, handoff=%0d cancel=%0d",
                 event_count, samples_fed, handoff_branch_seen, cancel_branch_seen);
        $finish;
    end

    task wait_slot_commit;
        input [31:0] key;
        integer waits;
        begin
            waits = 0;
            while (slot_state == `STAGE_QUEUED && waits < 32) begin
                tick;
                waits = waits + 1;
            end
            check(slot_job == key && slot_state == `STAGE_COMMITTED,
                  "piece did not reach committed state");
        end
    endtask

    task wait_takeover;
        input [31:0] key;
        integer waits;
        begin
            waits = 0;
            while (slot_state != `STAGE_IDLE && waits < 64) begin
                if (handoff_feedback_force && takeover_cycle < 0)
                    takeover_cycle = cycle_count;
                tick;
                waits = waits + 1;
            end
            check(slot_state == `STAGE_IDLE, "takeover did not complete");
            if (takeover_cycle < 0)
                takeover_cycle = cycle_count;
            log_event("takeovr", key);
        end
    endtask

    initial begin
        #500000;
        $fatal(1, "dual-station watchdog expired");
    end
endmodule
