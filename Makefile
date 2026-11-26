# FPGA build for the Tang Primer 20K Dock, plus the Pico side.
#
#   make                  synth + place&route + bitstream  -> Build/FpgaTop.fs
#   make prog             load to SRAM        make flash   write to flash
#   make pioHex           assemble the .pio programs only (Build/<Name>.{hex,v})
#   make sv2v             convert every Fpga/**/*.sv to Verilog under Build/Sv/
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
#   make src="$(call svOut,Fpga/FpgaTop.sv) $(pioEngineSrc) ..."

buildDir     ?= Build
top          ?= FpgaTop
pioNames     ?= UartTx UartRx
cst          ?= Fpga/$(top).cst

.DEFAULT_GOAL := all
include Pio.mk

# All hand-written hardware is SystemVerilog (Fpga/**/*.sv). sv2v converts each
# file to plain Verilog-2005 under Build/Sv/ (same sub-path, .v extension); only
# that generated Verilog is simulated (iverilog) and synthesised (yosys), never
# edit it. svOut maps source paths to their generated files.
svOut        = $(patsubst Fpga/%.sv,$(buildDir)/Sv/%.v,$(1))
svSrc        := $(wildcard Fpga/*.sv Fpga/*/*.sv)
svHeaders    := $(wildcard Fpga/Sim/*.svh)

pioEngineSrc := $(call svOut,$(wildcard Fpga/Pio/*.sv))
pioTestSrc   := $(call svOut,Fpga/Sim/PioEngineTb.sv $(wildcard Fpga/Sim/Pio*Test.sv) $(wildcard Fpga/Sim/*Model.sv))
uartSrc      := $(call svOut,Fpga/UartEcho.sv Fpga/FpgaTop.sv)
src          ?= $(uartSrc) $(pioEngineSrc) $(pioRoms)
include Fpga.mk

$(buildDir)/Sv/%.v: Fpga/%.sv $(svHeaders)
	@mkdir -p $(dir $@)
	$(fpgaEnv) sv2v -I Fpga/Sim $< -w $@

.PHONY: sv2v
sv2v: $(call svOut,$(svSrc))

# sv2v drops `timescale, so simulations compile this file first to set it for
# every generated testbench and design file (iverilog keeps it across files).
simTimescale := $(buildDir)/Sv/Timescale.v
$(simTimescale):
	@mkdir -p $(dir $@)
	printf '`timescale 1ns/1ps\n' > $@

# Synthesis needs the generated ROM contents.
$(synthOut): $(pioRoms)

# Simulation: engine testbench (ISA sweep, autopush/pull, UART loopback) and
# the FpgaTop echo at real 115200-baud timing.
.PHONY: sim
sim: $(simTimescale) $(simRoms) $(pioRoms) $(pioTestSrc) $(uartSrc) $(pioEngineSrc) $(call svOut,Fpga/Sim/FpgaTopTb.sv)
	$(fpgaEnv) iverilog -g2005 -Wall -Wno-timescale -o $(buildDir)/FpgaTopTb.vvp \
		$(simTimescale) $(call svOut,Fpga/Sim/FpgaTopTb.sv) $(uartSrc) $(pioEngineSrc) $(pioRoms)
	$(fpgaEnv) vvp -n $(buildDir)/FpgaTopTb.vvp
	$(fpgaEnv) iverilog -g2005 -Wall -Wno-timescale -o $(buildDir)/PioEngineTb.vvp \
		$(simTimescale) $(pioTestSrc) $(pioEngineSrc) $(simRoms) $(pioRoms)
	$(fpgaEnv) vvp -n $(buildDir)/PioEngineTb.vvp

# ---- HDMI colour bar demo (separate top level, own constraints) ----
hdmiTxSrc := $(call svOut,Fpga/Hdmi/HdmiClocks.sv Fpga/Hdmi/HdmiTmdsTx.sv Fpga/Hdmi/Tmds10.sv Fpga/Hdmi/TmdsEncoder.sv Fpga/Hdmi/VideoTiming.sv)
hdmiSrc := $(call svOut,Fpga/Hdmi/HdmiBarTop.sv) $(hdmiTxSrc)
hdmiVars := top=HdmiBarTop src="$(hdmiSrc)" cst=Fpga/Hdmi/HdmiBarTop.cst FREQ_MHZ=25

.PHONY: hdmiSim hdmiBar hdmiProg hdmiFlash
hdmiSimSrc := $(call svOut,Fpga/Sim/HdmiTb.sv Fpga/Hdmi/VideoTiming.sv Fpga/Hdmi/TmdsEncoder.sv)
hdmiSim: $(simTimescale) $(hdmiSimSrc) | $(buildDir)
	$(fpgaEnv) iverilog -g2005 -Wall -Wno-timescale -o $(buildDir)/HdmiTb.vvp $(simTimescale) $(hdmiSimSrc)
	$(fpgaEnv) vvp -n $(buildDir)/HdmiTb.vvp
hdmiBar:
	$(MAKE) $(hdmiVars) all
hdmiProg:
	$(MAKE) $(hdmiVars) prog
hdmiFlash:
	$(MAKE) $(hdmiVars) flash

# ---- HDMI text terminal: UART bytes shown on the HDMI screen ----
hdmiTextSrc  := $(call svOut,Fpga/Hdmi/HdmiTextTop.sv Fpga/Hdmi/TextDisplay.sv Fpga/UartEcho.sv) \
                $(hdmiTxSrc) $(pioEngineSrc) $(pioRoms)
hdmiTextVars := top=HdmiTextTop src="$(hdmiTextSrc)" cst=$(buildDir)/HdmiTextTop.cst FREQ_MHZ=25

$(buildDir)/HdmiTextTop.cst: Fpga/FpgaTop.cst Fpga/Hdmi/HdmiPins.cst | $(buildDir)
	cat $^ > $@

.PHONY: hdmiTextSim hdmiText hdmiTextProg hdmiTextFlash
textSimSrc   := $(call svOut,Fpga/Sim/TextDisplayTb.sv Fpga/Hdmi/TextDisplay.sv Fpga/Hdmi/VideoTiming.sv)
hdmiTextSim: $(simTimescale) $(pioRoms) $(textSimSrc) | $(buildDir)
	$(fpgaEnv) iverilog -g2005 -Wall -Wno-timescale -o $(buildDir)/TextDisplayTb.vvp $(simTimescale) $(textSimSrc)
	$(fpgaEnv) vvp -n $(buildDir)/TextDisplayTb.vvp
hdmiText: $(buildDir)/HdmiTextTop.cst $(pioRoms)
	$(MAKE) $(hdmiTextVars) all
hdmiTextProg: $(buildDir)/HdmiTextTop.cst $(pioRoms)
	$(MAKE) $(hdmiTextVars) prog
hdmiTextFlash: $(buildDir)/HdmiTextTop.cst $(pioRoms)
	$(MAKE) $(hdmiTextVars) flash
