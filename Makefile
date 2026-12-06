# FPGA build for the Tang Primer 20K Dock, plus the Pico side.
#
#   make                  synth + place&route + bitstream  -> Build/PioLoadTop.fs (PIO engines programmed over UART)
#   make prog             load to SRAM        make flash   write to flash
#   make pioHex           assemble the .pio programs only (Build/<Name>.{hex,v})
#   make sv2v             convert every Fpga/**/*.sv to Verilog under Build/Sv/
#   make sim              run every simulation: tool tests, UART loader, PIO engine (Verilator)
#   make loaderSim        UART link testbenches: receiver, transmitter, parser, data path, responder, end to end
#   make lint             Verilator lint of the synthesisable SystemVerilog (Fpga/**/*.sv except Sim)
#   make formal           SymbiYosys proofs in Formal/: FIFO, clock divider, instruction set, SRAM program memory, host link
#   make toolsTest        Python unit tests of the frame builder and the serial link
#   make picoBuild        build the Pico firmware   (make picoFlash to flash)
#   make loadTop          the same as make    loadTopProg / loadTopFlash are make prog / make flash
#   make clean
#
# Rules live in Fpga.mk (FPGA flow) and Pio.mk (PIO assembler + Pico).
# Tuning (command line or edit below), e.g.:
#   make pioNames="UartTx UartRx Other"   (each Pico/src/PioPrograms/<Name>.pio)
#   make FREQ_MHZ=27 top=PioLoadTop
#   make src="$(call svOut,Fpga/PioLoadTop.sv) $(pioEngineSrc) ..."

buildDir     ?= Build
top          ?= PioLoadTop
pioNames     ?= UartTx UartRx
cst          ?= Fpga/$(top).cst

.DEFAULT_GOAL := all
include Pio.mk

# All hand-written hardware is SystemVerilog (Fpga/**/*.sv; the interfaces are in
# Fpga/Interfaces together with the HostProtocolPkg package). sv2v converts each
# file to plain Verilog-2005 under Build/Sv/ (same sub-path, .v extension); only
# that generated Verilog is synthesised (yosys), never edit it. The simulations (make sim)
# and the timing diagrams compile the SystemVerilog directly with Verilator. svOut maps
# source paths to their generated files.
svOut        = $(patsubst Fpga/%.sv,$(buildDir)/Sv/%.v,$(1))
svIfaces     := $(wildcard Fpga/Interfaces/*.sv)
# only the design: the testbench wrappers and models (Fpga/Sim) are not converted, Verilator reads them directly
svSrc        := $(filter-out Fpga/Interfaces/% Fpga/Sim/%,$(wildcard Fpga/*.sv Fpga/*/*.sv))
# Modules with an interface port (`FooIf.modport name`): sv2v cannot convert them on
# their own, it inlines each into the module that instantiates it. Every conversion
# therefore gets the interfaces and these modules as extra inputs (they produce no
# output of their own, so their .v files are empty).
svIfaceMods  := $(shell grep -lE 'If\.[a-z][A-Za-z]* +[a-z]' $(svSrc))

