# FPGA build for the Tang Primer 20K Dock, plus the Pico side.
#
#   make                  synth + place&route + bitstream  -> Build/ChipFpgaTop.fs: the chip itself (tt_um_pioEmulator) on the Dock, 60 MHz from the 27 MHz oscillator's PLL
#   make prog             load to SRAM        make flash   write to flash
#   make pioHex           assemble the .pio programs only (Build/<Name>.{hex,json})
#   make sim              run every simulation: tool tests, UART loader, PIO engine (Verilator)
#   make loaderSim        UART link testbenches: receiver, transmitter, parser, data path, responder, end to end
#   make lint             Verilator lint of the synthesisable SystemVerilog (src/**/*.sv and Fpga/*.sv)
#   make formal           SymbiYosys proofs in Formal/: FIFO, clock divider, instruction set, SRAM program memory, host link, the 10BASE-T PHY round trip
#   make toolsTest        Python unit tests of the frame builder and the serial link
#   make picoBuild        build the Pico firmware   (make picoFlash to flash)
#   make rmiiTop          the bitstream with the Dock's own Ethernet PHY (RTL8201F, RMII) -> Build/PioLoadTopRMII.fs
#                         rmiiTopProg / rmiiTopFlash load it (make top=PioLoadTopRMII ... is the same)
#   make clean
#   make help             list the main targets
#
# Rules live in Fpga.mk (FPGA flow) and Pio.mk (PIO assembler + Pico).
# Tuning (command line or edit below), e.g.:
#   make pioNames="UartTx UartRx Other"   (each Pico/src/PioPrograms/<Name>.pio)
#   make top=PioLoadTopRMII
#   make src="$(svIfaces) Fpga/ChipFpgaTop.sv $(asicTopSv) $(pioEngineSv) ..."

buildDir     ?= Build
top          ?= ChipFpgaTop
verilogFlags ?= -DFPGA_CLOCK_BUFFER     # src/ClockHalf.sv: clkHalf on a global buffer, as clock-tree synthesis does on the chip
pioNames     ?= UartTx UartRx
cst          ?= Fpga/$(top).cst

.DEFAULT_GOAL := all

# make help: the main targets, one line each (the comments above and beside each rule say more).
define helpText
FPGA (Tang Primer 20K Dock, ChipFpgaTop)
  make                  synth + place and route + bitstream -> Build/ChipFpgaTop.fs
  make synth / pnr      only up to synthesis / place and route
  make prog / flash     load the bitstream to SRAM / write it to flash
  make rmiiTop          the bitstream with the Dock's RMII PHY (rmiiTopProg, rmiiTopFlash)
PIO programs and Pico
  make pioHex           assemble the .pio programs (Build/<Name>.{hex,json})
  make frames           the frame files the testbenches read (Build/Frames)
  make picoBuild        build the Pico firmware (picoFlash to flash it)
Simulation and checks
  make sim              every simulation (Verilator): tool tests, host link, engines, ASIC top, Ethernet
  make loaderSim        the host-link testbenches only
  make engineSim        the engine testbenches only
  make phy60Sim         the 10BASE-T PHY at 60 MHz against recordings of real lines
  make toolsTest        Python unit tests of the host tools
  make lint             Verilator lint of the synthesisable SystemVerilog
Formal
  make formal           SymbiYosys proofs in Formal/ (40 tasks)
  make formalEthernet   the 10BASE-T PHY's round trip (4 long tasks)
  make asicSynth        LibreLane up to synthesis, locally
  make formalSynth      equivalence: RTL against that synthesised netlist
  make gdsNetlist       fetch the routed netlist of the latest gds run
  make formalNetlist    equivalence: RTL against that routed netlist
ASIC (Tiny Tapeout)
  make asicSrc          write the source list into info.yaml (asicSrcCheck checks it)
  make asicTest         the cocotb test of the RTL (test/)
Documentation
  make docSite          build the website from docs/Site
  make timingFigures    redraw its timing diagrams from simulation (timingCheck checks them)
Other
  make clean            remove Build/ (every build output)
  make help             this list
endef
export helpText
.PHONY: help
help:
	@echo "$$helpText"

include Pio.mk

