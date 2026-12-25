---
title: Overview
group: Start
order: 1
---

{.lead}
One PIO assembly source runs on a Raspberry Pi Pico 2 and on a Tang Primer 20K FPGA. This site explains every part of the code, from the one-line idea down to the source, and you choose how deep to go.

{.crumb}
**Level 0 · Why.** Start here, then read [Design and reasoning](Design.md). The site then descends: programs and build flow, the board top level, the host link and the engine, down to the source.

<div class="callout">

**How to read this site.** Each topic has a short explanation that is always visible. Blue <i>Walkthrough</i> panels explain how it works. Green <i>Source</i> panels hold the real code, pulled from the repository when the site is built. Use the **Detail** switch in the top bar to open all walkthroughs or all source at once, or click a single panel. Press `/` to search.

</div>

## The idea {#idea}

A PIO (Programmable I/O) state machine is a tiny processor with nine instructions, two shift registers, two FIFOs and direct control of pins. You write a protocol such as UART, SPI, I2C, PS/2, SWD, JTAG or USB low speed once in PIO assembly. This project runs the very same machine code in two places:

<div class="cards">

<div class="card">

#### Raspberry Pi Pico 2 (RP2350)

Executes the program on its hardware PIO block. Firmware is Rust with the embassy framework.

</div>

<div class="card">

#### Tang Primer 20K FPGA

`PioEngine.sv` re-implements the PIO state machine in SystemVerilog, so the FPGA can run the same program.

</div>

<div class="card">

#### Laptop over USB serial

Python tools assemble a program, load it into the FPGA over UART and exchange data with it, with no re-synthesis.

</div>

</div>

## Architecture at a glance {#architecture}

<figure class="diagram">
<include src="docs/Site/Diagrams/PioRoutes.svg"></include>
<figcaption>One <code>.pio</code> file takes two routes. Green boxes are software on the host, orange is a generated file, blue is hardware, dashed boxes are pins.</figcaption>
</figure>

The same `.pio` file also goes to the Pico build through embassy's `pio_file!` macro, at compile time, and runs on the RP2350's PIO block. Both builds use the same assembler crate, `pio-parser`, so the instruction words on the FPGA are bit-identical to the ones on the Pico, and the two builds cannot drift apart because they start from one source file.

