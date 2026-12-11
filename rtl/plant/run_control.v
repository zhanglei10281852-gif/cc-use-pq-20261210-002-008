
`include "fixture_fields.vh"

module run_control (
    input wire clk,
    input wire reset_n,
    input wire start_valid,
    output wire start_ready,
    input wire [31:0] start_job,
    input wire [15:0] requested_recipe,
    input wire [15:0] requested_calibration,
    input wire recipe_valid,
    input wire [15:0] recipe_revision,
    input wire [2:0] recipe_count,
    input wire calibration_valid,
    input wire [15:0] calibration_revision,
    input wire room_for_run,
    input wire guard_closed,
    input wire abort_request,
    input wire fixture_settled,
    input wire feedback_lost,
    // Promotion of a piece already admitted and pinned by the pre-clamp slot.
    input wire launch_pulse,
    input wire slot_busy,
    input wire [31:0] launch_job,
    input wire [15:0] launch_recipe,
    input wire [15:0] launch_calibration,
    input wire [2:0] launch_step_count,
    input wire [15:0] step_deadline,
    input wire bad_sequence,
    input wire skew_expired,
    input wire calibrated_valid,
    input wire [1:0] calibrated_fault,
    input wire qualifies_now,
    input wire evidence_ready,
    output wire config_locked,
    output wire busy,
    output wire run_idle,
    output wire new_run,
    output reg reject_valid,
    output reg [2:0] reject_code,
    output reg [31:0] job,
    output reg [15:0] job_recipe_revision,
    output reg [15:0] job_calibration_revision,
    output reg [1:0] step_index,
    output wire step_clear,
    output wire drive_scheduled,
    output wire capture_enabled,
    output wire observe_pair,
    output wire evidence_valid,
    output wire evidence_summary,
    output wire commit_step,
    output wire [3:0] evidence_status,
    output reg [15:0] elapsed
);
    localparam [2:0] IDLE = 3'd0;
    localparam [2:0] LOAD = 3'd1;
    localparam [2:0] ACTIVE = 3'd2;
    localparam [2:0] SEAL = 3'd3;
    localparam [2:0] SUMMARY = 3'd4;

    reg [2:0] state;
    reg [2:0] job_step_count;
    reg [3:0] step_status;
    reg [3:0] summary_status;
    reg [2:0] admission;
    reg [3:0] active_status;
    reg end_step;
    wire start_fire;
    wire run_start;
    wire last_step;
    wire stop_requested;
    wire [3:0] stop_status;
    wire at_deadline;

    assign busy = state != IDLE;
    assign run_idle = state == IDLE;
    // Legacy single-station orders are only admitted while no pre-clamp piece
    // exists, so the two admission paths can never collide.
    assign start_ready = reset_n && !busy && !launch_pulse && !slot_busy &&
                         (admission != `REJECT_OK || room_for_run);
    assign start_fire = start_valid && start_ready;
    assign new_run = start_fire && admission == `REJECT_OK;
    assign run_start = new_run || launch_pulse;
    assign config_locked = busy || run_start;

    assign step_clear = state == LOAD;
    assign drive_scheduled = state == ACTIVE;
    assign stop_requested = abort_request || !guard_closed;
    assign stop_status = abort_request ? `RESULT_ABORT : `RESULT_GUARD;
    assign capture_enabled = reset_n && drive_scheduled && fixture_settled && !feedback_lost && !stop_requested;
    assign observe_pair = capture_enabled && calibrated_valid && calibrated_fault == 2'b00 &&
                          !bad_sequence && !skew_expired;
    assign at_deadline = elapsed >= step_deadline - 16'd1;
    assign last_step = ({1'b0, step_index} + 3'd1) == job_step_count;

    assign evidence_summary = state == SUMMARY;
    assign evidence_valid = state == SEAL || evidence_summary;
    assign evidence_status = evidence_summary ? summary_status : step_status;
    assign commit_step = state == SEAL && evidence_ready;

    always @* begin
        admission = `REJECT_OK;
        if (start_job == 32'd0)
            admission = `REJECT_JOB;
        else if (!recipe_valid)
            admission = `REJECT_RECIPE;
        else if (!calibration_valid)
            admission = `REJECT_CALIBRATION;
        else if (requested_recipe != recipe_revision || requested_calibration != calibration_revision)
            admission = `REJECT_VERSION;
        else if (stop_requested)
            admission = `REJECT_GUARD;
    end

    // A real inhibit wins over statistical success. A qualifying pair
    // transferred on the last allowed clock still completes the step.
    always @* begin
        end_step = 1'b1;
        active_status = `RESULT_PASS;
        if (stop_requested)
            active_status = stop_status;
        else if (feedback_lost)
            active_status = `RESULT_FIXTURE;
        else if (bad_sequence)
            active_status = `RESULT_SEQ;
        else if (skew_expired)
            active_status = `RESULT_SKEW;
        else if (capture_enabled && calibrated_valid && calibrated_fault != 2'b00)
            active_status = `RESULT_PROBE;
        else if (qualifies_now)
            active_status = `RESULT_PASS;
        else if (at_deadline)
            active_status = `RESULT_DEADLINE;
        else
            end_step = 1'b0;
    end

    always @(posedge clk) begin
        if (!reset_n) begin
            reject_valid <= 1'b0;
            reject_code <= `REJECT_OK;
        end else begin
            reject_valid <= start_fire && !new_run;
            if (start_fire)
                reject_code <= admission;
        end
    end

    always @(posedge clk) begin
        if (!reset_n) begin
            state <= IDLE;
            job <= 32'd0;
            job_recipe_revision <= 16'd0;
            job_calibration_revision <= 16'd0;
            job_step_count <= 3'd0;
            step_index <= 2'd0;
            elapsed <= 16'd0;
            step_status <= `RESULT_PASS;
            summary_status <= `RESULT_PASS;
        end else begin
            case (state)
                IDLE: begin
                    if (launch_pulse) begin
                        // A promoted pre-clamp piece runs with the revisions
                        // and recipe snapshot pinned at its own admission.
                        job <= launch_job;
                        job_recipe_revision <= launch_recipe;
                        job_calibration_revision <= launch_calibration;
                        job_step_count <= launch_step_count;
                        step_index <= 2'd0;
                        summary_status <= `RESULT_PASS;
                        state <= LOAD;
                    end else if (new_run) begin
                        job <= start_job;
                        job_recipe_revision <= recipe_revision;
                        job_calibration_revision <= calibration_revision;
                        job_step_count <= recipe_count;
                        step_index <= 2'd0;
                        summary_status <= `RESULT_PASS;
                        state <= LOAD;
                    end
                end
                LOAD: begin
                    elapsed <= 16'd0;
                    if (stop_requested) begin
                        step_status <= stop_status;
                        state <= SEAL;
                    end else begin
                        state <= ACTIVE;
                    end
                end
                ACTIVE: begin
                    elapsed <= elapsed + 16'd1;
                    if (end_step) begin
                        step_status <= active_status;
                        state <= SEAL;
                    end
                end
                SEAL: begin
                    if (step_status == `RESULT_PASS && !last_step && stop_requested)
                        summary_status <= stop_status;
                    if (evidence_ready) begin
                        if (step_status != `RESULT_PASS) begin
                            summary_status <= step_status;
                            state <= SUMMARY;
                        end else if (last_step || stop_requested || summary_status != `RESULT_PASS) begin
                            state <= SUMMARY;
                        end else begin
                            step_index <= step_index + 2'd1;
                            state <= LOAD;
                        end
                    end
                end
                SUMMARY: begin
                    if (evidence_ready)
                        state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule
