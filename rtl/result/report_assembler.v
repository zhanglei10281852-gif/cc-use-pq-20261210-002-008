
`include "fixture_fields.vh"

module report_assembler (
    input wire clk,
    input wire reset_n,
    input wire new_run,
    input wire commit_step,
    input wire summary,
    input wire [31:0] job,
    input wire [15:0] recipe_revision,
    input wire [15:0] calibration_revision,
    input wire [1:0] step_index,
    input wire [3:0] status,
    input wire [15:0] elapsed,
    input wire [15:0] seen,
    input wire [15:0] outside,
    input wire [15:0] min_a,
    input wire [15:0] max_a,
    input wire [15:0] min_b,
    input wire [15:0] max_b,
    input wire [7:0] best_streak,
    input wire [4:0] mask,
    input wire [15:0] first_bad_seq,
    input wire has_bad,
    input wire [15:0] peak_delta,
    input wire [15:0] peak_seq,
    input wire [31:0] sum_a,
    input wire [31:0] sum_b,
    output reg [`REPORT_BITS-1:0] data
);
    reg [2:0] passed;
    reg [15:0] total_seen;
    reg [15:0] total_outside;
    reg [15:0] overall_min_a;
    reg [15:0] overall_max_a;
    reg [15:0] overall_min_b;
    reg [15:0] overall_max_b;
    reg [7:0] longest_streak;
    reg [4:0] overall_mask;
    reg [15:0] widest_delta;
    reg [15:0] widest_seq;
    reg [1:0] widest_step;
    reg [31:0] total_sum_a;
    reg [31:0] total_sum_b;
    reg [17:0] total_clocks;

    function [15:0] saturating_sum;
        input [15:0] accumulated;
        input [15:0] increment;
        reg [16:0] sum;
        begin
            sum = {1'b0, accumulated} + {1'b0, increment};
            saturating_sum = sum[16] ? 16'hffff : sum[15:0];
        end
    endfunction

    function [31:0] saturating_sample_sum;
        input [31:0] accumulated;
        input [31:0] increment;
        reg [32:0] sum;
        begin
            sum = {1'b0, accumulated} + {1'b0, increment};
            saturating_sample_sum = sum[32] ? 32'hffffffff : sum[31:0];
        end
    endfunction

    always @* begin
        data = {`REPORT_BITS{1'b0}};
        data[`REPORT_JOB] = job;
        data[`REPORT_RECIPE] = recipe_revision;
        data[`REPORT_CAL] = calibration_revision;
        data[`REPORT_STEP] = step_index;
        data[`REPORT_FINAL] = summary;
        data[`REPORT_STATUS] = status;
        if (summary) begin
            data[`REPORT_PAIRS] = total_seen;
            data[`REPORT_BAD] = total_outside;
            data[`REPORT_MIN_A] = overall_min_a;
            data[`REPORT_MAX_A] = overall_max_a;
            data[`REPORT_MIN_B] = overall_min_b;
            data[`REPORT_MAX_B] = overall_max_b;
            data[`REPORT_BEST] = longest_streak;
            data[`REPORT_HAS_PAIR] = total_seen != 16'd0;
            data[`REPORT_MASK] = overall_mask;
            data[`REPORT_PASSED] = passed;
            data[`REPORT_PEAK_DELTA] = widest_delta;
            data[`REPORT_PEAK_SEQ] = widest_seq;
            data[`REPORT_PEAK_STEP] = widest_step;
            data[`REPORT_SUM_A] = total_sum_a;
            data[`REPORT_SUM_B] = total_sum_b;
            data[`REPORT_CLOCKS] = total_clocks;
        end else begin
            data[`REPORT_ELAPSED] = elapsed;
            data[`REPORT_PAIRS] = seen;
            data[`REPORT_BAD] = outside;
            data[`REPORT_MIN_A] = min_a;
            data[`REPORT_MAX_A] = max_a;
            data[`REPORT_MIN_B] = min_b;
            data[`REPORT_MAX_B] = max_b;
            data[`REPORT_BEST] = best_streak;
            data[`REPORT_HAS_PAIR] = seen != 16'd0;
            data[`REPORT_MASK] = mask;
            data[`REPORT_FIRST_BAD] = first_bad_seq;
            data[`REPORT_HAS_BAD] = has_bad;
            data[`REPORT_PEAK_DELTA] = peak_delta;
            data[`REPORT_PEAK_SEQ] = peak_seq;
            data[`REPORT_PEAK_STEP] = seen != 16'd0 ? step_index : 2'd0;
            data[`REPORT_SUM_A] = sum_a;
            data[`REPORT_SUM_B] = sum_b;
            data[`REPORT_CLOCKS] = {2'd0, elapsed};
        end
    end

    always @(posedge clk) begin
        if (!reset_n || new_run) begin
            passed <= 3'd0;
            total_seen <= 16'd0;
            total_outside <= 16'd0;
            overall_min_a <= 16'd0;
            overall_max_a <= 16'd0;
            overall_min_b <= 16'd0;
            overall_max_b <= 16'd0;
            longest_streak <= 8'd0;
            overall_mask <= 5'd0;
            widest_delta <= 16'd0;
            widest_seq <= 16'd0;
            widest_step <= 2'd0;
            total_sum_a <= 32'd0;
            total_sum_b <= 32'd0;
            total_clocks <= 18'd0;
        end else if (commit_step) begin
            if (status == `RESULT_PASS)
                passed <= passed + 3'd1;

            if (seen != 16'd0) begin
                if (total_seen == 16'd0 || min_a < overall_min_a)
                    overall_min_a <= min_a;
                if (total_seen == 16'd0 || max_a > overall_max_a)
                    overall_max_a <= max_a;
                if (total_seen == 16'd0 || min_b < overall_min_b)
                    overall_min_b <= min_b;
                if (total_seen == 16'd0 || max_b > overall_max_b)
                    overall_max_b <= max_b;
            end

            if (seen != 16'd0 && (total_seen == 16'd0 || peak_delta > widest_delta)) begin
                widest_delta <= peak_delta;
                widest_seq <= peak_seq;
                widest_step <= step_index;
            end
            total_clocks <= total_clocks + {2'd0, elapsed};
            total_sum_a <= saturating_sample_sum(total_sum_a, sum_a);
            total_sum_b <= saturating_sample_sum(total_sum_b, sum_b);
            total_seen <= saturating_sum(total_seen, seen);
            total_outside <= saturating_sum(total_outside, outside);
            overall_mask <= overall_mask | mask;
            if (best_streak > longest_streak)
                longest_streak <= best_streak;
        end
    end
endmodule
