
module fixture_drive (
    input wire clk,
    input wire reset_n,
    input wire clear,
    input wire schedule_drive,
    input wire guard_closed,
    input wire abort_request,
    input wire [2:0] requested_mode,
    input wire [7:0] settle_cycles,
    input wire feedback_valid,
    input wire [2:0] feedback_mode,
    output wire drive_enable,
    output wire [2:0] drive_mode,
    output reg settled,
    output wire feedback_lost
);
    reg [7:0] matching_cycles;
    wire feedback_matches;
    wire last_matching_cycle;

    assign feedback_matches = feedback_valid && (feedback_mode == requested_mode);
    assign feedback_lost = schedule_drive && settled && !feedback_matches;
    assign drive_enable = reset_n && schedule_drive && guard_closed &&
                          !abort_request && !feedback_lost;
    assign drive_mode = drive_enable ? requested_mode : 3'd0;
    assign last_matching_cycle = (matching_cycles == settle_cycles - 8'd1);

    // One continuous stretch of matching feedback is required after every
    // positioning command. Dropping feedback afterwards signals loss immediately.
    always @(posedge clk) begin
        if (!reset_n || clear || !schedule_drive) begin
            matching_cycles <= 8'd0;
            settled <= 1'b0;
        end else if (!settled) begin
            if (!feedback_matches || !drive_enable) begin
                matching_cycles <= 8'd0;
            end else if (last_matching_cycle) begin
                settled <= 1'b1;
            end else begin
                matching_cycles <= matching_cycles + 8'd1;
            end
        end
    end
endmodule
