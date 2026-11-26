# FPGA build for the Tang Primer 20K Dock, plus the Pico side.
#
#   make                  synth + place&route + bitstream  -> Build/FpgaTop.fs
#   make prog             load to SRAM        make flash   write to flash
#   make pioHex           assemble the .pio programs only (Build/<Name>.{hex,v})
#   make sim              run the Verilog PIO engine testbench (iverilog)
#   make picoBuild        build the Pico firmware   (make picoFlash to flash)
#   make clean
#
# Rules live in Fpga.mk (FPGA flow) and Pio.mk (PIO assembler + Pico).
# Tuning (command line or edit below), e.g.:
#   make pioNames="UartTx UartRx Other"   (each Pico/src/PioPrograms/<Name>.pio)
#   make FREQ_MHZ=27 top=FpgaTop
#   make src="Fpga/FpgaTop.v Fpga/PioEngine.v Fpga/PioFifo.v ..."

buildDir     ?= Build
top          ?= FpgaTop
pioNames     ?= UartTx UartRx
cst          ?= Fpga/$(top).cst

.DEFAULT_GOAL := all
include Pio.mk

# Verilog for the FPGA: engine + top + the generated ROMs of pioNames.
src          ?= Fpga/FpgaTop.v Fpga/PioEngine.v Fpga/PioFifo.v $(pioRoms)
include Fpga.mk

# Synthesis needs the generated ROM contents.
$(synthOut): $(pioRoms)

# Simulation: engine testbench (ISA sweep, autopush/pull, UART loopback) and
# the FpgaTop echo at real 115200-baud timing.
.PHONY: sim
sim: $(simRoms) $(pioRoms)
	$(fpgaEnv) iverilog -g2005 -Wall -Wno-timescale -o $(buildDir)/FpgaTopTb.vvp \
		Fpga/Sim/FpgaTopTb.v Fpga/FpgaTop.v Fpga/PioEngine.v Fpga/PioFifo.v $(pioRoms)
	$(fpgaEnv) vvp -n $(buildDir)/FpgaTopTb.vvp
	$(fpgaEnv) iverilog -g2005 -Wall -Wno-timescale -o $(buildDir)/PioEngineTb.vvp \
		Fpga/Sim/PioEngineTb.v Fpga/PioEngine.v Fpga/PioFifo.v $(simRoms) $(pioRoms)
	$(fpgaEnv) vvp -n $(buildDir)/PioEngineTb.vvp
