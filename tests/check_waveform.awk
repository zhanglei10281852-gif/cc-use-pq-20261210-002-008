
function fail(message) {
    print "waveform check: " message " at t=" stamp > "/dev/stderr"
    failed = 1
    exit 1
}
function flush() {
    if (!have_stamp)
        return
    if (value["drive_enable"] == "1") {
        drive_observed++
        if (value["reset_n"] != "1" || value["guard_closed"] != "1" ||
            value["abort_request"] != "0")
            fail("drive enabled during external inhibit")
    }
    if (value["sample_gate"] == "1" && value["drive_enable"] != "1")
        fail("sampling armed without fixture drive")
    if (value["clk"] == "1" && prior_clock == "0") {
        rising++
        if (value["reset_n"] == "1" && before_reset == "1" &&
            before_valid == "1" && before_ready == "0") {
            if (value["report_valid"] != "1" || value["report_data"] != before_data)
                fail("report changed on a stalled rising edge")
            held++
        }
    }
    prior_clock = value["clk"]
}
$1 == "$var" {
    signal[$4] = $5
}
/^#/ {
    flush()
    stamp = substr($0, 2)
    have_stamp = 1
    before_reset = value["reset_n"]
    before_valid = value["report_valid"]
    before_ready = value["report_ready"]
    before_data = value["report_data"]
}
/^[01xz]/ {
    name = signal[substr($0, 2)]
    if (name != "")
        value[name] = substr($0, 1, 1)
}
/^b/ && NF == 2 {
    name = signal[$2]
    if (name != "")
        value[name] = substr($1, 2)
}
END {
    if (failed)
        exit 1
    flush()
    if (held < 10 || rising < 100 || drive_observed < 20)
        fail("trace does not cover report stalls and operating fixture")
    printf "waveform verified: %d rising edges, %d held report edges\n", rising, held
}
