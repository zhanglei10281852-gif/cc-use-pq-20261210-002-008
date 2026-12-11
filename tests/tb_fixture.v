
`timescale 1ns/1ps
`include "fixture_fields.vh"

module tb_fixture;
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

    // Legacy single-station traffic never uses the pre-clamp slot.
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
    reg automatic_feedback = 1;
    reg feedback_override = 0;
    reg [2:0] override_mode = 0;
    reg [2:0] model_position = 0;
    wire feedback_valid = automatic_feedback || feedback_override;
    wire [2:0] feedback_mode = automatic_feedback ? model_position : override_mode;
    wire drive_enable;
    wire [2:0] drive_mode;
    wire measure_drive_enable;
    wire sample_gate;
    wire [1:0] current_step;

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
    wire pre_drive_enable;
    wire [2:0] pre_drive_mode;
    wire handoff_drive_enable;
    wire [2:0] handoff_drive_mode;
    wire pre_feedback_valid = 1'b0;
    wire [2:0] pre_feedback_mode = 3'd0;
    reg term_read = 0;
    wire term_pending;
    wire [31:0] term_job;
    wire [3:0] term_reason;

    reg [`REPORT_BITS-1:0] record;
    reg [`REPORT_BITS-1:0] held_record;
    reg [79:0] held_trace;
    reg [`STEP_BITS-1:0] stage_word;
    integer sample_index;
    integer old_step;

    fixture_qualifier dut (.*);

    always @(negedge clk)
        model_position <= drive_enable ? drive_mode : 3'd0;

    task tick;
        begin
            @(posedge clk);
            #1;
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
                $fatal(1, "%0t: %0s", $time, info);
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

    task job_start;
        input [31:0] key;
        input [15:0] recipe_ver;
        input [15:0] cal_ver;
        input [2:0] expected;
        begin
            start_job = key;
            start_recipe_revision = recipe_ver;
            start_cal_revision = cal_ver;
            start_valid = 1;
            #1;
            check(start_ready, "expected job handshake");
            tick;
            check(rejected == (expected != `REJECT_OK) && rejection_code == expected,
                  "job start produced the expected admission decision");
            check(busy == (expected == `REJECT_OK), "only admitted jobs enter the fixture sequence");
            start_valid = 0;
        end
    endtask

    task await_gate;
        input [1:0] index;
        input [2:0] mode;
        integer waits;
        begin
            waits = 0;
            while (!(sample_gate && current_step == index) && waits < 16) begin
                tick;
                waits = waits + 1;
            end
            check(sample_gate && drive_enable && drive_mode == mode && current_step == index,
                  "position must qualify before accepting probe traffic");
        end
    endtask

    task both;
        input [15:0] seq_index;
        input [11:0] raw_a;
        input [11:0] raw_b;
        input failed_b;
        begin
            a_job = start_job;
            b_job = start_job;
            a_step = current_step;
            b_step = current_step;
            a_seq = seq_index;
            b_seq = seq_index;
            a_raw = raw_a;
            b_raw = raw_b;
            a_fault = 0;
            b_fault = failed_b;
            a_valid = 1;
            b_valid = 1;
            #1;
            check(a_ready && b_ready, "expected empty sample slots");
            tick;
            a_valid = 0;
            b_valid = 0;
            b_fault = 0;
            tick;
        end
    endtask

    task one_a;
        input [31:0] key;
        input [1:0] index;
        input [15:0] seq_index;
        input [11:0] reading;
        begin
            a_job = key;
            a_step = index;
            a_seq = seq_index;
            a_raw = reading;
            a_valid = 1;
            a_fault = 0;
            #1;
            check(a_ready, "expected probe A handshake");
            tick;
            a_valid = 0;
        end
    endtask

    task one_b;
        input [15:0] seq_index;
        input [11:0] reading;
        begin
            b_job = start_job;
            b_step = current_step;
            b_seq = seq_index;
            b_raw = reading;
            b_valid = 1;
            b_fault = 0;
            #1;
            check(b_ready, "expected probe B handshake");
            tick;
            b_valid = 0;
        end
    endtask

    task await_idle;
        integer waits;
        begin
            waits = 0;
            while (busy && waits < 200) begin
                tick;
                waits = waits + 1;
            end
            check(!busy && !drive_enable && !sample_gate, "run did not stop cleanly");
        end
    endtask

    task take_record;
        input [31:0] key;
        input final_record;
        input [1:0] index;
        input [3:0] status;
        begin
            check(report_valid, "expected durable report entry");
            record = report_data;
            check(record[`REPORT_JOB] == key &&
                  record[`REPORT_FINAL] == final_record &&
                  record[`REPORT_STEP] == index &&
                  record[`REPORT_STATUS] == status, "report identity, order or outcome mismatch");
            check({record[343:340], record[223:219]} == 9'd0, "reserved report bits");
            $display("record job=%0d step=%0d final=%0d status=%0d elapsed=%0d pairs=%0d outside=%0d",
                     key, index, final_record, status, record[`REPORT_ELAPSED],
                     record[`REPORT_PAIRS], record[`REPORT_BAD]);
            report_ready = 1;
            tick;
            report_ready = 0;
        end
    endtask

    task expect_stop;
        input [31:0] key;
        input [3:0] status;
        input [15:0] observed_pairs;
        begin
            await_idle;
            take_record(key, 0, 0, status);
            check(record[`REPORT_PAIRS] == observed_pairs &&
                  record[`REPORT_HAS_PAIR] == (observed_pairs != 0), "terminal evidence pair count");
            take_record(key, 1, 0, status);
            check(record[`REPORT_PASSED] == 0 && !report_valid, "failed job has one final and zero passed steps");
        end
    endtask

    task request_trace;
        input [31:0] key;
        input [3:0] index;
        input [1:0] status;
        begin
            trace_read_job = key;
            trace_read_index = index;
            trace_read_valid = 1;
            #1;
            check(trace_read_ready, "expected trace request handshake");
            tick;
            trace_read_valid = 0;
            check(trace_reply_valid && trace_reply_status == status, "trace reply status");
        end
    endtask

    task consume_trace;
        begin
            trace_reply_ready = 1;
            tick;
            trace_reply_ready = 0;
            check(!trace_reply_valid, "trace reply must retire");
        end
    endtask

    initial begin
        if ($test$plusargs("trace")) begin
            $dumpfile("build/fixture.vcd");
            $dumpvars(1, tb_fixture);
        end

        cycles(2);
        reset_n = 1;
        tick;
        job_start(41, 11, 8, `REJECT_RECIPE);
        request_trace(41, 0, 1);
        check(trace_reply_data == 0, "unpublished trace returned data");
        consume_trace;

        recipe_revision = 11;
        recipe_count = 2;
        recipe_command(`CONFIG_DRAFT, `CFG_OK);
        recipe_row = 0;
        recipe_step = step(1, 1, 5, 2, 14, 17, 13, 17, 2, 3);
        recipe_command(`CONFIG_WRITE, `CFG_FIELD);
        recipe_step = step(1, 1, 30, 2, 10, 20, 40, 50, 2, 3);
        recipe_command(`CONFIG_WRITE, `CFG_FIELD);
        recipe_step = step(1, 2, 40, 2, 14, 17, 13, 17, 2, 3);
        recipe_command(`CONFIG_WRITE, `CFG_OK);
        recipe_command(`CONFIG_APPLY, `CFG_MISSING);
        recipe_row = 1;
        recipe_step = step(4, 1, 20, 1, 10, 30, 10, 30, 3, 2);
        recipe_command(`CONFIG_WRITE, `CFG_OK);
        recipe_command(`CONFIG_APPLY, `CFG_OK);
        recipe_command(`CONFIG_DRAFT, `CFG_VERSION);

        job_start(41, 11, 8, `REJECT_CALIBRATION);
        cal_revision = 8;
        cal_command(`CONFIG_DRAFT, `CFG_FIELD);
        cal_coefficients = {12'd256, 13'd20, 12'd384, 13'd100};
        cal_command(`CONFIG_DRAFT, `CFG_OK);
        cal_command(`CONFIG_APPLY, `CFG_OK);
        job_start(41, 12, 8, `REJECT_VERSION);
        job_start(41, 11, 8, `REJECT_OK);
        await_gate(0, 1);

        one_a(99, 0, 0, 150);
        one_a(41, 0, 0, 110);
        one_a(41, 0, 0, 125);
        cycles(1);
        one_b(0, 35); // Exact skew limit, including duplicate and idle cycles.
        tick;
        both(1, 113, 35, 0);

        recipe_revision = 12;
        recipe_count = 1;
        recipe_command(`CONFIG_DRAFT, `CFG_OK);
        recipe_row = 0;
        recipe_step = step(2, 1, 4, 1, 20, 30, 20, 30, 0, 1);
        recipe_command(`CONFIG_WRITE, `CFG_OK);
        cal_revision = 9;
        cal_coefficients = {12'd256, 13'd0, 12'd256, 13'd0};
        cal_command(`CONFIG_DRAFT, `CFG_OK);
        recipe_command(`CONFIG_APPLY, `CFG_LOCKED);
        cal_command(`CONFIG_APPLY, `CFG_LOCKED);
        both(2, 109, 34, 0);
        both(3, 111, 37, 0);
        await_gate(1, 4);
        one_a(41, 0, 0, 150);
        both(0, 110, 35, 0);
        await_idle;
        check(report_pending == 3 && trace_job == 41 && trace_count == 12,
              "worker finished two stages with both readers stalled");
        held_record = report_data;
        cycles(4);
        check(report_valid && report_data == held_record, "held ready/valid payload changed");
        take_record(41, 0, 0, `RESULT_PASS);
        check(record[`REPORT_RECIPE] == 11 && record[`REPORT_CAL] == 8 &&
              record[`REPORT_PAIRS] == 4 && record[`REPORT_BAD] == 1 &&
              record[`REPORT_MIN_A] == 14 && record[`REPORT_MAX_A] == 20 &&
              record[`REPORT_MIN_B] == 14 && record[`REPORT_MAX_B] == 17 &&
              record[`REPORT_MASK] == 5'b10010 && record[`REPORT_FIRST_BAD] == 1 &&
              record[`REPORT_HAS_BAD] && record[`REPORT_BEST] == 2, "step statistics and calibrated cutoffs");
        take_record(41, 0, 1, `RESULT_PASS);
        check(record[`REPORT_PAIRS] == 1 && record[`REPORT_MIN_A] == 15 &&
              !record[`REPORT_HAS_BAD], "new step uses clean pairing and evidence");
        take_record(41, 1, 1, `RESULT_PASS);
        check(record[`REPORT_PAIRS] == 5 && record[`REPORT_BAD] == 1 &&
              record[`REPORT_MAX_B] == 17 && record[`REPORT_PASSED] == 2 && !report_valid &&
              record[`REPORT_PEAK_DELTA] == 5 && record[`REPORT_PEAK_SEQ] == 1 &&
              record[`REPORT_PEAK_STEP] == 0 && record[`REPORT_SUM_A] == 81 &&
              record[`REPORT_SUM_B] == 76 && record[`REPORT_CLOCKS] > 10,
              "job summary combines only the published step observations");
        request_trace(41, 6, 0);
        check(trace_reply_data[72:70] == 3 && trace_reply_data[47:32] == 3 &&
              trace_reply_data[31:16] == 16'h0101, "step trace records exact skew and stale/duplicate counts");
        held_trace = trace_reply_data;

        recipe_command(`CONFIG_APPLY, `CFG_OK);
        cal_command(`CONFIG_APPLY, `CFG_OK);
        job_start(42, 12, 9, `REJECT_OK);
        await_gate(0, 2);
        both(0, 24, 24, 0);
        await_idle;
        check(!trace_read_ready && trace_reply_valid && trace_reply_data == held_trace,
              "published trace bank changed while response was held");
        consume_trace;
        request_trace(41, 0, 1);
        consume_trace;
        request_trace(42, 15, 2);
        consume_trace;
        take_record(42, 0, 0, `RESULT_PASS);
        check(record[`REPORT_ELAPSED] == 4 && record[`REPORT_PAIRS] == 1,
              "a final-clock qualified pair passes with exact deadline");
        take_record(42, 1, 0, `RESULT_PASS);

        job_start(43, 12, 9, `REJECT_OK);
        await_gate(0, 2);
        tick;
        both(0, 24, 24, 0);
        expect_stop(43, `RESULT_DEADLINE, 0);

        stage_word = step(3, 2, 40, 1, 0, 200, 0, 200, 100, 1);
        install_recipe(13, 4, stage_word);
        job_start(51, 13, 9, `REJECT_OK);
        for (old_step = 0; old_step < 4; old_step = old_step + 1) begin
            await_gate(old_step, 3);
            both(0, 12, 12, 0);
        end
        await_idle;
        check(report_pending == 5, "four-step run emits five records");

        start_job = 52;
        start_valid = 1;
        cycles(2);
        check(!start_ready && !busy && !drive_enable, "admission requires all report credits");
        take_record(51, 0, 0, `RESULT_PASS);
        check(!start_ready && !busy, "one credit freed is insufficient");
        take_record(51, 0, 1, `RESULT_PASS);
        check(start_ready && !busy, "five credits have now become available");
        tick;
        start_valid = 0;
        await_gate(0, 3);
        abort_request = 1;
        guard_closed = 0;
        #1;
        check(!drive_enable && !sample_gate, "guard and abort cut drive without waiting for a state transition");
        tick;
        guard_closed = 1;
        abort_request = 0;
        await_idle;
        take_record(51, 0, 2, `RESULT_PASS);
        take_record(51, 0, 3, `RESULT_PASS);
        take_record(51, 1, 3, `RESULT_PASS);
        check(record[`REPORT_PASSED] == 4, "completed step count is not truncated");
        expect_stop(52, `RESULT_ABORT, 0);

        install_recipe(14, 1, stage_word);
        job_start(61, 14, 9, `REJECT_OK);
        await_gate(0, 3);
        one_a(61, 0, 1, 12);
        expect_stop(61, `RESULT_SEQ, 0);

        job_start(62, 14, 9, `REJECT_OK);
        await_gate(0, 3);
        one_a(62, 0, 0, 12);
        expect_stop(62, `RESULT_SKEW, 0);

        job_start(63, 14, 9, `REJECT_OK);
        await_gate(0, 3);
        automatic_feedback = 0;
        #1;
        check(!drive_enable && !sample_gate, "lost fixture feedback cut drive");
        expect_stop(63, `RESULT_FIXTURE, 0);
        automatic_feedback = 1;

        job_start(64, 14, 9, `REJECT_OK);
        await_gate(0, 3);
        both(0, 12, 12, 1);
        expect_stop(64, `RESULT_PROBE, 0);

        job_start(65, 14, 9, `REJECT_OK);
        await_gate(0, 3);
        both(0, 12, 12, 0);
        guard_closed = 0; // Coincides with a candidate that would qualify.
        #1;
        check(!drive_enable, "guard priority even at the qualifying edge");
        tick;
        guard_closed = 1;
        expect_stop(65, `RESULT_GUARD, 0);

        install_recipe(15, 1, step(5, 1, 55, 18, 10, 100, 10, 100, 1, 2));
        job_start(71, 15, 9, `REJECT_OK);
        await_gate(0, 5);
        for (sample_index = 0; sample_index < 18; sample_index = sample_index + 1)
            both(sample_index, 20 + sample_index, 20 + sample_index, 0);
        await_idle;
        check(trace_available && trace_count == 16 && trace_dropped == 6, "bounded trace exposes overwritten history");
        request_trace(71, 0, 0);
        check(trace_reply_data[72:70] == 0, "first step marker survives trace wrap");
        consume_trace;
        request_trace(71, 1, 0);
        check(trace_reply_data[72:70] == 2 && trace_reply_data[47:32] == 5 &&
              trace_reply_data[31:16] == 25 && trace_reply_data[15:0] == 25,
              "trace suffix starts at expected sequence after wrap");
        consume_trace;
        request_trace(71, 15, 0);
        check(trace_reply_data[72:70] == 4 && trace_reply_data[67:64] == `RESULT_PASS,
              "committed trace ends at final verdict");

        job_start(72, 15, 9, `REJECT_OK);
        await_gate(0, 5);
        one_a(72, 0, 0, 22);
        reset_n = 0;
        #1;
        check(!drive_enable && !report_valid && !trace_read_ready, "immediate reset-facing port inhibit");
        cycles(2);
        reset_n = 1;
        tick;
        check(!trace_available && !trace_reply_valid && report_pending == 0, "reset flushes both evidence channels");
        job_start(73, 15, 9, `REJECT_RECIPE);
        install_recipe(1, 1, stage_word);
        install_identity(1);
        job_start(74, 1, 1, `REJECT_OK);
        await_gate(0, 3);
        one_a(72, 0, 0, 110);
        both(0, 16, 16, 0);
        await_idle;
        take_record(74, 0, 0, `RESULT_PASS);
        take_record(74, 1, 0, `RESULT_PASS);
        check(record[`REPORT_MIN_A] == 16 && record[`REPORT_PAIRS] == 1 && !report_valid,
              "fresh job after reprogramming cannot inherit a half pair or reserved credit");
        $display("fixture integration passed");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "integration watchdog expired");
    end
endmodule