On the FPGA route, `Tools/PioToHex` writes `Build/<Name>.hex` (the instruction words, one per line) and `Build/<Name>.json` (wrap, side-set, origin, `relativeJumps`). The testbenches, and the board top level `ChipFpgaTop` (the chip's own top) over the UART with `Tools/PioLoad.py`, write them into a `PioBlock`'s program RAM and settings. The bitstream itself contains no program: yosys, nextpnr-himbaechel and gowin_pack build `Build/ChipFpgaTop.fs`, and openFPGALoader loads it into the Tang Primer 20K Dock (Gowin GW2A-18). See [Build flow](BuildFlow.md).

For the reasons behind each choice, and a map that opens the design one level at a time, read [Design and reasoning](Design.md).

<details class="detail" data-level="1"><summary>Three layers of the design</summary><div class="detailBody">

1. **Programs** ([PIO programs](PioPrograms.md)): an 8N1 UART transmitter and receiver, SPI master modes 0 and 1, an I2C master, a PS/2 host, an SWD master, a JTAG master, a USB low-speed host (`UsbHost.pio`) and a 10BASE-T MAC (`EthMacTX.pio`, `EthMacRX.pio`, FPGA only), written in PIO assembly. On the Pico's side of the USB test runs a low-speed device emulator, `UsbDevice.pio`.
2. **Engine** ([The PIO engine](Engine.md)): `PioEngine` and its helper modules implement the instruction set, clock divider, FIFOs, shifters and pin logic.
3. **Host link** ([UART host link](HostLink.md)): a frame protocol over the USB serial port lets a laptop load a program and settings into `PioBlock`, feed its TX FIFO and read its RX FIFO. No protocol is built into the hardware.

Around these sit the [build flow](BuildFlow.md), the [Python tools](HostTools.md), the [Pico firmware](PicoFirmware.md) and the [simulation tests](Testing.md) and the [formal proofs](Formal.md).

</div></details>

## The board design: ChipFpgaTop {#loadTopView}

The FPGA design is the chip itself, `ChipFpgaTop` around `tt_um_pioEmulator`: an engine that is completely controlled over UART. This is how its pieces connect:

<div class="flow col">
<div class="lane"><div class="node hw"><b>HostUartRx</b><small>bits to bytes</small></div><span class="arrow">→</span><div class="node hw"><b>FrameParser</b><small>A5 5A type len payload sum</small></div>
<span class="arrow">→</span><div class="node hw"><b>ProgramLoader</b><small>type 01: config + program RAM + run</small></div>
<span class="arrow">→</span><div class="node hw"><b>PioConfigRegs</b><small>43 config bytes</small></div></div>
<div class="lane"><div class="node hw" style="margin-left:140px"><b>DataPush</b><small>type 02: words into TX FIFO</small></div><span class="arrow">→</span><div class="node hw"><b>PioBlock</b><small>program RAM + PioEngine + FIFOs</small></div><span class="arrow">→</span><div class="node hw"><b>PioPads</b><small>tri-state pins</small></div></div>
<div class="lane"><div class="node hw"><b>HostUartTx</b><small>bytes to bits</small></div><span class="arrow">←</span><div class="node hw"><b>HostResponder</b><small>acknowledgements + RX FIFO words</small></div></div>
</div>

## Repository map {#repoMap}

| Path | What it holds | Page |
|---|---|---|
| `Pico/src/PioPrograms/` | The shared `.pio` programs | [PIO programs](PioPrograms.md) |
| `src/Pio/` | The engine (shared by the FPGA and the ASIC), host-link modules and generic block, one module per file | [Engine](Engine.md), [Host link](HostLink.md) |
| `src/Interfaces/` | SystemVerilog interfaces that carry signals between modules, plus the packages (frame constants, instruction fields, state-machine struct) | [Interfaces](Interfaces.md) |
| `Fpga/ChipFpgaTop.sv` | Board top level: the chip's `tt_um_pioEmulator` on the Dock, 60 MHz from the board oscillator's PLL | [ChipFpgaTop](TopLevel.md#pioLoadTop) |
| `src/PioAsicTop.sv` | Tiny Tapeout ASIC top level `tt_um_pioEmulator` | [PioAsicTop](TopLevel.md#asicTop) |
| `src/PioAsicPads.sv` | the ASIC's PIO pins on the `uio` pins (`PioAsicPads`) | [PioAsicTop](TopLevel.md#asicTop) |
| `Fpga/Sim/` | Testbenches, device models, test programs | [Tests](Testing.md) |
| `Formal/` | Formal checkers and reference models (SymbiYosys) | [Formal proofs](Formal.md) |
| `Tools/` | Python host tools and the Rust assembler front end `PioToHex` | [Host tools](HostTools.md), [Build flow](BuildFlow.md) |
| `Pico/` | Rust/embassy firmware for the Pico 2 | [Pico firmware](PicoFirmware.md) |
| `Makefile`, `Pio.mk`, `Fpga.mk` | Build, simulate, program | [Build flow](BuildFlow.md) |
| `docs/Site/` | The documentation: the pages of this site in Markdown, `Diagrams/` (drawn, SVG), `Figures/` (timing diagrams from the simulation) and `Assets/` (stylesheet and script). `Tools/BuildSite.py` (`make docSite`) builds them into `Site/` | [Make targets](BuildFlow.md#targets) |
| `Site/` | This website as built HTML (`make docSite`; generated, not committed). Its sources are in `docs/Site/`: the pages, `Diagrams/` (drawn), `Figures/` (timing diagrams made from the simulation) and `Assets/` (stylesheet and script) | — |
| `test/`, `info.yaml` | Tiny Tapeout ASIC: the cocotb test and the project description (`source_files`: `make asicSrc`) | [PioAsicTop](TopLevel.md#asicTop) |

<details class="detail" data-level="1"><summary>Every folder and file, one line each</summary><div class="detailBody">

```
Makefile                 settings; includes Pio.mk and Fpga.mk; the ASIC's src/, the simulations (sim, loaderSim, toolsTest), lint, formal, docSite
Pio.mk                   .pio -> Build/<Name>.{hex,json}; Pico build/flash targets
Fpga.mk                  generic FPGA flow: synth, pnr, pack, prog, flash, clean
TangPrimer20KDock.cst    full pin reference for the board (all commented out)
src/                     the design both targets share (Tiny Tapeout reads this folder; so does the FPGA build)
  Interfaces/            SystemVerilog interfaces (ByteStreamIf, FrameIf, WritePortIf, PinWriteIf, Pio...CfgIf, PioPinsIf,
                         TxPortIf, RxPortIf) and packages (HostProtocolPkg, PioIsaPkg, PioStatePkg)
  Pio/                   the PIO state machine, the CRC unit and the UART host link, one module per file
  Ethernet/              the 10BASE-T PHY: EthernetTX (ManchesterTX, NLPGen, TXDriver), EthernetRX (PairInput, ManchesterRX, MIIRXAlign)
  ClockHalf.sv           the core's clock: half the 60 MHz chip clock, and the reset delay (bootN)
  PioAsicEthernet.sv     the PHY at the chip's settings (60 MHz, 6 clocks a bit, the ui[7] strap)
  PioAsicTop.sv          Tiny Tapeout ASIC top level (tt_um_pioEmulator)
  PioAsicPads.sv         its PIO pins on the uio pins (PioPinsIf to uio_out / uio_oe / uio_in)
  config.json            LibreLane settings
  PdnCfg.tcl             power-grid settings
Asic/                    ASIC notes (README, TODO), SRAM macro stubs and the LibreLane flow's helper scripts
librelane_plugin_PioSram.py  LibreLane plugin: the flow steps for the SRAM macros
Fpga/                    the FPGA board only, and the testbenches
  ChipFpgaTop.sv/.cst/.sdc  board top level: the chip's own top (tt_um_pioEmulator, memories as flops) with the 27 MHz oscillator's PLL
  PioLoadTopRMII.sv/.cst the engines with the Dock's own Ethernet PHY (RTL8201F, RMII) instead of ours (make rmiiTop); not converted to the chip's 60/30 MHz clocks yet, still the 27 MHz board clock, and its testbench is not built
  PioPads.sv             its pad cells (tri-state, read back)
  Ethernet/              the FPGA's Ethernet parts (the PHY itself is in src/Ethernet): EthernetPLL; the MAC programs (EthMacTX.pio,
                         EthMacRXFcs.pio, EthMacRX.pio); for the Dock's PHY: RMIITX, RMIIRX, MDIOSetup,
                         and EthRecorder (the line and the RMII at 120 MHz, read out by EthRecRead.pio; Tools/EthRecorder.py)
  Gowin/GowinCells.sv    Gowin primitives (rPLL) declared for yosys-slang (synthesis only)
  Lint/Lint.vlt          Verilator lint waivers (make lint)
  Sim/                   testbenches: C++ <Name>Tb.cpp driving a SystemVerilog <Name>Dut.sv with plain ports
    ClockBench.h         time and clock handling shared by the C++ testbenches (checks, optional waveform)
    HostLink.h           host side of the UART link for the loader testbenches (frames, acks, RX words)
    FrameBuild.h         hand-built frames for ProgramLoaderTb and DataPushTb
    HostUartRxTb, HostUartTxTb, ProgramLoaderTb, DataPushTb, HostResponderTb    one module each (.cpp + Dut.sv)
    PioLoadTb, PioI2cTb, PioPs2Tb, PioSwdTb, PioJtagTb, PioJtagTapPioTb, PioSwdTargetPioTb, PioUartTb, PioUsbTb,
    PioUsbNrziTb, PioUsbTwoTb, PioUsbNrziRxTb, PioUsbCrcTb, PioCrcHwTb, PioAsicTb
                         UART link testbenches at the chip's settings (30 MHz core, its baud, FIFOs and frame size, memories as flops; PioAsicTb is the chip's top; PioUsbCrcTb is PioUsbNrziTb.cpp built with USB_CRC);
                         make loaderSim also builds each link testbench a second time as <Name>SramTb (the chip's SRAM macros)
    EthernetTXTb         the 10BASE-T transmitter (src/Ethernet/EthernetTX) at 120 MHz; ManchesterLineCheck.h decodes its pads
    PioAsicEthernetTb    the chip's top with the PHY on, TD looped into RD: EthMacTX's frames out and back through EthMacRXFcs (FIFOs joined, FCS checked on chip)
    PioLoadTopRMIITb     PioLoadTopRMII against a model of the RTL8201F's MDIO, RMII and line, with two recordings of EthRecorder
                         (not built by make sim: the top is not converted to the chip's clocks yet; EthMacWords.h: the frame list it shares with PioAsicEthernetTb, and the decoding of EthMacRX's words)
    EthernetRXTb         the 10BASE-T receiver (src/Ethernet/EthernetRX) at 120 MHz, from a two-wire line model with jitter, skew, clock offset and noise
    EthernetRecordingTb  our PHY against recordings of a real line (Fpga/Ethernet/Recordings): the receiver as recorded, stretched to
                         +-200 ppm, with jitter and the threshold moved; the transmitter's pads for EthRecorder.py compare
    PioLoadCoreDut.sv    the one top level of the protocol testbenches: PioLoadCore + PioPads, pads and pulls set per testbench (Makefile)
    PioPicoTargetDut.sv  top level of the testbenches that run the Pico-only emulator programs (PioJtagTapPioTb, PioSwdTargetPioTb)
    PioAsicDut.sv        top level of the ASIC testbench
    UsbBench.h           the USB bus on PioLoadCoreDut, shared by the USB testbenches
    PioEngineTb          the engine tests, on PioBlockDut.sv (19 PioBlocks with plain array ports)
    PioFifoTb            the FIFO at each depth (PioFifoD<depth>Tb)
    PioBlockBench.h      a block's program (Build/<Name>.hex and .json) and settings, for PioEngineTb and the Pico-side benches
    SpiSlaveModel.h, I2cSlaveModel.h, Ps2DeviceModel.h, SwdTargetModel.h, JtagTapModel.h, UsbDeviceModel.h
                         C++ device models, run by the testbenches
    UartModel.h          the host's ends of a UART line in C++ (a monitor that decodes, a transmitter)
    IhpSram/             models of the IHP SRAM macro, from the PDK
    Programs/*.pio       test programs (simulation only)
Formal/                  SymbiYosys checkers (.sby, .sv), the instruction-set reference model, equivalence checks of the ASIC netlist (.eqy)
Pico/                    Rust/embassy firmware (own README, Makefile, Cargo.toml)
  src/PioPrograms/       shared with the FPGA: UartTx.pio, UartRx.pio, SpiCpha0.pio, SpiCpha1.pio, I2c.pio, Ps2.pio, Swd.pio,
                         Jtag.pio, UsbHost.pio, UsbHostNrzi.pio, UsbHostNrziRx.pio, UsbHostNrziCrc.pio, UsbHostRx.pio
                         FPGA engine only (use the xor and CRC extensions): CrcOffload.pio, XorProbe.pio
                         Pico only (emulators and capture): JtagTap.pio, UsbDevice.pio, SwdTarget.pio, SwdCapture.pio
  src/*.rs, src/bin/     drivers and example binaries
Tools/PioToHex/          host-side assembler front end (Rust): .hex, .json settings; Extensions.rs: xor, crc and set crc
Tools/PioToHexTest.py    tests of the assembler's relative-jump mode;  PioToHexExtensionTest.py: tests of the extensions
Tools/PioCrcModel.py     reference model of the engine's CRC unit; PioCrcModelTest.py checks it against zlib, binascii and PioUsb
Tools/PioFrame.py        builds and parses the host-link frames;  PioFrameTest.py = unit tests
Tools/PioLink.py         serial link: send frames, read acknowledgements and data;  PioLinkTest.py
Tools/PioLoad.py         assemble + load a program into the FPGA over UART
Tools/PioUart.py         UART through the loaded UartRx/UartTx programs;  UartPicoCheck.py = board check against the Pico (T1)
Tools/PioEthernet.py     10BASE-T frames through our PHY: load the MACs, send, receive, loop back
Tools/GateLevelXCensus.py  counts the flops still unknown (x) in a gate-level run
Tools/PioSpi.py          SPI transfers and the T4 loopback test through the loaded program
Tools/SpiPicoCheck.py    SPI check against the Pico as a slave (T6)
Tools/PioI2c.py          I2C transactions through the loaded I2c program;  I2cTransaction.py builds them
Tools/PioPs2.py          PS/2 host;  Ps2PicoCheck.py = board check against the Pico as a keyboard (T7)
Tools/PioSwd.py          SWD master;  SwdPicoCheck.py (the Pico's own debug port), SwdTargetCheck.py (the Pico SWD target emulator),
                         SwdCapture.py (decodes the Pico's SwdCapture logic analyser) = board checks and tools for T8
Tools/PioJtag.py         JTAG master (idcode, ir, dr, swd-to-jtag); JtagDueCheck.py / JtagPicoCheck.py = board checks (T9)
Tools/PioUsb.py          USB low-speed host (enumerate, control transfers); UsbPicoCheck.py = board check (T11), UsbTwoPicoCheck.py (T12),
                         UsbOnePicoCheck.py (T13), UsbCrcPicoCheck.py (T14), CrcHwCheck.py (CRC and XOR); UsbDeviceModel.py = device reference model
Tools/PioUsbNrzi.py      packets for the transmitter with NRZI and bit stuffing in PIO (UsbHostNrzi.pio); TwoEngineUsbHost runs PioUsb.py's
                         enumeration on it and the receiver on the other engine (UsbHostRx.pio); a one-engine variant with the receiver,
                         UsbHostNrziRx.pio, where NrziUsbHost runs the enumeration
Tools/PicoSupport.py     shared by the board checks: the Pico's report lines and counters, loading a program into the FPGA,
                         the run of a counter check (JtagPicoCheck.py, SwdTargetCheck.py)
Tools/*Test.py           unit tests of the tools (make toolsTest);  FakeShifterLink.py: the fake link of PioJtagTest.py and PioSwdTest.py
Tools/BuildSite.py       builds the documentation website in Site/ from the Markdown pages in docs/Site/ (make docSite)
Tools/PioTimingFigures.py  makes the website's timing diagrams from the simulation (make timingFigures)
Tools/AsicSources.py     writes info.yaml's source_files, the ASIC design's files in src/ in the order the tools need (make asicSrc)
Tools/AsicFrames.py      the frames the ASIC testbench sends;  AsicSynth.sh: ASIC synthesis the way the gds workflow runs it
docs/Site/               the pages of this website (Markdown); Diagrams/ the drawn diagrams (SVG), Figures/ the timing
                         diagrams from the simulation (make timingFigures), Assets/ the stylesheet and script
Site/                    this website, built by make docSite (not committed)
test/, info.yaml         Tiny Tapeout ASIC project: cocotb test and project description
Build/                   generated, git-ignored
```

The USB tools are explained with [the USB programs](PioPrograms.md#usb): [NRZI and bit stuffing in PIO](PioPrograms.md#usbNrzi), [the host on two engines](PioPrograms.md#usbTwoEngines), [the host on one engine](PioPrograms.md#usbOneEngine) and [the CRC in the engine](PioPrograms.md#usbCrc). The assembler's relative jumps are in [Relative jumps](Engine.md#relativeJumps), the `xor`, `crc` and `set crc` extensions and the CRC unit in [Extensions](Engine.md#extensions), the board checks in [Hardware tests](HardwareTests.md).

</div></details>

## Quick start {#quickStart}

Requirements: an [oss-cad-suite](https://github.com/YosysHQ/oss-cad-suite-build) (yosys with the yosys-slang plugin, nextpnr-himbaechel, gowin_pack, openFPGALoader), Verilator (simulations, timing diagrams and lint), Rust, and for the Pico `picotool`. Set `OSS_CAD_SUITE` to the suite directory; if it is unset the build uses `~/oss-cad-suite`.

<pre class="plain">make sim                               # simulate everything, no hardware needed
make                                   # synth + place&amp;route + bitstream -&gt; Build/ChipFpgaTop.fs
make prog                              # load the bitstream into FPGA SRAM (lost at power-off)
make flash                             # write it to the board's flash (persistent)

make picoBuild BIN=PioUartPartner      # build Pico firmware
make picoFlash BIN=PioUartPartner      # flash it (a running test binary is rebooted into BOOTSEL; else hold BOOTSEL)

make pioHex                            # assemble the .pio programs only
make docSite                           # rebuild this website
make clean</pre>

Settings such as the programs to assemble, the top module or the timing target are make variables, set on the command line ([overrides](BuildFlow.md#overrides)).

<div class="callout">

**Naming convention.** The project follows its organisation's rules: UpperCamelCase for files, folders, modules and interfaces; camelCase for variables, functions and ports; UPPER_CASE for constants and parameters. Each hardware file holds one module and stays at about 250 lines at most; a module is split rather than let a file grow past that.

</div>

## Scope, limits and future work {#limits}

The engine implements one state machine per `PioEngine`, with one FIFO join (`joinRx`) and IRQ flags the two engines share ([details](Engine.md#differences)). Everything here has been verified in simulation; what has run on the Tang Primer 20K Dock, and against which partner, is in the [hardware test results](HardwareTests.md#hwResults).

- **Engines and link.** One state machine per engine; the RX FIFO can be joined to the TX FIFO's memory (`joinRx`), not the other way. The loader has two engines ([PioLoadCore](TopLevel.md#pioLoadCore)) that share the pads and the one serial link, 3 Mbaud on the chip (10 core clocks a bit, exact), tested on the board. The UART host link loads one program and its settings per engine; there is no run-time register read-back.
- **Link speed.** The data path moves whole 32-bit words (an SPI byte costs 4 bytes each way) and the link runs at 3 Mbaud, about 300 kB/s. The rate is fixed at synthesis (`BAUD`); a host adapter that cannot do 3 Mbaud cannot talk to the chip.
- **I2C** ([I2c.pio](PioPrograms.md#i2c)) passed on the board against the Pico as a slave ([T5](HardwareTests.md#hwT5)), at up to about 100 kHz with only the weak internal pull-ups, but there is no real I2C device other than that and no logic-analyser capture yet. A NAK halts the program and only a reload recovers (the host cannot clear IRQ flags). The program is the SDK's, so there is no 10-bit addressing and no multi-master arbitration beyond the echo check. Long transactions are sent as 8-word frames (the loader takes up to 64 words a frame and the TX FIFO holds 64).
- **SPI chip select** is not driven by the SPI programs. The [T4](HardwareTests.md#hwT4) loopback needs none; a real device needs CS from a program variant (for example a second side-set bit) or another PIO pin.
- **SPI at divider 1** reads MISO one bit late: the always-on two-flop input synchroniser has no bypass ([input synchroniser](Engine.md#inputSync)). Use a divider of 2 or more.
- **T4** passed on the board with a loopback jumper only; there is no real SPI device and no logic-analyser capture of SCK yet.
- **The Tiny Tapeout ASIC** top level `{{info.project.top_module}}` ([`src/PioAsicTop.sv`](TopLevel.md#asicTop), {{info.project.tiles}} tiles) has not been fabricated. It is checked in simulation (RTL and gate level) and its GDS builds in CI with the Tiny Tapeout precheck on every push (all pass on the frozen build `33b45cb`), and its routed netlist is proved equivalent to the RTL ([formal](Formal.md#formalEquiv)). The synthesised area is in the `synth` workflow's summary.
- **Program memory in SRAM macros** (`PROG_SRAM`, on in the ASIC). Each engine's 64 x 16 program RAM is 83,005 µm² as flops (yosys, `sg13cmos5l` typical corner; 1,024 flops), and the IHP macro `RM_IHPSG13_1P_64x16_c2` is 15,240 µm²: (the macros' areas are from their timing libraries). The macro has one port and a registered read, so `PioEngine` asks for the address of the *next* instruction (`nst.pc`; 0 while stopped) and `PioProgramSram` gives the port to the loader's writes (the engine is stopped while it loads). `make loaderSim` runs the protocol testbenches and the ASIC testbench again as `*SramTb` with `PROG_SRAM=1` (macro models in `Fpga/Sim/IhpSram`, from the PDK). The flow places and powers the macros with additions adapted from kdp1965/ihp-um-janestreet-prism: a PDN script without the per-macro grid (PDN-0233 otherwise), a step that runs the tile's Metal4 stripes over the macros' supply columns, trimmed SRAM LEFs and antenna diodes on the SRAM pins ([Asic/README.md](../../Asic/README.md)). Checked locally up to detailed routing; LVS and the IR-drop check are the `gds` workflow's. 
- **FIFOs in SRAM macros** (`FIFO_SRAM`, on in the ASIC). The two TX FIFOs are the dual-port macro `RM_IHPSG13_2P_64x32_c2` (64 words × 32 bits, 52,621 µm² each); the two RX FIFOs are 16 words of flops (`RX_FIFO_DEPTH`), because with all four FIFOs in macros global routing needed 84 % of what the macros left and failed (2026-12-12, [Asic/README.md](../../Asic/README.md)). An RX FIFO only has to hold what the engine pushes before the host reads it: a USB answer is 8 words, and every ASIC testbench passes at 8 and at 16; an engine that needs more joins its FIFOs (`joinRx`, 64 words), as the Ethernet receiver does. The data frame waits for its checksum in the TX FIFO itself ([staged](Engine.md#fifo)) instead of a buffer in `DataPush`. So the ASIC has a 64-word TX FIFO, a 16-word RX FIFO (64 joined) and 64-word frames, as the FPGA's frames, and runs every USB program. The final build (`33b45cb`): synthesis 361,561 µm² of standard cells (25,485 cells, with the PHY and `joinRx`) beside the four macros, and after routing 500,094 µm² of placed cells (taps and buffers included, fill not) and 135,723 µm² of macros, 52.6 % of the core. Earlier, with `SYNTH_STRATEGY` `DELAY 4`: 305,992 µm² of standard cells beside six macros, against 608,577 µm² for the last all-flop build with 4-word FIFOs (which placed at 50.8 % of the core); 32-word FIFOs in flops would have been 1,201,232 µm², about the whole core. The first signed-off SRAM layout (`AREA 0`, 2026-12-15, before the PHY): 471,510 µm² of placed cells (taps and buffers included, fill not) and 135,723 µm² of macros, 50.3 % of the 1,208,170 µm² core.
- **Closer to silicon, future work:** eager autopull; shift-then-stall on autopush (the engine stalls before shifting, which gives the same pushed word); a saturating 6-bit shift count (32 + 32 wraps to 0); the TX join (FJOIN_TX); state machines sharing instruction memory.

What runs in the FPGA and what stays on the laptop is discussed in [Host or FPGA](PioPrograms.md#hostVsFpga).
