# PIO on Pico and on FPGA: design, implementation, tests

This project runs the **same PIO programs** on two targets:

* a Raspberry Pi **Pico 2** (RP2350), which executes them on its hardware PIO block;
* a **Tang Primer 20K Dock** FPGA (Gowin GW2A-18), which executes them on
  `Fpga/Pio/PioEngine.sv`, a SystemVerilog implementation of the PIO state machine.

You write a protocol once in PIO assembly (`.pio`). The Pico build and the FPGA
build both start from that one source file, so the two cannot drift apart.
Eight protocols exist today: an 8N1 UART transmitter and receiver, SPI master modes 0 and 1, an I2C master, a PS/2 host, an SWD master, a JTAG master and a USB low-speed host (`UsbHost.pio`; the Pico's side is a low-speed device emulator, `UsbDevice.pio`).

Contents: [1 Overview](#1-overview) | [2 Quick start](#2-quick-start) |
[3 Repository layout](#3-repository-layout) | [4 Build flow](#4-build-flow) |
[5 PIO programs](#5-pio-programs) | [6 PioEngine](PioEngine.md) |
[7 FPGA top level](#7-fpga-top-level-fpgafpgatopv) | [8 Pico side](#8-pico-side) |
[9 Tests](#9-tests) | [10 Hardware test plan](HardwareTests.md) |
[11 Limitations and future work](#11-limitations-and-future-work)

---

## 1. Overview

```
 Pico/src/PioPrograms/<Name>.pio            one source of truth
        |
        +--> embassy pio_file! (compile time) --> Pico firmware (RP2350 PIO block)
        |
        +--> Tools/PioToHex (pio-parser, the same assembler embassy uses)
                  |
                  +--> Build/<Name>.hex     instruction words, one per line
                  +--> Build/<Name>.v       module <Name>Rom: instruction ROM + wrap + side-set
                             |
                             v
                     a ROM-driven engine (PioEngine + <Name>Rom + PioRomConfig); the testbenches and the board top
                     level (Fpga/PioLoadTop.sv) write .hex into a PioBlock's program RAM instead
                             |  yosys -> nextpnr-himbaechel -> gowin_pack
                             v
                     Build/PioLoadTop.fs  --openFPGALoader-->  Tang Primer 20K Dock
```

Design decisions:

* **One assembler.** `Tools/PioToHex` uses `pio-parser`, the crate behind
  embassy's `pio_file!` macro. The machine code on the FPGA is therefore
  bit-identical to what the Pico loads.
* **Program metadata comes from the program.** Wrap points and side-set
  settings (`.wrap_target`, `.wrap`, `.side_set`) are read from the `.pio` file
  and emitted into the generated ROM module. Settings that the Pico sets in
  Rust (`Config`) are ports of the engine, set by the FPGA top level.
* **No vendor primitives.** The engine simulates in Verilator (straight from the
  SystemVerilog) and synthesises with yosys (through `sv2v`) unchanged.

## 2. Quick start

Requirements: an [oss-cad-suite](https://github.com/YosysHQ/oss-cad-suite-build)
(yosys, nextpnr-himbaechel, gowin_pack, openFPGALoader, sv2v), Verilator (simulations, timing diagrams and lint), Rust, and for
the Pico `picotool`. Set `OSS_CAD_SUITE` to the suite directory; if it is unset
the build uses `~/oss-cad-suite`.

```sh
make sim            # simulate everything (no hardware needed)
make                # synth + place&route + bitstream -> Build/PioLoadTop.fs
make prog           # load the bitstream into FPGA SRAM (lost at power-off)
make flash          # write it to the board's flash (persistent)

make picoBuild BIN=PioUartPartner      # build Pico firmware
make picoFlash BIN=PioUartPartner      # flash (hold BOOTSEL while plugging in USB)

make pioHex         # assemble the .pio programs only
make clean
```

Useful overrides, all on the command line:

| Variable | Default | Meaning |
|---|---|---|
| `pioNames` | `UartTx UartRx` | programs to assemble; each is `Pico/src/PioPrograms/<Name>.pio` |
| `src` | `PioLoadTop` and the engine | Verilog files given to yosys |
| `top` | `PioLoadTop` | top module (also names `Build/<top>.fs` and `Fpga/<top>.cst`) |
| `cst` | `Fpga/$(top).cst` | pin constraints |
| `FREQ_MHZ` | `27` | timing target for nextpnr |
| `DEVICE` `FAMILY` `PACK_DEV` `BOARD` | Tang Primer 20K values | see `Fpga.mk` |
| `OSS_CAD_SUITE` | `~/oss-cad-suite` | tool suite sourced before every tool command |

## 3. Repository layout

```
Makefile                 settings; includes Pio.mk and Fpga.mk; the `sim` target
Pio.mk                   .pio -> Build/<Name>.{hex,v}; Pico build/flash targets
Fpga.mk                  generic FPGA flow: synth, pnr, pack, prog, flash, clean
TangPrimer20KDock.cst    full pin reference for the board (all commented out)
Fpga/
  Interfaces/            SystemVerilog interfaces (ByteStreamIf, FrameIf, WritePortIf, Pio...CfgIf, PioPinsIf, TxPortIf, RxPortIf) and packages (HostProtocolPkg, PioStatePkg)
  Pio/                   the PIO state machine and the UART host link, one module per file (see 6.1)
  PioLoadTop.sv/.cst     board top level for the UART-programmed engine (6.6, 6.7)
  Sim/                   testbenches: C++ <Name>Tb.cpp driving a SystemVerilog <Name>Dut.sv with plain ports
    ClockBench.h         time and clock handling shared by the C++ testbenches (checks, optional waveform)
    HostLink.h           host side of the UART link for the loader testbenches (frames, acks, RX words)
    FrameBuild.h         hand-built frames for ProgramLoaderTb and DataPushTb
    HostUartRxTb, HostUartTxTb, ProgramLoaderTb, DataPushTb, HostResponderTb,
    PioLoadTb, PioI2cTb, PioPs2Tb, PioSwdTb, PioJtagTb, PioJtagTapPioTb, PioSwdTargetPioTb, PioUartTb, PioUsbTb, PioUsbNrziTb, PioUsbTwoTb, PioUsbNrziRxTb, PioUsbCrcTb, PioLoadTopTb    UART link testbenches (.cpp + Dut.sv), from one module up to the board top level
    PioLoadCoreDut.sv    the one top level of the protocol testbenches: PioLoadCore + PioPads, pads and pulls set per testbench (Makefile)
    UsbBench.h           the USB bus on PioLoadCoreDut, shared by the USB testbenches
    PioEngineTb          the engine tests, on PioBlockDut.sv (18 PioBlocks with plain array ports)
    PioBlockBench.h      a block's program (Build/<Name>.hex and .json) and settings, for PioEngineTb and the Pico-side benches
    SpiSlaveModel.h, I2cSlaveModel.h, Ps2DeviceModel.h, SwdTargetModel.h, JtagTapModel.h, UsbDeviceModel.h   C++ device models, run by the testbenches
    UartModel.h          the host's ends of a UART line in C++ (a monitor that decodes, a transmitter)
    Programs/*.pio       test programs (simulation only)
Pico/                    Rust/embassy firmware (own README, Makefile, Cargo.toml)
  src/PioPrograms/       UartTx.pio, UartRx.pio, SpiCpha0.pio, SpiCpha1.pio, I2c.pio, Ps2.pio, Swd.pio, Jtag.pio, UsbHost.pio, UsbHostNrzi.pio, UsbHostNrziRx.pio, UsbHostNrziCrc.pio, UsbHostRx.pio  <- shared with the FPGA
                         (Pico-only emulator programs: JtagTap.pio, UsbDevice.pio, SwdTarget.pio)
  src/*.rs, src/bin/     drivers and example binaries
  Docs/                  cycle-by-cycle explanations of the UART programs
Tools/PioToHex/          host-side assembler front end (Rust): .hex, .v ROM, .json settings; Extensions.rs: xor, crc and set crc (6.14 of PioEngine.md); PioToHexExtensionTest.py
Tools/PioCrcModel.py     reference model of the engine's CRC unit (6.14); PioCrcModelTest.py checks it against zlib, binascii and PioUsb
Tools/PioLoad.py         assemble + load a program into the FPGA over UART (6.6)
Tools/PioJtag.py         JTAG master (idcode, ir, dr, swd-to-jtag); JtagDueCheck.py / JtagPicoCheck.py = board checks (T9)
Tools/PioUsb.py          USB low-speed host (enumerate, control transfers); UsbPicoCheck.py = board check (T11), UsbTwoPicoCheck.py (T12), UsbOnePicoCheck.py (T13), UsbCrcPicoCheck.py (T14), CrcHwCheck.py (CRC and XOR); UsbDeviceModel.py = device reference model
Tools/PioUsbNrzi.py      packets for the transmitter with NRZI and bit stuffing in PIO (UsbHostNrzi.pio, 6.12.1); TwoEngineUsbHost runs PioUsb.py's enumeration on it
                         and the receiver on the other engine (UsbHostRx.pio, 6.12.2)
                         (a one-engine variant with the receiver, UsbHostNrziRx.pio, 6.12.3; NrziUsbHost runs the enumeration on it)
Tools/PioToHexTest.py    tests of the assembler's relative-jump mode (6.13)
Tools/PioSpi.py          SPI transfers and the T4 loopback test through the loaded program
Tools/PioI2c.py          I2C transactions through the loaded I2c program;  I2cTransaction.py builds them
Tools/SpiPicoCheck.py    SPI check against the Pico as a slave (T6)
Tools/BuildSite.py       builds the documentation website in Site/ (make docSite)
Tools/PioTimingFigures.py  makes the website's timing diagrams from the simulation (make timingFigures)
Tools/PioFrame.py        builds and parses the host-link frames;  PioFrameTest.py = unit tests
Tools/PioLink.py         serial link: send frames, read acknowledgements and data;  PioLinkTest.py
src/, test/, info.yaml   Tiny Tapeout ASIC project (separate from the FPGA flow)
Build/                   generated, git-ignored
```

File and folder names are UpperCamelCase, variables and functions camelCase,
constants UPPER_CASE (organisation convention). Each hardware file holds one
module and stays under 250 lines; split a module rather than grow a file past that.

All hand-written hardware, including the test wrappers and the device models, is SystemVerilog
(`Fpga/**/*.sv`). `make sv2v` converts each file with `sv2v` to plain
Verilog-2005 in `Build/Sv/` (same sub-path, `.v` extension). Only that generated
Verilog is synthesised with yosys; it is git-ignored
and must not be edited. The generated ROM modules from `PioToHex` (`Build/*.v`)
are the other generated Verilog. The testbenches (`make sim`) and the timing
diagrams do not use the converted files: Verilator compiles the SystemVerilog
itself. To lint
the SystemVerilog itself (stricter than `sv2v`): `slang --ignore-unknown-modules
--timescale 1ns/1ps -I Fpga/Sim <files>`, or `verilator --lint-only`.

Related signals travel in SystemVerilog interfaces (`Fpga/Interfaces/`, one per
file, named `...If`). A module port is `FooIf.modport name`; the modport gives the
direction (`FrameIf.parser` drives, `FrameIf.sink` reads). `sv2v` cannot convert
a module with an interface port on its own: it inlines the module into whatever
instantiates it, which then references the signals hierarchically. The Makefile
therefore passes the interfaces and every module with an interface port (found by
the `If.modport` pattern) to each conversion; those modules' own `.v` files are
empty, and their logic appears inside the generated parent (`PioLoadTop.v`, the
testbench). Because of that inlining a testbench instance of a `...If` must not be
named like a testbench variable (for example `frame`, `out`), and a module with an
`inout` must keep plain ports (`PioPads`): the inlining turns the `inout` into a
one-way connection.

| Interface | Carries | Used by |
|---|---|---|
| `ByteStreamIf` | `data`, `valid`, `ready` | `HostUartRx` to `FrameParser`; `HostResponder` to `HostUartTx` |
| `FrameIf` | the pieces of a host frame (start, type, engine, length, payload byte and index, end, status) | `FrameParser` to `ProgramLoader`, `DataPush`, `PioLoadCore` |
| `WritePortIf` (`ADDR_W`, `DATA_W`) | `wrEn`, `addr`, `data` | configuration byte writes (`ProgramLoader` to `PioConfigRegs`), program memory writes (`ProgramLoader` to `PioProgramRam`) |
| `PioProgramCfgIf` | wrap bounds and side-set layout (what the assembler reports) | `PioConfigRegs` or `PioRomConfig` to `PioEngine`, `PioExecute` |
| `PioClockCfgIf` | clock divider `clkDivInt`, `clkDivFrac` | to `PioEngine` |
| `PioPinCfgIf` | pin mapping (in/out/set/side-set bases and counts, JMP pin), initial pin values and directions, pad output-enable inversion | to `PioEngine`, `PioExecute`; `padOeInvert` to `PioPads` |
| `PioShiftCfgIf` | shift direction, autopush/autopull, thresholds, STATUS source | to `PioEngine`, `PioExecute` |
| `TxPortIf`, `RxPortIf` | CPU side of the TX FIFO (`wrEn`, `wrData`, `full`, `level`) and RX FIFO (`rdEn`, `rdData`, `empty`, `level`) | `DataPush` and `HostResponder` to `PioBlock` |
| `PinWriteIf` | one pin vector's update requests: OUT/MOV, SET and side-set enables and data, and `sideCount` (one instance for the levels, one for the directions) | `PioExecute` to `PioPinUpdate` (with `PioPinCfgIf` for the bases and counts) |
| `PioPinsIf` | `pinsIn`, `pinsOut`, `pinsDir` | `PioBlock`, `PioLoadCore`, the top level and the testbenches (connected to `PioPads` member by member) |

The frame format constants (magic bytes, frame types, header size, status codes) are
in one package, `Fpga/Interfaces/HostProtocolPkg.sv`, which `FrameParser`,
`ProgramLoader`, `DataPush` and `HostResponder` import; it is passed to every
`sv2v` conversion like the interfaces. `Tools/PioFrame.py` holds the same values.

Instruction fields are named, not binary: `Fpga/Interfaces/PioIsaPkg.sv` has the
enums for the opcode, JMP condition, WAIT source, IN/MOV source, OUT/MOV/SET
destination and MOV operation, and `PioExecute`, `PioOperands` and `PioSourceMux`
`case` on them. The load frame's configuration byte numbers are the `cfgReg_t` enum
in `HostProtocolPkg`, and every state machine (`FrameParser`, `HostResponder`,
`HostUartRx`) uses a `state_t` enum.

`PioEngine`, `PioExecute`, `PioPinUpdate`, `PioBlock` and `PioConfigRegs` take the interfaces above, so
their port lists are short. A generated ROM has plain ports, so `PioRomConfig` fills the
four configuration interfaces from the ROM's wrap and side-set outputs plus parameters
(pin mapping, shift control, initial pins). No testbench uses it now: they write the
program into a `PioBlock` (`PioBlockBench.h`).
The registers of one state machine (pc, X, Y, OSR, ISR, their counts, delay, EXEC, IRQ
wait) are one `pioState_t` struct from `PioStatePkg`: `PioEngine` holds `st`, `PioExecute`
computes `nst` from it, and the reset value is all zero but `osrCount` = 32. The small combinational
helpers below `PioExecute` (`PioOperands`, `PioFifo`, `PioPinMerge`, ...) keep plain ports.

## 4. Build flow

### 4.1 `Tools/PioToHex`

```
PioToHex <file.pio> <outPrefix> [programName]
```

`programName` may be omitted when the file holds one program. For
`outPrefix = Build/UartTx` it writes:

* `Build/UartTx.hex`: one 16-bit instruction per line, usable with `$readmemh`.
* `Build/UartTx.v`: module `UartTxRom`:

```verilog
module UartTxRom (
    input  wire [5:0]  addr,         // PROG_ADDR_BITS wide (PioIsaPkg)
    output reg  [15:0] instr,        // asynchronous read
    output wire [5:0]  wrapBottom,   // .wrap_target
    output wire [5:0]  wrapTop,      // .wrap
    output wire [2:0]  sideSetCount, // includes the enable bit when optional
    output wire        sideSetOpt,
    output wire        sideSetPindirs
);
```

The ROM is an inline `case` (no file path baked into the Verilog) and returns
`jmp 0` for unused addresses. A program of up to 32 instructions is assembled as on silicon; up to 64 words need relative jumps
(`--relative` or the line `; PioToHex: relative`, see 6.13 of [PioEngine.md](PioEngine.md)). Errors (parse failures, unknown program name) exit
non-zero with a message.

### 4.2 Makefiles

* **`Pio.mk`** builds the tool (`cargo build`, only when its sources change) and
  assembles each name in `pioNames` with a pattern rule. The `.hex` and `.v` of
  a program come from one assembler run (a grouped target, GNU make 4.3+).
  The same rule assembles the test programs in `Fpga/Sim/Programs` into
  `Build/` (`simPioNames`). It also has `picoBuild` and `picoFlash`, which call
  `make -C Pico`.
* **`Fpga.mk`** is the generic flow: yosys `synth_gowin` -> `nextpnr-himbaechel`
  -> `gowin_pack` -> `openFPGALoader`. If `OSS_CAD_SUITE` is set (or
  `~/oss-cad-suite` exists) every tool command first sources
  `$OSS_CAD_SUITE/environment`; otherwise tools come from `PATH`.
* **`Makefile`** sets `top`, `pioNames`, `src`, `cst`, makes synthesis depend on
  the generated ROMs, and defines `sim`.

Editing a `.pio` file re-assembles it and re-runs synthesis automatically.

## 5. PIO programs

Both programs use **8 PIO cycles per bit**. Set the state machine clock divider
to `sysclk / (8 * baud)`. Each instruction costs 1 cycle plus its `[delay]`.

### 5.1 `UartTx.pio`

```
.wrap_target
    pull block          ; idle high; wait for a byte
    set pins, 0 [6]     ; start bit, 7 cycles low
    set x, 7            ; +1 cycle = 8; load bit counter
bitLoop:
    out pins, 1 [6]     ; one data bit, LSB first, 7 cycles
    jmp x-- bitLoop     ; +1 cycle = 8 per bit, 8 iterations
    set pins, 1 [6]     ; stop bit, 7 cycles (the next pull adds the 8th)
.wrap
```

Pins: `set pins` and `out pins` both map to the TX pin; shift direction right,
autopull off. Walkthrough: `Pico/Docs/PioUartExplained.md`.

### 5.2 `UartRx.pio`

```
start:
    wait 0 pin 0        ; stall until the start bit pulls the line low
    set x, 7 [10]       ; 8 bits to read; 11 cycles lands mid-bit 0
bitLoop:
    in pins, 1          ; sample one bit (shift right into ISR)
    jmp x-- bitLoop [6] ; 8 cycles per bit, 8 iterations
    jmp pin goodStop    ; stop bit must be high
    irq 4 rel           ; framing error: set flag 4 + SM number
    wait 1 pin 0        ; wait for the line to go idle
    jmp start           ; drop the byte
goodStop:
    push                ; no delay: slack in case the sender's clock is fast
```

Pins: `in pins`, `wait ... pin` and `jmp pin` all map to the RX pin. Shift
direction right, autopush off, so the received byte sits in bits **31:24** of
the word in the RX FIFO (read it and shift right by 24). Sampling happens
1.5 bit times after the start edge, then every 8 cycles; the stop bit is checked
9.5 bit times after the edge. Walkthrough: `Pico/Docs/PioUartRxExplained.md`.

### 5.3 Adding a program

1. Create `Pico/src/PioPrograms/Foo.pio` (at most 32 instructions to run on the Pico too, 64 with relative jumps, labels on
   their own line).
2. Use it from Rust with `pio_file!` (see `CustomPioUartTx.rs`).
3. Add `Foo` to `pioNames` and instantiate `FooRom` + a `PioEngine` in the FPGA
   top level, wiring the engine's configuration ports the way the Rust `Config`
   does (table in 6.3).

## 6. PioEngine (`Fpga/Pio/PioEngine.sv`)

The state machine itself (structure, instruction set, ports, differences from silicon, the UART host link,
the SPI, I2C, PS/2, SWD, JTAG (6.11) and USB low-speed host (6.12) programs' engine-side details) is described in [PioEngine.md](PioEngine.md);
sections 6.1 to 6.12 keep their numbers there.

## 7. FPGA top level (`Fpga/PioLoadTop.sv`)

The board top level is `PioLoadTop`: the engines are programmed over the Dock's USB-serial port (6.6, 6.7), so nothing protocol-specific is built in.
Pins (`Fpga/PioLoadTop.cst`):

| Port | Ball | Notes |
|---|---|---|
| `clk` | H11 | 27 MHz oscillator |
| `keyRstN` | T3 | key 2, idle high, low = restart (LVCMOS15, pull-up) |
| `ledN[3:0]` | N16 N14 L14 L16 | LEDs 2-5, active low |
| `uartTx` | M11 | to BL702 UART bridge |
| `uartRx` | T13 | from BL702 UART bridge (pull-up) |
| `pad[0]` ... `pad[4]` | L9 N8 N9 N7 N6 | PMOD J5 pins 5 to 9, 3.3 V, pull-up |

The PMOD pin numbers were read from the Dock schematic (sheet 6, `RGB LCD`): J5
and J6 are 2x6 sockets with **pins 1-2 = +3V3 (an output, never connect it),
pins 3-4 = GND**, and pins 5-12 carrying the signals listed in
`TangPrimer20KDock.cst`. Those nets are shared with the 40-pin LCD connector J7,
so leave an LCD unplugged. The schematic does not state bank voltages: bank 3
(where `L9` and `N8` live) also carries other 3.3 V peripherals and the pins are
constrained `LVCMOS33`, but measure or confirm the VCCIO of your board revision
before connecting a 3.3 V Pico. The key pin `T3` is in a 1.5 V bank, hence
`LVCMOS15`.

**Last build** (Gowin GW2A-18, yosys + nextpnr-himbaechel): 3239 / 20736 LUT4
(15%), 505 flip-flops, no block RAM, max frequency 76-82 MHz against a 27 MHz
target. About 1600 LUTs per engine: the shifters and pin loops are not
optimised.

## 8. Pico side

Everything lives in `Pico/` (see `Pico/README.md`).

| File | Role |
|---|---|
| `src/PioPrograms/UartTx.pio`, `UartRx.pio` | the shared programs |
| `src/CustomPioUartTx.rs` | loads `UartTx.pio`, configures the state machine, `write()` queues bytes |
| `src/CustomPioUartRx.rs` | loads `UartRx.pio`, pin pull-up, in/jmp pin, shift right, RX FIFO joined, `read()` returns `word >> 24` |
| `src/bin/PioUartPartner.rs` | PIO UART TX on GP16 and a PIO UART RX on GP18 with a frame checker (`src/UartFrames.rs`), the Pico's side of the FPGA UART test on the loadable-engine bitstream (T1, section 10.13) |
| `src/bin/SpiSlaveCounter.rs` | SPI0 slave, mode 1 (SCK GP18, MOSI GP16, MISO GP19, CSn GP17 held low), the partner of the FPGA's SPI master (T6, 10.8) |
| `src/bin/I2cSlaveRegisters.rs` | I2C1 slave at 0x50 (SDA GP18, SCL GP19) with a 256-byte register file, the partner of the FPGA's I2C master (T5, 10.7) |
| `src/StatusLed.rs` | onboard LED (GP25): off = idle, steady = all pass, blinking = failure seen |
| `src/bin/PioUartCustom.rs`, `UartCompare.rs`, `PicoUart.rs` | earlier comparison binaries (hardware UART vs PIO UART) |

Pin map (Pico 2): GP0/GP1 hardware UART0 TX/RX, GP2 PIO UART TX, GP3 PIO UART RX,
GP16, GP18, GP19 and GP20 are the shared FPGA-link wires (`docs/HardwareTests.md` 10.13): PIO UART TX/RX on GP16/GP18 (`PioUartPartner`), I2C1 SDA/SCL on
GP18/GP19 (`I2cSlaveRegisters`), SPI0 MOSI/SCK/MISO on GP16/GP18/GP19 (`SpiSlaveCounter`), and the PS/2, JTAG and SWD emulators.
Baud rate 115200, payload `AU`, 10 ms interval (`src/Board.rs`).

## 9. Tests

All tests are simulation, run with **`make sim`**. Each testbench is a C++ program
(`Fpga/Sim/<Name>Tb.cpp`, built on `ClockBench.h`) that drives a SystemVerilog top level
with plain ports (`Fpga/Sim/<Name>Dut.sv`: the design and, where the test needs them, the pads
and the buses; the protocol testbenches share one, `PioLoadCoreDut.sv`). The device models are
C++ (`Fpga/Sim/*Model.h`), part of the testbench. Verilator
(`--cc --exe --build --timing`) compiles both into one executable,
`Build/Verilator/<Name>Tb/V<Name>Tb`; `make -j sim` builds them in parallel. They need
no hardware. The C++ side owns the clock and the time, so an input it sets is seen by the
design at the next rising edge and there are no simulator races; an output read after
`clocks(n)` is the state just after that edge. Every testbench exits with 1 when a check
fails. Expected final output:

```
PASS: PioEngine testbench
```

Any failure prints `FAIL <check>: got <x> want <y>` and a `FAILED: n error(s)`
summary line.

### 9.1 `Fpga/Sim/PioEngineTb.cpp`

`PioEngineTb` releases reset once and runs nine independent tests one after the
other on one top level, `PioBlockDut.sv`: 18 `PioBlock`s side by side whose ports
are arrays (the `Slot` enum of the testbench says which block belongs to which test;
the Makefile sets the blocks' SM_IDs and FIFO depths). Before the reset ends the
testbench writes every block's program from `Build/<Name>.hex` and `.json`
(`PioBlockBench.h`) and sets its settings; the UART loopback lines, the shared IRQ
flags and the SPI slaves are wired in C++. The engines of a test stay disabled until
its function starts them: `runIsa` (the `isaSet` rows), `runAuto`, `runUartLoop`
(`pair`, TX monitor), `runFrameErr`, `runSpi` (9.4), `runStall`, `runShare` (two engines sharing the IRQ flags, 6.6.1 of [PioEngine.md](PioEngine.md)), `runCrc` (the CRC unit and XOR, five engines, 6.14) and `runRel` (relative jumps in a 57-word program, 6.13). It prints one PASS
line only if all nine finish without errors. A monitor in the testbench drains the RX
FIFOs into arrays.

| Block | Program | What it checks |
|---|---|---|
| `isaSet[0]` | `TestIsaA.pio` | `mov` (plain, invert `~`, bit-reverse `::`), `in` with right shift, `jmp x--` loop, `jmp pin`, `jmp !x`, `jmp x!=y`, `set`, `push`. Expects 7 words: `00000015`, `FFFFFFEA`, `A8000000`, `01230000`, `FFFFFFFF`, `A5000000`, `00000007` |
| `isaSet[1]` | `TestIsaB.pio` | `pull` block / `ifempty` / noblock, `out` to X/Y/pins, `out exec` (runs `set x, 9`), `push iffull` no-op, `irq set/clear/wait`, `wait gpio`, side-set, `set pins`, `set pindirs`. Expects words `0000BEEF`, `0000DEAD`, `00123456`, `00000009`, `00000011`; `pinsOut = 0000017F`, `pinsDir = 00000003`, IRQ flags `0x40` |
| `au` | `TestAuto.pio` | autopush at threshold 16 (`1A1A0000`) and autopull across two TX words (`BE`, `BA`, `44`) |
| `pair[0]` | `UartTx` + `UartRx` | loopback `Hello\x55` at divider 1.0; no IRQ flags |
| `pair[1]` | `UartTx` + `UartRx` | same at the real divider 29 + 76/256 |
| TX monitor | `UartTx` | independent of the RX engine: start bit low, byte `0x48` (`H`) LSB first with 8 clocks per bit, stop bit high |
| `PioSpiTest` | `SpiCpha0.pio`, `SpiCpha1.pio` | see 9.4 |
| `PioAutopushStallTest` | hand-coded `in pins,8 ; jmp 0` | autopush at 16 bits into a 4-word RX FIFO nobody reads: after the engine has stalled on a full FIFO, the FIFO is drained slowly and all eight words (the last four pushed after the stall) are `0000A5A5`; an engine that keeps shifting while stalled pushes `A5A5A5A5` |
| `fe` (`SM_ID=1`) | `UartRx` | good byte, byte with low stop bit (dropped, RX level unchanged, IRQ flag 5 = 4 + `SM_ID`), good byte |

The test programs are ordinary `.pio` files assembled by the same tool, so the
tests also exercise the assembler.

### 9.3 Confidence

The engine testbench was validated by **mutation**: deliberately breaking the
engine (ignoring delays, bit-reverse, IN shift direction, `jmp x--` decrement,
relative-IRQ numbering) made it fail every time. One gap was found and closed:
a delay bug that affects TX and RX equally was invisible to the loopback, so the
independent TX waveform monitor was added.

Not covered: expected values were derived from the PIO instruction set
documentation, not compared against silicon; WAIT with JMPPIN source, MOV STATUS,
MOV to PINDIRS and `PUSH` noblock on a full FIFO are implemented but not
exercised. These are simulation tests only; the hardware results are in
section 10.5.

### 9.4 SPI on the generic block (`runSpi` in `Fpga/Sim/PioEngineTb.cpp`)

SPI master programs from `Pico/src/PioPrograms/` (`SpiCpha0.pio`, mode 0;
`SpiCpha1.pio`, mode 1; 4 PIO cycles per bit, SCK on the side-set pin) are
written into a `PioBlock` through its program write port and run against
`SpiSlaveModel` (`Fpga/Sim/SpiSlaveModel.h`, 32-bit message, selectable CPHA).
Pins: MOSI 0 (OUT), SCK 1 (side-set), MISO 2 (IN); chip select is a testbench
signal. Frames are 8 bits, MSB first (shift left, autopush/autopull threshold 8).

Four runs reuse the same block, reloading the program and configuration between
them: mode 0 and mode 1 at divider 4, then at divider 2, sending four bytes each
time. Each run checks that the four RX words equal the bytes the slave sent, that
the slave received the four bytes the master sent, and that SCK is idle low
afterwards. Loading the wrong program makes the test fail.

At divider 1 the MISO bytes come back shifted by one bit (the input synchroniser
delay, see 6.4), so the test uses dividers 2 and 4. The SPI programs also run on the board (T4 loopback, 10.6), and
`Pico/src/bin/SpiSlaveCounter.rs` is the Pico's SPI slave for T6 (10.8).

### 9.5 The UART host link (`make loaderSim`, `make toolsTest`)

Tests build up from one module to the board top level:

| Test | Level | What it checks |
|---|---|---|
| `HostUartRxTb` (C++) | receiver, 27 MHz / 115200 | back-to-back bytes; transmitters 3 % slow and 3 % fast; a bad stop bit (one error, no byte, next byte fine); a 20-bit break (one error); a quarter-bit glitch (ignored) |
| `HostUartTxTb` | transmitter | start/data/stop levels at 234 clocks per bit, `ready` low while a byte is on the wire, back-to-back bytes decoded by an independent receiver |
| `ProgramLoaderTb` | `FrameParser` + `ProgramLoader` + `PioConfigRegs` + `PioProgramRam`, bytes fed directly, frames built by hand (`FrameBuild.h`) | a good load frame (all 26 settings and the words); reload while running (run drops when the load type arrives); status 1 bad checksum, 2 bad type, 3 bad length, 4 timeout; noise and a stray magic byte before a frame; a 32-word program |
| `DataPushTb` | `FrameParser` + `ProgramLoader` + `DataPush` | refused with status 5 while stopped; pushed words and order; a data frame leaves the running program alone; status 6 when the FIFO is too full (and the exact-fit case); nothing pushed for a bad checksum, length or timeout; the largest frame (8 words in this bench, whose FIFO is 8; the board build takes 64) |
| `PioFifoD2Tb`, `PioFifoD8Tb`, `PioFifoD64Tb`, `PioFifoD512Tb` (one `PioFifoTb.cpp`, built per depth, `PioFifo` as the top level; 64 and 512 are block RAM) | random write/read phases against a reference queue, every clock: first-word-fall-through data, level, full and empty, writes into a full and reads from an empty FIFO ignored, a push and a pop on one clock, the bypass when a word is read as it is written; mutation-checked |
| `HostResponderTb` | `HostResponder` with a stub FIFO per engine | exact acknowledgement and data frame bytes and checksums; the type bytes `91` and `92` of engine 1 and their checksums; data frames alternating between the engines when both have words, each popping its own FIFO; the cap on words per frame; acknowledgement before waiting data; a slow transmitter loses nothing |
| `PioLoadTb` | `PioLoadCore` end to end, real UART timing, nothing but the two serial lines | frames made by `PioLoad.py` and `PioSpi.py` go in bit by bit; data before any program (status 5); `SpiCpha0` loads and a 4-byte transfer matches the slave both ways; `SpiCpha1` loads over it; a corrupted load frame (status 1, engine stopped, data refused); bad type and bad length; a slow program makes a second data frame fail with status 6; reload and transfer again |
| `PioI2cTb` | `PioLoadCore` + `PioPads` (inverted output enables) + two `I2cSlaveModel`s on a `tri1` open-drain bus, real UART timing | the I2c program and every transaction come from `PioLoad.py` and `PioI2c.py`; write 0x50 `[10 AB CD]` (every byte echoes, registers hold the data, one start and one stop); write the pointer, repeated start, read 3 (echoes and data, the master's NAK ends the read); every transaction ends with the zero end marker word; an unanswered address (the echo arrives, then the program halts with SCL low, no stop and no end marker); reload recovers; the same against 0x51, which stretches SCL after every byte; the lines are released between transactions; the start hold and stop setup times are at least 500 ns (8 PIO cycles, so an EXEC'd instruction's delay is really applied) |
| `PioPs2Tb` | `PioLoadCore` + `PioPads` + a `Ps2DeviceModel` keyboard on a `tri1` open-drain bus, real UART timing | the Ps2 program and every byte come from `PioLoad.py` and `PioPs2.py`; FF -> FA AA; ED then 02 -> FA, FA (the LED command takes a second byte); EE -> EE; F2 -> FA AB 83; F4 -> FA and eight scan codes (1C F0 1C E0 75 E0 F0 75); a byte with bad parity -> FE; every device frame has start 0, odd parity and stop 1 and the low 21 bits clear; the keyboard receives each byte intact (the host's clock inhibit, start bit, data, parity and stop bit), the inhibit lasts at least 100 us, and there is exactly one clock inhibit per byte sent, so no glitch while the program loads; the lines are released between transactions |
| `PioSwdTb` | `PioLoadCore` + `PioPads` + a `SwdTargetModel` multidrop debug port on a pulled-up bus, real UART timing | the Swd program and the script (`PioSwd.py scriptPhases`, frames in `Build/Frames/Swd_*.hex` and `Swd_rx.txt`): line reset, JTAG-to-SWD, line reset and TARGETSEL (the target model ignores everything until it sees its ID); a DPIDR read that gets WAIT first (the model's first answer), the abort, then OK and the IDCODE `0BC12477` with its parity; a CTRL/STAT write of `50000000` and its read-back `F0000000`; a SELECT write; every word that comes back (14), the acknowledge codes, the target's counts (2 line resets, the select sequence read as one bad request, 1 TARGETSEL, 6 requests, 1 WAIT, 4 OK, no data parity errors) and the values the debug port ended up with; SWCLK idles high, SWDIO is released (pulled up) after the load and driven low after the last write phase |
| `PioLoadTopTb` | the board top level `PioLoadTop` with a MOSI-to-MISO jumper on the pad nets | load `SpiCpha0`, send eight bytes, all come back unchanged through the pins (the T4 loopback); then two 64-word frames, all 128 words back in order; a released pad floats high; the status LEDs |
| `PioJtagTb` | `PioLoadCore` + `PioPads` + a `JtagTapModel` TAP on a pulled-up bus, real UART timing | the Jtag program and the script (`PioJtag.py scriptPhases`, frames in `Build/Frames/Jtag_*.hex`, with the RX word counts, the clocks of each primitive and the scans to check in `Jtag_rx.txt`, `Jtag_prims.txt` and `Jtag_scan.txt`): reset, IDCODE read (`1BA00477`), an instruction scan that captures `0001`, USER register writes read back one scan later (`00000000`, `CAFEF00D`), BYPASS with a one-bit delay (`A5` -> `4A`), and a second reset that selects IDCODE again; the 196 TCK clocks, every scan result, the TAP's counts (1 entry into Test-Logic-Reset, 2 instruction scans of 8 bits, 5 data scans of 136 bits) and the register values it ended up with; TCK idles high, TDO is released |
| `PioJtagTapPioTb` | the same master as `PioJtagTb` (divider 8) against the Pico's PIO TAP emulator: a `PioBlock` running the assembled `JtagTap.pio` with the Pico's pin map (TCK GPIO 16, TDI and TMS GPIO 18 and 19, TDO GPIO 20), and a behavioural stand-in for core 1 that steps a `JtagTapModel` 6 clocks after each RX word | the same script and every check of `PioJtagTb` (7 scans, 196 clocks, the TAP's counts and register values), so TDO from the PIO program, and TDI and TMS sampled at the rising edge, are proved against the real master. Sweeping the stand-in's latency showed scans correct up to 52 clocks (1.9 us, with the high phase of TCK 1.2 us) and wrong from 58, so the default has about 9 times margin. On the board the real core 1 step measured 46 cycles at most (0.31 us at 150 MHz), and the check passed 30 of 30 runs at every master divider from 8 down to 2 (TCK 1.5 MHz; `docs/HardwareTests.md` 10.11, variant B) |
| `PioSwdTargetPioTb` | the same master as `PioSwdTb` (divider 4) against the Pico's PIO SWD target emulator: a `PioBlock` running the assembled `SwdTarget.pio` with the Pico's pin map (SWCLK GPIO 16, SWDIO GPIO 18, in and out), and a behavioural stand-in for core 1 that steps a `SwdTargetModel` 3 clocks plus 6 after each RX word | the same script and every check of `PioSwdTb` (14 words, 2 line resets, 1 bad request, 1 TARGETSEL, 6 requests, 1 WAIT, 4 OK, the register values), so SWDIO from the PIO program, the sample taken at the rising edge and the hand-over of the line between the master's pad and the target's are proved against the real master. Sweeping the stand-in's latency showed words correct up to 22 clocks (0.8 us) and wrong from 30, so the default has about 3.5 times margin. On the board the real core 1 step measured 54 cycles at most (0.36 us at 150 MHz, 36 on average) and the check passed 100 of 100 runs at master divider 2 (SWCLK 1.5 MHz) and at every divider from 3 to 8; it fails at 1 (`docs/HardwareTests.md` 10.12) |
| `PioUartTb` | `PioLoadCore` (two engines) + `PioPads` with a UART peer (`UartTxModel`, 8N1 at 115200 baud) on the FPGA's RX pad 0 and an independent `UartMonitor` on its TX pad 1, real timing | the UartRx and UartTx programs loaded one after the other through the loader, as on the board (state machine clocked at 27 MHz / 29.296875, the settings of `Tools/PioUart.py`): the peer's 12 bytes (including 00, FF, 55, AA) come back as RX words with the byte in bits 31:24, in order; then the 8 bytes sent from the host are decoded on the TX pin exactly and in order, with no framing error; both pins idle high before, between and after; then **full duplex on the two engines**: the transmitter on engine 0 and the receiver loaded on engine 1 (type `11` and `92` frames), the host sending 8 bytes while the peer sends 12, all of them out of the TX pin and back as RX words of engine 1; and again with the roles swapped (transmitter on engine 1 with `12` data frames, receiver on engine 0). With the engine mask of `PioSlice` removed the test fails (36 errors) |
| `PioUsbTb` | `PioLoadCore` with the UsbHost program's pins (D+ pad 1, D- pad 2) on a USB low-speed bus (`PioLoadCoreDut` with `PioPads`, the host's pull-down on D+ and the device's pull-up on D-; `UsbBench.h` flags when both drive) and a C++ low-speed device (`UsbDeviceModel.h`), real timing | a whole enumeration through the loader, the 52 frames of `Tools/PioUsb.py script`: a 12 ms bus reset by starving the sender, GET_DESCRIPTOR at address 0, SET_ADDRESS 5, the device and configuration descriptors, SET_CONFIGURATION 1 and 3 polls; **every one of the 140 RX words the engine returns equals the Python model's prediction** (SYNC, NRZI, stuffing, CRC and EOP of the device's answers, so the host's samples and both codecs agree bit for bit), the device ended as reset once, address 5, configuration 1, 3 reports acknowledged, no undecodable packet, the host and the device never driving at once, the bus idle J before and after; a sampling point moved into the next bit makes it fail (107 errors) |
| `PioFrameTest.py`, `PioLinkTest.py`, `PioI2cTest.py`, `PioPs2Test.py`, `Ps2PicoCheckTest.py`, `PioSwdTest.py`, `PioJtagTest.py`, `JtagPicoCheckTest.py`, `JtagDueCheckTest.py`, `SwdTargetCheckTest.py`, `SwdPicoCheckTest.py`, `SwdCaptureTest.py`, `PioUartTest.py`, `UartPicoCheckTest.py`, `PioUsbTest.py`, `UsbPicoCheckTest.py` | Python | exact frame bytes, checksum for 200 random frames, divider encoding, threshold 32, bad-input rejection, response parsing (split reads, noise, bad checksum), acknowledgement and word reading with a fake serial port (data before an acknowledgement is kept); the SDK's start/stop/address/data words, the end marker, echo checking, a missing marker reported as no acknowledge, retry on a full FIFO; the PS/2 odd parity bit, the word that makes the program send a byte, decoding of a device frame and each framing fault, waiting for the send-done marker, and the expected replies of the keyboard emulator; the SWD request bytes (`A5` DPIDR read, `81` ABORT write, `8D`/`A9` CTRL/STAT read/write, `B1` SELECT write, `BD` RDBUFF read, `99` TARGETSEL write), primitive words, the grouping into frames, WAIT retried and FAULT and parity errors reported against a fake multidrop target, a wrong TARGETSEL leaving the target silent, and the DPIDR decoding |

The hand-built frames (`ProgramLoaderTb`, `DataPushTb`) and the tool-built frames
(`PioLoadTb`) are independent, so a layout or byte-order mismatch between the
Python tools and the Verilog fails the end-to-end test. `PioLoadTb` and
`PioLoadTopTb` read the frames written by the Makefile into `Build/Frames/`.

### 9.6 Formal proofs (`make formal`)

Beside the simulations, SymbiYosys proves properties for every input rather than for the
stimuli a testbench chooses (`Formal/`, see the README for the table): the FIFO, the clock
divider and the SRAM program memory against reference models, the whole instruction set in
one step from any state (`Formal/PioIsaSpec.sv`, written from the datasheets), and the host
link's receive side (frame format, loader, data push). Most are unbounded (k-induction).
They found three bugs the simulations had missed (the divider at 65535, the delay of an
EXEC, a chained EXEC), all fixed.

## 10. Hardware test plan

The tests T1 to T15 (wiring, expected results, the Pico firmware each one uses) are in
[HardwareTests.md](HardwareTests.md); sections 10.1 to 10.18 are the tests.

## 11. Limitations and future work

* One state machine per engine, no FIFO joining; the loader has two engines (6.6) that share the pads and the one 115200-baud
  serial link (a higher baud rate is a `BAUD` parameter, not tested). The UART host link (6.6) loads
  one program and its settings per engine; there is no run-time register read-back.
* **I2C** (6.8) passed on the board against the Pico as a slave (T5, 10.7), at up to about
  100 kHz with only the weak internal pull-ups, but no real I2C device other than that and no
  logic-analyser capture yet. A NAK halts the program and only a reload recovers (the host
  cannot clear IRQ flags). The program is the SDK's, so there is no 10-bit
  addressing and no multi-master arbitration beyond the echo check. Long
  transactions are sent as 8-word frames (the loader takes up to 64 and its FIFOs hold 512 words).
* **SPI chip select** is not driven by the SPI programs. The T4 loopback needs
  none; a real device needs CS from a program variant (for example a second
  side-set bit) or another PIO pin.
* **SPI at divider 1** reads MISO one bit late: the always-on two-flop input
  synchroniser has no bypass (6.4). Use a divider of 2 or more.
* The data path moves whole 32-bit words (an SPI byte costs 4 bytes each way) and
  the loader link is 115200 baud; a faster rate needs a fractional bit clock in
  `HostUartRx`/`HostUartTx` (921600 baud is about 3 % off with an integer divide).
* T4 passed on the board with a loopback jumper only; no real SPI device and no
  logic-analyser capture of SCK yet.
* The Tiny Tapeout ASIC top level `tt_um_pioEmulator` (`Fpga/PioAsicTop.sv`, 8x4 tiles) is simulated only; synthesised area is 0.46 mm² (yosys, `sg13cmos5l` typical corner), no GDS run yet.
* **Program memory in SRAM macros (`PROG_SRAM`, off by default):** each engine's 64 x 16 program RAM is 83,005 um² as flops (yosys, `sg13cmos5l`
  typical corner; 1,024 flops) and the IHP macro `RM_IHPSG13_1P_64x16_c2` is 15,240 um², about 135,000 um² (29 %) less for the two engines.
  The macro has one port and a registered read, so `PioEngine` asks for the address of the *next* instruction (`nst.pc`; 0 while stopped) and
  `PioProgramSram` gives the port to the loader's writes (the engine is stopped while it loads). It is simulated: `make loaderSim` runs fourteen
  protocol testbenches and the ASIC testbench again as `*SramTb` with `PROG_SRAM=1` (macro models in `Fpga/Sim/IhpSram`, from the PDK), all pass.
  Not done: the physical flow. The stock Tiny Tapeout `config.json` has no macro placement, and the example project that places these macros
  (kdp1965/ihp-um-janestreet-prism) needs custom LibreLane steps for the power stripes (pdngen fails with PDN-0233 on the single-layer grid)
  and runs for about 50 minutes. The FIFOs and the data-frame buffer (4 x 32 bits) stay in flops: the smallest dual-port macro is far bigger.
* Match silicon more closely: eager autopull, shift-then-stall on autopush (the
  engine stalls before shifting, which gives the same pushed word), a
  saturating 6-bit shift count (32 + 32 wraps to 0), joined FIFOs, multiple
  state machines sharing IRQ flags and instruction memory.
