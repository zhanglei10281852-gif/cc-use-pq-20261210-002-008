
`include "fixture_fields.vh"

module probe_calibration (
    input wire clk,
    input wire reset_n,
    input wire locked,
    input wire cmd_valid,
    input wire [1:0] cmd_op,
    input wire [15:0] cmd_revision,
    input wire [`CAL_BITS-1:0] cmd_coefficients,
    output reg reply_valid,
    output reg [2:0] reply_code,
    output reg live_valid,
    output reg [15:0] live_revision,
    // A promoted pre-clamp piece measures against the calibration pinned at
    // its own admission even if a newer revision was applied meanwhile.
    input wire override_coefficients,
    input wire [`CAL_BITS-1:0] override_data,
    input wire clear,
    input wire pair_valid,
    output wire pair_ready,
    input wire [15:0] pair_sequence,
    input wire [11:0] pair_raw_a,
    input wire [11:0] pair_raw_b,
    input wire [1:0] pair_health_fault,
    output reg scaled_valid,
    input wire scaled_ready,
    output reg [15:0] scaled_sequence,
    output reg [15:0] scaled_a,
    output reg [15:0] scaled_b,
    output reg [1:0] scaled_fault,
    output wire [`CAL_BITS-1:0] live_coefficients_out
);
    reg draft_open;
    reg [15:0] draft_revision;
    reg [`CAL_BITS-1:0] draft_coefficients;
    reg [`CAL_BITS-1:0] live_coefficients;
    reg [2:0] decision;

    assign live_coefficients_out = live_coefficients;

    reg [`CAL_BITS-1:0] active_coefficients;
    wire [16:0] converted_a;
    wire [16:0] converted_b;

    // Use signed intermediates through the range check. Gains are unsigned Q4.8.
    function [16:0] convert;
        input [11:0] raw;
        input signed [12:0] zero;
        input [11:0] gain;
        reg signed [13:0] centered;
        reg signed [26:0] product;
        reg signed [26:0] rounded;
        begin
            centered = $signed({2'b00, raw}) - $signed({zero[12], zero});
            product = centered * $signed({1'b0, gain});
            rounded = (product + 27'sd128) >>> 8;
            if (product < 0)
                convert = {1'b1, 16'd0};
            else if (rounded > 27'sd65535)
                convert = {1'b1, 16'hffff};
            else
                convert = {1'b0, rounded[15:0]};
        end
    endfunction

    assign pair_ready = reset_n && !clear && (!scaled_valid || scaled_ready);
    always @* begin
        active_coefficients = override_coefficients ? override_data : live_coefficients;
    end
    assign converted_a = convert(pair_raw_a, active_coefficients[`CAL_ZERO_A],
                                 active_coefficients[`CAL_GAIN_A]);
    assign converted_b = convert(pair_raw_b, active_coefficients[`CAL_ZERO_B],
                                 active_coefficients[`CAL_GAIN_B]);

    always @* begin
        decision = `CFG_OK;
        case (cmd_op)
            `CONFIG_DRAFT: begin
                if (cmd_revision == 16'd0 || cmd_revision <= live_revision)
                    decision = `CFG_VERSION;
                else if (cmd_coefficients[`CAL_GAIN_A] == 12'd0 ||
                         cmd_coefficients[`CAL_GAIN_B] == 12'd0)
                    decision = `CFG_FIELD;
            end
            `CONFIG_APPLY: begin
                if (locked)
                    decision = `CFG_LOCKED;
                else if (!draft_open)
                    decision = `CFG_MISSING;
            end
            `CONFIG_CANCEL: begin
                if (!draft_open)
                    decision = `CFG_MISSING;
            end
            default: decision = `CFG_OPERATION;
        endcase
    end

    always @(posedge clk) begin
        if (!reset_n) begin
            reply_valid <= 1'b0;
            reply_code <= `CFG_OK;
            draft_open <= 1'b0;
            draft_revision <= 16'd0;
            draft_coefficients <= {`CAL_BITS{1'b0}};
            live_valid <= 1'b0;
            live_revision <= 16'd0;
            live_coefficients <= {`CAL_BITS{1'b0}};
        end else begin
            reply_valid <= cmd_valid;
            if (cmd_valid) begin
                reply_code <= decision;
                if (decision == `CFG_OK) begin
                    case (cmd_op)
                        `CONFIG_DRAFT: begin
                            draft_open <= 1'b1;
                            draft_revision <= cmd_revision;
                            draft_coefficients <= cmd_coefficients;
                        end
                        `CONFIG_APPLY: begin
                            live_valid <= 1'b1;
                            live_revision <= draft_revision;
                            live_coefficients <= draft_coefficients;
                            draft_open <= 1'b0;
                        end
                        `CONFIG_CANCEL: draft_open <= 1'b0;
                        default: begin end
                    endcase
                end
            end
        end
    end

    always @(posedge clk) begin
        if (!reset_n || clear) begin
            scaled_valid <= 1'b0;
            scaled_sequence <= 16'd0;
            scaled_a <= 16'd0;
            scaled_b <= 16'd0;
            scaled_fault <= 2'b00;
        end else if (pair_ready) begin
            scaled_valid <= pair_valid;
            if (pair_valid) begin
                scaled_sequence <= pair_sequence;
                scaled_a <= converted_a[15:0];
                scaled_b <= converted_b[15:0];
                scaled_fault <= pair_health_fault | {converted_b[16], converted_a[16]};
            end
        end
    end
endmodule