# All hand-written hardware is SystemVerilog. The design both targets share is in src/ (the
# folder Tiny Tapeout reads): src/Interfaces (interfaces and packages), src/Pio (the engines,
# the host link and PioLoadCore) and the ASIC top level (src/PioAsicTop.sv, src/PioAsicPads.sv).
# Fpga/ holds the FPGA's top level (ChipFpgaTop.sv: the chip's own top) and pad cells (PioPads.sv) and the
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
src          ?= $(svIfaces) Fpga/$(top).sv $(asicTopSv) $(pioEngineSv) $(ethernetSv) $(gowinCellsSv)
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
# The frames are made by the tools for the chip (Tools/PioFrame.py: its clock, frame sizes and baud) into Build/Frames.
frameDir     := $(buildDir)/Frames
# The dividers depend on the core clock only, 30 MHz (Tools/PioFrame.py CLOCK_HZ; the tools' unit tests check them)
ps2ClkDiv    := 30                    # 1 us per PIO cycle
uartClkDiv   := 26                    # 115200 baud, 10 PIO cycles a bit: 30 MHz / 1152000 = 26.04 (115385 baud, +0.16 %)
usbClkDiv    := 1                     # USB: 20 PIO cycles a bit, 1.5 Mbit/s
# The ASIC's settings: the defaults of tt_um_pioEmulator's parameters in src/PioAsicTop.sv (Tools/PioFrame.py reads CLK_HZ
# and MAX_FRAME_WORDS from there too), for PioAsicTb, the <Name>SramTb builds and the ASIC target's frames. asicParam(name): the default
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
# With smaller FIFOs or frames the chip cannot run USB: its frames and USB <Name>SramTb builds are left out (asicUsb empty).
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
# the largest data frame: MAX_FRAME_WORDS words (bytes 01, 02, ...)
$(eval $(call dataFrame,DataFull,$(shell python3 -c 'print("".join(f"{i:02X}" for i in range(1, $(asicFrameWords) + 1)))')))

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
ifneq ($(asicUsb),)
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
# and the go (an IRQ frame): frames of 25 to 244 bytes, one with a bad FCS (PioEthernet.simFrames)
ethMacTXLoadArgs := --clkDiv 1 --inBase 13 --outBase 8 --outCount 4 --sideBase 12 --outShift right --autoPull 32 --pinsOutInit 0x0 --pinsDirInit 0x1F00
# the receive MAC of the RMII side demo (PioLoadTopRMII: 5-bit samples, no FCS check) and the chip's (EthMacRXFcs: records, the FCS
# checked by the CRC unit, the FIFOs joined)
ethMacRXRmiiLoadArgs := --engine 1 --clkDiv 1 --inBase 14 --jmpPin 18 --inShift right --pinsDirInit 0x0
ethMacRXLoadArgs := --engine 1 --clkDiv 1 --inBase 14 --jmpPin 18 --inShift right --pinsDirInit 0x0 --joinRx --statusSel 2 --crcWidth 32 --crcPoly 0xEDB88320 --crcInit 0xFFFFFFFF --crcXorOut 0xFFFFFFFF --crcResidue 0xDEBB20E3 --crcReflected --crcFeed in
$(eval $(call loadFrame,EthMacTX,$(ethMacTXLoadArgs)))
$(eval $(call loadFrame,EthMacRX,$(ethMacRXRmiiLoadArgs)))
$(eval $(call loadFrame,EthMacRXFcs,$(ethMacRXLoadArgs)))
$(eval $(call scriptFrames,$(foreach i,0 1 2 3 4,Eth_$(i).hex) Eth_go.hex Eth_go1.hex Eth_frames.txt,Tools/PioEthernet.py,python3 Tools/PioEthernet.py script --dry-run $$(frameDir)/Eth_))

# the recorder of PioLoadTopRMII (EthRecorder): its reader on engine 1 (settings in Tools/EthRecorder.py) and the trigger words
ethRecReadLoadArgs := --engine 1 --clkDiv 1 --inBase 21 --jmpPin 30 --setBase 6 --setCount 1 --sideBase 5 --outBase 5 --outCount 3 --inShift right --autoPush 32 --outShift right --pinsOutInit 0x0 --pinsDirInit 0xE0
$(eval $(call loadFrame,EthRecRead,$(ethRecReadLoadArgs)))
$(eval $(call scriptFrames,Rec_tx.hex Rec_rx.hex,Tools/EthRecorder.py,python3 Tools/EthRecorder.py script --dry-run $$(frameDir)/Rec_))

.PHONY: frames
frames: $(loaderFrames)

# Lint: Verilator on the hand-written synthesisable sources (not the testbenches), one run per top level: with all three in one
# run, Verilator 5.046-5.055 gave the FPGA tops' 512-word PioFifo the 2-bit address of the ASIC's 4-word one (WIDTHEXPAND) once
# the ASIC's PROG_SRAM was on. A new top level goes into lintTops. The SRAM macros are black boxes (Asic/, as LibreLane's linter).
.PHONY: lint
lintSrc      := $(svIfaces) $(svSrc) Asic/RM_IHPSG13_1P_64x16_c2.vh Asic/RM_IHPSG13_2P_64x32_c2.vh
lintTops     := tt_um_pioEmulator ChipFpgaTop PioLoadTopRMII
lint:
	$(foreach t,$(lintTops),verilator --lint-only -Wall -fno-gate -Wno-DECLFILENAME --top-module $(t) Fpga/Lint/Lint.vlt $(lintSrc) &&) true

