
`timescale 1ns/1ps
`include "fixture_fields.vh"

module tb_measurement;
    reg clk = 0;
    always #5 clk = !clk;
    reg reset_n = 0;
    reg locked = 0;
    reg cmd_valid = 0;
    reg [1:0] cmd_op = 0;
    reg [15:0] cmd_revision = 0;
    reg [`CAL_BITS-1:0] cmd_coefficients = 0;
    wire reply_valid;
    wire [2:0] reply_code;
    wire live_valid;
    wire [15:0] live_revision;
    wire override_coefficients = 0;
    wire [`CAL_BITS-1:0] override_data = 0;
    reg clear = 0;
    reg pair_valid = 0;
    wire pair_ready;
    reg [15:0] pair_sequence = 0;
    reg [11:0] pair_raw_a = 0;
    reg [11:0] pair_raw_b = 0;
    reg [1:0] pair_health_fault = 0;
    wire scaled_valid;
    reg scaled_ready = 0;
    wire [15:0] scaled_sequence;
    wire [15:0] scaled_a;
    wire [15:0] scaled_b;
    wire [1:0] scaled_fault;
    wire [`CAL_BITS-1:0] live_coefficients_out;

    integer stimulus;
    integer hold_cycles;
    integer raw_a;
    integer raw_b;
    reg [1:0] health;
    reg [16:0] answer_a;
    reg [16:0] answer_b;
    reg [15:0] retired;

    probe_calibration dut (.*);

    task tick;
        begin
            @(posedge clk);
            #1;
        end
    endtask

    function [16:0] expected;
        input integer raw;
        input integer zero;
        input integer gain;
        integer product;
        integer nearest;
        begin
            product = (raw - zero) * gain;
            nearest = (product + 128) / 256;
            if (product < 0)
                expected = {1'b1, 16'd0};
            else if (nearest > 65535)
                expected = {1'b1, 16'hffff};
            else
                expected = {1'b0, nearest[15:0]};
        end
    endfunction

    task apply;
        input [1:0] op;
        input [2:0] expected_code;
        begin
            cmd_op = op;
            cmd_valid = 1;
            tick;
            if (!reply_valid || reply_code !== expected_code)
                $fatal(1, "coefficient command %d expected %d got %d", op, expected_code, reply_code);
            cmd_valid = 0;
        end
    endtask

    task check_sample;
        input [15:0] tag;
        begin
            if (!scaled_valid || scaled_sequence !== tag ||
                scaled_a !== answer_a[15:0] || scaled_b !== answer_b[15:0] ||
                scaled_fault !== ({answer_b[16], answer_a[16]} | health))
                $fatal(1, "scaled sample mismatch at tag %d for raw readings %d/%d", tag, raw_a, raw_b);
        end
    endtask

    initial begin
        tick;
        reset_n = 1;
        apply(`CONFIG_WRITE, `CFG_OPERATION);
        apply(`CONFIG_APPLY, `CFG_MISSING);
        cmd_revision = 7;
        cmd_coefficients = {12'd4095, 13'h1000, 12'd384, 13'd100};
        apply(`CONFIG_DRAFT, `CFG_OK);
        locked = 1;
        apply(`CONFIG_APPLY, `CFG_LOCKED);
        locked = 0;
        apply(`CONFIG_APPLY, `CFG_OK);
        if (!live_valid || live_revision !== 7)
            $fatal(1, "active calibration revision mismatch");

        for (stimulus = 0; stimulus < 96; stimulus = stimulus + 1) begin
            case (stimulus)
                0: begin raw_a = 99; raw_b = 0; end
                1: begin raw_a = 101; raw_b = 4095; end
                2: begin raw_a = 100; raw_b = 1; end
                default: begin
                    raw_a = (stimulus * 149 + 263) % 4096;
                    raw_b = (stimulus * 191 + 876) % 4096;
                end
            endcase
            health = stimulus % 9 == 0 ? 2'b01 : 2'b00;
            answer_a = expected(raw_a, 100, 384);
            answer_b = expected(raw_b, -4096, 4095);
            pair_sequence = stimulus;
            pair_raw_a = raw_a;
            pair_raw_b = raw_b;
            pair_health_fault = health;
            pair_valid = 1;
            #1;
            if (!pair_ready)
                $fatal(1, "empty scaler refused a pair");
            tick;
            check_sample(stimulus);
            pair_valid = 0;
            pair_raw_a = 0;
            pair_raw_b = 0;
            pair_health_fault = 0;
            for (hold_cycles = 0; hold_cycles < (stimulus % 3); hold_cycles = hold_cycles + 1) begin
                tick;
                if (pair_ready)
                    $fatal(1, "full scaler failed to apply backpressure");
                check_sample(stimulus);
            end
            scaled_ready = 1;
            tick;
            if (scaled_valid)
                $fatal(1, "drained scaler failed to clear valid");
            scaled_ready = 0;
        end

        pair_sequence = 97;
        pair_valid = 1;
        tick;
        retired = scaled_sequence;
        if (!scaled_valid || retired != 97)
            $fatal(1, "replacement test did not start with a pending sample");
        pair_sequence = 98;
        scaled_ready = 1;
        tick;
        if (!scaled_valid || scaled_sequence != 98)
            $fatal(1, "drain and replacement on the same edge lost a sample");
        scaled_ready = 0;
        clear = 1;
        tick;
        if (scaled_valid || pair_ready)
            $fatal(1, "stage close did not discard held calibrated sample");
        $display("calibration arithmetic and elastic transfer passed");
        $finish;
    end

    initial begin
        #20000;
        $fatal(1, "measurement test watchdog expired");
    end
endmodule
