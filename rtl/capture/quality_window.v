
module quality_window (
    input wire clk,
    input wire reset_n,
    input wire clear,
    input wire observe,
    input wire [15:0] sequence_index,
    input wire [15:0] a_value,
    input wire [15:0] b_value,
    input wire [15:0] min_a,
    input wire [15:0] max_a,
    input wire [15:0] min_b,
    input wire [15:0] max_b,
    input wire [15:0] max_delta,
    input wire [7:0] required_streak,
    output wire passes_now,
    output reg [15:0] seen,
    output reg [15:0] outside,
    output reg [15:0] smallest_a,
    output reg [15:0] largest_a,
    output reg [15:0] smallest_b,
    output reg [15:0] largest_b,
    output reg [7:0] best_streak,
    output reg [4:0] violation_mask,
    output reg [15:0] first_bad_seq,
    output reg has_bad,
    output reg [15:0] peak_delta,
    output reg [15:0] peak_seq,
    output reg [31:0] sum_a,
    output reg [31:0] sum_b
);
    reg [7:0] current_streak;
    wire [7:0] next_streak;
    wire [15:0] span;
    wire [4:0] violations;
    wire within_envelope;
    wire first;

    assign span = a_value >= b_value ? a_value - b_value : b_value - a_value;
    assign violations[0] = a_value < min_a;
    assign violations[1] = a_value > max_a;
    assign violations[2] = b_value < min_b;
    assign violations[3] = b_value > max_b;
    assign violations[4] = span > max_delta;
    assign within_envelope = (violations == 5'd0);
    assign next_streak = current_streak == 8'hff ? 8'hff : current_streak + 8'd1;
    assign passes_now = observe && within_envelope && next_streak >= required_streak;
    assign first = seen == 16'd0;

    always @(posedge clk) begin
        if (!reset_n || clear) begin
            seen <= 16'd0;
            outside <= 16'd0;
            smallest_a <= 16'd0;
            largest_a <= 16'd0;
            smallest_b <= 16'd0;
            largest_b <= 16'd0;
            current_streak <= 8'd0;
            best_streak <= 8'd0;
            violation_mask <= 5'd0;
            first_bad_seq <= 16'd0;
            has_bad <= 1'b0;
            peak_delta <= 16'd0;
            peak_seq <= 16'd0;
            sum_a <= 32'd0;
            sum_b <= 32'd0;
        end else if (observe) begin
            if (seen != 16'hffff)
                seen <= seen + 16'd1;
            // With at most 65535 samples in one stage, each sum fits in 32 bits.
            if (seen != 16'hffff) begin
                sum_a <= sum_a + {16'd0, a_value};
                sum_b <= sum_b + {16'd0, b_value};
            end
            if (first || span > peak_delta) begin
                peak_delta <= span;
                peak_seq <= sequence_index;
            end
            if (first || a_value < smallest_a)
                smallest_a <= a_value;
            if (first || a_value > largest_a)
                largest_a <= a_value;
            if (first || b_value < smallest_b)
                smallest_b <= b_value;
            if (first || b_value > largest_b)
                largest_b <= b_value;

            if (within_envelope) begin
                current_streak <= next_streak;
                if (next_streak > best_streak)
                    best_streak <= next_streak;
            end else begin
                current_streak <= 8'd0;
                if (outside != 16'hffff)
                    outside <= outside + 16'd1;
                violation_mask <= violation_mask | violations;
                if (!has_bad) begin
                    has_bad <= 1'b1;
                    first_bad_seq <= sequence_index;
                end
            end
        end
    end
endmodule
