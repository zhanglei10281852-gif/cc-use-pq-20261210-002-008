
`timescale 1ns/1ps
`include "fixture_fields.vh"

module tb_queue;
    reg clk = 0;
    always #5 clk = !clk;
    reg reset_n = 0;
    reg [2:0] requested_entries = 0;
    wire can_reserve;
    reg reserve = 0;
    reg write_valid = 0;
    wire write_ready;
    reg [`REPORT_BITS-1:0] write_data = 0;
    reg close_reservation = 0;
    wire read_valid;
    reg read_ready = 0;
    wire [`REPORT_BITS-1:0] read_data;
    wire [3:0] pending;

    integer word;

    evidence_queue dut (.*);

    task tick;
        begin
            @(posedge clk);
            #1;
        end
    endtask

    task book;
        input [2:0] count;
        begin
            requested_entries = count;
            #1;
            if (!can_reserve)
                $fatal(1, "capacity should fit %d new records", count);
            reserve = 1;
            tick;
            reserve = 0;
            if (can_reserve || !write_ready)
                $fatal(1, "an open reservation has one writer and blocks another run");
        end
    endtask

    task append;
        input [15:0] value;
        input close_now;
        begin
            if (!write_ready)
                $fatal(1, "missing previously reserved slot");
            write_valid = 1;
            write_data = value;
            close_reservation = close_now;
            tick;
            write_valid = 0;
            close_reservation = 0;
        end
    endtask

    task expect_front;
        input [15:0] value;
        begin
            if (!read_valid || read_data !== {{(`REPORT_BITS-16){1'b0}}, value})
                $fatal(1, "expected FIFO head %0d, saw %0d", value, read_data[15:0]);
        end
    endtask

    initial begin
        tick;
        reset_n = 1;
        book(5);
        for (word = 10; word < 15; word = word + 1)
            append(word, word == 14);
        expect_front(10);
        if (pending != 5 || can_reserve)
            $fatal(1, "cannot reserve five records with five queued");

        book(3);
        append(15, 0);
        append(16, 0);
        append(17, 1);
        if (pending != 8 || write_ready)
            $fatal(1, "eight committed records fill the store");
        expect_front(10);
        read_ready = 1;
        for (word = 10; word < 13; word = word + 1) begin
            expect_front(word);
            tick;
        end
        read_ready = 0;

        book(3);
        expect_front(13);
        read_ready = 1;
        append(18, 0);
        expect_front(14);
        read_ready = 0;
        append(19, 1); // Early completion returns one unused credit.
        if (pending != 6 || write_ready)
            $fatal(1, "partial run released its remaining reservation");
        book(2);
        append(20, 0);
        append(21, 1);
        read_ready = 1;
        for (word = 14; word <= 21; word = word + 1) begin
            expect_front(word);
            tick;
        end
        if (read_valid || pending != 0)
            $fatal(1, "wrapping FIFO did not empty");
        $display("record reservation, early return and FIFO wrap passed");
        $finish;
    end

    initial begin
        #10000;
        $fatal(1, "queue test watchdog expired");
    end
endmodule