# Formal: SymbiYosys (from the oss-cad-suite, with its yosys-slang frontend) on Formal/<Name>.sby, one run per task, results in
# Build/Formal/. Each entry is <Name>:<task>.
#   make formal           formalTasks: the quick set (a few minutes)
#   make formalEthernet   formalEthernetTasks: the 10BASE-T PHY's round trip at 120 MHz and at the chip's 60 MHz, with the cover that shows the
#                         60 MHz proof is not vacuous and the equivalence that lets it use PairInputIdeal; half an hour in all (in CI: 6, 16, 7 and
#                         under 1 minute), so the formal workflow runs each as a job of its own, in parallel (formalEthernetTasks=<entry>)
# Two slow tasks are left out of both (run them by hand, see the README): PioProgSram:bmc (about 35 minutes) and HostLink:deep (about
# 20 minutes), whose checkers' unbounded proofs are in. EthernetLoop:cover (the 120 MHz one, about 20 minutes) is also by hand: the bmc's
# latency assertions already make every frame come through.
.PHONY: formal formalEthernet
formalTasks := PioFifo:d2 PioFifo:d4 PioFifo:d8 PioFifo:bram PioFifo:prove4 PioFifo:prove8 PioFifo:proveBram PioFifo:cover \
               PioFifo:s4 PioFifo:proveS4 PioFifo:proveS8 PioFifo:coverS \
               PioClockDivider:prove PioClockDivider:bmc PioClockDivider:cover \
               $(foreach t,op0 op1 op2 op3 op4 op5 op6 op7 rel1 rel6 idle,PioExecute:$(t)) \
               PioProgSram:prove PioProgSram:cover \
               HostLink:prove HostLink:bmc HostLink:cover \
               HostTx:prove HostTx:proveAsic HostTx:bmc HostTx:cover HostTx:uart HostTx:uart2 HostTx:uart3 HostTx:uart10 HostTx:uartCover
# bmc: 120 MHz. bmc60 and cover60: the chip's PHY, 60 MHz. PairInputEquiv: PairInputIdeal, which
# those two use in place of PairInput, equals it for wires that change on a rising edge.
formalEthernetTasks ?= EthernetLoop:bmc EthernetLoop:bmc60 EthernetLoop:cover60 PairInputEquiv:bmc
# The SRAM macro's behavioural model without `celldefine (read_slang keeps a cell's boundary, so the miter could not look inside it).
formalSram := $(addprefix $(buildDir)/Formal/Sram/,RM_IHPSG13_1P_64x16_c2.v RM_IHPSG13_1P_core_behavioral.v)
$(buildDir)/Formal/Sram/%.v: Fpga/Sim/IhpSram/%.v
	@mkdir -p $(dir $@)
	@sed '/`celldefine\|`endcelldefine/d' $< > $@
