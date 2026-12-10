
module sample_join (
    input wire clk,
    input wire reset_n,
    input wire clear,
    input wire enabled,
    input wire [31:0] job,
    input wire [1:0] step_index,
    input wire [7:0] max_skew,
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
    output wire pair_valid,
    input wire pair_ready,
    output wire [15:0] pair_sequence,
    output wire [11:0] pair_raw_a,
    output wire [11:0] pair_raw_b,
    output wire [1:0] pair_health_fault,
    output wire wrong_sequence,
    output wire skew_expired,
    output wire [15:0] discarded_a,
    output wire [15:0] discarded_b,
    output reg [7:0] peak_skew
);
    reg a_full;
    reg b_full;
    reg [11:0] a_value;
    reg [11:0] b_value;
    reg a_health;
    reg b_health;
    reg [15:0] expected_seq;
    reg [15:0] cycle_index;
    reg [15:0] first_arrival;
    reg [7:0] stale_a;
    reg [7:0] stale_b;
    reg [7:0] repeated_a;
    reg [7:0] repeated_b;

    wire open;
    wire a_matches;
    wire b_matches;
    wire take_a;
    wire take_b;
    wire save_a;
    wire save_b;
    wire release_pair;
    wire half_pair;
    wire [15:0] separation;
    wire a_transfer;
    wire b_transfer;
    wire duplicate_a;
    wire duplicate_b;

    function [7:0] tally;
        input [7:0] previous;
        begin
            tally = previous == 8'hff ? 8'hff : previous + 8'd1;
        end
    endfunction

    assign open = reset_n && enabled && !clear;
    assign a_matches = (a_job == job) && (a_step == step_index);
    assign b_matches = (b_job == job) && (b_step == step_index);

    // While a slot is occupied, suck up repeats and stale traffic. A sender
    // can put its next word on the bus and hold it until the current pair leaves.
    assign a_ready = open && (!a_full || !a_matches || a_seq <= expected_seq);
    assign b_ready = open && (!b_full || !b_matches || b_seq <= expected_seq);
    assign a_transfer = a_valid && a_ready;
    assign b_transfer = b_valid && b_ready;
    assign take_a = a_transfer && a_matches;
    assign take_b = b_transfer && b_matches;
    assign duplicate_a = take_a && (a_seq < expected_seq || (a_full && a_seq == expected_seq));
    assign duplicate_b = take_b && (b_seq < expected_seq || (b_full && b_seq == expected_seq));
    assign discarded_a = {stale_a, repeated_a};
    assign discarded_b = {stale_b, repeated_b};
    assign save_a = take_a && !a_full && a_seq == expected_seq;
    assign save_b = take_b && !b_full && b_seq == expected_seq;

    assign wrong_sequence = (take_a && a_seq > expected_seq) ||
                            (take_b && b_seq > expected_seq);
    assign half_pair = a_full != b_full;
    assign separation = cycle_index - first_arrival;
    assign skew_expired = open && half_pair && separation > {8'd0, max_skew};

    assign pair_valid = open && a_full && b_full && !wrong_sequence;
    assign pair_sequence = expected_seq;
    assign pair_raw_a = a_value;
    assign pair_raw_b = b_value;
    assign pair_health_fault = {b_health, a_health};
    assign release_pair = pair_valid && pair_ready;

    always @(posedge clk) begin
        if (!reset_n || clear) begin
            stale_a <= 8'd0;
            stale_b <= 8'd0;
            repeated_a <= 8'd0;
            repeated_b <= 8'd0;
            peak_skew <= 8'd0;
        end else begin
            if (a_transfer && !a_matches)
                stale_a <= tally(stale_a);
            if (b_transfer && !b_matches)
                stale_b <= tally(stale_b);
            if (duplicate_a)
                repeated_a <= tally(repeated_a);
            if (duplicate_b)
                repeated_b <= tally(repeated_b);
            if (half_pair && ((a_full && save_b) || (b_full && save_a)) &&
                !skew_expired && !wrong_sequence && separation > {8'd0, peak_skew})
                peak_skew <= separation[7:0];
        end
    end

    always @(posedge clk) begin
        if (!open) begin
            a_full <= 1'b0;
            b_full <= 1'b0;
            a_value <= 12'd0;
            b_value <= 12'd0;
            a_health <= 1'b0;
            b_health <= 1'b0;
            expected_seq <= 16'd0;
            cycle_index <= 16'd0;
            first_arrival <= 16'd0;
        end else begin
            cycle_index <= cycle_index + 16'd1;
            if (!a_full && !b_full && (save_a || save_b))
                first_arrival <= cycle_index;

            if (release_pair) begin
                a_full <= 1'b0;
                b_full <= 1'b0;
                expected_seq <= expected_seq + 16'd1;
            end else if (!wrong_sequence && !skew_expired) begin
                if (save_a) begin
                    a_full <= 1'b1;
                    a_value <= a_raw;
                    a_health <= a_fault;
                end
                if (save_b) begin
                    b_full <= 1'b1;
                    b_value <= b_raw;
                    b_health <= b_fault;
                end
            end
        end
    end
endmodule
