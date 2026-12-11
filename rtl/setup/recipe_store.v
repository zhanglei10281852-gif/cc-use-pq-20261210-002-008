
`include "fixture_fields.vh"

// Programming a draft never invalidates a previously published plan.
module recipe_store (
    input wire clk,
    input wire reset_n,
    input wire locked,
    input wire cmd_valid,
    input wire [1:0] cmd_op,
    input wire [15:0] cmd_revision,
    input wire [2:0] cmd_count,
    input wire [1:0] cmd_row,
    input wire [`STEP_BITS-1:0] cmd_step,
    output reg reply_valid,
    output reg [2:0] reply_code,
    input wire [1:0] step_index,
    output wire [`STEP_BITS-1:0] step_data,
    output reg live_valid,
    output reg [15:0] live_revision,
    output reg [2:0] live_count,
    output wire [`STEP_BITS-1:0] live_row_0,
    output wire [`STEP_BITS-1:0] live_row_1,
    output wire [`STEP_BITS-1:0] live_row_2,
    output wire [`STEP_BITS-1:0] live_row_3
);
    reg [`STEP_BITS-1:0] draft_steps [0:3];
    reg [`STEP_BITS-1:0] live_steps [0:3];
    reg draft_open;
    reg [15:0] draft_revision;
    reg [2:0] draft_count;
    reg [3:0] draft_written;

    wire [3:0] required_rows;
    reg [2:0] decision;
    integer index;

    function [3:0] row_mask;
        input [2:0] count;
        begin
            case (count)
                3'd1: row_mask = 4'b0001;
                3'd2: row_mask = 4'b0011;
                3'd3: row_mask = 4'b0111;
                3'd4: row_mask = 4'b1111;
                default: row_mask = 4'b0000;
            endcase
        end
    endfunction

    function valid_step;
        input [`STEP_BITS-1:0] step_word;
        reg [15:0] deadline;
        reg [15:0] settle;
        reg [15:0] minimum_time;
        reg [15:0] interval_gap;
        begin
            deadline = step_word[`STEP_DEADLINE];
            settle = {8'd0, step_word[`STEP_SETTLE]};
            // The first verdict follows settling by three clocks.
            // Each additional pair can be accepted two clocks later.
            minimum_time = settle + {7'd0, step_word[`STEP_STREAK], 1'b0} + 16'd1;
            if (step_word[`STEP_MIN_A] > step_word[`STEP_MAX_B])
                interval_gap = step_word[`STEP_MIN_A] - step_word[`STEP_MAX_B];
            else if (step_word[`STEP_MIN_B] > step_word[`STEP_MAX_A])
                interval_gap = step_word[`STEP_MIN_B] - step_word[`STEP_MAX_A];
            else
                interval_gap = 16'd0;
            valid_step =
                (step_word[`STEP_MODE] != 3'd0) &&
                (step_word[`STEP_MODE] != 3'd7) &&
                (settle != 16'd0) &&
                (step_word[`STEP_STREAK] != 8'd0) &&
                (deadline >= minimum_time) &&
                (interval_gap <= step_word[`STEP_DELTA]) &&
                (step_word[`STEP_MIN_A] <= step_word[`STEP_MAX_A]) &&
                (step_word[`STEP_MIN_B] <= step_word[`STEP_MAX_B]);
        end
    endfunction

    assign required_rows = row_mask(draft_count);
    assign step_data = live_steps[step_index];
    assign live_row_0 = live_steps[0];
    assign live_row_1 = live_steps[1];
    assign live_row_2 = live_steps[2];
    assign live_row_3 = live_steps[3];

    always @* begin
        decision = `CFG_OK;
        case (cmd_op)
            `CONFIG_DRAFT: begin
                if (cmd_revision == 16'd0 || cmd_revision <= live_revision)
                    decision = `CFG_VERSION;
                else if (row_mask(cmd_count) == 4'd0)
                    decision = `CFG_FIELD;
            end
            `CONFIG_WRITE: begin
                if (!draft_open)
                    decision = `CFG_MISSING;
                else if ({1'b0, cmd_row} >= draft_count || !valid_step(cmd_step))
                    decision = `CFG_FIELD;
            end
            `CONFIG_APPLY: begin
                if (locked)
                    decision = `CFG_LOCKED;
                else if (!draft_open || draft_written != required_rows)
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
            draft_count <= 3'd0;
            draft_written <= 4'd0;
            live_valid <= 1'b0;
            live_revision <= 16'd0;
            live_count <= 3'd0;
            for (index = 0; index < 4; index = index + 1) begin
                draft_steps[index] <= {`STEP_BITS{1'b0}};
                live_steps[index] <= {`STEP_BITS{1'b0}};
            end
        end else begin
            reply_valid <= cmd_valid;
            if (cmd_valid) begin
                reply_code <= decision;
                if (decision == `CFG_OK) begin
                    case (cmd_op)
                        `CONFIG_DRAFT: begin
                            draft_open <= 1'b1;
                            draft_revision <= cmd_revision;
                            draft_count <= cmd_count;
                            draft_written <= 4'd0;
                        end
                        `CONFIG_WRITE: begin
                            draft_steps[cmd_row] <= cmd_step;
                            draft_written[cmd_row] <= 1'b1;
                        end
                        `CONFIG_APPLY: begin
                            for (index = 0; index < 4; index = index + 1) begin
                                if (required_rows[index])
                                    live_steps[index] <= draft_steps[index];
                                else
                                    live_steps[index] <= {`STEP_BITS{1'b0}};
                            end
                            live_revision <= draft_revision;
                            live_count <= draft_count;
                            live_valid <= 1'b1;
                            draft_open <= 1'b0;
                            draft_written <= 4'd0;
                        end
                        `CONFIG_CANCEL: begin
                            draft_open <= 1'b0;
                            draft_written <= 4'd0;
                        end
                        default: begin end
                    endcase
                end
            end
        end
    end
endmodule
