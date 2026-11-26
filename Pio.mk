# PIO flow: assemble a .pio program (shared by Pico and FPGA) and build/flash
# the Pico firmware. Set pioProgram and pioName before including.
#
#   make pioHex     -> Build/Program.hex + Build/Program.vh
#   make picoBuild  /  make picoFlash

buildDir   ?= Build
picoDir    ?= Pico
pioProgram ?= Pico/src/PioPrograms/UartTx.pio
pioName    ?= uartTx
pioPrefix  := $(buildDir)/Program
pioTool    := Tools/PioToHex/target/release/PioToHex

.PHONY: pioHex picoBuild picoFlash

pioHex: $(pioPrefix).hex

$(pioTool): $(wildcard Tools/PioToHex/src/*.rs) Tools/PioToHex/Cargo.toml
	cargo build --release --manifest-path Tools/PioToHex/Cargo.toml

# One assembler run writes both files; .vh carries wrap points and the hex path.
$(pioPrefix).hex $(pioPrefix).vh &: $(pioProgram) $(pioTool) | $(buildDir)
	$(pioTool) $(pioProgram) $(pioName) $(pioPrefix)
	@touch $(pioPrefix).hex $(pioPrefix).vh

picoBuild:
	$(MAKE) -C $(picoDir) build

picoFlash:
	$(MAKE) -C $(picoDir) flash
