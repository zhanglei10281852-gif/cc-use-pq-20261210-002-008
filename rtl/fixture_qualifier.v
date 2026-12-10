
`include "fixture_fields.vh"

module fixture_qualifier (
    input wire clk,
    input wire reset_n,

    input wire recipe_valid,
    input wire [1:0] recipe_op,
    input wire [15:0] recipe_revision,
    input wire [2:0] recipe_count,
    input wire [1:0] recipe_row,
    input wire [`STEP_BITS-1:0] recipe_step,
    output wire recipe_ack,
    output wire [2:0] recipe_status,

    input wire cal_valid,
    input wire [1:0] cal_op,
    input wire [15:0] cal_revision,
    input wire [`CAL_BITS-1:0] cal_coefficients,
    output wire cal_ack,
    output wire [2:0] cal_status,

    input wire start_valid,
    output wire start_ready,
    input wire [31:0] start_job,
    input wire [15:0] start_recipe_revision,
    input wire [15:0] start_cal_revision,
    output wire rejected,
    output wire [2:0] rejection_code,
    output wire busy,

    input wire guard_closed,
    input wire abort_request,
    input wire feedback_valid,
    input wire [2:0] feedback_mode,
    output wire drive_enable,
    output wire [2:0] drive_mode,
    output wire sample_gate,
    output wire [1:0] current_step,

    input wire a_valid,
    output wire a_ready,
    input wire [31:0] a_job,
    input wire [1:0] a_step,
    input wire [15:0] a_seq,
    input wire [11:0] a_raw,
    input wire a_fault,
    input wire b_valid,
    output wire b_ready,
    input wire [31:0] b_job,
    input wire [1:0] b_step,
    input wire [15:0] b_seq,
    input wire [11:0] b_raw,
    input wire b_fault,

    output wire report_valid,
    input wire report_ready,
    output wire [`REPORT_BITS-1:0] report_data,
    output wire [3:0] report_pending,

    output wire trace_available,
    output wire [31:0] trace_job,
    output wire [4:0] trace_count,
    output wire [15:0] trace_dropped,
    input wire trace_read_valid,
    output wire trace_read_ready,
    input wire [31:0] trace_read_job,
    input wire [3:0] trace_read_index,
    output wire trace_reply_valid,
    input wire trace_reply_ready,
    output wire [1:0] trace_reply_status,
    output wire [79:0] trace_reply_data
);
    wire locked;
    wire [`STEP_BITS-1:0] step_data;
    wire active_recipe_valid;
    wire [15:0] active_recipe_revision;
    wire [2:0] active_recipe_count;
    wire active_cal_valid;
    wire [15:0] active_cal_revision;

    wire room_for_run;
    wire new_run;
    wire [31:0] job;
    wire [15:0] job_recipe;
    wire [15:0] job_calibration;
    wire step_clear;
    wire drive_scheduled;
    wire fixture_settled;
    wire feedback_lost;
    wire evidence_valid;
    wire evidence_ready;
    wire evidence_summary;
    wire commit_step;
    wire [3:0] evidence_status;
    wire [15:0] elapsed;

    wire wrong_sequence;
    wire skew_expired;
    wire [15:0] discarded_a;
    wire [15:0] discarded_b;
    wire [7:0] peak_skew;
    wire pair_valid;
    wire pair_ready;
    wire [15:0] pair_sequence;
    wire [11:0] pair_raw_a;
    wire [11:0] pair_raw_b;
    wire [1:0] health_fault;
    wire scaled_valid;
    wire [15:0] scaled_sequence;
    wire [15:0] scaled_a;
    wire [15:0] scaled_b;
    wire [1:0] scaled_fault;

    wire observe_pair;
    wire passes_now;
    wire [15:0] seen;
    wire [15:0] outside;
    wire [15:0] min_a;
    wire [15:0] max_a;
    wire [15:0] min_b;
    wire [15:0] max_b;
    wire [7:0] best_streak;
    wire [4:0] mask;
    wire [15:0] first_bad;
    wire has_bad;
    wire [15:0] peak_delta;
    wire [15:0] peak_seq;
    wire [31:0] sum_a;
    wire [31:0] sum_b;
    wire [`REPORT_BITS-1:0] evidence_data;

    recipe_store recipes (
        .clk(clk),
        .reset_n(reset_n),
        .locked(locked),
        .cmd_valid(recipe_valid),
        .cmd_op(recipe_op),
        .cmd_revision(recipe_revision),
        .cmd_count(recipe_count),
        .cmd_row(recipe_row),
        .cmd_step(recipe_step),
        .reply_valid(recipe_ack),
        .reply_code(recipe_status),
        .step_index(current_step),
        .step_data(step_data),
        .live_valid(active_recipe_valid),
        .live_revision(active_recipe_revision),
        .live_count(active_recipe_count)
    );

    probe_calibration calibration (
        .clk(clk),
        .reset_n(reset_n),
        .locked(locked),
        .cmd_valid(cal_valid),
        .cmd_op(cal_op),
        .cmd_revision(cal_revision),
        .cmd_coefficients(cal_coefficients),
        .reply_valid(cal_ack),
        .reply_code(cal_status),
        .live_valid(active_cal_valid),
        .live_revision(active_cal_revision),
        .clear(step_clear || !sample_gate),
        .pair_valid(pair_valid),
        .pair_ready(pair_ready),
        .pair_sequence(pair_sequence),
        .pair_raw_a(pair_raw_a),
        .pair_raw_b(pair_raw_b),
        .pair_health_fault(health_fault),
        .scaled_valid(scaled_valid),
        .scaled_ready(sample_gate),
        .scaled_sequence(scaled_sequence),
        .scaled_a(scaled_a),
        .scaled_b(scaled_b),
        .scaled_fault(scaled_fault)
    );

    run_control control (
        .clk(clk),
        .reset_n(reset_n),
        .start_valid(start_valid),
        .start_ready(start_ready),
        .start_job(start_job),
        .requested_recipe(start_recipe_revision),
        .requested_calibration(start_cal_revision),
        .recipe_valid(active_recipe_valid),
        .recipe_revision(active_recipe_revision),
        .recipe_count(active_recipe_count),
        .calibration_valid(active_cal_valid),
        .calibration_revision(active_cal_revision),
        .room_for_run(room_for_run),
        .guard_closed(guard_closed),
        .abort_request(abort_request),
        .fixture_settled(fixture_settled),
        .feedback_lost(feedback_lost),
        .step_deadline(step_data[`STEP_DEADLINE]),
        .bad_sequence(wrong_sequence),
        .skew_expired(skew_expired),
        .calibrated_valid(scaled_valid),
        .calibrated_fault(scaled_fault),
        .qualifies_now(passes_now),
        .evidence_ready(evidence_ready),
        .config_locked(locked),
        .busy(busy),
        .new_run(new_run),
        .reject_valid(rejected),
        .reject_code(rejection_code),
        .job(job),
        .job_recipe_revision(job_recipe),
        .job_calibration_revision(job_calibration),
        .step_index(current_step),
        .step_clear(step_clear),
        .drive_scheduled(drive_scheduled),
        .capture_enabled(sample_gate),
        .observe_pair(observe_pair),
        .evidence_valid(evidence_valid),
        .evidence_summary(evidence_summary),
        .commit_step(commit_step),
        .evidence_status(evidence_status),
        .elapsed(elapsed)
    );

    fixture_drive actuator (
        .clk(clk),
        .reset_n(reset_n),
        .clear(step_clear),
        .schedule_drive(drive_scheduled),
        .guard_closed(guard_closed),
        .abort_request(abort_request),
        .requested_mode(step_data[`STEP_MODE]),
        .settle_cycles(step_data[`STEP_SETTLE]),
        .feedback_valid(feedback_valid),
        .feedback_mode(feedback_mode),
        .drive_enable(drive_enable),
        .drive_mode(drive_mode),
        .settled(fixture_settled),
        .feedback_lost(feedback_lost)
    );

    sample_join capture (
        .clk(clk),
        .reset_n(reset_n),
        .clear(step_clear),
        .enabled(sample_gate),
        .job(job),
        .step_index(current_step),
        .max_skew(step_data[`STEP_SKEW]),
        .a_valid(a_valid),
        .a_ready(a_ready),
        .a_job(a_job),
        .a_step(a_step),
        .a_seq(a_seq),
        .a_raw(a_raw),
        .a_fault(a_fault),
        .b_valid(b_valid),
        .b_ready(b_ready),
        .b_job(b_job),
        .b_step(b_step),
        .b_seq(b_seq),
        .b_raw(b_raw),
        .b_fault(b_fault),
        .pair_valid(pair_valid),
        .pair_ready(pair_ready),
        .pair_sequence(pair_sequence),
        .pair_raw_a(pair_raw_a),
        .pair_raw_b(pair_raw_b),
        .pair_health_fault(health_fault),
        .wrong_sequence(wrong_sequence),
        .skew_expired(skew_expired),
        .discarded_a(discarded_a),
        .discarded_b(discarded_b),
        .peak_skew(peak_skew)
    );

    quality_window window (
        .clk(clk),
        .reset_n(reset_n),
        .clear(step_clear),
        .observe(observe_pair),
        .sequence_index(scaled_sequence),
        .a_value(scaled_a),
        .b_value(scaled_b),
        .min_a(step_data[`STEP_MIN_A]),
        .max_a(step_data[`STEP_MAX_A]),
        .min_b(step_data[`STEP_MIN_B]),
        .max_b(step_data[`STEP_MAX_B]),
        .max_delta(step_data[`STEP_DELTA]),
        .required_streak(step_data[`STEP_STREAK]),
        .passes_now(passes_now),
        .seen(seen),
        .outside(outside),
        .smallest_a(min_a),
        .largest_a(max_a),
        .smallest_b(min_b),
        .largest_b(max_b),
        .best_streak(best_streak),
        .violation_mask(mask),
        .first_bad_seq(first_bad),
        .peak_delta(peak_delta),
        .peak_seq(peak_seq),
        .sum_a(sum_a),
        .sum_b(sum_b),
        .has_bad(has_bad)
    );

    report_assembler reporting (
        .clk(clk),
        .reset_n(reset_n),
        .new_run(new_run),
        .commit_step(commit_step),
        .summary(evidence_summary),
        .job(job),
        .recipe_revision(job_recipe),
        .calibration_revision(job_calibration),
        .step_index(current_step),
        .status(evidence_status),
        .elapsed(elapsed),
        .seen(seen),
        .outside(outside),
        .min_a(min_a),
        .max_a(max_a),
        .min_b(min_b),
        .max_b(max_b),
        .best_streak(best_streak),
        .mask(mask),
        .first_bad_seq(first_bad),
        .peak_delta(peak_delta),
        .peak_seq(peak_seq),
        .sum_a(sum_a),
        .sum_b(sum_b),
        .has_bad(has_bad),
        .data(evidence_data)
    );

    trace_journal service_trace (
        .clk(clk),
        .reset_n(reset_n),
        .new_run(new_run),
        .job(job),
        .step_index(current_step),
        .step_clear(step_clear),
        .gate_open(sample_gate),
        .scaled_valid(scaled_valid),
        .scaled_sequence(scaled_sequence),
        .scaled_a(scaled_a),
        .scaled_b(scaled_b),
        .scaled_fault(scaled_fault),
        .observe_pair(observe_pair),
        .commit_step(commit_step),
        .discarded_a(discarded_a),
        .discarded_b(discarded_b),
        .peak_skew(peak_skew),
        .commit_summary(evidence_valid && evidence_ready && evidence_summary),
        .status(evidence_status),
        .elapsed(elapsed),
        .trace_available(trace_available),
        .trace_job(trace_job),
        .trace_count(trace_count),
        .trace_dropped(trace_dropped),
        .read_valid(trace_read_valid),
        .read_ready(trace_read_ready),
        .read_job(trace_read_job),
        .read_index(trace_read_index),
        .reply_valid(trace_reply_valid),
        .reply_ready(trace_reply_ready),
        .reply_status(trace_reply_status),
        .reply_data(trace_reply_data)
    );

    evidence_queue evidence (
        .clk(clk),
        .reset_n(reset_n),
        .requested_entries(active_recipe_count + 3'd1),
        .can_reserve(room_for_run),
        .reserve(new_run),
        .write_valid(evidence_valid),
        .write_ready(evidence_ready),
        .write_data(evidence_data),
        .close_reservation(evidence_summary),
        .read_valid(report_valid),
        .read_ready(report_ready),
        .read_data(report_data),
        .pending(report_pending)
    );
endmodule