formalDeps := $(wildcard Formal/*.sby Formal/*.sv) $(svIfaces) $(wildcard src/Pio/*.sv) $(wildcard src/Ethernet/*.sv) $(formalSram)
define runFormalTasks
	@mkdir -p $(buildDir)/Formal
	@for entry in $(1); do \
	    name=$${entry%:*}; task=$${entry#*:}; echo "== formal $$name $$task"; \
	    (cd Formal && $(fpgaEnv) sby -f -d ../$(buildDir)/Formal/$${name}_$$task $$name.sby $$task) > $(buildDir)/Formal/$${name}_$$task.log 2>&1 \
	        && echo "   PASS" || { echo "   FAIL (see $(buildDir)/Formal/$${name}_$$task.log)"; exit 1; }; \
	done
endef
formal: $(formalDeps)
	$(call runFormalTasks,$(formalTasks))
formalEthernet: $(formalDeps)
	$(call runFormalTasks,$(formalEthernetTasks))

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
# the SRAM macros the chip uses (black boxes in the check: only their ports are read)
sramMacros := RM_IHPSG13_1P_64x16_c2 RM_IHPSG13_2P_64x32_c2
SRAM_LIBS ?= $(foreach m,$(sramMacros),$(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/sg13cmos5l_sram/lib/$(m)_typ_1p20V_25C.lib)
formalNetlist: Formal/AsicNetlist.eqy Formal/FsmStateSanitize.v
	@test -f $(GDS_DIR)/tt_submission/tt_um_pioEmulator.v || { echo "no netlist in $(GDS_DIR): make gdsNetlist"; exit 1; }
	@mkdir -p $(buildDir)/Formal
	@gdsSrc=$$(sed -n 's/^    - "\(.*\.sv\)"$$/\1/p' $(GDS_DIR)/info.yaml | sed 's#^#$(abspath $(GDS_DIR))/src/#' | tr '\n' ' '); \
	    test -n "$$gdsSrc" || { echo "no source_files in $(GDS_DIR)/info.yaml"; exit 1; }; \
	    sed "s#@GDS_DIR@#$(abspath $(GDS_DIR))#g; s#@GDS_SRC@#$$gdsSrc#g; s#@LIBERTY@#$(LIBERTY)#g; s#@SRAM_LIBS@#$(SRAM_LIBS)#g; s#@FORMAL_DIR@#$(abspath Formal)#g" \
	        Formal/AsicNetlist.eqy > $(buildDir)/Formal/$(netlistRun).eqy
	@echo "netlist of $$(grep -o '"commit": *"[0-9a-f]*"' $(GDS_DIR)/tt_submission/commit_id.json)"
	cd $(buildDir)/Formal && $(fpgaEnv) eqy -k -j $(eqyJobs) -f -d $(netlistRun) $(netlistRun).eqy > $(netlistRun).log 2>&1 \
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
# One set of protocol testbenches, at the chip's settings (chipTbVars: clock, baud, FIFOs and data frames from src/PioAsicTop.sv), with the
# program memories and FIFOs as flops, which is what the FPGA build runs. They are built a second time with the chip's SRAM macros
# (<Name>SramTb): the protocol programs through the one-clock-late read. The USB ones only if the chip's FIFOs hold a USB packet (asicUsb).
chipTbVars   := -GCLK_HZ=$(asicClkHz) -GBAUD=$(asicBaud) -GFIFO_DEPTH=$(asicFifoDepth) -GMAX_FRAME_WORDS=$(asicFrameWords) -GRX_FIFO_DEPTH=$(asicRxFifoDepth) \
                -CFLAGS -DUART_BAUD=$(asicBaud) -CFLAGS -DASIC_FRAME_WORDS=$(asicFrameWords) -CFLAGS -DASIC_FIFO_DEPTH=$(asicFifoDepth)
chipSramVars := -GPROG_SRAM=$(asicProgSram) -GFIFO_SRAM=$(asicFifoSram) -GRX_FIFO_SRAM=$(asicRxFifoSram) -DFUNCTIONAL
linkTbs      := PioLoadTb PioI2cTb PioPs2Tb PioSwdTb PioJtagTb PioJtagTapPioTb PioSwdTargetPioTb PioUartTb PioCrcHwTb \
                $(if $(asicUsb),PioUsbTb PioUsbNrziTb PioUsbTwoTb PioUsbCrcTb PioUsbNrziRxTb)
fifoDepths   := 2 8 64 512
# the 10BASE-T PHY at 120 MHz (src/Ethernet): plain ports, so the module is the top level (the chip's PHY runs at 60 MHz: the *60Tb builds)
ethernetTbs  := EthernetTXTb EthernetRXTb EthernetRecordingTb
tbName       := $(unitTbs) PioAsicTb $(linkTbs) $(foreach d,$(fifoDepths),PioFifoD$(d)Tb) PioFifoSramTb PioAsicEthernetTb $(linkTbs:Tb=SramTb) $(ethernetTbs)
# built but not run by loaderSim: the PHY at 60 MHz (Fpga/Ethernet/TODO.md, the ASIC), run by hand: make phy60Sim
phy60Tbs     := EthernetRX60Tb EthernetRecording60Tb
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
vlx_$(1) := $(2) $$(chipTbVars)
endef
$(eval $(call loadCoreTb,PioLoadTb,-GN_PADS=3 -GPULL_DOWN=7))     # SPI: MOSI 0, SCK 1, MISO 2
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
vlx_$(1) := $(3) $$(chipTbVars)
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
# The same testbenches again with the chip's memories in SRAM macros: protocol programs through the one-clock-late read
# sramTb(Tb): <Name>SramTb is <Name>Tb with the SRAM macros' models and settings
define sramTb
top_$(1:Tb=SramTb) := $$(top_$(1))
src_$(1:Tb=SramTb) := $$(src_$(1)) $$(sramTbSrc)
vlx_$(1:Tb=SramTb) := $$(vlx_$(1)) $$(chipSramVars)
dep_$(1:Tb=SramTb) := $$(dep_$(1))
endef
$(foreach t,$(linkTbs),$(eval $(call sramTb,$(t))))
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
# what both 60 MHz builds give the receiver
phy60Vars            = -GHALF_SAMPLES=1 -GCLOCKS_PER_BIT=6 -GWINDOW=$(phy60Window) -GWINDOW_EARLY=$(phy60WindowEarly) \
                       -GACQUIRE_ERROR=$(phy60AcquireError) -GFRACTION=$(phy60Fraction) -GLOOP_DIVIDE=$(phy60LoopDivide) \
                       -GHIGH_CLOCKS=10 -GMIN_PERIOD=20
top_EthernetRX60Tb   := EthernetRX
src_EthernetRX60Tb   := $(src_EthernetRXTb)
vlx_EthernetRX60Tb   := $(phy60Vars) -CFLAGS -DCLK_MHZ=60
.PHONY: phy60Sim
# the same recordings of real lines as EthernetRecordingTb, into the 60 MHz receiver, and the 60 MHz transmitter's frames compared with them
top_EthernetRecording60Tb := EthernetRecordingDut
src_EthernetRecording60Tb  = $(src_EthernetRecordingTb)
vlx_EthernetRecording60Tb := $(phy60Vars) -GPHY_MHZ=60 -CFLAGS -DPHY_MHZ=60
phy60Sim: $(simDir)/EthernetRX60Tb/VEthernetRX60Tb $(simDir)/EthernetRecording60Tb/VEthernetRecording60Tb $(buildDir)/EthernetRecording/Manifest.txt $(loaderFrames)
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

# the ASIC top level with the PHY on and the pair looped back: the frames of PioEthernet.py script out and back (EthMacRXFcs: the
# FCS checked on the chip); the MII between the 60 MHz PHY and the 30 MHz core (Build/EthernetAsicRxWords.txt for PioEthernet.py decode)
top_PioAsicEthernetTb := PioAsicEthernetDut
src_PioAsicEthernetTb := Fpga/Sim/PioAsicEthernetTb.cpp Fpga/Sim/PioAsicEthernetDut.sv $(asicTopSv) $(wildcard src/Ethernet/*.sv) $(pioEngineSv) $(sramTbSrc)
vlx_PioAsicEthernetTb := -DFUNCTIONAL -CFLAGS -DUART_BAUD=$(asicBaud) -CFLAGS -DPHY_MHZ=60
# the engine tests: PioBlockDut with 19 blocks (the Slot enum of PioEngineTb.cpp: SM_ID 1 for FE = 7 and SHARE1 = 10,
# FIFOs of 16 words for the CRC blocks 11 to 15, and for JOIN = 18 a TX FIFO of 16 words and an RX FIFO of 4, as the
# chip's 64 and 16); the testbench writes the programs (Build/<Name>.hex and .json)
# The values have one hex digit per block, block 0 on the right, in groups of four blocks: FIFO depth 2**digit
# (SM_IDS has 2 bits per block).
engineSlotsSmIds  := 64'h104000
engineSlotsFifos  := 128'h2222_2222_2222_2422_4444_4222_2222_2222
engineSlotsRxFifos := 128'h2222_2222_2222_2222_4444_4222_2222_2222
top_PioEngineTb      := PioBlockDut
src_PioEngineTb      := Fpga/Sim/PioEngineTb.cpp Fpga/Sim/PioBlockDut.sv $(pioEngineSv)
vlx_PioEngineTb      := -GN_BLOCKS=19 -GSM_IDS="$(engineSlotsSmIds)" -GFIFO_LOG2="$(engineSlotsFifos)" -GRX_FIFO_LOG2="$(engineSlotsRxFifos)"
dep_PioEngineTb      := $(pioPrograms)

$(frameDir)/AsicBlink.hex $(frameDir)/AsicBlinkBad.hex $(frameDir)/AsicPin.hex $(frameDir)/AsicDataFull.hex $(frameDir)/AsicDataLong.hex &: Tools/AsicFrames.py Tools/PioFrame.py src/PioAsicTop.sv
	python3 Tools/AsicFrames.py $(frameDir)

loaderSim: $(frameDir)/AsicBlink.hex $(foreach t,$(tbName),$(simDir)/$(t)/V$(t)) $(loaderFrames) $(buildDir)/EthernetRecording/Manifest.txt
	$(foreach t,$(tbName),$(call vlRun,$(t)))
	python3 Tools/PioEthernet.py decode --file $(buildDir)/EthernetAsicRxWords.txt --expect 5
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
