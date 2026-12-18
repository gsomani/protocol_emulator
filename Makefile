# FPGA build for the Tang Primer 20K Dock, plus the Pico side.
#
#   make                  synth + place&route + bitstream  -> Build/PioLoadTop.fs (PIO engines programmed over UART)
#   make prog             load to SRAM        make flash   write to flash
#   make pioHex           assemble the .pio programs only (Build/<Name>.{hex,json})
#   make sim              run every simulation: tool tests, UART loader, PIO engine (Verilator)
#   make loaderSim        UART link testbenches: receiver, transmitter, parser, data path, responder, end to end
#   make lint             Verilator lint of the synthesisable SystemVerilog (src/**/*.sv and Fpga/*.sv)
#   make formal           SymbiYosys proofs in Formal/: FIFO, clock divider, instruction set, SRAM program memory, host link, the 10BASE-T PHY round trip
#   make toolsTest        Python unit tests of the frame builder and the serial link
#   make picoBuild        build the Pico firmware   (make picoFlash to flash)
#   make loadTop          the same as make    loadTopProg / loadTopFlash are make prog / make flash
#   make rmiiTop          the bitstream with the Dock's own Ethernet PHY (RTL8201F, RMII) -> Build/PioLoadTopRMII.fs
#                         rmiiTopProg / rmiiTopFlash load it (make top=PioLoadTopRMII ... is the same)
#   make clean
#
# Rules live in Fpga.mk (FPGA flow) and Pio.mk (PIO assembler + Pico).
# Tuning (command line or edit below), e.g.:
#   make pioNames="UartTx UartRx Other"   (each Pico/src/PioPrograms/<Name>.pio)
#   make FREQ_MHZ=27 top=PioLoadTop
#   make src="$(svIfaces) Fpga/PioLoadTop.sv $(pioEngineSv) ..."

buildDir     ?= Build
top          ?= PioLoadTop
pioNames     ?= UartTx UartRx
cst          ?= Fpga/$(top).cst

.DEFAULT_GOAL := all
include Pio.mk

