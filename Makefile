IVERILOG ?= iverilog
VVP ?= vvp
YOSYS ?= yosys

RTL := $(sort $(wildcard rtl/*.v rtl/*/*.v))
FIELDS := rtl/fixture_fields.vh
BUILD := build
BENCHES := $(BUILD)/tb_fixture $(BUILD)/tb_measurement $(BUILD)/tb_queue

.PHONY: all test synth acceptance clean
all: test synth

$(BUILD):
	mkdir -p $@

$(BUILD)/tb_%: tests/tb_%.v $(RTL) $(FIELDS) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -Wno-timescale -Irtl -s tb_$* -o $@ $(RTL) $<

test: $(BENCHES)
	$(VVP) $(BUILD)/tb_fixture
	$(VVP) $(BUILD)/tb_measurement
	$(VVP) $(BUILD)/tb_queue

synth: | $(BUILD)
	$(YOSYS) -Q -T -l $(BUILD)/synth.log -q -p 'read_verilog -Irtl $(RTL); hierarchy -check -top fixture_qualifier; proc; select -assert-none t:$$dlatch t:$$adlatch t:$$dlatchsr; check -assert; synth -flatten -top fixture_qualifier; check -assert; select -assert-none t:*LATCH*; tee -o $(BUILD)/resources.json stat -json; write_json $(BUILD)/netlist.json'
	awk -f tests/check_resources.awk $(BUILD)/resources.json

acceptance: $(BUILD)/tb_fixture
	$(VVP) $(BUILD)/tb_fixture +trace
	awk -f tests/check_waveform.awk $(BUILD)/fixture.vcd

clean:
	rm -rf $(BUILD)