pioEngineSrc := $(call svOut,$(wildcard Fpga/Pio/*.sv))
src          ?= $(call svOut,Fpga/PioLoadTop.sv) $(pioEngineSrc)
include Fpga.mk

# Files every conversion needs besides its own: interfaces, the package, and the modules with interface ports.
svSupport    := $(svIfaces) $(svIfaceMods)

$(buildDir)/Sv/%.v: Fpga/%.sv $(svSupport)
	@mkdir -p $(dir $@)
	@echo "sv2v $<"
	@$(fpgaEnv) sv2v $(sort $(svSupport) $<) -w $@ 2> $@.log || { cat $@.log >&2; rm -f $@ $@.log; exit 1; }
	@grep -v 'output is empty' $@.log >&2 || true; rm -f $@.log

.PHONY: sv2v
sv2v: $(call svOut,$(svSrc))

# ---- Simulation (Verilator) ----
# Every testbench is C++ (Fpga/Sim/<Name>Tb.cpp, built on ClockBench.h) driving the design itself when it has
# plain ports (PioFifo) or else a thin SystemVerilog top level with plain ports
# (Fpga/Sim/<Name>Dut.sv: the interfaces of the design, and where a test needs them the
# device models and the open-drain buses). Verilator compiles both into its own executable,
# Build/Verilator/<Name>Tb/V<Name>Tb, which is run from the repository root (the testbenches read
# Build/Frames/*.hex). `make -j sim` builds them in parallel. The models of the devices have `#`
# delays, hence --timing; modules without a `timescale get 1ns/1ps. The warnings left out are
# about the style of the models, not about the design.
simDir       := $(buildDir)/Verilator
vlFlags      := --timing --timescale 1ns/1ps -j 0 -fno-gate \
                -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-ZERODLY
vlCppFlags   := --cc --exe --build $(vlFlags)

# run one testbench
define vlRun
	$(simDir)/$(1)/V$(1)

endef

pioEngineSv  := $(wildcard Fpga/Pio/*.sv)

.PHONY: sim
sim: toolsTest loaderSim engineSim

# the testbench of the PIO engine: the engine tests (ISA sweep, autopush/pull, UART loopback, SPI, ...)
engineTbName := PioEngineTb
.PHONY: engineSim
engineSim: $(foreach t,$(engineTbName),$(simDir)/$(t)/V$(t))
	$(foreach t,$(engineTbName),$(call vlRun,$(t)))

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
# 64 words in one frame (bytes 01..40): the loader's largest data frame
$(eval $(call dataFrame,DataDeep,0102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F202122232425262728292A2B2C2D2E2F303132333435363738393A3B3C3D3E3F40))

# I2C: the load frame and the data frames of the transactions the testbench runs
# (PioI2c.py --dry-run writes <prefix>0.hex, <prefix>1.hex, ...)
i2cLoadArgs  := --clkDiv 2 --inBase 0 --outBase 0 --outCount 1 --setBase 0 --setCount 1 --sideBase 1 --jmpPin 0 \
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
# JTAG: the load frame (settings in Tools/PioJtag.py) and the script the testbench replays (Jtag_<n>.hex, Jtag_rx.txt, Jtag_prims.txt, Jtag_scan.txt)
jtagLoadArgs := --clkDiv 2 --inBase 3 --outBase 1 --outCount 2 --sideBase 0 \
                --inShift right --outShift right --pinsOutInit 0x1 --pinsDirInit 0x7
$(eval $(call loadFrame,Jtag,$(jtagLoadArgs)))
$(foreach i,0 1 2 3 4 5 6 7 8,$(frameDir)/Jtag_$(i).hex) $(frameDir)/Jtag_rx.txt $(frameDir)/Jtag_prims.txt $(frameDir)/Jtag_scan.txt &: $(loaderTools) Tools/PioJtag.py
	@mkdir -p $(frameDir)
	python3 Tools/PioJtag.py script --dry-run $(frameDir)/Jtag_
# the same program with a divider of 8 (TCK 0.375 MHz): what the Pico PIO emulator is tested with (PioJtagTapPioTb)
$(frameDir)/JtagSlowLoad.hex: $(buildDir)/Jtag.hex $(buildDir)/Jtag.json $(loaderTools)
	@mkdir -p $(frameDir)
	python3 Tools/PioLoad.py $(buildDir)/Jtag --dry-run $@ $(subst --clkDiv 2,--clkDiv 8,$(jtagLoadArgs))
# the SWD program with a divider of 4 (SWCLK 0.75 MHz): what the Pico PIO target is tested with in simulation (PioSwdTargetPioTb)
$(frameDir)/SwdSlowLoad.hex: $(buildDir)/Swd.hex $(buildDir)/Swd.json $(loaderTools)
	@mkdir -p $(frameDir)
	python3 Tools/PioLoad.py $(buildDir)/Swd --dry-run $@ $(subst --clkDiv 2,--clkDiv 4,$(swdLoadArgs))
jtagFrameFiles := SwdSlowLoad.hex JtagSlowLoad.hex JtagLoad.hex Jtag_rx.txt Jtag_prims.txt Jtag_scan.txt $(foreach i,0 1 2 3 4 5 6 7 8,Jtag_$(i).hex)
# UART through the loadable engine: the receiver and the transmitter load frames (settings in Tools/PioUart.py) and the bytes the testbench sends
uartRxLoadArgs := --clkDiv 29.296875 --inBase 0 --jmpPin 0 --inShift right --pinsDirInit 0x0
uartTxLoadArgs := --clkDiv 29.296875 --setBase 1 --setCount 1 --outBase 1 --outCount 1 --outShift right --pinsOutInit 0x2 --pinsDirInit 0x2
$(eval $(call loadFrame,UartRx,$(uartRxLoadArgs)))
$(eval $(call loadFrame,UartTx,$(uartTxLoadArgs)))
$(frameDir)/Uart_tx.hex $(frameDir)/Uart_tx1.hex: $(loaderTools) Tools/PioUart.py
	@mkdir -p $(frameDir)
	python3 Tools/PioUart.py script --dry-run $(frameDir)/Uart_
# the same programs for engine 1 (the full-duplex part of PioUartTb: a transmitter on one engine and a receiver on the other)
$(frameDir)/UartTxLoad1.hex: $(buildDir)/UartTx.hex $(buildDir)/UartTx.json $(loaderTools)
	@mkdir -p $(frameDir)
	python3 Tools/PioLoad.py $(buildDir)/UartTx --dry-run $@ $(uartTxLoadArgs) --engine 1
$(frameDir)/UartRxLoad1.hex: $(buildDir)/UartRx.hex $(buildDir)/UartRx.json $(loaderTools)
	@mkdir -p $(frameDir)
	python3 Tools/PioLoad.py $(buildDir)/UartRx --dry-run $@ $(uartRxLoadArgs) --engine 1
uartFrameFiles := UartRxLoad.hex UartTxLoad.hex Uart_tx.hex Uart_tx1.hex UartTxLoad1.hex UartRxLoad1.hex
# USB low-speed host: the load frame (settings in Tools/PioUsb.py) and the script the testbench replays (Usb_<n>.hex, Usb_rx.txt, Usb_exp.txt)
usbLoadArgs := --clkDiv 1 --inBase 1 --jmpPin 1 --outBase 1 --outCount 2 --setBase 1 --setCount 2 \
               --inShift right --outShift right --autoPush 32 --pinsOutInit 0x4 --pinsDirInit 0x0
$(eval $(call loadFrame,UsbHost,$(usbLoadArgs)))
$(frameDir)/Usb_rx.txt $(frameDir)/Usb_exp.txt &: $(loaderTools) Tools/PioUsb.py Tools/UsbDeviceModel.py
	@mkdir -p $(frameDir)
	python3 Tools/PioUsb.py script --dry-run $(frameDir)/Usb_
usbFrameFiles := UsbHostLoad.hex Usb_rx.txt Usb_exp.txt
# USB low-speed transmitter with NRZI and bit stuffing in the PIO program (UsbHostNrzi.pio; settings in Tools/PioUsbNrzi.py): the load frame, the data frames of the packets and the symbols they must make
usbNrziLoadArgs := --clkDiv 1 --inBase 1 --outBase 1 --outCount 2 --setBase 1 --setCount 2 \
                   --inShift right --outShift right --autoPull 8 --pinsOutInit 0x4 --pinsDirInit 0x0
$(eval $(call loadFrame,UsbHostNrzi,$(usbNrziLoadArgs)))
$(foreach i,0 1 2 3,$(frameDir)/UsbNrzi_$(i).hex) $(frameDir)/UsbNrzi_exp.txt $(frameDir)/UsbNrzi_frames.txt &: $(loaderTools) Tools/PioUsbNrzi.py Tools/PioUsb.py
	@mkdir -p $(frameDir)
	python3 Tools/PioUsbNrzi.py script --dry-run $(frameDir)/UsbNrzi_
usbNrziFrameFiles := UsbHostNrziLoad.hex UsbNrzi_exp.txt UsbNrzi_frames.txt $(foreach i,0 1 2 3,UsbNrzi_$(i).hex)
# the same transmitter with the CRC16 of a data packet computed by the engine (UsbHostNrziCrc.pio, 43 words, relative jumps, the CRC unit fed by OUT): its load frame and the script of the packets
usbCrcLoadArgs := $(usbNrziLoadArgs) --crcWidth 16 --crcPoly 0xA001 --crcInit 0xFFFF --crcXorOut 0xFFFF --crcResidue 0xB001 --crcReflected --crcFeed out
$(eval $(call loadFrame,UsbHostNrziCrc,$(usbCrcLoadArgs)))
$(foreach i,0 1 2 3,$(frameDir)/UsbCrc_$(i).hex) $(frameDir)/UsbCrc_exp.txt $(frameDir)/UsbCrc_frames.txt &: $(loaderTools) Tools/PioUsbNrzi.py Tools/PioUsb.py
	@mkdir -p $(frameDir)
	python3 Tools/PioUsbNrzi.py script-crc --dry-run $(frameDir)/UsbCrc_
usbCrcFrameFiles := UsbHostNrziCrcLoad.hex UsbCrc_exp.txt UsbCrc_frames.txt $(foreach i,0 1 2 3,UsbCrc_$(i).hex)
# both engines: the transmitter above on engine 0 and the receiver UsbHostRx.pio on engine 1 (they share the IRQ flags): the receiver's load frame and the script of a whole enumeration
usbRxLoadArgs := --engine 1 --clkDiv 1 --inBase 1 --jmpPin 1 --inShift right --autoPush 32 --pinsOutInit 0x0 --pinsDirInit 0x0
$(frameDir)/UsbHostRxLoad.hex: $(buildDir)/UsbHostRx.hex $(buildDir)/UsbHostRx.json $(loaderTools)
	@mkdir -p $(frameDir)
	python3 Tools/PioLoad.py $(buildDir)/UsbHostRx --dry-run $@ $(usbRxLoadArgs)
$(frameDir)/UsbTwo_rx.txt $(frameDir)/UsbTwo_exp.txt &: $(loaderTools) Tools/PioUsbNrzi.py Tools/PioUsb.py Tools/UsbDeviceModel.py
	@mkdir -p $(frameDir)
	python3 Tools/PioUsbNrzi.py enumerate --dry-run $(frameDir)/UsbTwo_
usbTwoFrameFiles := UsbHostRxLoad.hex UsbTwo_rx.txt UsbTwo_exp.txt
# the same transmitter with the receiver in one engine (UsbHostNrziRx.pio, 42 words, relative jumps): the load frame and the script of a whole enumeration
usbNrziRxLoadArgs := --clkDiv 1 --inBase 1 --jmpPin 1 --outBase 1 --outCount 2 --setBase 1 --setCount 2 \
                     --inShift right --outShift right --autoPush 32 --autoPull 8 --pinsOutInit 0x4 --pinsDirInit 0x0
$(eval $(call loadFrame,UsbHostNrziRx,$(usbNrziRxLoadArgs)))
$(frameDir)/UsbNrziRx_rx.txt $(frameDir)/UsbNrziRx_exp.txt &: $(loaderTools) Tools/PioUsbNrzi.py Tools/PioUsb.py Tools/UsbDeviceModel.py
	@mkdir -p $(frameDir)
	python3 Tools/PioUsbNrzi.py enumerate-one --dry-run $(frameDir)/UsbNrziRx_
usbNrziRxFrameFiles := UsbHostNrziRxLoad.hex UsbNrziRx_rx.txt UsbNrziRx_exp.txt
# the CRC unit and XOR over the UART link: the script of Tools/CrcHwCheck.py (the same run as on the board) and the words the reference model predicts
$(frameDir)/CrcHw_manifest.txt $(frameDir)/CrcHw_exp.txt &: $(loaderTools) Tools/CrcHwCheck.py Tools/PioCrcModel.py Pico/src/PioPrograms/CrcOffload.pio Pico/src/PioPrograms/XorProbe.pio
	@mkdir -p $(frameDir)
	python3 Tools/CrcHwCheck.py script --dry-run $(frameDir)/CrcHw_
crcHwFrameFiles := CrcHw_manifest.txt CrcHw_exp.txt
loaderFrames := $(addprefix $(frameDir)/,SpiCpha0.hex SpiCpha1.hex SpiSlow.hex DataA.hex DataB.hex DataC.hex DataEight.hex DataFour.hex DataDeep.hex $(i2cFrameFiles) $(ps2FrameFiles) $(swdFrameFiles) $(jtagFrameFiles) $(uartFrameFiles) $(usbFrameFiles) $(usbNrziFrameFiles) $(usbTwoFrameFiles) $(usbNrziRxFrameFiles) $(usbCrcFrameFiles) $(crcHwFrameFiles))

# Lint: Verilator on the hand-written synthesisable sources (not the testbenches). The Gowin
# primitives come from yosys's cell models and the PIO ROM modules from the assembler output;
# both are given with -v (library files), so only our own files are reported.
.PHONY: lint
lintSrc      := $(svIfaces) $(filter-out Fpga/Sim/%,$(svSrc))
gowinCells   := $(if $(OSS_CAD_SUITE),$(OSS_CAD_SUITE),$(dir $(shell command -v yosys)).. )/share/yosys/gowin/cells_sim.v
lint: $(pioRoms)
	verilator --lint-only -Wall -fno-gate -Wno-MULTITOP -Wno-DECLFILENAME Fpga/Lint/Lint.vlt $(lintSrc) $(foreach f,$(pioRoms) $(gowinCells) Fpga/Lint/GowinStubs.v,-v $(f))

# Formal: SymbiYosys (from the oss-cad-suite, with its yosys-slang frontend) on Formal/<Name>.sby, one run per task, results in
# Build/Formal/. Each entry is <Name>:<task>. Two slow bounded tasks are left out (run them by hand, see the README):
# PioProgSram:bmc (about 35 minutes) and HostLink:deep (about 20 minutes); the unbounded proofs of both checkers are in.
.PHONY: formal
formalTasks := PioFifo:d2 PioFifo:d4 PioFifo:d8 PioFifo:bram PioFifo:prove4 PioFifo:prove8 PioFifo:proveBram PioFifo:cover \
               PioClockDivider:prove PioClockDivider:bmc PioClockDivider:cover \
               $(foreach t,op0 op1 op2 op3 op4 op5 op6 op7 rel1 rel6 idle,PioExecute:$(t)) \
               PioProgSram:prove PioProgSram:cover \
               HostLink:prove HostLink:bmc HostLink:cover \
               HostTx:prove HostTx:proveAsic HostTx:bmc HostTx:cover HostTx:uart HostTx:uart2 HostTx:uart3 HostTx:uartCover
# The SRAM macro's behavioural model without `celldefine (read_slang keeps a cell's boundary, so the miter could not look inside it).
formalSram := $(addprefix $(buildDir)/Formal/Sram/,RM_IHPSG13_1P_64x16_c2.v RM_IHPSG13_1P_core_behavioral.v)
$(buildDir)/Formal/Sram/%.v: Fpga/Sim/IhpSram/%.v
	@mkdir -p $(dir $@)
	@sed '/`celldefine\|`endcelldefine/d' $< > $@
formal: $(wildcard Formal/*.sby Formal/*.sv) $(svIfaces) $(wildcard Fpga/Pio/*.sv) $(formalSram)
	@mkdir -p $(buildDir)/Formal
	@for entry in $(formalTasks); do \
	    name=$${entry%:*}; task=$${entry#*:}; echo "== formal $$name $$task"; \
	    (cd Formal && $(fpgaEnv) sby -f -d ../$(buildDir)/Formal/$${name}_$$task $$name.sby $$task) > $(buildDir)/Formal/$${name}_$$task.log 2>&1 \
	        && echo "   PASS" || { echo "   FAIL (see $(buildDir)/Formal/$${name}_$$task.log)"; exit 1; }; \
	done

# Equivalence checks (EQY), each an unbounded proof over every flip-flop; together they link Fpga/ to the cells on the chip:
#   formalSrc      Fpga/*.sv (yosys-slang) against src/*.v, the sv2v output the GDS flow reads (Formal/AsicSrc.eqy; ~45 minutes)
#   formalNetlist  a GDS run's src/*.v against the routed gate-level netlist it produced (Formal/AsicNetlist.eqy), cells from the
#                  PDK's Liberty file. GDS_DIR is the unpacked tt_submission artifact: make gdsNetlist fetches the one of the latest
#                  successful gds workflow run into $(buildDir)/Gds/<commit> and points $(buildDir)/Gds/latest at it.
# The netlist is only as current as the GDS run: after a change to src/, run the gds workflow again before make formalNetlist.
#   asicSynth      the gds workflow's flow up to and including synthesis, locally (~1 minute; Tools/AsicSynth.sh: the same
#                  tt-support-tools and LibreLane version as CI, yosys 0.66 from PyPI instead of LibreLane's container image,
#                  the PDK in PDK_ROOT), from a fresh make asicSrc, into $(buildDir)/Gds/local in the artifact's layout. The synth
#                  workflow runs the same script with the container on every push and uploads the netlist (synth_netlist)
#   formalSynth    formalNetlist on that netlist: the current src/ against what synthesis makes of it, without a GDS run
.PHONY: formalSrc formalNetlist gdsNetlist asicSynth formalSynth
eqyJobs  ?= $(shell nproc)
netlistRun ?= AsicNetlist
PDK_ROOT ?= $(HOME)/.ciel
GDS_DIR  ?= $(buildDir)/Gds/latest
LIBERTY  ?= $(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib/sg13cmos5l_stdcell_typ_1p20V_25C.lib
formalSrc:
	@mkdir -p $(buildDir)/Formal
	cd Formal && $(fpgaEnv) eqy -j $(eqyJobs) -f -d ../$(buildDir)/Formal/AsicSrc AsicSrc.eqy > ../$(buildDir)/Formal/AsicSrc.log 2>&1 \
	    && echo "PASS" || { echo "FAIL (see $(buildDir)/Formal/AsicSrc.log)"; exit 1; }
formalNetlist: Formal/AsicNetlist.eqy Formal/FsmStateSanitize.v
	@test -f $(GDS_DIR)/tt_submission/tt_um_pioEmulator.v || { echo "no netlist in $(GDS_DIR): make gdsNetlist"; exit 1; }
	@mkdir -p $(buildDir)/Formal
	@sed "s#@GDS_DIR@#$(abspath $(GDS_DIR))#g; s#@LIBERTY@#$(LIBERTY)#g; s#@FORMAL_DIR@#$(abspath Formal)#g" Formal/AsicNetlist.eqy > $(buildDir)/Formal/$(netlistRun).eqy
	@echo "netlist of $$(grep -o '"commit": *"[0-9a-f]*"' $(GDS_DIR)/tt_submission/commit_id.json)"
	cd $(buildDir)/Formal && $(fpgaEnv) eqy -j $(eqyJobs) -f -d $(netlistRun) $(netlistRun).eqy > $(netlistRun).log 2>&1 \
	    && echo "PASS" || { echo "FAIL (see $(buildDir)/Formal/$(netlistRun).log)"; exit 1; }
asicSynth: asicSrc
	Tools/AsicSynth.sh $(buildDir)/AsicSynth $(buildDir)/Gds/local
formalSynth:
	$(MAKE) formalNetlist GDS_DIR=$(buildDir)/Gds/local netlistRun=AsicSynth
gdsNetlist:
	@run=$$(gh run list --workflow gds.yaml --status success -L 1 --json databaseId,headSha -q '.[0] | "\(.databaseId) \(.headSha)"'); \
	    id=$${run% *}; sha=$${run#* }; short=$$(echo $$sha | cut -c1-7); \
	    test -n "$$id" -a -n "$$short" || { echo "no successful gds run found"; exit 1; }; \
	    dir=$(buildDir)/Gds/$$short; echo "gds run $$id, commit $$sha -> $$dir"; \
	    test ! -e $$dir || { echo "$$dir exists already (delete it to fetch again)"; exit 1; }; \
	    mkdir -p $$dir && gh run download $$id -n tt_submission -D $$dir && ln -sfn $$short $(buildDir)/Gds/latest; \
	    git diff --quiet $$sha HEAD -- src || echo "note: src/ has changed since that run (the check is of the run's own src/ and netlist)"

.PHONY: toolsTest loaderSim
toolsTest: $(frameDir)/Usb_rx.txt
	python3 Tools/PioFrameTest.py
	python3 Tools/PioCrcModelTest.py
	python3 Tools/PioToHexExtensionTest.py
	python3 Tools/PioToHexTest.py
	python3 Tools/PioLinkTest.py
	python3 Tools/PioI2cTest.py
	python3 Tools/PioPs2Test.py
	python3 Tools/Ps2PicoCheckTest.py
	python3 Tools/PioSwdTest.py
	python3 Tools/PioJtagTest.py
	python3 Tools/PioUartTest.py
	python3 Tools/PioUsbTest.py
	python3 Tools/PioUsbNrziTest.py
	python3 Tools/UsbTwoPicoCheckTest.py
	python3 Tools/CrcHwCheckTest.py
	python3 Tools/UsbPicoCheckTest.py
	rustc --edition 2021 --test Pico/src/UsbDeviceCore.rs -o $(buildDir)/UsbDeviceCoreTest && $(buildDir)/UsbDeviceCoreTest
	python3 Tools/UartPicoCheckTest.py
	rustc --edition 2021 --test Pico/src/UartFrames.rs -o $(buildDir)/UartFramesTest && $(buildDir)/UartFramesTest
	python3 Tools/JtagPicoCheckTest.py
	python3 Tools/JtagDueCheckTest.py
	rustc --edition 2021 --test Pico/src/JtagTapCore.rs -o $(buildDir)/JtagTapCoreTest && $(buildDir)/JtagTapCoreTest
	rustc --edition 2021 --test Pico/src/SwdTargetCore.rs -o $(buildDir)/SwdTargetCoreTest && $(buildDir)/SwdTargetCoreTest
	python3 Tools/SwdTargetCheckTest.py
	python3 Tools/SwdCaptureTest.py
	python3 Tools/SwdPicoCheckTest.py
	python3 Tools/SpiPicoCheckTest.py

# One entry per testbench: top_<Tb> is its SystemVerilog top level and src_<Tb> the sources of the
# build: the .cpp, the Dut wrapper, models, and the design. HostUartRxDut is also the UART monitor
# of the testbenches that talk to the board over the serial line (see HostLink.h).
tbName       := HostUartRxTb HostUartTxTb ProgramLoaderTb DataPushTb HostResponderTb PioLoadTb PioI2cTb PioPs2Tb PioSwdTb PioJtagTb PioJtagTapPioTb PioSwdTargetPioTb PioUartTb PioUsbTb PioUsbNrziTb PioUsbTwoTb PioUsbNrziRxTb PioUsbCrcTb PioCrcHwTb PioFifoD2Tb PioFifoD8Tb PioFifoD64Tb PioFifoD512Tb PioLoadTopTb PioAsicTb PioAsicSramTb PioLoadSramTb PioI2cSramTb PioPs2SramTb PioSwdSramTb PioJtagSramTb PioJtagTapPioSramTb PioSwdTargetPioSramTb PioUartSramTb PioUsbSramTb PioUsbNrziSramTb PioUsbTwoSramTb PioUsbCrcSramTb PioUsbNrziRxSramTb PioCrcHwSramTb
cppTbName    := $(tbName) $(engineTbName)
top_HostUartRxTb     := HostUartRxDut
src_HostUartRxTb     := Fpga/Sim/HostUartRxTb.cpp Fpga/Sim/HostUartRxDut.sv Fpga/Pio/HostUartRx.sv
top_HostUartTxTb     := HostUartTxDut
src_HostUartTxTb     := Fpga/Sim/HostUartTxTb.cpp Fpga/Sim/HostUartTxDut.sv Fpga/Pio/HostUartTx.sv Fpga/Sim/HostUartRxDut.sv Fpga/Pio/HostUartRx.sv
top_ProgramLoaderTb  := ProgramLoaderDut
src_ProgramLoaderTb  := Fpga/Sim/ProgramLoaderTb.cpp Fpga/Sim/ProgramLoaderDut.sv Fpga/Pio/FrameParser.sv Fpga/Pio/ProgramLoader.sv Fpga/Pio/PioConfigRegs.sv Fpga/Pio/PioProgramRam.sv
top_DataPushTb       := DataPushDut
src_DataPushTb       := Fpga/Sim/DataPushTb.cpp Fpga/Sim/DataPushDut.sv Fpga/Pio/FrameParser.sv Fpga/Pio/ProgramLoader.sv Fpga/Pio/DataPush.sv
top_HostResponderTb  := HostResponderDut
src_HostResponderTb  := Fpga/Sim/HostResponderTb.cpp Fpga/Sim/HostResponderDut.sv Fpga/Pio/HostResponder.sv
top_PioLoadTb        := PioLoadDut
src_PioLoadTb        := Fpga/Sim/PioLoadTb.cpp Fpga/Sim/PioLoadDut.sv Fpga/Sim/SpiSlaveModel.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
top_PioI2cTb         := PioI2cDut
src_PioI2cTb         := Fpga/Sim/PioI2cTb.cpp Fpga/Sim/PioI2cDut.sv Fpga/Sim/I2cSlaveModel.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
top_PioPs2Tb         := PioPs2Dut
src_PioPs2Tb         := Fpga/Sim/PioPs2Tb.cpp Fpga/Sim/PioPs2Dut.sv Fpga/Sim/Ps2DeviceModel.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
top_PioSwdTb         := PioSwdDut
src_PioSwdTb         := Fpga/Sim/PioSwdTb.cpp Fpga/Sim/PioSwdDut.sv Fpga/Sim/SwdTargetModel.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
top_PioJtagTb        := PioJtagDut
src_PioJtagTb        := Fpga/Sim/PioJtagTb.cpp Fpga/Sim/PioJtagDut.sv Fpga/Sim/JtagTapModel.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
top_PioJtagTapPioTb  := PioJtagTapPioDut
src_PioJtagTapPioTb  := Fpga/Sim/PioJtagTapPioTb.cpp Fpga/Sim/PioJtagTapPioDut.sv Fpga/Sim/JtagTapModel.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv) $(buildDir)/JtagTap.v
top_PioSwdTargetPioTb := PioSwdTargetPioDut
src_PioSwdTargetPioTb := Fpga/Sim/PioSwdTargetPioTb.cpp Fpga/Sim/PioSwdTargetPioDut.sv Fpga/Sim/SwdTargetModel.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv) $(buildDir)/SwdTarget.v
top_PioUartTb        := PioUartDut
src_PioUartTb        := Fpga/Sim/PioUartTb.cpp Fpga/Sim/PioUartDut.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
top_PioUsbTb         := PioUsbDut
src_PioUsbTb         := Fpga/Sim/PioUsbTb.cpp Fpga/Sim/PioUsbDut.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
top_PioUsbNrziTb     := PioUsbDut
src_PioUsbNrziTb     := Fpga/Sim/PioUsbNrziTb.cpp Fpga/Sim/PioUsbDut.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
top_PioUsbTwoTb      := PioUsbDut
src_PioUsbTwoTb      := Fpga/Sim/PioUsbTwoTb.cpp Fpga/Sim/PioUsbDut.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
top_PioUsbCrcTb      := PioUsbDut
src_PioUsbCrcTb      := Fpga/Sim/PioUsbCrcTb.cpp Fpga/Sim/PioUsbDut.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
top_PioUsbNrziRxTb   := PioUsbDut
src_PioUsbNrziRxTb   := Fpga/Sim/PioUsbNrziRxTb.cpp Fpga/Sim/PioUsbDut.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
top_PioCrcHwTb       := PioUsbDut
src_PioCrcHwTb       := Fpga/Sim/PioCrcHwTb.cpp Fpga/Sim/PioUsbDut.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
# PioFifo has plain ports, so it is the top level itself, built once per depth (-G sets the parameter, -DFIFO_DEPTH tells the .cpp)
define fifoTb
top_PioFifoD$(1)Tb := PioFifo
src_PioFifoD$(1)Tb := Fpga/Sim/PioFifoTb.cpp Fpga/Pio/PioFifo.sv
vlx_PioFifoD$(1)Tb := -GDEPTH=$(1) -CFLAGS -DFIFO_DEPTH=$(1)
endef
$(foreach d,2 8 64 512,$(eval $(call fifoTb,$(d))))
top_PioAsicTb        := PioAsicDut
src_PioAsicTb        := Fpga/Sim/PioAsicTb.cpp Fpga/Sim/PioAsicDut.sv Fpga/PioAsicTop.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv) $(wildcard Fpga/Sim/IhpSram/*.v)
vlx_PioAsicTb        := -DFUNCTIONAL                # the SRAM macro model without the timing checks
# The same testbenches again with the program memories in the SRAM macro (PROG_SRAM=1, the ASIC's): protocol programs through the one-clock-late read
sramTbSrc    := $(wildcard Fpga/Sim/IhpSram/*.v)
$(foreach t,PioAsicTb PioLoadTb PioI2cTb PioPs2Tb PioSwdTb PioJtagTb PioJtagTapPioTb PioSwdTargetPioTb PioUartTb PioUsbTb PioUsbNrziTb PioUsbTwoTb PioUsbCrcTb PioUsbNrziRxTb PioCrcHwTb,$(eval top_$(t:Tb=SramTb) := $(top_$(t)))$(eval src_$(t:Tb=SramTb) := $(src_$(t)) $(sramTbSrc))$(eval vlx_$(t:Tb=SramTb) := $(vlx_$(t)) -GPROG_SRAM=1 -DFUNCTIONAL))
top_PioLoadTopTb     := PioLoadTopDut
src_PioLoadTopTb     := Fpga/Sim/PioLoadTopTb.cpp Fpga/Sim/PioLoadTopDut.sv Fpga/PioLoadTop.sv Fpga/Sim/HostUartRxDut.sv $(pioEngineSv)
# the engine tests: one wrapper per test (Fpga/Sim/PioEngine<Test>Dut.sv) inside the top level PioEngineDut
top_PioEngineTb      := PioEngineDut
src_PioEngineTb      := Fpga/Sim/PioEngineTb.cpp $(wildcard Fpga/Sim/PioEngine*Dut.sv) Fpga/Sim/SpiSlaveModel.sv $(pioEngineSv) $(simRoms) $(pioRoms)

$(frameDir)/AsicBlink.hex $(frameDir)/AsicBlinkBad.hex $(frameDir)/AsicPin.hex $(frameDir)/AsicData4.hex $(frameDir)/AsicData5.hex &: Tools/AsicFrames.py Tools/PioFrame.py
	python3 Tools/AsicFrames.py $(frameDir)

loaderSim: $(frameDir)/AsicBlink.hex $(foreach t,$(tbName),$(simDir)/$(t)/V$(t)) $(loaderFrames)
	$(foreach t,$(tbName),$(call vlRun,$(t)))
	python3 Tools/SwdCapture.py --file $(buildDir)/SwdCapture.txt | grep -q "the target answered: 4 OK acknowledge(s), 1 WAIT, 0 FAULT" && echo "PASS: SwdCapture decodes the testbench's SWD waveform"

# a C++ testbench, one rule per executable: Verilator makes the model and builds it with the .cpp
# into V<Tb>; a change in any source (or the generated ROMs) rebuilds it
define cppTbRule
$$(simDir)/$(1)/V$(1): $$(src_$(1)) $$(svIfaces) $$(wildcard Fpga/Sim/*.h)
	@mkdir -p $$(simDir)
	@echo "verilator $(1)"
	@verilator $$(vlCppFlags) --top-module $$(top_$(1)) $$(vlx_$(1)) -o V$(1) -Mdir $$(simDir)/$(1) $$(svIfaces) $$(src_$(1)) > $$(simDir)/$(1).log 2>&1 || { cat $$(simDir)/$(1).log >&2; exit 1; }
endef
$(foreach t,$(cppTbName),$(eval $(call cppTbRule,$(t))))

# ---- PIO engine programmed over the USB-serial port (the board top level for the loader) ----
.PHONY: loadTop loadTopProg loadTopFlash
loadTop: all
loadTopProg: prog
loadTopFlash: flash

# Documentation website: Site/Src/*.html (with code snippets taken from the sources) -> Site/*.html
.PHONY: docSite
docSite:
	python3 Tools/BuildSite.py

# The timing diagrams of the website are made from the simulation: the script builds the
# testbenches with Verilator (tracing on) and reads their waveforms. It needs the generated ROMs
# and the frame files the testbenches read. The result, Site/Src/Figures/, is committed, so
# docSite does not need this.
figureSrc := $(simRoms) $(pioRoms) $(loaderFrames)
.PHONY: timingFigures timingCheck
timingFigures: $(figureSrc)
	python3 Tools/PioTimingFigures.py

# Fails when the committed timing diagrams no longer match what the simulation gives
# (for example after a change to the RTL or to a program).
timingCheck: $(figureSrc)
	python3 Tools/PioTimingFigures.py --check

# ---------------------------------------------------------------- Tiny Tapeout ASIC
# The ASIC flow reads plain Verilog from src/, so the design (Fpga/PioAsicTop.sv and Fpga/Pio/*.sv) is converted with sv2v and each
# resulting module is copied to src/<Name>.v (committed, never edit). The conversions that come out empty (modules with interface ports,
# which sv2v inlines into their parent) are skipped. Tools/AsicSources.py also rewrites `source_files` in info.yaml to match.
# `make asicSrc` rebuilds them, `make asicTest` runs the cocotb test (test/Makefile reads src/*.v).
asicParts := $(call svOut,Fpga/PioAsicTop.sv) $(filter-out %/PioPads.v %/PioRomConfig.v,$(pioEngineSrc))   # the pad cells and the ROM config are for the FPGA and the testbenches
.PHONY: asicSrc asicTest
asicSrc: $(asicParts)
	@python3 -I Tools/AsicSources.py src info.yaml $(asicParts)
# The test runs as in the test workflow: Python 3.11 (uv fetches it) with test/requirements.txt (cocotb, pytest) in
# $(buildDir)/AsicTest/venv, which comes first on the PATH, and the distribution's Icarus Verilog (iverilog, as the workflow's apt
# package; not the oss-cad-suite's, whose vvp cannot load this Python); the result is checked from results.xml, as there.
asicTestDir := $(abspath $(buildDir))/AsicTest
$(asicTestDir)/venv/.installed: test/requirements.txt
	@test -x $(asicTestDir)/uvVenv/bin/uv || { python3 -m venv $(asicTestDir)/uvVenv && $(asicTestDir)/uvVenv/bin/pip -q install uv; }
	UV_PYTHON_INSTALL_DIR=$(asicTestDir)/python $(asicTestDir)/uvVenv/bin/uv venv -q --allow-existing --python 3.11 $(asicTestDir)/venv
	VIRTUAL_ENV=$(asicTestDir)/venv $(asicTestDir)/uvVenv/bin/uv pip install -q -r test/requirements.txt
	@touch $@
asicTest: asicSrc $(asicTestDir)/venv/.installed
	cd test && PATH=$(asicTestDir)/venv/bin:$$PATH $(MAKE) -B     # cd, not -C: test/Makefile finds its files from $$PWD
	PATH=$(asicTestDir)/venv/bin:$$PATH python -m cocotb_tools.check_results test/results.xml
