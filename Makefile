# FPGA build for the Tang Primer 20K Dock, plus the Pico side.
#
#   make                  synth + place&route + bitstream  -> Build/FpgaTop.fs
#   make prog             load to SRAM        make flash   write to flash
#   make pioHex           assemble the .pio programs only (Build/<Name>.{hex,v})
#   make sv2v             convert every Fpga/**/*.sv to Verilog under Build/Sv/
#   make sim              run every simulation: tool tests, UART loader, PIO engine (iverilog)
#   make loaderSim        UART link testbenches: receiver, transmitter, parser, data path, responder, end to end
#   make lint             Verilator lint of the synthesisable SystemVerilog (Fpga/**/*.sv except Sim)
#   make toolsTest        Python unit tests of the frame builder and the serial link
#   make picoBuild        build the Pico firmware   (make picoFlash to flash)
#   make loadTop          build Build/PioLoadTop.fs (PIO engine programmed over UART)  loadTopProg / loadTopFlash to load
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

# All hand-written hardware is SystemVerilog (Fpga/**/*.sv; the interfaces are in
# Fpga/Interfaces together with the HostProtocolPkg package). sv2v converts each
# file to plain Verilog-2005 under Build/Sv/ (same sub-path, .v extension); only
# that generated Verilog is simulated (iverilog) and synthesised (yosys), never
# edit it. svOut maps source paths to their generated files.
svOut        = $(patsubst Fpga/%.sv,$(buildDir)/Sv/%.v,$(1))
svIfaces     := $(wildcard Fpga/Interfaces/*.sv)
svSrc        := $(filter-out Fpga/Interfaces/%,$(wildcard Fpga/*.sv Fpga/*/*.sv))
# Modules with an interface port (`FooIf.modport name`): sv2v cannot convert them on
# their own, it inlines each into the module that instantiates it. Every conversion
# therefore gets the interfaces and these modules as extra inputs (they produce no
# output of their own, so their .v files are empty).
svIfaceMods  := $(shell grep -lE 'If\.[a-z][A-Za-z]* +[a-z]' $(svSrc))
svHeaders    := $(wildcard Fpga/Sim/*.svh)

pioEngineSrc := $(call svOut,$(wildcard Fpga/Pio/*.sv))
pioTestSrc   := $(call svOut,Fpga/Sim/PioEngineTb.sv $(wildcard Fpga/Sim/Pio*Test.sv) $(wildcard Fpga/Sim/*Model.sv))
uartSrc      := $(call svOut,Fpga/UartEcho.sv Fpga/FpgaTop.sv)
src          ?= $(uartSrc) $(pioEngineSrc) $(pioRoms)
include Fpga.mk

# Files every conversion needs besides its own: interfaces, the package, and the modules with interface ports.
svSupport    := $(svIfaces) $(svIfaceMods)

$(buildDir)/Sv/%.v: Fpga/%.sv $(svHeaders) $(svSupport)
	@mkdir -p $(dir $@)
	@echo "sv2v $<"
	@$(fpgaEnv) sv2v -I Fpga/Sim $(sort $(svSupport) $<) -w $@ 2> $@.log || { cat $@.log >&2; rm -f $@ $@.log; exit 1; }
	@grep -v 'output is empty' $@.log >&2 || true; rm -f $@.log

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
sim: toolsTest loaderSim $(simTimescale) $(simRoms) $(pioRoms) $(pioTestSrc) $(uartSrc) $(pioEngineSrc) $(call svOut,Fpga/Sim/FpgaTopTb.sv)
	$(fpgaEnv) iverilog -g2005 -Wall -Wno-timescale -o $(buildDir)/FpgaTopTb.vvp \
		$(simTimescale) $(call svOut,Fpga/Sim/FpgaTopTb.sv) $(uartSrc) $(pioEngineSrc) $(pioRoms)
	$(fpgaEnv) vvp -n $(buildDir)/FpgaTopTb.vvp
	$(fpgaEnv) iverilog -g2005 -Wall -Wno-timescale -o $(buildDir)/PioEngineTb.vvp \
		$(simTimescale) $(pioTestSrc) $(pioEngineSrc) $(simRoms) $(pioRoms)
	$(fpgaEnv) vvp -n $(buildDir)/PioEngineTb.vvp

# ---- Program loading over UART: tests ----
# The end-to-end test uses frames made by the same tools that talk to the board.
frameDir     := $(buildDir)/Frames
spiLoadArgs  := --clkDiv 4 --inBase 2 --outBase 0 --outCount 1 --sideBase 1 \
                --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3
loaderTools  := Tools/PioLoad.py Tools/PioFrame.py Tools/PioSpi.py Tools/PioLink.py

# Keep generated files that make would otherwise delete as intermediates.
.SECONDARY:

$(frameDir)/SpiSlow.hex: $(buildDir)/SpiCpha0.hex $(buildDir)/SpiCpha0.json $(loaderTools)
	@mkdir -p $(frameDir)
	python3 Tools/PioLoad.py $(buildDir)/SpiCpha0 --dry-run $@ $(subst --clkDiv 4,--clkDiv 3000,$(spiLoadArgs))

$(frameDir)/Spi%.hex: $(buildDir)/Spi%.hex $(buildDir)/Spi%.json $(loaderTools)
	@mkdir -p $(frameDir)
	python3 Tools/PioLoad.py $(buildDir)/Spi$* --dry-run $@ $(spiLoadArgs)

# the frame that loads a program: <Name>.hex/.json from the assembler, settings as PioLoad.py arguments
define loadFrame
$(frameDir)/$(1)Load.hex: $(buildDir)/$(1).hex $(buildDir)/$(1).json $(loaderTools)
	@mkdir -p $(frameDir)
	python3 Tools/PioLoad.py $(buildDir)/$(1) --dry-run $$@ $(2)
endef

# data frames: SPI bytes sent as left-justified words
define dataFrame
$(frameDir)/$(1).hex: $(loaderTools)
	@mkdir -p $(frameDir)
	python3 Tools/PioSpi.py xfer $(2) --dry-run $$@
endef
$(eval $(call dataFrame,DataA,A53CFF00))
$(eval $(call dataFrame,DataB,12345678))
$(eval $(call dataFrame,DataC,DEADBEEF))
$(eval $(call dataFrame,DataEight,0102030405060708))
$(eval $(call dataFrame,DataFour,11223344))

# I2C: the load frame and the data frames of the transactions the testbench runs
# (PioI2c.py --dry-run writes <prefix>0.hex, <prefix>1.hex, ...)
i2cLoadArgs  := --clkDiv 2 --inBase 0 --outBase 0 --outCount 1 --setBase 0 --setCount 1 --sideBase 1 \
                --inShift left --outShift left --autoPush 8 --autoPull 16 --pinsDirInit 0x3 --oeInvert 0x3
$(eval $(call loadFrame,I2c,$(i2cLoadArgs)))
# one command per transaction writes all its chunks (grouped targets)
define i2cFrames
$(foreach c,$(3),$(frameDir)/I2c$(1)_$(c).hex) &: $(loaderTools) Tools/PioI2c.py Tools/I2cTransaction.py
	@mkdir -p $(frameDir)
	python3 Tools/PioI2c.py $(2) --dry-run $(frameDir)/I2c$(1)_
endef
$(eval $(call i2cFrames,W50,write 50 10ABCD,0 1))
$(eval $(call i2cFrames,R50,writeread 50 10 3,0 1 2))
$(eval $(call i2cFrames,P52,probe 52,0 1))
$(eval $(call i2cFrames,W51,write 51 2077,0 1))
$(eval $(call i2cFrames,R51,writeread 51 20 2,0 1 2))
i2cFrameFiles := I2cLoad.hex I2cW50_0.hex I2cW50_1.hex I2cR50_0.hex I2cR50_1.hex I2cR50_2.hex I2cP52_0.hex I2cP52_1.hex \
                 I2cW51_0.hex I2cW51_1.hex I2cR51_0.hex I2cR51_1.hex I2cR51_2.hex
# PS/2: the load frame (settings in Tools/PioPs2.py) and the bytes the testbench sends
ps2LoadArgs := --clkDiv 27 --inBase 1 --outBase 1 --outCount 1 --setBase 0 --setCount 2 --jmpPin 0 \
               --inShift right --outShift right --pinsDirInit 0x3 --oeInvert 3
$(eval $(call loadFrame,Ps2,$(ps2LoadArgs)))
$(frameDir)/Ps2Tx_%.hex: $(loaderTools) Tools/PioPs2.py
	@mkdir -p $(frameDir)
	python3 Tools/PioPs2.py send $* --dry-run $@
$(frameDir)/Ps2Tx_55Bad.hex: $(loaderTools) Tools/PioPs2.py
	@mkdir -p $(frameDir)
	python3 Tools/PioPs2.py send 55 --bad-parity --dry-run $@
ps2FrameFiles := Ps2Load.hex Ps2Tx_FF.hex Ps2Tx_ED.hex Ps2Tx_02.hex Ps2Tx_EE.hex Ps2Tx_F2.hex Ps2Tx_F4.hex Ps2Tx_55Bad.hex
# SWD: the load frame (settings in Tools/PioSwd.py) and the script the testbench replays (Swd_<n>.hex, Swd_rx.txt)
swdLoadArgs := --clkDiv 2 --inBase 1 --outBase 1 --outCount 1 --setBase 1 --setCount 1 --sideBase 0 \
               --inShift right --outShift right --pinsOutInit 0x1 --pinsDirInit 0x1
$(eval $(call loadFrame,Swd,$(swdLoadArgs)))
$(foreach i,0 1 2 3 4 5 6 7 8 9 10 11 12,$(frameDir)/Swd_$(i).hex) $(frameDir)/Swd_rx.txt &: $(loaderTools) Tools/PioSwd.py
	@mkdir -p $(frameDir)
	python3 Tools/PioSwd.py script --dry-run $(frameDir)/Swd_
swdFrameFiles := SwdLoad.hex Swd_rx.txt $(foreach i,0 1 2 3 4 5 6 7 8 9 10 11 12,Swd_$(i).hex)
loaderFrames := $(addprefix $(frameDir)/,SpiCpha0.hex SpiCpha1.hex SpiSlow.hex DataA.hex DataB.hex DataC.hex DataEight.hex DataFour.hex $(i2cFrameFiles) $(ps2FrameFiles) $(swdFrameFiles))

# Lint: Verilator on the hand-written synthesisable sources (not the testbenches). The Gowin
# primitives come from yosys's cell models and the PIO ROM modules from the assembler output;
# both are given with -v (library files), so only our own files are reported.
.PHONY: lint
lintSrc      := $(svIfaces) $(filter-out Fpga/Sim/%,$(svSrc))
gowinCells   := $(if $(OSS_CAD_SUITE),$(OSS_CAD_SUITE),$(dir $(shell command -v yosys)).. )/share/yosys/gowin/cells_sim.v
lint: $(pioRoms)
	verilator --lint-only -Wall -fno-gate -Wno-MULTITOP -Wno-DECLFILENAME Fpga/Lint/Lint.vlt $(lintSrc) $(foreach f,$(pioRoms) $(gowinCells) Fpga/Lint/GowinStubs.v,-v $(f))

.PHONY: toolsTest loaderSim
toolsTest:
	python3 Tools/PioFrameTest.py
	python3 Tools/PioLinkTest.py
	python3 Tools/PioI2cTest.py
	python3 Tools/PioPs2Test.py
	python3 Tools/Ps2PicoCheckTest.py
	python3 Tools/PioSwdTest.py
	python3 Tools/SwdCaptureTest.py
	python3 Tools/SwdPicoCheckTest.py
	python3 Tools/SpiPicoCheckTest.py

# one entry per testbench: <top> = its sources; each is compiled and run in turn
tbName       := HostUartRxTb HostUartTxTb ProgramLoaderTb DataPushTb HostResponderTb PioLoadTb PioI2cTb PioPs2Tb PioSwdTb PioLoadTopTb
src_HostUartRxTb     := $(call svOut,Fpga/Sim/HostUartRxTb.sv Fpga/Pio/HostUartRx.sv)
src_HostUartTxTb     := $(call svOut,Fpga/Sim/HostUartTxTb.sv Fpga/Pio/HostUartTx.sv Fpga/Pio/HostUartRx.sv)
src_ProgramLoaderTb  := $(call svOut,Fpga/Sim/ProgramLoaderTb.sv Fpga/Pio/FrameParser.sv Fpga/Pio/ProgramLoader.sv Fpga/Pio/PioConfigRegs.sv Fpga/Pio/PioProgramRam.sv)
src_DataPushTb       := $(call svOut,Fpga/Sim/DataPushTb.sv Fpga/Pio/FrameParser.sv Fpga/Pio/ProgramLoader.sv Fpga/Pio/DataPush.sv)
src_HostResponderTb  := $(call svOut,Fpga/Sim/HostResponderTb.sv Fpga/Pio/HostResponder.sv)
src_PioLoadTb        := $(call svOut,Fpga/Sim/PioLoadTb.sv Fpga/Sim/SpiSlaveModel.sv) $(pioEngineSrc)
src_PioI2cTb         := $(call svOut,Fpga/Sim/PioI2cTb.sv Fpga/Sim/I2cSlaveModel.sv) $(pioEngineSrc)
src_PioPs2Tb         := $(call svOut,Fpga/Sim/PioPs2Tb.sv Fpga/Sim/Ps2DeviceModel.sv) $(pioEngineSrc)
src_PioSwdTb         := $(call svOut,Fpga/Sim/PioSwdTb.sv Fpga/Sim/SwdTargetModel.sv) $(pioEngineSrc)
src_PioLoadTopTb     := $(call svOut,Fpga/Sim/PioLoadTopTb.sv Fpga/PioLoadTop.sv) $(pioEngineSrc)
loaderSimSrc := $(sort $(foreach t,$(tbName),$(src_$(t))))

# compile and run one testbench: $(1) = top name, $(2) = its generated sources
define runTb
	$(fpgaEnv) iverilog -g2005 -Wall -Wno-timescale -o $(buildDir)/$(1).vvp $(simTimescale) $(2)
	$(fpgaEnv) vvp -n $(buildDir)/$(1).vvp

endef

loaderSim: $(simTimescale) $(loaderSimSrc) $(loaderFrames)
	$(foreach t,$(tbName),$(call runTb,$(t),$(src_$(t))))
	python3 Tools/SwdCapture.py --file $(buildDir)/SwdCapture.txt | grep -q "the target answered: 4 OK acknowledge(s), 1 WAIT, 0 FAULT" && echo "PASS: SwdCapture decodes the testbench's SWD waveform"

# ---- PIO engine programmed over the USB-serial port (the board top level for the loader) ----
loadTopSrc  := $(call svOut,Fpga/PioLoadTop.sv) $(pioEngineSrc)
loadTopVars := top=PioLoadTop src="$(loadTopSrc)" cst=Fpga/PioLoadTop.cst FREQ_MHZ=27

.PHONY: loadTop loadTopProg loadTopFlash
loadTop:
	$(MAKE) $(loadTopVars) all
loadTopProg:
	$(MAKE) $(loadTopVars) prog
loadTopFlash:
	$(MAKE) $(loadTopVars) flash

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

# Documentation website: Site/Src/*.html (with code snippets taken from the sources) -> Site/*.html
.PHONY: docSite
docSite:
	python3 Tools/BuildSite.py

# The timing diagrams of the website are made from the simulation (they need the generated Verilog
# of `make sim`). The result, Site/Src/Figures/, is committed, so docSite does not need this.
.PHONY: timingFigures timingCheck
timingFigures: sim
	python3 Tools/PioTimingFigures.py

# Fails when the committed timing diagrams no longer match what the simulation gives
# (for example after a change to the RTL or to a program).
timingCheck: sim
	python3 Tools/PioTimingFigures.py --check
