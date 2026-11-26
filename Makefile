# FPGA build for the Tang Primer 20K Dock, plus the Pico side.
#
#   make                  synth + place&route + bitstream  -> Build/FpgaTop.fs
#   make prog             load to SRAM        make flash   write to flash
#   make pioHex           assemble the .pio program only (Build/Program.{hex,vh})
#   make picoBuild        build the Pico firmware   (make picoFlash to flash)
#   make clean
#
# Rules live in Fpga.mk (FPGA flow) and Pio.mk (PIO assembler + Pico).
# Tuning (command line or edit below), e.g.:
#   make pioProgram=Pico/src/PioPrograms/Other.pio pioName=otherProgram
#   make FREQ_MHZ=27 top=FpgaTop
#   make src="Fpga/FpgaTop.v Fpga/PioProgramRom.v src/project.v src/MyEngine.v"

buildDir     ?= Build
top          ?= FpgaTop
src          ?= Fpga/FpgaTop.v Fpga/PioProgramRom.v src/project.v
cst          ?= Fpga/$(top).cst
verilogFlags := -I$(buildDir)

pioProgram   ?= Pico/src/PioPrograms/UartTx.pio
pioName      ?= uartTx

.DEFAULT_GOAL := all
include Pio.mk
include Fpga.mk

# Synthesis needs the generated ROM contents.
$(synthOut): $(pioPrefix).hex $(pioPrefix).vh
