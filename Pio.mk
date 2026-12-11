# PIO flow: assemble .pio programs (shared by Pico and FPGA) and build/flash
# the Pico firmware.
#
# Each name in pioNames is assembled from $(pioDir)/<Name>.pio into
#   Build/<Name>.hex   instruction words
#   Build/<Name>.json  wrap/side-set/origin as data, for Tools/PioLoad.py
#
#   make pioHex     /  make picoBuild  /  make picoFlash

buildDir ?= Build
picoDir  ?= Pico
pioDir   ?= Pico/src/PioPrograms
pioNames ?= UartTx UartRx
# Test programs for the Verilog engine (simulation only, not run on the Pico): Fpga/Sim/Programs, and SpiCpha0/1 from $(pioDir).
simPioDir   ?= Fpga/Sim/Programs
simPioNames ?= TestIsaA TestIsaB TestAuto TestShareA TestShareB TestCrcA TestCrcB TestCrcC TestCrcD TestXor TestRel SpiCpha0 SpiCpha1
# The 10BASE-T MAC programs (FPGA only: they drive the PHY of Fpga/Ethernet)
ethPioDir   ?= Fpga/Ethernet
pioTool  := Tools/PioToHex/target/release/PioToHex
pioHexes := $(foreach n,$(pioNames),$(buildDir)/$(n).hex)
# what the engine testbench and the timing figures read: the words and the settings of every program
pioPrograms := $(foreach n,$(simPioNames) $(pioNames),$(buildDir)/$(n).hex $(buildDir)/$(n).json)

.PHONY: pioHex picoBuild picoFlash

pioHex: $(pioHexes)

$(pioTool): $(wildcard Tools/PioToHex/src/*.rs) Tools/PioToHex/Cargo.toml
	cargo build --release --manifest-path Tools/PioToHex/Cargo.toml

# One assembler run writes both files of a program, from $(pioDir), $(simPioDir) or $(ethPioDir).
vpath %.pio $(pioDir) $(simPioDir) $(ethPioDir)
$(buildDir)/%.hex $(buildDir)/%.json &: %.pio $(pioTool) | $(buildDir)
	$(pioTool) $< $(buildDir)/$*
	@touch $(buildDir)/$*.hex $(buildDir)/$*.json

picoBuild:
	$(MAKE) -C $(picoDir) build

picoFlash:
	$(MAKE) -C $(picoDir) flash
