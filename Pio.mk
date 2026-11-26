# PIO flow: assemble .pio programs (shared by Pico and FPGA) and build/flash
# the Pico firmware.
#
# Each name in pioNames is assembled from $(pioDir)/<Name>.pio into
#   Build/<Name>.hex   instruction words
#   Build/<Name>.v     Verilog module <Name>Rom (instruction ROM + wrap/side-set)
#
#   make pioHex     /  make picoBuild  /  make picoFlash

buildDir ?= Build
picoDir  ?= Pico
pioDir   ?= Pico/src/PioPrograms
pioNames ?= UartTx UartRx
# Test programs for the Verilog engine (simulation only, not run on the Pico).
simPioDir   ?= Fpga/Sim/Programs
simPioNames ?= TestIsaA TestIsaB TestAuto SpiCpha0 SpiCpha1
simRoms     := $(foreach n,$(simPioNames),$(buildDir)/$(n).v)
pioTool  := Tools/PioToHex/target/release/PioToHex
pioRoms  := $(foreach n,$(pioNames),$(buildDir)/$(n).v)
pioHexes := $(foreach n,$(pioNames),$(buildDir)/$(n).hex)

.PHONY: pioHex picoBuild picoFlash

pioHex: $(pioHexes) $(pioRoms)

$(pioTool): $(wildcard Tools/PioToHex/src/*.rs) Tools/PioToHex/Cargo.toml
	cargo build --release --manifest-path Tools/PioToHex/Cargo.toml

# One assembler run writes both files of a program.
$(buildDir)/%.hex $(buildDir)/%.v &: $(pioDir)/%.pio $(pioTool) | $(buildDir)
	$(pioTool) $< $(buildDir)/$*
	@touch $(buildDir)/$*.hex $(buildDir)/$*.v

$(buildDir)/%.hex $(buildDir)/%.v &: $(simPioDir)/%.pio $(pioTool) | $(buildDir)
	$(pioTool) $< $(buildDir)/$*
	@touch $(buildDir)/$*.hex $(buildDir)/$*.v

picoBuild:
	$(MAKE) -C $(picoDir) build

picoFlash:
	$(MAKE) -C $(picoDir) flash
