# Generic FPGA flow (yosys -> nextpnr-himbaechel -> gowin_pack -> openFPGALoader).
# Set top (and optionally src, cst, verilogFlags, board vars) before including.
# If OSS_CAD_SUITE points at an oss-cad-suite install, every tool command first
# sources its environment (bash, since the script uses BASH_SOURCE); otherwise
# the tools are taken from PATH.
# Falls back to ~/oss-cad-suite when the variable is not exported.
OSS_CAD_SUITE ?= $(wildcard $(HOME)/oss-cad-suite)
SHELL    := /bin/bash
fpgaEnv  := $(if $(OSS_CAD_SUITE),. $(OSS_CAD_SUITE)/environment &&,)

buildDir ?= Build
DEVICE   ?= GW2A-LV18PG256C8/I7
FAMILY   ?= GW2A-18
PACK_DEV ?= GW2A-18
BOARD    ?= tangprimer20k
FREQ_MHZ ?= 27

# src may list several files; verilogFlags passes extra yosys read flags (-I, -D). SystemVerilog sources (any .sv in
# src) are read by the yosys-slang plugin (read_slang, elaborated from $(top)), plain Verilog by read_verilog.
src      ?= $(top).v
verilogFlags ?=
cst      ?= $(top).cst
# optional SDC clock constraints, for clocks --freq does not cover (PLL outputs); used when the file exists
sdc      ?= $(wildcard $(basename $(cst)).sdc)
synthOut = $(buildDir)/$(top).json
pnrOut   = $(buildDir)/$(top)Pnr.json
bitstream = $(buildDir)/$(top).fs

.PHONY: all synth pnr pack prog flash clean

all: pack

# Step 1: synthesis (Yosys): SystemVerilog or Verilog -> netlist JSON
synth: $(synthOut)
$(synthOut): $(src) | $(buildDir)
	$(fpgaEnv) yosys -q $(if $(filter %.sv,$(src)),-m slang -p "read_slang $(verilogFlags) --top $(top) $(src)",-p "read_verilog $(verilogFlags) $(src)") \
	    -p "synth_gowin -top $(top) -json $@"

# Step 2: place and route (nextpnr-himbaechel): netlist -> routed JSON
pnr: $(pnrOut)
$(pnrOut): $(synthOut) $(cst) $(sdc)
	$(fpgaEnv) nextpnr-himbaechel --json $< --write $@ \
		--device $(DEVICE) \
		--vopt family=$(FAMILY) --vopt cst=$(cst) $(if $(sdc),--sdc $(sdc)) \
		--freq $(FREQ_MHZ)

# Step 3: bitstream (gowin_pack): routed JSON -> .fs
pack: $(bitstream)
$(bitstream): $(pnrOut)
	$(fpgaEnv) gowin_pack -d $(PACK_DEV) -o $@ $<

# Step 4a: load into SRAM (lost at power-off)
prog: $(bitstream)
	$(fpgaEnv) openFPGALoader -b $(BOARD) $<

# Step 4b: write to flash (persists across power cycles)
flash: $(bitstream)
	$(fpgaEnv) openFPGALoader -b $(BOARD) -f $<

$(buildDir):
	mkdir -p $@

clean:
	rm -rf $(buildDir)
