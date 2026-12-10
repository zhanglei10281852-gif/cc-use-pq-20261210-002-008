
`include "fixture_fields.vh"

module evidence_queue (
    input wire clk,
    input wire reset_n,
    input wire [2:0] requested_entries,
    output wire can_reserve,
    input wire reserve,
    input wire write_valid,
    output wire write_ready,
    input wire [`REPORT_BITS-1:0] write_data,
    input wire close_reservation,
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
    reg [2:0] reserved;
    wire [4:0] with_reservation;
    wire push;
    wire pop;

    assign read_valid = reset_n && used != 4'd0;
    assign read_data = read_valid ? storage[read_at] : {`REPORT_BITS{1'b0}};
    assign pending = used;
    assign write_ready = reset_n && reserved != 3'd0 && used < DEPTH;
    assign push = write_valid && write_ready;
    assign pop = read_valid && read_ready;

    // Account for the terminal record at admission even when all earlier
    // records for a previous job are still waiting for the host.
    assign with_reservation = {1'b0, used} + {2'b0, requested_entries};
    assign can_reserve = reset_n && reserved == 3'd0 &&
                         requested_entries != 3'd0 && with_reservation <= {1'b0, DEPTH};

    always @(posedge clk) begin
        if (!reset_n) begin
            write_at <= 3'd0;
            read_at <= 3'd0;
            used <= 4'd0;
            reserved <= 3'd0;
        end else begin
            if (pop)
                read_at <= read_at + 3'd1;
            if (push) begin
                storage[write_at] <= write_data;
                write_at <= write_at + 3'd1;
            end
            case ({push, pop})
                2'b10: used <= used + 4'd1;
                2'b01: used <= used - 4'd1;
                default: begin end
            endcase

            if (reserve && can_reserve)
                reserved <= requested_entries;
            else if (push) begin
                if (close_reservation)
                    reserved <= 3'd0;
                else
                    reserved <= reserved - 3'd1;
            end
        end
    end
endmodule
