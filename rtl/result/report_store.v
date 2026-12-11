
`include "fixture_fields.vh"

// Eight-entry report FIFO with two independent reservation holders plus a
// bypass writer. The measurement station owns reservation 0; the pre-clamp
// slot owns reservation 1. A slot's entire record budget is reserved before
// its commitment is answered, so used entries plus every live reservation
// always fit in eight slots and no committed record can find the store full.
// Reservation 1 is released in one shot when a waiting piece ends before
// takeover; that piece's single terminal record then enters through the
// bypass path and only occupies the one slot it actually needs.
module report_store (
    input wire clk,
    input wire reset_n,

    input wire [2:0] requested_0,
    output wire can_reserve_0,
    input wire reserve_0,
    input wire write_0_valid,
    output wire write_0_ready,
    input wire [`REPORT_BITS-1:0] write_0_data,
    input wire close_0,

    input wire [2:0] requested_1,
    output wire can_reserve_1,
    input wire reserve_1,
    input wire release_1,
    // Atomic handoff: the promoted piece's whole budget moves from holder 1
    // to holder 0 in one clock when the measurement station takes it over.
    input wire transfer_1_to_0,

    input wire write_bypass_valid,
    output wire write_bypass_ready,
    input wire [`REPORT_BITS-1:0] write_bypass_data,

    output wire read_valid,
    input wire read_ready,
    output wire [`REPORT_BITS-1:0] read_data,
    output wire [3:0] pending
);
    localparam [3:0] DEPTH = 4'd8;
    reg [`REPORT_BITS-1:0] storage [0:7];
    reg [2:0] write_at;
    reg [2:0] read_at;
    reg [3:0] used;
    reg [2:0] reserved_0;
    reg [2:0] reserved_1;
    wire [3:0] headroom_0;
    wire [3:0] headroom_1;
    wire push_0;
    wire push_bypass;
    wire push_any;
    wire pop;
    reg [`REPORT_BITS-1:0] push_data;

    assign read_valid = reset_n && used != 4'd0;
    assign read_data = read_valid ? storage[read_at] : {`REPORT_BITS{1'b0}};
    assign pending = used;

    assign headroom_0 = DEPTH - used - {1'b0, reserved_1};
    assign headroom_1 = DEPTH - used - {1'b0, reserved_0};
    assign can_reserve_0 = reset_n && reserved_0 == 3'd0 && requested_0 != 3'd0 &&
                           {1'b0, requested_0} <= headroom_0;
    assign can_reserve_1 = reset_n && reserved_1 == 3'd0 && requested_1 != 3'd0 &&
                           {1'b0, requested_1} <= headroom_1;

    // One write per clock; the measurement station wins arbitration and the
    // pre-clamp terminal writer holds its valid until the next free edge.
    assign write_0_ready = reset_n && reserved_0 != 3'd0 && used < DEPTH;
    assign push_0 = write_0_valid && write_0_ready;
    assign write_bypass_ready = reset_n && used < DEPTH && !push_0;
    assign push_bypass = write_bypass_valid && write_bypass_ready;
    assign push_any = push_0 || push_bypass;
    assign pop = read_valid && read_ready;

    always @* begin
        if (push_0)
            push_data = write_0_data;
        else
            push_data = write_bypass_data;
    end

    always @(posedge clk) begin
        if (!reset_n) begin
            write_at <= 3'd0;
            read_at <= 3'd0;
            used <= 4'd0;
            reserved_0 <= 3'd0;
            reserved_1 <= 3'd0;
        end else begin
            if (pop)
                read_at <= read_at + 3'd1;
            if (push_any) begin
                storage[write_at] <= push_data;
                write_at <= write_at + 3'd1;
            end
            case ({push_any, pop})
                2'b10: used <= used + 4'd1;
                2'b01: used <= used - 4'd1;
                default: begin end
            endcase

            if (reserve_0 && can_reserve_0)
                reserved_0 <= requested_0;
            else if (push_0) begin
                if (close_0)
                    reserved_0 <= 3'd0;
                else
                    reserved_0 <= reserved_0 - 3'd1;
            end

            if (reserve_1 && can_reserve_1)
                reserved_1 <= requested_1;
            else if (release_1)
                reserved_1 <= 3'd0;
            else if (transfer_1_to_0 && reserved_1 != 3'd0 && reserved_0 == 3'd0) begin
                // The station is idle at takeover, so holder 0 is always free;
                // the total committed count is unchanged by the move.
                reserved_0 <= reserved_1;
                reserved_1 <= 3'd0;
            end
        end
    end
endmodule
