
`ifndef FIXTURE_FIELDS_VH
`define FIXTURE_FIELDS_VH

`define STEP_MODE       2:0
`define STEP_SETTLE    10:3
`define STEP_DEADLINE  26:11
`define STEP_STREAK    34:27
`define STEP_MIN_A     50:35
`define STEP_MAX_A     66:51
`define STEP_MIN_B     82:67
`define STEP_MAX_B     98:83
`define STEP_DELTA    114:99
`define STEP_SKEW    122:115
`define STEP_BITS 123

`define CAL_ZERO_A     12:0
`define CAL_GAIN_A    24:13
`define CAL_ZERO_B    37:25
`define CAL_GAIN_B    49:38
`define CAL_BITS 50

`define CONFIG_DRAFT 2'd0
`define CONFIG_WRITE 2'd1
`define CONFIG_APPLY 2'd2
`define CONFIG_CANCEL 2'd3

`define CFG_OK        3'd0
`define CFG_MISSING   3'd1
`define CFG_VERSION   3'd2
`define CFG_FIELD     3'd3
`define CFG_LOCKED    3'd4
`define CFG_OPERATION 3'd5

`define REJECT_OK          3'd0
`define REJECT_RECIPE      3'd1
`define REJECT_CALIBRATION 3'd2
`define REJECT_VERSION     3'd3
`define REJECT_JOB         3'd4
`define REJECT_GUARD       3'd5
`define REJECT_FIELD       3'd7

`define RESULT_PASS     4'd0
`define RESULT_DEADLINE 4'd1
`define RESULT_GUARD    4'd2
`define RESULT_FIXTURE  4'd3
`define RESULT_SEQ      4'd4
`define RESULT_SKEW     4'd5
`define RESULT_PROBE    4'd6
`define RESULT_ABORT    4'd7
`define RESULT_CANCEL   4'd8
`define RESULT_TIMEOUT  4'd9

`define STAGE_IDLE      3'd0
`define STAGE_QUEUED    3'd1
`define STAGE_COMMITTED 3'd2
`define STAGE_HANDOVER  3'd3
`define STAGE_TAKEN     3'd4
`define STAGE_TERMINAL  3'd5

`define REPORT_JOB           31:0
`define REPORT_RECIPE       47:32
`define REPORT_CAL         63:48
`define REPORT_STEP        65:64
`define REPORT_FINAL       66
`define REPORT_STATUS      70:67
`define REPORT_ELAPSED     86:71
`define REPORT_PAIRS      102:87
`define REPORT_BAD        118:103
`define REPORT_MIN_A      134:119
`define REPORT_MAX_A      150:135
`define REPORT_MIN_B      166:151
`define REPORT_MAX_B      182:167
`define REPORT_BEST       190:183
`define REPORT_HAS_PAIR   191
`define REPORT_MASK       198:192
`define REPORT_FIRST_BAD  214:199
`define REPORT_HAS_BAD    215
`define REPORT_PASSED     218:216
`define REPORT_PEAK_DELTA 239:224
`define REPORT_PEAK_SEQ   255:240
`define REPORT_PEAK_STEP  257:256
`define REPORT_SUM_A      289:258
`define REPORT_SUM_B      321:290
`define REPORT_CLOCKS     339:322
`define REPORT_BITS 344
`endif