# All hand-written hardware is SystemVerilog. The design both targets share is in src/ (the
# folder Tiny Tapeout reads): src/Interfaces (interfaces and packages), src/Pio (the engines,
# the host link and PioLoadCore) and the ASIC top level (src/PioAsicTop.sv, src/PioAsicPads.sv).
# Fpga/ holds the FPGA's top level and pad cells (PioLoadTop.sv, PioPads.sv) and the
# testbenches (Fpga/Sim). Every tool reads the sources as they are: yosys through the
# yosys-slang frontend (the FPGA build, see Fpga.mk, the formal runs, and LibreLane for the
# ASIC) and Verilator (the simulations, the timing diagrams and lint).
svIfaces     := $(wildcard src/Interfaces/*.sv)
# only the design: the testbench wrappers and models (Fpga/Sim) are not synthesised
svSrc        := $(wildcard src/*.sv src/Pio/*.sv src/Ethernet/*.sv Fpga/*.sv Fpga/Ethernet/*.sv)

# the engine and the host link, with the FPGA's pad cells (the testbenches of the pins use them; the ASIC leaves them out)
pioEngineSv  := $(wildcard src/Pio/*.sv) Fpga/PioPads.sv
ethernetSv   := $(wildcard src/Ethernet/*.sv Fpga/Ethernet/*.sv)   # the 10BASE-T PHY (src/Ethernet: one copy, FPGA and ASIC) and the FPGA's PLL, recorder, RMII
gowinCellsSv := Fpga/Gowin/GowinCells.sv                     # vendor primitives (rPLL) declared for yosys-slang; synthesis only
asicTopSv    := src/PioAsicTop.sv src/PioAsicPads.sv src/PioAsicEthernet.sv src/ClockHalf.sv     # the Tiny Tapeout top level (tt_um_pioEmulator)
src          ?= $(svIfaces) Fpga/$(top).sv $(pioEngineSv) $(ethernetSv) $(gowinCellsSv)
include Fpga.mk

# ---- Simulation (Verilator) ----
# Every testbench is C++ (Fpga/Sim/<Name>Tb.cpp, built on ClockBench.h) driving the design itself when it has
# plain ports (PioFifo) or else a thin SystemVerilog top level with plain ports
# (Fpga/Sim/<Name>Dut.sv: the interfaces of the design, and where a test needs them the pads
# and the open-drain buses). The models of the devices on the pins (Fpga/Sim/*Model.h) and the
# UART on the host side (UartModel.h) are C++, part of the testbench. Verilator compiles both into
# its own executable, Build/Verilator/<Name>Tb/V<Name>Tb, which is run from the repository root (the
# testbenches read Build/Frames/*.hex). `make -j sim` builds them in parallel. The model of the SRAM
# macro (Fpga/Sim/IhpSram) has a `#0`, hence --timing; modules without a `timescale get 1ns/1ps.
# The warnings left out are about the style of the wrappers and of that model, not about the design.
simDir       := $(buildDir)/Verilator
vlFlags      := --timing --timescale 1ns/1ps -j 0 -fno-gate \
                -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-ZERODLY
vlCppFlags   := --cc --exe --build $(vlFlags)

# run one testbench
define vlRun
	$(simDir)/$(1)/V$(1)

endef

.PHONY: sim
sim: toolsTest loaderSim engineSim

# the testbench of the PIO engine: the engine tests (ISA sweep, autopush/pull, UART loopback, SPI, ...)
engineTbName := PioEngineTb
.PHONY: engineSim
engineSim: $(foreach t,$(engineTbName),$(simDir)/$(t)/V$(t))
	$(foreach t,$(engineTbName),$(call vlRun,$(t)))

# ---- Program loading over UART: tests ----
# The end-to-end test uses frames made by the same tools that talk to the board.
# target: what the frames are for (Tools/PioFrame.py's PIO_TARGET). fpga: Build/Frames. asic: Build/FramesAsic, made by a
# sub-make with target=asic (make asicFrames): the ASIC's 30 MHz dividers and data frames of at most MAX_FRAME_WORDS, which
# the <Name>AsicTb builds read. The dividers that depend on the clock are set here; the others are the same on both.
target       ?= fpga
ifeq ($(target),asic)
frameDir     := $(buildDir)/FramesAsic
export PIO_TARGET := asic
ps2ClkDiv    := 30                    # 1 us per PIO cycle
uartClkDiv   := 32.55078125           # 115200 baud, 8 PIO cycles a bit: 30 MHz / 921600 = 32.552, to 1/256
usbClkDiv    := 1.109375              # USB: the programs count 18 engine cycles a bit, at 27 MHz: 30/27, to 1/256
else
frameDir     := $(buildDir)/Frames
ps2ClkDiv    := 27
uartClkDiv   := 29.296875             # 27 MHz / 921600, exact
usbClkDiv    := 1
endif
# The ASIC's settings: the defaults of tt_um_pioEmulator's parameters in src/PioAsicTop.sv (Tools/PioFrame.py reads CLK_HZ
# and MAX_FRAME_WORDS from there too), for the <Name>AsicTb builds and the ASIC target's frames. asicParam(name): the default
# of `parameter int|bit <name>`, as a number (underscores and 1'b dropped).
asicParam = $(shell sed -nE -e "s/^[[:space:]]*parameter[[:space:]]+bit[[:space:]]+$(1)[[:space:]]*=[[:space:]]*1.b([01]).*/\1/p" -e "s/^[[:space:]]*parameter[[:space:]]+int[[:space:]]+$(1)[[:space:]]*=[[:space:]]*([0-9_]+).*/\1/p" src/PioAsicTop.sv | tr -d _)
asicClkHz       := $(call asicParam,CLK_HZ)
asicBaud        := $(call asicParam,BAUD)
asicFifoDepth   := $(call asicParam,FIFO_DEPTH)
asicFrameWords  := $(call asicParam,MAX_FRAME_WORDS)
asicRxFifoDepth ?= $(call asicParam,RX_FIFO_DEPTH)
asicProgSram    := $(call asicParam,PROG_SRAM)
asicFifoSram    := $(call asicParam,FIFO_SRAM)
asicRxFifoSram  := $(call asicParam,RX_FIFO_SRAM)
$(foreach v,asicClkHz asicBaud asicFifoDepth asicFrameWords asicRxFifoDepth asicProgSram asicFifoSram asicRxFifoSram,$(if $($(v)),,$(error $(v): not found in src/PioAsicTop.sv)))
# USB on the ASIC: the two-engine host sends a token and its DATA packet, 18 words, without a break, and an answer is 8 words.
# With smaller FIFOs or frames the chip cannot run USB: its frames and <Name>AsicTb builds are left out (asicUsb empty).
asicUsb := $(shell [ $(asicFrameWords) -ge 18 ] && [ $(asicFifoDepth) -ge 18 ] && [ $(asicRxFifoDepth) -ge 8 ] && echo yes)
spiLoadArgs  := --clkDiv 4 --inBase 2 --outBase 0 --outCount 1 --sideBase 1 \
                --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3
loaderTools  := Tools/PioLoad.py Tools/PioFrame.py src/PioAsicTop.sv Tools/PioSpi.py Tools/PioLink.py

# Keep generated files that make would otherwise delete as intermediates.
.SECONDARY:

$(frameDir):
	mkdir -p $@

# Every rule below adds its outputs to loaderFrames (what loaderSim and the timing figures need).
loaderFrames :=

# loadFrameAs(out, program, args): the frame that loads a program, $(frameDir)/<out>.hex, from <program>.hex/.json of the
# assembler, with the settings as PioLoad.py arguments; loadFrame(program, args) writes <program>Load.hex
define loadFrameAs
$(frameDir)/$(1).hex: $(buildDir)/$(2).hex $(buildDir)/$(2).json $(loaderTools) | $(frameDir)
	python3 Tools/PioLoad.py $(buildDir)/$(2) --dry-run $$@ $(3)
loaderFrames += $(frameDir)/$(1).hex
endef
loadFrame = $(call loadFrameAs,$(1)Load,$(1),$(2))

# scriptFrames(outputs, prerequisites, command): one command writes all the outputs (file names in $(frameDir), a grouped
# target; write $$(frameDir) in the command)
define scriptFrames
$(addprefix $(frameDir)/,$(1)) &: $(loaderTools) $(2) | $(frameDir)
	$(3)
loaderFrames += $(addprefix $(frameDir)/,$(1))
endef

# SPI: the two programs, the first one again with a slow clock, and the data frames (bytes sent as left-justified words)
$(eval $(call loadFrameAs,SpiCpha0,SpiCpha0,$(spiLoadArgs)))
$(eval $(call loadFrameAs,SpiCpha1,SpiCpha1,$(spiLoadArgs)))
$(eval $(call loadFrameAs,SpiSlow,SpiCpha0,$(subst --clkDiv 4,--clkDiv 3000,$(spiLoadArgs))))
dataFrame = $(call scriptFrames,$(1).hex,,python3 Tools/PioSpi.py xfer $(2) --dry-run $$(frameDir)/$(1).hex)
$(eval $(call dataFrame,DataA,A53CFF00))
$(eval $(call dataFrame,DataB,12345678))
$(eval $(call dataFrame,DataC,DEADBEEF))
$(eval $(call dataFrame,DataFour,11223344))
ifneq ($(target),asic)
$(eval $(call dataFrame,DataEight,0102030405060708))
# 64 words in one frame (bytes 01..40): the loader's largest data frame
$(eval $(call dataFrame,DataDeep,0102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F202122232425262728292A2B2C2D2E2F303132333435363738393A3B3C3D3E3F40))
else
# the ASIC's largest data frame: MAX_FRAME_WORDS words (bytes 01, 02, ...)
$(eval $(call dataFrame,DataFull,$(shell python3 -c 'print("".join(f"{i:02X}" for i in range(1, $(asicFrameWords) + 1)))')))
endif

# I2C: the load frame and the data frames of the transactions the testbench runs
# (PioI2c.py --dry-run writes <prefix>0.hex, <prefix>1.hex, ...; one command per transaction writes all its chunks)
i2cLoadArgs  := --clkDiv 2 --inBase 0 --outBase 0 --outCount 1 --setBase 0 --setCount 1 --sideBase 1 --jmpPin 0 \
                --inShift left --outShift left --autoPush 8 --autoPull 16 --pinsDirInit 0x3 --oeInvert 0x3
$(eval $(call loadFrame,I2c,$(i2cLoadArgs)))
i2cFrames = $(call scriptFrames,$(foreach c,$(3),I2c$(1)_$(c).hex),Tools/PioI2c.py Tools/I2cTransaction.py,python3 Tools/PioI2c.py $(2) --dry-run $$(frameDir)/I2c$(1)_)
$(eval $(call i2cFrames,W50,write 50 10ABCD,0 1))
$(eval $(call i2cFrames,R50,writeread 50 10 3,0 1 2))
$(eval $(call i2cFrames,P52,probe 52,0 1))
$(eval $(call i2cFrames,W51,write 51 2077,0 1))
$(eval $(call i2cFrames,R51,writeread 51 20 2,0 1 2))
# PS/2: the load frame (settings in Tools/PioPs2.py) and the bytes the testbench sends
ps2LoadArgs := --clkDiv $(ps2ClkDiv) --inBase 1 --outBase 1 --outCount 1 --setBase 0 --setCount 2 --jmpPin 0 \
               --inShift right --outShift right --pinsDirInit 0x3 --oeInvert 3
$(eval $(call loadFrame,Ps2,$(ps2LoadArgs)))
$(foreach b,FF ED 02 EE F2 F4,$(eval $(call scriptFrames,Ps2Tx_$(b).hex,Tools/PioPs2.py,python3 Tools/PioPs2.py send $(b) --dry-run $$(frameDir)/Ps2Tx_$(b).hex)))
$(eval $(call scriptFrames,Ps2Tx_55Bad.hex,Tools/PioPs2.py,python3 Tools/PioPs2.py send 55 --bad-parity --dry-run $$(frameDir)/Ps2Tx_55Bad.hex))
# SWD: the load frame (settings in Tools/PioSwd.py) and the script the testbench replays (Swd_<n>.hex, Swd_rx.txt)
swdLoadArgs := --clkDiv 2 --inBase 1 --outBase 1 --outCount 1 --setBase 1 --setCount 1 --sideBase 0 \
               --inShift right --outShift right --pinsOutInit 0x1 --pinsDirInit 0x1
$(eval $(call loadFrame,Swd,$(swdLoadArgs)))
$(eval $(call scriptFrames,$(foreach i,0 1 2 3 4 5 6 7 8 9 10 11 12,Swd_$(i).hex) Swd_rx.txt,Tools/PioSwd.py,python3 Tools/PioSwd.py script --dry-run $$(frameDir)/Swd_))
# the SWD program with a divider of 4 (SWCLK 0.75 MHz): what the Pico PIO target is tested with in simulation (PioSwdTargetPioTb)
$(eval $(call loadFrameAs,SwdSlowLoad,Swd,$(subst --clkDiv 2,--clkDiv 4,$(swdLoadArgs))))
# JTAG: the load frame (settings in Tools/PioJtag.py) and the script the testbench replays (Jtag_<n>.hex, Jtag_rx.txt, Jtag_prims.txt, Jtag_scan.txt)
jtagLoadArgs := --clkDiv 2 --inBase 3 --outBase 1 --outCount 2 --sideBase 0 \
                --inShift right --outShift right --pinsOutInit 0x1 --pinsDirInit 0x7
$(eval $(call loadFrame,Jtag,$(jtagLoadArgs)))
$(eval $(call scriptFrames,$(foreach i,0 1 2 3 4 5 6 7 8,Jtag_$(i).hex) Jtag_rx.txt Jtag_prims.txt Jtag_scan.txt,Tools/PioJtag.py,python3 Tools/PioJtag.py script --dry-run $$(frameDir)/Jtag_))
# the same program with a divider of 8 (TCK 0.375 MHz): what the Pico PIO emulator is tested with (PioJtagTapPioTb)
$(eval $(call loadFrameAs,JtagSlowLoad,Jtag,$(subst --clkDiv 2,--clkDiv 8,$(jtagLoadArgs))))
# UART through the loadable engine: the receiver and the transmitter load frames (settings in Tools/PioUart.py) and the bytes the testbench sends
uartRxLoadArgs := --clkDiv $(uartClkDiv) --inBase 0 --jmpPin 0 --inShift right --pinsDirInit 0x0
uartTxLoadArgs := --clkDiv $(uartClkDiv) --setBase 1 --setCount 1 --outBase 1 --outCount 1 --outShift right --pinsOutInit 0x2 --pinsDirInit 0x2
$(eval $(call loadFrame,UartRx,$(uartRxLoadArgs)))
$(eval $(call loadFrame,UartTx,$(uartTxLoadArgs)))
$(eval $(call scriptFrames,Uart_tx.hex Uart_tx1.hex,Tools/PioUart.py,python3 Tools/PioUart.py script --dry-run $$(frameDir)/Uart_))
# the same programs for engine 1 (the full-duplex part of PioUartTb: a transmitter on one engine and a receiver on the other)
$(eval $(call loadFrameAs,UartTxLoad1,UartTx,$(uartTxLoadArgs) --engine 1))
$(eval $(call loadFrameAs,UartRxLoad1,UartRx,$(uartRxLoadArgs) --engine 1))
ifneq ($(target)-$(asicUsb),asic-)
# USB low-speed host: the load frame (settings in Tools/PioUsb.py) and the script the testbench replays (Usb_<n>.hex, Usb_rx.txt, Usb_exp.txt)
usbLoadArgs := --clkDiv $(usbClkDiv) --inBase 1 --jmpPin 1 --outBase 1 --outCount 2 --setBase 1 --setCount 2 \
               --inShift right --outShift right --autoPush 32 --pinsOutInit 0x4 --pinsDirInit 0x0
$(eval $(call loadFrame,UsbHost,$(usbLoadArgs)))
$(eval $(call scriptFrames,Usb_rx.txt Usb_exp.txt,Tools/PioUsb.py Tools/UsbDeviceModel.py,python3 Tools/PioUsb.py script --dry-run $$(frameDir)/Usb_))
# USB low-speed transmitter with NRZI and bit stuffing in the PIO program (UsbHostNrzi.pio; settings in Tools/PioUsbNrzi.py): the load frame, the data frames of the packets and the symbols they must make
usbNrziLoadArgs := --clkDiv $(usbClkDiv) --inBase 1 --outBase 1 --outCount 2 --setBase 1 --setCount 2 \
                   --inShift right --outShift right --autoPull 8 --pinsOutInit 0x4 --pinsDirInit 0x0
$(eval $(call loadFrame,UsbHostNrzi,$(usbNrziLoadArgs)))
$(eval $(call scriptFrames,$(foreach i,0 1 2 3,UsbNrzi_$(i).hex) UsbNrzi_exp.txt UsbNrzi_frames.txt,Tools/PioUsbNrzi.py Tools/PioUsb.py,python3 Tools/PioUsbNrzi.py script --dry-run $$(frameDir)/UsbNrzi_))
# the same transmitter with the CRC16 of a data packet computed by the engine (UsbHostNrziCrc.pio, 43 words, relative jumps, the CRC unit fed by OUT): its load frame and the script of the packets
usbCrcLoadArgs := $(usbNrziLoadArgs) --crcWidth 16 --crcPoly 0xA001 --crcInit 0xFFFF --crcXorOut 0xFFFF --crcResidue 0xB001 --crcReflected --crcFeed out
$(eval $(call loadFrame,UsbHostNrziCrc,$(usbCrcLoadArgs)))
$(eval $(call scriptFrames,$(foreach i,0 1 2 3,UsbCrc_$(i).hex) UsbCrc_exp.txt UsbCrc_frames.txt,Tools/PioUsbNrzi.py Tools/PioUsb.py,python3 Tools/PioUsbNrzi.py script-crc --dry-run $$(frameDir)/UsbCrc_))
# both engines: the transmitter above on engine 0 and the receiver UsbHostRx.pio on engine 1 (they share the IRQ flags): the receiver's load frame and the script of a whole enumeration
usbRxLoadArgs := --engine 1 --clkDiv $(usbClkDiv) --inBase 1 --jmpPin 1 --inShift right --autoPush 32 --pinsOutInit 0x0 --pinsDirInit 0x0
$(eval $(call loadFrame,UsbHostRx,$(usbRxLoadArgs)))
$(eval $(call scriptFrames,UsbTwo_rx.txt UsbTwo_exp.txt,Tools/PioUsbNrzi.py Tools/PioUsb.py Tools/UsbDeviceModel.py,python3 Tools/PioUsbNrzi.py enumerate --dry-run $$(frameDir)/UsbTwo_))
# the same transmitter with the receiver in one engine (UsbHostNrziRx.pio, 42 words, relative jumps): the load frame and the script of a whole enumeration
usbNrziRxLoadArgs := --clkDiv $(usbClkDiv) --inBase 1 --jmpPin 1 --outBase 1 --outCount 2 --setBase 1 --setCount 2 \
                     --inShift right --outShift right --autoPush 32 --autoPull 8 --pinsOutInit 0x4 --pinsDirInit 0x0
$(eval $(call loadFrame,UsbHostNrziRx,$(usbNrziRxLoadArgs)))
$(eval $(call scriptFrames,UsbNrziRx_rx.txt UsbNrziRx_exp.txt,Tools/PioUsbNrzi.py Tools/PioUsb.py Tools/UsbDeviceModel.py,python3 Tools/PioUsbNrzi.py enumerate-one --dry-run $$(frameDir)/UsbNrziRx_))
endif
# the CRC unit and XOR over the UART link: the script of Tools/CrcHwCheck.py (the same run as on the board) and the words the reference model predicts
$(eval $(call scriptFrames,CrcHw_manifest.txt CrcHw_exp.txt,$(pioTool) Tools/CrcHwCheck.py Tools/PioCrcModel.py Pico/src/PioPrograms/CrcOffload.pio Pico/src/PioPrograms/XorProbe.pio,python3 Tools/CrcHwCheck.py script --dry-run $$(frameDir)/CrcHw_))

# 10BASE-T: the transmit MAC on engine 0 and the receive MAC on engine 1 (settings in Tools/PioEthernet.py), the frames' words
# and the go (an IRQ frame). On the ASIC target the frames are short (the chip's receive FIFO holds 47 bytes of a frame)
ethMacTXLoadArgs := --clkDiv 1 --inBase 13 --outBase 8 --outCount 4 --sideBase 12 --outShift right --autoPull 32 --pinsOutInit 0x0 --pinsDirInit 0x1F00
ethMacRXLoadArgs := --engine 1 --clkDiv 1 --inBase 14 --jmpPin 18 --inShift right --pinsDirInit 0x0
$(eval $(call loadFrame,EthMacTX,$(ethMacTXLoadArgs)))
$(eval $(call loadFrame,EthMacRX,$(ethMacRXLoadArgs)))
$(eval $(call scriptFrames,$(foreach i,0 1 2,Eth_$(i).hex) Eth_go.hex Eth_go1.hex Eth_frames.txt,Tools/PioEthernet.py,python3 Tools/PioEthernet.py script --dry-run $$(frameDir)/Eth_))
ifneq ($(target),asic)
# the recorder of PioLoadTopRMII (EthRecorder): its reader on engine 1 (settings in Tools/EthRecorder.py) and the trigger words
ethRecReadLoadArgs := --engine 1 --clkDiv 1 --inBase 21 --jmpPin 30 --setBase 6 --setCount 1 --sideBase 5 --outBase 5 --outCount 3 --inShift right --autoPush 32 --outShift right --pinsOutInit 0x0 --pinsDirInit 0xE0
$(eval $(call loadFrame,EthRecRead,$(ethRecReadLoadArgs)))
$(eval $(call scriptFrames,Rec_tx.hex Rec_rx.hex,Tools/EthRecorder.py,python3 Tools/EthRecorder.py script --dry-run $$(frameDir)/Rec_))
endif

# every frame of this target; the ASIC's through a sub-make (target=asic writes Build/FramesAsic)
.PHONY: frames asicFrames
frames: $(loaderFrames)
asicFrames:
	$(MAKE) --no-print-directory target=asic frames

# Lint: Verilator on the hand-written synthesisable sources (not the testbenches), one run per top level: with all three in one
# run, Verilator 5.046-5.055 gave the FPGA tops' 512-word PioFifo the 2-bit address of the ASIC's 4-word one (WIDTHEXPAND) once
# the ASIC's PROG_SRAM was on. A new top level goes into lintTops. The SRAM macros are black boxes (Asic/, as LibreLane's linter).
.PHONY: lint
lintSrc      := $(svIfaces) $(svSrc) Asic/RM_IHPSG13_1P_64x16_c2.vh Asic/RM_IHPSG13_2P_64x32_c2.vh
lintTops     := tt_um_pioEmulator PioLoadTop PioLoadTopRMII
lint:
	$(foreach t,$(lintTops),verilator --lint-only -Wall -fno-gate -Wno-DECLFILENAME --top-module $(t) Fpga/Lint/Lint.vlt $(lintSrc) &&) true

# Formal: SymbiYosys (from the oss-cad-suite, with its yosys-slang frontend) on Formal/<Name>.sby, one run per task, results in
# Build/Formal/. Each entry is <Name>:<task>. Three slow tasks are left out (run them by hand, see the README):
# PioProgSram:bmc (about 35 minutes) and HostLink:deep (about 20 minutes), whose checkers' unbounded proofs are in, and
# EthernetLoop:cover (about 20 minutes; the bmc's latency assertions already make every frame come through).
.PHONY: formal
formalTasks := PioFifo:d2 PioFifo:d4 PioFifo:d8 PioFifo:bram PioFifo:prove4 PioFifo:prove8 PioFifo:proveBram PioFifo:cover \
               PioFifo:s4 PioFifo:proveS4 PioFifo:proveS8 PioFifo:coverS \
               PioClockDivider:prove PioClockDivider:bmc PioClockDivider:cover \
               $(foreach t,op0 op1 op2 op3 op4 op5 op6 op7 rel1 rel6 idle,PioExecute:$(t)) \
               PioProgSram:prove PioProgSram:cover \
               HostLink:prove HostLink:bmc HostLink:cover \
               HostTx:prove HostTx:proveAsic HostTx:bmc HostTx:cover HostTx:uart HostTx:uart2 HostTx:uart3 HostTx:uartCover \
               EthernetLoop:bmc
# The SRAM macro's behavioural model without `celldefine (read_slang keeps a cell's boundary, so the miter could not look inside it).
formalSram := $(addprefix $(buildDir)/Formal/Sram/,RM_IHPSG13_1P_64x16_c2.v RM_IHPSG13_1P_core_behavioral.v)
$(buildDir)/Formal/Sram/%.v: Fpga/Sim/IhpSram/%.v
	@mkdir -p $(dir $@)
	@sed '/`celldefine\|`endcelldefine/d' $< > $@
formal: $(wildcard Formal/*.sby Formal/*.sv) $(svIfaces) $(wildcard src/Pio/*.sv) $(wildcard src/Ethernet/*.sv) $(formalSram)
	@mkdir -p $(buildDir)/Formal
	@for entry in $(formalTasks); do \
	    name=$${entry%:*}; task=$${entry#*:}; echo "== formal $$name $$task"; \
	    (cd Formal && $(fpgaEnv) sby -f -d ../$(buildDir)/Formal/$${name}_$$task $$name.sby $$task) > $(buildDir)/Formal/$${name}_$$task.log 2>&1 \
	        && echo "   PASS" || { echo "   FAIL (see $(buildDir)/Formal/$${name}_$$task.log)"; exit 1; }; \
	done

# Equivalence check (EQY), an unbounded proof over every flip-flop; it links the SystemVerilog in src/ to the cells on the chip:
#   formalNetlist  a GDS run's src/ (the files in its info.yaml, through yosys-slang) against the routed gate-level netlist it produced (Formal/AsicNetlist.eqy),
#                  cells from the PDK's Liberty file. GDS_DIR is the unpacked tt_submission artifact: make gdsNetlist fetches the one of the latest
#                  successful gds workflow run into $(buildDir)/Gds/<commit> and points $(buildDir)/Gds/latest at it.
# The netlist is only as current as the GDS run: after a change to src/, run the gds workflow again before make formalNetlist.
#   asicSynth      the gds workflow's flow up to and including synthesis, locally (~1 minute; Tools/AsicSynth.sh: the same
#                  tt-support-tools and LibreLane version as CI, yosys 0.71 from PyPI instead of LibreLane's container image,
#                  the PDK in PDK_ROOT), after make asicSrc, into $(buildDir)/Gds/local in the artifact's layout. The synth
#                  workflow runs the same script with the container on every push, on through CTS and global routing
#                  (LIBRELANE_TO=OpenROAD.GlobalRouting), and uploads the last completed step's netlist (synth_netlist)
#   formalSynth    formalNetlist on that netlist: the current src/ against what synthesis makes of it, without a GDS run
.PHONY: formalNetlist gdsNetlist asicSynth formalSynth
eqyJobs  ?= $(shell nproc)
netlistRun ?= AsicNetlist
PDK_ROOT ?= $(HOME)/.ciel
GDS_DIR  ?= $(buildDir)/Gds/latest
LIBERTY  ?= $(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib/sg13cmos5l_stdcell_typ_1p20V_25C.lib
formalNetlist: Formal/AsicNetlist.eqy Formal/FsmStateSanitize.v
	@test -f $(GDS_DIR)/tt_submission/tt_um_pioEmulator.v || { echo "no netlist in $(GDS_DIR): make gdsNetlist"; exit 1; }
	@mkdir -p $(buildDir)/Formal
	@gdsSrc=$$(sed -n 's/^    - "\(.*\.sv\)"$$/\1/p' $(GDS_DIR)/info.yaml | sed 's#^#$(abspath $(GDS_DIR))/src/#' | tr '\n' ' '); \
	    test -n "$$gdsSrc" || { echo "no source_files in $(GDS_DIR)/info.yaml"; exit 1; }; \
	    sed "s#@GDS_DIR@#$(abspath $(GDS_DIR))#g; s#@GDS_SRC@#$$gdsSrc#g; s#@LIBERTY@#$(LIBERTY)#g; s#@FORMAL_DIR@#$(abspath Formal)#g" \
	        Formal/AsicNetlist.eqy > $(buildDir)/Formal/$(netlistRun).eqy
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
# the unit tests of the host tools (Tools/*Test.py) and of the Pico's protocol cores (Rust, built on their own with rustc --test)
pyTests   := PioFrame PioCrcModel PioToHexExtension PioToHex PioLink PioI2c PioPs2 Ps2PicoCheck PioSwd PioJtag PioUart PioUsb \
             PioUsbNrzi UsbTwoPicoCheck CrcHwCheck UsbPicoCheck UartPicoCheck JtagPicoCheck JtagDueCheck SwdTargetCheck \
             SwdCapture SwdPicoCheck SpiPicoCheck PioEthernet EthRecorder
rustTests := UsbDeviceCore UartFrames JtagTapCore SwdTargetCore
define pyTest
	python3 Tools/$(1)Test.py

endef
define rustTest
	rustc --edition 2021 --test Pico/src/$(1).rs -o $(buildDir)/$(1)Test && $(buildDir)/$(1)Test

endef
toolsTest: $(frameDir)/Usb_rx.txt
	$(foreach t,$(pyTests),$(call pyTest,$(t)))
	$(foreach t,$(rustTests),$(call rustTest,$(t)))

# One entry per testbench: top_<Tb> is its SystemVerilog top level and src_<Tb> the sources of the
# build: the .cpp, the Dut wrapper and the design (the C++ headers of Fpga/Sim are dependencies of every build).
unitTbs      := HostUartRxTb HostUartTxTb ProgramLoaderTb DataPushTb HostResponderTb
# the testbenches over the UART link that are built a second time with the program memories in the SRAM macro (<Name>SramTb)
linkTbs      := PioAsicTb PioLoadTb PioI2cTb PioPs2Tb PioSwdTb PioJtagTb PioJtagTapPioTb PioSwdTargetPioTb PioUartTb PioUsbTb \
                PioUsbNrziTb PioUsbTwoTb PioUsbCrcTb PioUsbNrziRxTb PioCrcHwTb
fifoDepths   := 2 8 64 512
# the protocol testbenches again at the ASIC's settings (<Name>AsicTb): PioLoadCore as tt_um_pioEmulator builds it (asicParam
# above: clock, FIFOs, data frames, SRAM macros) and the frames of the ASIC target (Build/FramesAsic, make asicFrames). The USB
# ones only if the ASIC's FIFOs hold a USB packet (asicUsb). 10BASE-T is not among them: its PHY is not on the chip.
asicTbs      := PioLoadTb PioI2cTb PioPs2Tb PioSwdTb PioJtagTb PioUartTb PioCrcHwTb \
                $(if $(asicUsb),PioUsbTb PioUsbNrziTb PioUsbTwoTb PioUsbCrcTb PioUsbNrziRxTb)
# the 10BASE-T PHY at 120 MHz (src/Ethernet): plain ports, so the module is the top level
ethernetTbs  := EthernetTXTb EthernetRXTb EthernetRecordingTb
tbName       := $(unitTbs) $(linkTbs) $(foreach d,$(fifoDepths),PioFifoD$(d)Tb) PioFifoSramTb PioLoadTopTb PioLoadTopEthernetTb PioLoadTopRMIITb PioAsicEthernetTb $(linkTbs:Tb=SramTb) $(asicTbs:Tb=AsicTb) $(ethernetTbs)
# built but not run by loaderSim: the PHY at 60 MHz (Fpga/Ethernet/TODO.md, the ASIC), run by hand: make phy60Sim
phy60Tbs     := EthernetRX60Tb EthernetRecording60Tb PioLoadTopEthernet60Tb
cppTbName    := $(tbName) $(engineTbName) $(phy60Tbs)
# the units of the host link: <Name>Dut.sv around the modules given
unitTb = $(eval top_$(1) := $(1:Tb=Dut))$(eval src_$(1) := Fpga/Sim/$(1).cpp Fpga/Sim/$(1:Tb=Dut).sv $(addprefix src/Pio/,$(2)))
$(call unitTb,HostUartRxTb,HostUartRx.sv)
$(call unitTb,HostUartTxTb,HostUartTx.sv)
$(call unitTb,ProgramLoaderTb,FrameParser.sv ProgramLoader.sv PioConfigRegs.sv PioProgramRam.sv)
$(call unitTb,DataPushTb,FrameParser.sv ProgramLoader.sv DataPush.sv)
$(call unitTb,HostResponderTb,HostResponder.sv)
# the protocol testbenches: PioLoadCoreDut with the pads of the protocol (N_PADS, PULL_DOWN), the device in C++
define loadCoreTb
top_$(1) := PioLoadCoreDut
src_$(1) := Fpga/Sim/$(1).cpp Fpga/Sim/PioLoadCoreDut.sv $$(pioEngineSv)
vlx_$(1) := $(2)
endef
$(eval $(call loadCoreTb,PioLoadTb,-GN_PADS=3 -GPULL_DOWN=7 -GFIFO_DEPTH=8 -GMAX_FRAME_WORDS=8))     # SPI: MOSI 0, SCK 1, MISO 2; the old sizes: this testbench checks the "TX FIFO full" status at 8 words
$(eval $(call loadCoreTb,PioI2cTb,-GN_PADS=2))                  # SDA 0, SCL 1
$(eval $(call loadCoreTb,PioPs2Tb,-GN_PADS=2))                  # CLK 0, DATA 1
$(eval $(call loadCoreTb,PioSwdTb,-GN_PADS=2))                  # SWCLK 0, SWDIO 1
$(eval $(call loadCoreTb,PioJtagTb,-GN_PADS=4))                 # TCK 0, TDI 1, TMS 2, TDO 3
$(eval $(call loadCoreTb,PioUartTb,-GN_PADS=2))                 # the FPGA's RX 0 and TX 1
$(foreach t,PioUsbTb PioUsbNrziTb PioUsbTwoTb PioUsbCrcTb PioUsbNrziRxTb PioCrcHwTb,$(eval $(call loadCoreTb,$(t),-GN_PADS=3 -GPULL_DOWN=3)))     # USB, see UsbBench.h
src_PioUsbCrcTb := Fpga/Sim/PioUsbNrziTb.cpp Fpga/Sim/PioLoadCoreDut.sv $(pioEngineSv)     # PioUsbNrziTb's checks on the CRC program
vlx_PioUsbCrcTb += -CFLAGS -DUSB_CRC
# the Pico's PIO emulators against the master: a PioBlock with the Pico's program beside PioLoadCoreDut
define picoTargetTb
top_$(1) := PioPicoTargetDut
src_$(1) := Fpga/Sim/$(1).cpp Fpga/Sim/PioPicoTargetDut.sv Fpga/Sim/PioLoadCoreDut.sv $$(pioEngineSv)
vlx_$(1) := $(3)
dep_$(1) := $$(buildDir)/$(2).hex $$(buildDir)/$(2).json
endef
$(eval $(call picoTargetTb,PioJtagTapPioTb,JtagTap,-GN_PADS=4 -GPUSH_THRESH=2))      # TCK 0, TDI 1, TMS 2, TDO 3
$(eval $(call picoTargetTb,PioSwdTargetPioTb,SwdTarget,-GN_PADS=2 -GPUSH_THRESH=1))  # SWCLK 0, SWDIO 1
# PioFifo has plain ports, so it is the top level itself, built once per depth (-G sets the parameter, -DFIFO_DEPTH tells the .cpp)
define fifoTb
top_PioFifoD$(1)Tb := PioFifo
src_PioFifoD$(1)Tb := Fpga/Sim/PioFifoTb.cpp src/Pio/PioFifo.sv
vlx_PioFifoD$(1)Tb := -GDEPTH=$(1) -CFLAGS -DFIFO_DEPTH=$(1)
endef
$(foreach d,$(fifoDepths),$(eval $(call fifoTb,$(d))))
# and once on the ASIC's memory: 64 words in the dual-port SRAM macro's model (FIFO_SRAM)
top_PioFifoSramTb := PioFifo
src_PioFifoSramTb  = Fpga/Sim/PioFifoTb.cpp src/Pio/PioFifo.sv $(sramTbSrc)
vlx_PioFifoSramTb := -GDEPTH=64 -GSRAM=1 -DFUNCTIONAL -CFLAGS -DFIFO_DEPTH=64
sramTbSrc    := $(wildcard Fpga/Sim/IhpSram/*.v)
top_PioAsicTb        := PioAsicDut
src_PioAsicTb        := Fpga/Sim/PioAsicTb.cpp Fpga/Sim/PioAsicDut.sv $(asicTopSv) $(wildcard src/Ethernet/*.sv) $(pioEngineSv) $(sramTbSrc)
vlx_PioAsicTb        := -DFUNCTIONAL -CFLAGS -DUART_BAUD=$(asicBaud)                # the SRAM macro model without the timing checks
# The same testbenches again with the program memories in the SRAM macro (PROG_SRAM=1, the ASIC's): protocol programs through the one-clock-late read
$(foreach t,$(linkTbs),$(eval top_$(t:Tb=SramTb) := $(top_$(t)))$(eval src_$(t:Tb=SramTb) := $(src_$(t)) $(sramTbSrc))$(eval vlx_$(t:Tb=SramTb) := $(vlx_$(t)) -GPROG_SRAM=1 -DFUNCTIONAL)$(eval dep_$(t:Tb=SramTb) := $(dep_$(t))))
$(foreach t,$(asicTbs),$(eval top_$(t:Tb=AsicTb) := $(top_$(t)))$(eval src_$(t:Tb=AsicTb) := $(src_$(t)) $(sramTbSrc))$(eval vlx_$(t:Tb=AsicTb) := $(vlx_$(t)) -GPROG_SRAM=$(asicProgSram) -DFUNCTIONAL -GCLK_HZ=$(asicClkHz) -GBAUD=$(asicBaud) -CFLAGS -DUART_BAUD=$(asicBaud) -GFIFO_DEPTH=$(asicFifoDepth) -GMAX_FRAME_WORDS=$(asicFrameWords) -GFIFO_SRAM=$(asicFifoSram) -GRX_FIFO_DEPTH=$(asicRxFifoDepth) -GRX_FIFO_SRAM=$(asicRxFifoSram) -CFLAGS -DASIC_TARGET -CFLAGS -DASIC_FRAME_WORDS=$(asicFrameWords) -CFLAGS -DASIC_FIFO_DEPTH=$(asicFifoDepth))$(eval dep_$(t:Tb=AsicTb) := $(dep_$(t)) src/PioAsicTop.sv))
top_EthernetTXTb     := EthernetTX
src_EthernetTXTb     := Fpga/Sim/EthernetTXTb.cpp $(addprefix src/Ethernet/,ManchesterTX.sv NLPGen.sv TXDriver.sv EthernetTX.sv)
top_EthernetRXTb     := EthernetRX
src_EthernetRXTb     := Fpga/Sim/EthernetRXTb.cpp $(addprefix src/Ethernet/,PairInput.sv ManchesterRX.sv MIIRXAlign.sv EthernetRX.sv)
# the same receiver at 60 MHz, 6 clocks a bit (the ASIC); ManchesterRX's WINDOW and ACQUIRE_ERROR in clocks, MIIRXAlign's
# RX_CLK timing halved with the clock
phy60Window         ?= 3
phy60WindowEarly    ?= 3
phy60AcquireError   ?= 2
phy60Fraction       ?= 64
phy60LoopDivide     ?= 16
top_EthernetRX60Tb   := EthernetRX
src_EthernetRX60Tb   := $(src_EthernetRXTb)
vlx_EthernetRX60Tb   := -GHALF_SAMPLES=1 -GCLOCKS_PER_BIT=6 -GWINDOW=$(phy60Window) -GWINDOW_EARLY=$(phy60WindowEarly) -GACQUIRE_ERROR=$(phy60AcquireError) -GFRACTION=$(phy60Fraction) -GLOOP_DIVIDE=$(phy60LoopDivide) -GHIGH_CLOCKS=10 -GMIN_PERIOD=20 -CFLAGS -DCLK_MHZ=60
.PHONY: phy60Sim
# the board top level with the PHY at 60 MHz (PioLoadTop built with PHY_CLOCK_MHZ=60), as PioLoadTopEthernetTb: both frames on
# the line and back through the receiver (Build/EthernetRxWords.txt is rewritten: run make sim after it to get the 120 MHz file back)
top_PioLoadTopEthernet60Tb := PioLoadTopEthernetDut
src_PioLoadTopEthernet60Tb  = $(src_PioLoadTopEthernetTb)
vlx_PioLoadTopEthernet60Tb := -DSIM_CLOCK_120 -DPHY_CLOCK_MHZ=60 -CFLAGS -DPHY_MHZ=60
# the same recordings of real lines as EthernetRecordingTb, into the 60 MHz receiver, and the 60 MHz transmitter's frames compared with them
top_EthernetRecording60Tb := EthernetRecordingDut
src_EthernetRecording60Tb  = $(src_EthernetRecordingTb)
vlx_EthernetRecording60Tb := -GHALF_SAMPLES=1 -GCLOCKS_PER_BIT=6 -GWINDOW=$(phy60Window) -GWINDOW_EARLY=$(phy60WindowEarly) -GACQUIRE_ERROR=$(phy60AcquireError) -GFRACTION=$(phy60Fraction) -GLOOP_DIVIDE=$(phy60LoopDivide) -GHIGH_CLOCKS=10 -GMIN_PERIOD=20 -GPHY_MHZ=60 -CFLAGS -DPHY_MHZ=60
phy60Sim: $(simDir)/EthernetRX60Tb/VEthernetRX60Tb $(simDir)/EthernetRecording60Tb/VEthernetRecording60Tb $(simDir)/PioLoadTopEthernet60Tb/VPioLoadTopEthernet60Tb $(buildDir)/EthernetRecording/Manifest.txt $(loaderFrames)
	$(simDir)/PioLoadTopEthernet60Tb/VPioLoadTopEthernet60Tb
	$(simDir)/EthernetRX60Tb/VEthernetRX60Tb +sweep
	mkdir -p $(buildDir)/EthernetRecording60
	$(simDir)/EthernetRecording60Tb/VEthernetRecording60Tb +sweep +outdir=$(buildDir)/EthernetRecording60
	for r in $(recordingTX); do python3 Tools/EthRecorder.py compare --file Fpga/Ethernet/Recordings/$$r.txt --ours $(buildDir)/EthernetRecording60/$${r}Ours.txt || exit 1; done
# our PHY against the recordings of a real line (Fpga/Ethernet/Recordings): the receiver must give each recording's frame,
# as recorded and stretched to +-200 ppm; the transmitter's pads for the same frames go to Build/EthernetRecording/*Ours.txt,
# which EthRecorder.py compare checks against the RTL8201F's (in loaderSim)
top_EthernetRecordingTb := EthernetRecordingDut
src_EthernetRecordingTb := Fpga/Sim/EthernetRecordingTb.cpp Fpga/Sim/EthernetRecordingDut.sv $(addprefix src/Ethernet/,PairInput.sv ManchesterRX.sv MIIRXAlign.sv EthernetRX.sv ManchesterTX.sv NLPGen.sv TXDriver.sv EthernetTX.sv)
recordings   := $(wildcard Fpga/Ethernet/Recordings/*.txt)
recordingTX  := $(notdir $(basename $(filter Fpga/Ethernet/Recordings/TX%,$(recordings))))
$(buildDir)/EthernetRecording/Manifest.txt: $(recordings) Tools/EthRecorder.py
	python3 Tools/EthRecorder.py manifest --out $@ $(recordings)

top_PioLoadTopTb     := PioLoadTopDut
src_PioLoadTopTb     := Fpga/Sim/PioLoadTopTb.cpp Fpga/Sim/PioLoadTopDut.sv Fpga/PioLoadTop.sv $(pioEngineSv) $(ethernetSv)
# the board top level with the PHY at its own 120 MHz (EthernetPLL's simulation clock, SIM_CLOCK_120), the pair looped back:
# EthMacTX sends frames and EthMacRX gets them back (the RX words go to Build/EthernetRxWords.txt, which PioEthernet.py decodes)
# the ASIC top level with the PHY on and the pair looped back: the same frames (short ones, Build/FramesAsic) out and back; the
# MII between the 60 MHz PHY and the 30 MHz core (Build/EthernetAsicRxWords.txt for PioEthernet.py decode)
top_PioAsicEthernetTb := PioAsicEthernetDut
src_PioAsicEthernetTb := Fpga/Sim/PioAsicEthernetTb.cpp Fpga/Sim/PioAsicEthernetDut.sv $(asicTopSv) $(wildcard src/Ethernet/*.sv) $(pioEngineSv) $(sramTbSrc)
vlx_PioAsicEthernetTb := -DFUNCTIONAL -CFLAGS -DUART_BAUD=$(asicBaud) -CFLAGS -DASIC_TARGET -CFLAGS -DPHY_MHZ=60
top_PioLoadTopEthernetTb := PioLoadTopEthernetDut
src_PioLoadTopEthernetTb := Fpga/Sim/PioLoadTopEthernetTb.cpp Fpga/Sim/PioLoadTopEthernetDut.sv Fpga/PioLoadTop.sv $(pioEngineSv) $(ethernetSv)
vlx_PioLoadTopEthernetTb := -DSIM_CLOCK_120
# the board top level with the Dock's RTL8201F (PioLoadTopRMII) against a model of that PHY's MDIO and RMII: the same MACs
# and frames, sent back by the model (the RX words go to Build/EthernetRMIIRxWords.txt); then two recordings of
# EthRecorder (Build/RecordingTX.txt, RecordingRX.txt), which EthRecorder.py decode checks
top_PioLoadTopRMIITb := PioLoadTopRMIIDut
src_PioLoadTopRMIITb := Fpga/Sim/PioLoadTopRMIITb.cpp Fpga/Sim/PioLoadTopRMIIDut.sv Fpga/PioLoadTopRMII.sv $(pioEngineSv) $(ethernetSv)
vlx_PioLoadTopRMIITb := -DSIM_CLOCK_120
# the engine tests: PioBlockDut with 18 blocks (the Slot enum of PioEngineTb.cpp: SM_ID 1 for FE = 7 and SHARE1 = 10,
# FIFOs of 16 words for the CRC blocks 11 to 15); the testbench writes the programs (Build/<Name>.hex and .json)
engineSlotsSmIds  := 64'h104000
engineSlotsFifos  := 128'h22222222222222224444422222222222
top_PioEngineTb      := PioBlockDut
src_PioEngineTb      := Fpga/Sim/PioEngineTb.cpp Fpga/Sim/PioBlockDut.sv $(pioEngineSv)
vlx_PioEngineTb      := -GN_BLOCKS=18 -GSM_IDS="$(engineSlotsSmIds)" -GFIFO_LOG2="$(engineSlotsFifos)"
dep_PioEngineTb      := $(pioPrograms)

$(frameDir)/AsicBlink.hex $(frameDir)/AsicBlinkBad.hex $(frameDir)/AsicPin.hex $(frameDir)/AsicDataFull.hex $(frameDir)/AsicDataLong.hex &: Tools/AsicFrames.py Tools/PioFrame.py src/PioAsicTop.sv
	python3 Tools/AsicFrames.py $(frameDir)

loaderSim: asicFrames $(frameDir)/AsicBlink.hex $(foreach t,$(tbName),$(simDir)/$(t)/V$(t)) $(loaderFrames) $(buildDir)/EthernetRecording/Manifest.txt
	$(foreach t,$(tbName),$(call vlRun,$(t)))
	python3 Tools/PioEthernet.py decode --file $(buildDir)/EthernetRxWords.txt --expect 2
	python3 Tools/PioEthernet.py decode --file $(buildDir)/EthernetRMIIRxWords.txt --expect 2
	python3 Tools/PioEthernet.py decode --file $(buildDir)/EthernetAsicRxWords.txt --expect 2
	python3 Tools/EthRecorder.py decode --file $(buildDir)/RecordingTX.txt --check tx
	python3 Tools/EthRecorder.py decode --file $(buildDir)/RecordingRX.txt --check rx
	for r in $(recordingTX); do python3 Tools/EthRecorder.py compare --file Fpga/Ethernet/Recordings/$$r.txt --ours $(buildDir)/EthernetRecording/$${r}Ours.txt || exit 1; done
	python3 Tools/SwdCapture.py --file $(buildDir)/SwdCapture.txt | grep -q "the target answered: 4 OK acknowledge(s), 1 WAIT, 0 FAULT" && echo "PASS: SwdCapture decodes the testbench's SWD waveform"

# a C++ testbench, one rule per executable: Verilator makes the model and builds it with the .cpp
# into V<Tb>; a change in any source (or the assembled programs it reads, dep_<Tb>) rebuilds it
define cppTbRule
$$(simDir)/$(1)/V$(1): $$(src_$(1)) $$(dep_$(1)) $$(svIfaces) $$(wildcard Fpga/Sim/*.h)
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

# ---- the same engines with our PHY at 60 MHz, 6 clocks a bit (the ASIC's PHY clock; Fpga/Ethernet/TODO.md, step 2) -> Build/Phy60/PioLoadTop.fs
# (its own build directory, so the 120 MHz bitstream stays; the rPLL makes 27 * 20 / 9 = 60 MHz, Fpga/PioLoadTop60.sdc checks it)
.PHONY: phy60Top phy60TopProg
phy60Top:
	$(MAKE) top=PioLoadTop buildDir=Build/Phy60 sdc=Fpga/PioLoadTop60.sdc verilogFlags=-DPHY_CLOCK_MHZ=60
phy60TopProg:
	$(MAKE) top=PioLoadTop buildDir=Build/Phy60 sdc=Fpga/PioLoadTop60.sdc verilogFlags=-DPHY_CLOCK_MHZ=60 prog

# ---- the host link at 3 Mbaud (9 clocks a bit at 27 MHz, exact; docs/Site/HostLink.md) -> Build/FastUart/PioLoadTop.fs; the host tools take
# the rate from PIO_BAUD (Tools/PioFrame.py LINK_BAUD): PIO_BAUD=3000000 python3 Tools/PioLoad.py ...
.PHONY: fastUartTop fastUartTopProg
fastUartTop:
	$(MAKE) top=PioLoadTop buildDir=Build/FastUart verilogFlags=-DUART_BAUD=3000000
fastUartTopProg:
	$(MAKE) top=PioLoadTop buildDir=Build/FastUart verilogFlags=-DUART_BAUD=3000000 prog

# ---- the same engines with the Dock's RTL8201F (Fpga/PioLoadTopRMII.sv, .cst, .sdc) instead of our own PHY ----
.PHONY: rmiiTop rmiiTopProg rmiiTopFlash
rmiiTop:
	$(MAKE) top=PioLoadTopRMII
rmiiTopProg:
	$(MAKE) top=PioLoadTopRMII prog
rmiiTopFlash:
	$(MAKE) top=PioLoadTopRMII flash

# Documentation website: docs/Site/*.md (Markdown, with code snippets taken from the sources) -> Site/*.html.
# The built pages are not committed (.gitignore); the site workflow builds them on every push.
# The Markdown renderer lives in its own venv (Build/DocSite/venv), made on first use.
docVenv := Build/DocSite/venv
$(docVenv)/.installed: Tools/SiteRequirements.txt          # reinstalls when the pinned packages change
	python3 -m venv $(docVenv)
	$(docVenv)/bin/pip install -q --disable-pip-version-check -r $<
	touch $@
.PHONY: docSite
docSite: $(docVenv)/.installed
	$(docVenv)/bin/python Tools/BuildSite.py

# The timing diagrams of the website are made from the simulation: the script builds the
# testbenches with Verilator (tracing on) and reads their waveforms. It needs the assembled programs
# and the frame files the testbenches read. The result, docs/Site/Figures/, is committed, so
# docSite does not need this.
figureSrc := $(pioPrograms) $(loaderFrames)
.PHONY: timingFigures timingCheck
timingFigures: $(figureSrc)
	python3 Tools/PioTimingFigures.py

# Fails when the committed timing diagrams no longer match what the simulation gives
# (for example after a change to the RTL or to a program).
timingCheck: $(figureSrc)
	python3 Tools/PioTimingFigures.py --check

# ---------------------------------------------------------------- Tiny Tapeout ASIC
# The Tiny Tapeout flow reads the files that `source_files` in info.yaml lists (paths under src/); LibreLane synthesises them with
# yosys-slang (USE_SLANG in src/config.json). make asicSrc writes that list (Tools/AsicSources.py) in the order the tools need. The top
# level comes first: tt_tool.py reads the design's ports from the first file alone with read_verilog -sv, which parses PioAsicTop.sv but
# not the interfaces or the packages. Then the order LibreLane's linter (Verilator) needs: a package before its users (PioIsaPkg before
# PioStatePkg, which imports it: the names sort that way), then the interfaces and the modules. Run it after adding, removing or
# renaming a file of the ASIC design; asicSrcCheck fails when info.yaml is not what make asicSrc would write (the fpga workflow's sim
# job runs it after lint). make asicTest runs the cocotb test of the RTL (test/Makefile reads the files info.yaml lists).
asicSv     := $(asicTopSv) $(sort $(filter %Pkg.sv,$(svIfaces))) $(sort $(filter-out %Pkg.sv,$(svIfaces))) \
              $(sort $(filter-out %/PioPads.sv,$(pioEngineSv))) $(sort $(wildcard src/Ethernet/*.sv))   # the pad cells are for the FPGA
.PHONY: asicSrc asicSrcCheck asicTest
asicSrc:
	@python3 -I Tools/AsicSources.py src info.yaml $(asicSv)
asicSrcCheck: asicSrc
	@git diff --exit-code --stat -- info.yaml || { echo "info.yaml is out of date: run make asicSrc and commit the result"; exit 1; }
# The test runs as in the test workflow: Python 3.11 (uv fetches it) with test/requirements.txt (cocotb, pytest) in
# $(buildDir)/AsicTest/venv, which comes first on the PATH, and Verilator from the PATH (the oss-cad-suite's, as the workflow); the
# result is checked from results.xml, as there.
asicTestDir := $(abspath $(buildDir))/AsicTest
$(asicTestDir)/venv/.installed: test/requirements.txt
	@test -x $(asicTestDir)/uvVenv/bin/uv || { python3 -m venv $(asicTestDir)/uvVenv && $(asicTestDir)/uvVenv/bin/pip -q install uv; }
	UV_PYTHON_INSTALL_DIR=$(asicTestDir)/python $(asicTestDir)/uvVenv/bin/uv venv -q --allow-existing --python 3.11 $(asicTestDir)/venv
	VIRTUAL_ENV=$(asicTestDir)/venv $(asicTestDir)/uvVenv/bin/uv pip install -q -r test/requirements.txt
	@touch $@
asicTest: asicSrc $(asicTestDir)/venv/.installed
	cd test && PATH=$(asicTestDir)/venv/bin:$$PATH $(MAKE) -B     # cd, not -C: test/Makefile finds its files from $$PWD
	PATH=$(asicTestDir)/venv/bin:$$PATH python -m cocotb_tools.check_results test/results.xml
