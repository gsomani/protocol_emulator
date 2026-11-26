# FPGA build for the Tang Primer 20K Dock, plus the Pico side.
#
#   make                  synth + place&route + bitstream  -> Build/FpgaTop.fs
#   make prog             load to SRAM        make flash   write to flash
#   make pioHex           assemble the .pio programs only (Build/<Name>.{hex,v})
#   make sim              run the Verilog PIO engine testbench (iverilog)
#   make picoBuild        build the Pico firmware   (make picoFlash to flash)
#   make hdmiSim          simulate the HDMI video timing and TMDS encoder
#   make hdmiBar          build Build/HdmiBarTop.fs (colour bars)  hdmiProg / hdmiFlash to load
#   make hdmiTextSim      render one text frame to Build/TextFrame.ppm
#   make hdmiText         build Build/HdmiTextTop.fs (UART text on HDMI)  hdmiTextProg / hdmiTextFlash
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

# ---- HDMI colour bar demo (separate top level, own constraints) ----
hdmiSrc := Fpga/Hdmi/HdmiBarTop.v Fpga/Hdmi/HdmiTx.v Fpga/Hdmi/VideoTiming.v Fpga/Hdmi/TmdsEncoder.v
hdmiVars := top=HdmiBarTop src="$(hdmiSrc)" cst=Fpga/Hdmi/HdmiBarTop.cst FREQ_MHZ=25

.PHONY: hdmiSim hdmiBar hdmiProg hdmiFlash
hdmiSim: | $(buildDir)
	$(fpgaEnv) iverilog -g2005 -Wall -Wno-timescale -o $(buildDir)/HdmiTb.vvp \
		Fpga/Sim/HdmiTb.v Fpga/Hdmi/VideoTiming.v Fpga/Hdmi/TmdsEncoder.v
	$(fpgaEnv) vvp -n $(buildDir)/HdmiTb.vvp
hdmiBar:
	$(MAKE) $(hdmiVars) all
hdmiProg:
	$(MAKE) $(hdmiVars) prog
hdmiFlash:
	$(MAKE) $(hdmiVars) flash

# ---- HDMI text terminal: UART bytes shown on the HDMI screen ----
hdmiTextSrc  := Fpga/Hdmi/HdmiTextTop.v Fpga/Hdmi/TextDisplay.v Fpga/Hdmi/HdmiTx.v Fpga/Hdmi/VideoTiming.v \
                Fpga/Hdmi/TmdsEncoder.v Fpga/FpgaTop.v Fpga/PioEngine.v Fpga/PioFifo.v $(pioRoms)
hdmiTextVars := top=HdmiTextTop src="$(hdmiTextSrc)" cst=$(buildDir)/HdmiTextTop.cst FREQ_MHZ=25

$(buildDir)/HdmiTextTop.cst: Fpga/FpgaTop.cst Fpga/Hdmi/HdmiPins.cst | $(buildDir)
	cat $^ > $@

.PHONY: hdmiTextSim hdmiText hdmiTextProg hdmiTextFlash
hdmiTextSim: $(pioRoms) | $(buildDir)
	$(fpgaEnv) iverilog -g2005 -Wall -Wno-timescale -o $(buildDir)/TextDisplayTb.vvp \
		Fpga/Sim/TextDisplayTb.v Fpga/Hdmi/TextDisplay.v Fpga/Hdmi/VideoTiming.v
	$(fpgaEnv) vvp -n $(buildDir)/TextDisplayTb.vvp
hdmiText: $(buildDir)/HdmiTextTop.cst $(pioRoms)
	$(MAKE) $(hdmiTextVars) all
hdmiTextProg: $(buildDir)/HdmiTextTop.cst $(pioRoms)
	$(MAKE) $(hdmiTextVars) prog
hdmiTextFlash: $(buildDir)/HdmiTextTop.cst $(pioRoms)
	$(MAKE) $(hdmiTextVars) flash
