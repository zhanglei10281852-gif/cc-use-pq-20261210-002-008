
module trace_journal (
    input wire clk,
    input wire reset_n,
    input wire new_run,
    input wire [31:0] job,
    input wire [1:0] step_index,
    input wire step_clear,
    input wire gate_open,
    input wire scaled_valid,
    input wire [15:0] scaled_sequence,
    input wire [15:0] scaled_a,
    input wire [15:0] scaled_b,
    input wire [1:0] scaled_fault,
    input wire observe_pair,
    input wire commit_step,
    input wire [15:0] discarded_a,
    input wire [15:0] discarded_b,
    input wire [7:0] peak_skew,
    input wire commit_summary,
    input wire [3:0] status,
    input wire [15:0] elapsed,
    output reg trace_available,
    output reg [31:0] trace_job,
    output reg [4:0] trace_count,
    output reg [15:0] trace_dropped,
    input wire read_valid,
    output wire read_ready,
    input wire [31:0] read_job,
    input wire [3:0] read_index,
    output reg reply_valid,
    input wire reply_ready,
    output reg [1:0] reply_status,
    output reg [79:0] reply_data
);
    localparam [2:0] STEP_START = 3'd0;
    localparam [2:0] GATE_OPEN = 3'd1;
    localparam [2:0] CANDIDATE = 3'd2;
    localparam [2:0] STEP_RESULT = 3'd3;
    localparam [2:0] FINAL_RESULT = 3'd4;

    localparam [1:0] TRACE_OK = 2'd0;
    localparam [1:0] TRACE_JOB = 2'd1;
    localparam [1:0] TRACE_INDEX = 2'd2;

    reg [79:0] entries [0:31];
    reg published_bank;
    reg [3:0] published_tail;
    reg [4:0] working_count;
    reg [3:0] working_tail;
    reg [15:0] working_dropped;
    reg previous_gate;

    reg note;
    reg [2:0] event_type;
    reg [3:0] event_status;
    reg [15:0] event_sequence;
    reg [15:0] event_a;
    reg [15:0] event_b;
    reg [15:0] event_elapsed;
    wire [3:0] write_slot;
    wire [3:0] next_tail;
    wire [4:0] next_count;
    wire [15:0] next_dropped;
    wire [4:0] logical_offset;
    wire [3:0] read_slot;

    assign write_slot = working_count == 5'd0 ? 4'd0 : working_tail;
    assign next_tail = write_slot == 4'd15 ? 4'd1 : write_slot + 4'd1;
    assign next_count = working_count == 5'd16 ? 5'd16 : working_count + 5'd1;
    assign next_dropped = (working_count == 5'd16 && working_dropped != 16'hffff) ?
                          working_dropped + 16'd1 : working_dropped;

    // Slot zero keeps the first phase start. The rest form the retained suffix.
    assign logical_offset = {1'b0, published_tail} + {1'b0, read_index} - 5'd1;
    assign read_slot = read_index == 4'd0 ? 4'd0 :
                       logical_offset > 5'd15 ? logical_offset[3:0] + 4'd1 :
                                               logical_offset[3:0];
    assign read_ready = reset_n && (!reply_valid || reply_ready);

    always @* begin
        note = 1'b1;
        event_type = STEP_START;
        event_status = 4'd0;
        event_sequence = 16'd0;
        event_a = 16'd0;
        event_b = 16'd0;
        event_elapsed = elapsed;
        if (commit_summary) begin
            event_type = FINAL_RESULT;
            event_status = status;
            event_elapsed = 16'd0;
        end else if (commit_step) begin
            event_type = STEP_RESULT;
            event_status = status;
            event_sequence = {8'd0, peak_skew};
            event_a = discarded_a;
            event_b = discarded_b;
        end else if (scaled_valid && gate_open) begin
            event_type = CANDIDATE;
            event_status = {1'b0, observe_pair, scaled_fault};
            event_sequence = scaled_sequence;
            event_a = scaled_a;
            event_b = scaled_b;
        end else if (gate_open && !previous_gate) begin
            event_type = GATE_OPEN;
        end else if (step_clear) begin
            event_elapsed = 16'd0;
        end else begin
            note = 1'b0;
        end
    end

    // Publish the finished bank in the same transaction as its final event.
    // Readers always see the previously finished run until that edge.
    always @(posedge clk) begin
        if (!reset_n) begin
            trace_available <= 1'b0;
            trace_job <= 32'd0;
            trace_count <= 5'd0;
            trace_dropped <= 16'd0;
            published_bank <= 1'b0;
            published_tail <= 4'd1;
            working_count <= 5'd0;
            working_tail <= 4'd1;
            working_dropped <= 16'd0;
            previous_gate <= 1'b0;
        end else begin
            previous_gate <= gate_open;
            if (new_run) begin
                working_count <= 5'd0;
                working_tail <= 4'd1;
                working_dropped <= 16'd0;
            end else if (note) begin
                entries[{!published_bank, write_slot}] <=
                    {7'd0, event_type, step_index, event_status, event_elapsed,
                     event_sequence, event_a, event_b};
                working_count <= next_count;
                working_tail <= next_tail;
                working_dropped <= next_dropped;
                if (commit_summary) begin
                    trace_available <= 1'b1;
                    trace_job <= job;
                    trace_count <= next_count;
                    trace_dropped <= next_dropped;
                    published_bank <= !published_bank;
                    published_tail <= next_dropped == 16'd0 ? 4'd1 : next_tail;
                end
            end
        end
    end

    always @(posedge clk) begin
        if (!reset_n) begin
            reply_valid <= 1'b0;
            reply_status <= TRACE_OK;
            reply_data <= 80'd0;
        end else if (read_ready) begin
            reply_valid <= read_valid;
            if (read_valid) begin
                reply_data <= 80'd0;
                if (!trace_available || read_job != trace_job)
                    reply_status <= TRACE_JOB;
                else if ({1'b0, read_index} >= trace_count)
                    reply_status <= TRACE_INDEX;
                else begin
                    reply_status <= TRACE_OK;
                    reply_data <= entries[{published_bank, read_slot}];
                end
            end
        end
    end
endmodule
