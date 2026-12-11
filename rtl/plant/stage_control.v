
`include "fixture_fields.vh"

// Independent pre-clamp slot sitting in front of the measurement station.
//
// A piece is admitted with its work order identity and recipe/calibration
// revisions; the configuration words themselves are snapshotted so a later
// successful apply cannot change what a committed piece will measure with.
// Admission is only a tentative clamp (QUEUED). The eight-record budget is
// reserved before the handover commitment is answered (COMMITTED), so both
// pieces' outstanding records always fit. Once the measurement station is
// empty and every release/takeover/guard condition holds, the transporter is
// offered an identifiable grant. Takeover is recognized solely through the
// handoff clamp's own settled feedback inside the granted window; late
// release readbacks and pre-clamp readbacks outside that window never count.
// Cancel and the configured handover deadline terminate the piece, with
// cancel/timeout winning over a takeover readback on the same clock edge.
module stage_control (
    input wire clk,
    input wire reset_n,

    // Host admission (tentative pre-clamp).
    input wire stage_valid,
    output wire stage_ready,
    input wire [31:0] stage_job,
    input wire [15:0] stage_recipe_rev,
    input wire [15:0] stage_cal_rev,
    input wire [2:0] stage_clamp,
    input wire [15:0] stage_deadline,
    input wire live_recipe_valid,
    input wire [15:0] live_recipe_revision,
    input wire [2:0] live_recipe_count,
    input wire [`STEP_BITS-1:0] live_recipe_0,
    input wire [`STEP_BITS-1:0] live_recipe_1,
    input wire [`STEP_BITS-1:0] live_recipe_2,
    input wire [`STEP_BITS-1:0] live_recipe_3,
    input wire live_cal_valid,
    input wire [15:0] live_cal_revision,
    input wire [`CAL_BITS-1:0] live_cal_coefficients,
    output reg stage_reject_valid,
    output reg [2:0] stage_reject_code,

    // Operator cancel.
    input wire cancel_valid,
    output wire cancel_ready,

    // Eight-record store, reservation 1 and bypass terminal writer.
    input wire can_reserve_1,
    output wire reserve_1,
    output wire [2:0] requested_1,
    output reg release_1,
    input wire write_bypass_ready,
    output reg write_bypass_valid,
    output wire [`REPORT_BITS-1:0] write_bypass_data,

    // Physical plant. The pre-clamp gets its own feedback channel because it
    // overlaps a running measurement; the handoff clamp shares the measurement
    // station's channel since the two are never scheduled together.
    input wire guard_closed,
    input wire abort_request,
    input wire pre_feedback_valid,
    input wire [2:0] pre_feedback_mode,
    input wire feedback_valid,
    input wire [2:0] feedback_mode,
    output wire pre_drive_enable,
    output wire [2:0] pre_drive_mode,
    output wire handoff_drive_enable,
    output wire [2:0] handoff_drive_mode,

    // Handoff into the measurement run controller.
    input wire run_idle,
    output reg launch_pulse,
    output wire [31:0] launch_job,
    output wire [15:0] launch_recipe_rev,
    output wire [15:0] launch_cal_rev,
    output wire [2:0] launch_step_count,

    // Pinned configuration snapshot for the launched run.
    output reg snap_active,
    output wire [`STEP_BITS-1:0] snap_recipe_0,
    output wire [`STEP_BITS-1:0] snap_recipe_1,
    output wire [`STEP_BITS-1:0] snap_recipe_2,
    output wire [`STEP_BITS-1:0] snap_recipe_3,
    output wire [2:0] snap_recipe_count,
    output wire [`CAL_BITS-1:0] snap_cal_coefficients,

    // PLC-visible status and identifiable handover qualification.
    output wire [2:0] slot_state,
    output wire [31:0] slot_job,
    output wire grant_valid,
    output wire [31:0] grant_job,

    // Identity-bearing terminal result, queryable while the other piece runs.
    input wire term_read,
    output wire term_pending,
    output wire [31:0] term_job,
    output wire [3:0] term_reason
);
    localparam [2:0] S_IDLE = 3'd0;
    localparam [2:0] S_QUEUED = 3'd1;
    localparam [2:0] S_COMMITTED = 3'd2;
    localparam [2:0] S_HANDOVER = 3'd3;
    localparam [2:0] S_LAUNCH = 3'd4;
    localparam [2:0] S_TERMINAL = 3'd5;

    reg [2:0] state;
    reg [31:0] latched_job;
    reg [15:0] latched_recipe_rev;
    reg [15:0] latched_cal_rev;
    reg [2:0] latched_clamp;
    reg [15:0] latched_deadline;
    reg [2:0] latched_step_count;
    reg [15:0] deadline_count;
    reg committed;
    reg [2:0] admission_code;
    reg [3:0] terminal_reason;
    reg terminal_committed;

    // Pinned configuration snapshot.
    reg [`STEP_BITS-1:0] snap_steps [0:3];
    reg [2:0] snap_count;
    reg [`CAL_BITS-1:0] snap_cal;

    // Two independent terminal duties:
    //  - term_held* : the identity-bearing result a host can query at any time
    //    (cleared by term_read), independent of report delivery.
    //  - inject_*  : the one formal terminal record that must be placed in the
    //    report FIFO in admission order, exactly once.
    reg term_held;
    reg [31:0] term_held_job;
    reg [3:0] term_held_reason;
    reg inject_pending;
    reg [31:0] inject_job;
    reg [3:0] inject_reason;
    reg [15:0] inject_recipe_rev;
    reg [15:0] inject_cal_rev;

    wire admission_fire;
    wire admission_ok;
    wire safety_open;
    wire deadline_expired;
    wire terminal_event;
    wire [3:0] terminal_code;
    wire pre_scheduled;
    wire handoff_scheduled;
    wire pre_settled;
    wire pre_feedback_lost;
    wire handoff_settled;
    wire handoff_feedback_lost;
    wire takeover_readback;
    wire [`REPORT_BITS-1:0] terminal_record;

    assign safety_open = !guard_closed || abort_request;
    assign deadline_expired = deadline_count >= latched_deadline - 16'd1;

    always @* begin
        admission_code = `REJECT_OK;
        if (stage_job == 32'd0)
            admission_code = `REJECT_JOB;
        else if (!live_recipe_valid)
            admission_code = `REJECT_RECIPE;
        else if (!live_cal_valid)
            admission_code = `REJECT_CALIBRATION;
        else if (stage_recipe_rev != live_recipe_revision ||
                 stage_cal_rev != live_cal_revision)
            admission_code = `REJECT_VERSION;
        else if (stage_deadline == 16'd0)
            admission_code = `REJECT_FIELD;
        else if (stage_clamp == 3'd0 || stage_clamp == 3'd7)
            admission_code = `REJECT_FIELD;
    end
    assign admission_ok = admission_code == `REJECT_OK;
    // Rejections are answered in the idle slot regardless of the ordering
    // gate; a valid admission additionally waits until the prior piece's
    // formal terminal record has been placed (keeping reports in admission
    // order with a single entry of terminal buffering). The host identity
    // query (term_held) never blocks anything.
    assign stage_ready = reset_n && state == S_IDLE &&
                         (!admission_ok || !inject_pending);
    assign admission_fire = stage_valid && state == S_IDLE;

    assign cancel_ready = reset_n && (state == S_QUEUED || state == S_COMMITTED ||
                                      state == S_HANDOVER);

    // Cancel and deadline take precedence over a takeover readback arriving on
    // the same rising edge; abort/guard outrank both while a piece is waiting.
    assign terminal_code = cancel_valid          ? `RESULT_CANCEL  :
                           deadline_expired      ? `RESULT_TIMEOUT :
                           abort_request         ? `RESULT_ABORT   :
                           !guard_closed         ? `RESULT_GUARD   :
                           pre_feedback_lost     ? `RESULT_FIXTURE :
                           handoff_feedback_lost ? `RESULT_FIXTURE : `RESULT_CANCEL;
    assign terminal_event =
        (state == S_QUEUED || state == S_COMMITTED || state == S_HANDOVER) &&
        (cancel_valid || deadline_expired || safety_open ||
         pre_feedback_lost || handoff_feedback_lost);

    assign pre_scheduled = state == S_QUEUED || state == S_COMMITTED ||
                           state == S_HANDOVER || state == S_LAUNCH;
    assign handoff_scheduled = state == S_HANDOVER || state == S_LAUNCH;
    assign grant_valid = state == S_HANDOVER;
    assign grant_job = latched_job;
    assign slot_state = state == S_TERMINAL ? `STAGE_TERMINAL : state;
    assign slot_job = state == S_IDLE ? 32'd0 : latched_job;

    // Takeover is only the handoff clamp's settled readback inside the grant.
    assign takeover_readback = state == S_HANDOVER && handoff_settled &&
                               !terminal_event;

    assign requested_1 = latched_step_count + 3'd1;
    assign reserve_1 = state == S_QUEUED && can_reserve_1 && !terminal_event;

    assign launch_job = latched_job;
    assign launch_recipe_rev = latched_recipe_rev;
    assign launch_cal_rev = latched_cal_rev;
    assign launch_step_count = latched_step_count;
    assign snap_recipe_0 = snap_steps[0];
    assign snap_recipe_1 = snap_steps[1];
    assign snap_recipe_2 = snap_steps[2];
    assign snap_recipe_3 = snap_steps[3];
    assign snap_recipe_count = snap_count;
    assign snap_cal_coefficients = snap_cal;

    assign term_pending = term_held || state == S_TERMINAL;
    assign term_job = state == S_TERMINAL ? latched_job : term_held_job;
    assign term_reason = state == S_TERMINAL ? terminal_reason : term_held_reason;
    assign write_bypass_data = terminal_record;

    integer snap_index;

    fixture_drive pre_clamp (
        .clk(clk),
        .reset_n(reset_n),
        .clear(1'b0),
        .schedule_drive(pre_scheduled),
        .guard_closed(guard_closed),
        .abort_request(abort_request),
        .requested_mode(latched_clamp),
        .settle_cycles(8'd1),
        .feedback_valid(pre_feedback_valid),
        .feedback_mode(pre_feedback_mode),
        .drive_enable(pre_drive_enable),
        .drive_mode(pre_drive_mode),
        .settled(pre_settled),
        .feedback_lost(pre_feedback_lost)
    );

    fixture_drive handoff_clamp (
        .clk(clk),
        .reset_n(reset_n),
        .clear(1'b0),
        .schedule_drive(handoff_scheduled),
        .guard_closed(guard_closed),
        .abort_request(abort_request),
        .requested_mode(latched_clamp),
        .settle_cycles(8'd1),
        .feedback_valid(feedback_valid),
        .feedback_mode(feedback_mode),
        .drive_enable(handoff_drive_enable),
        .drive_mode(handoff_drive_mode),
        .settled(handoff_settled),
        .feedback_lost(handoff_feedback_lost)
    );

    // Terminal summary layout: identity and pinned revisions, no measured
    // evidence, final bit set with the cancel/timeout/inhibit reason.
    function [`REPORT_BITS-1:0] build_terminal;
        input [31:0] key;
        input [15:0] recipe_rev;
        input [15:0] cal_rev;
        input [3:0] reason;
        reg [`REPORT_BITS-1:0] word;
        begin
            word = {`REPORT_BITS{1'b0}};
            word[`REPORT_JOB] = key;
            word[`REPORT_RECIPE] = recipe_rev;
            word[`REPORT_CAL] = cal_rev;
            word[`REPORT_FINAL] = 1'b1;
            word[`REPORT_STATUS] = reason;
            build_terminal = word;
        end
    endfunction
    assign terminal_record = build_terminal(inject_job, inject_recipe_rev,
                                            inject_cal_rev, inject_reason);

    always @(posedge clk) begin
        if (!reset_n) begin
            state <= S_IDLE;
            for (snap_index = 0; snap_index < 4; snap_index = snap_index + 1)
                snap_steps[snap_index] <= {`STEP_BITS{1'b0}};
            stage_reject_valid <= 1'b0;
            stage_reject_code <= `REJECT_OK;
            latched_job <= 32'd0;
            latched_recipe_rev <= 16'd0;
            latched_cal_rev <= 16'd0;
            latched_clamp <= 3'd0;
            latched_deadline <= 16'd0;
            latched_step_count <= 3'd0;
            deadline_count <= 16'd0;
            committed <= 1'b0;
            terminal_reason <= `RESULT_CANCEL;
            terminal_committed <= 1'b0;
            launch_pulse <= 1'b0;
            snap_active <= 1'b0;
            snap_count <= 3'd0;
            snap_cal <= {`CAL_BITS{1'b0}};
            term_held <= 1'b0;
            term_held_job <= 32'd0;
            term_held_reason <= `RESULT_CANCEL;
            inject_pending <= 1'b0;
            inject_job <= 32'd0;
            inject_reason <= `RESULT_CANCEL;
            inject_recipe_rev <= 16'd0;
            inject_cal_rev <= 16'd0;
            release_1 <= 1'b0;
        end else begin
            stage_reject_valid <= admission_fire && !admission_ok;
            if (admission_fire && !admission_ok)
                stage_reject_code <= admission_code;
            launch_pulse <= 1'b0;
            release_1 <= 1'b0;

            case (state)
                S_IDLE: begin
                    // The pinned snapshot of a launched piece stays engaged for
                    // the whole measurement run and is only released once the
                    // station has finished, so a mid-run newer apply cannot leak
                    // into the running piece. No new piece is admitted while a
                    // launched run still owns the snapshot.
                    if (snap_active && run_idle)
                        snap_active <= 1'b0;
                    if (admission_fire && admission_ok) begin
                        latched_job <= stage_job;
                        latched_recipe_rev <= stage_recipe_rev;
                        latched_cal_rev <= stage_cal_rev;
                        latched_clamp <= stage_clamp;
                        latched_deadline <= stage_deadline;
                        latched_step_count <= live_recipe_count;
                        deadline_count <= 16'd0;
                        committed <= 1'b0;
                        snap_count <= live_recipe_count;
                        snap_steps[0] <= live_recipe_0;
                        snap_steps[1] <= live_recipe_1;
                        snap_steps[2] <= live_recipe_2;
                        snap_steps[3] <= live_recipe_3;
                        snap_cal <= live_cal_coefficients;
                        state <= S_QUEUED;
                    end
                end

                S_QUEUED: begin
                    deadline_count <= deadline_count + 16'd1;
                    if (terminal_event) begin
                        terminal_reason <= terminal_code;
                        terminal_committed <= committed;
                        state <= S_TERMINAL;
                    end else if (can_reserve_1) begin
                        // The whole record budget (steps + summary) is reserved
                        // before the commitment is answered.
                        committed <= 1'b1;
                        state <= S_COMMITTED;
                    end
                end

                S_COMMITTED: begin
                    deadline_count <= deadline_count + 16'd1;
                    if (terminal_event) begin
                        terminal_reason <= terminal_code;
                        terminal_committed <= 1'b1;
                        state <= S_TERMINAL;
                    end else if (run_idle && pre_settled)
                        state <= S_HANDOVER;
                end

                S_HANDOVER: begin
                    deadline_count <= deadline_count + 16'd1;
                    if (terminal_event) begin
                        terminal_reason <= terminal_code;
                        terminal_committed <= 1'b1;
                        state <= S_TERMINAL;
                    end else if (takeover_readback) begin
                        launch_pulse <= 1'b1;
                        snap_active <= 1'b1;
                        state <= S_LAUNCH;
                    end
                end

                S_LAUNCH: begin
                    // The measurement station has taken the piece and now owns
                    // it through the ordinary stop path. The slot itself is
                    // free to admit the next work order; the pinned snapshot
                    // remains selected (snap_active) until the station finishes,
                    // which is cleared back in S_IDLE once run_idle is seen.
                    state <= S_IDLE;
                end

                S_TERMINAL: begin
                    // A committed reservation is released in full at once; the
                    // single terminal record enters through the bypass path.
                    if (terminal_committed)
                        release_1 <= 1'b1;
                    if (!term_read) begin
                        term_held <= 1'b1;
                        term_held_job <= latched_job;
                        term_held_reason <= terminal_reason;
                    end
                    // Arm the one-shot formal-record injection with its own
                    // identity snapshot, independent of the host query.
                    inject_pending <= 1'b1;
                    inject_job <= latched_job;
                    inject_reason <= terminal_reason;
                    inject_recipe_rev <= latched_recipe_rev;
                    inject_cal_rev <= latched_cal_rev;
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase

            if (term_read)
                term_held <= 1'b0;
            // The bypass handshake completes the one-shot formal injection.
            if (write_bypass_valid && write_bypass_ready)
                inject_pending <= 1'b0;
        end
    end

    // FIFO-ordered, exactly-once injection of the formal terminal record. It
    // waits until any earlier admitted piece has finished so formal reports
    // stay in admission order, while the identity/result stay queryable via
    // term_* immediately. A single ready/valid handshake retires the request.
    always @(posedge clk) begin
        if (!reset_n)
            write_bypass_valid <= 1'b0;
        else begin
            if (inject_pending && !write_bypass_valid && run_idle && write_bypass_ready)
                write_bypass_valid <= 1'b1;
            if (write_bypass_valid && write_bypass_ready)
                write_bypass_valid <= 1'b0;
        end
    end
endmodule
