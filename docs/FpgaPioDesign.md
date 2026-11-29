# PIO on Pico and on FPGA: design, implementation, tests

This project runs the **same PIO programs** on two targets:

* a Raspberry Pi **Pico 2** (RP2350), which executes them on its hardware PIO block;
* a **Tang Primer 20K Dock** FPGA (Gowin GW2A-18), which executes them on
  `Fpga/Pio/PioEngine.sv`, a SystemVerilog implementation of the PIO state machine.

You write a protocol once in PIO assembly (`.pio`). The Pico build and the FPGA
build both start from that one source file, so the two cannot drift apart.
Six programs exist today: an 8N1 UART transmitter and receiver, SPI master modes 0 and 1, an I2C master, a PS/2 host and an SWD master.

Contents: [1 Overview](#1-overview) | [2 Quick start](#2-quick-start) |
[3 Repository layout](#3-repository-layout) | [4 Build flow](#4-build-flow) |
[5 PIO programs](#5-pio-programs) | [6 PioEngine](#6-pioengine-fpgapioenginev) |
[7 FPGA top level](#7-fpga-top-level-fpgafpgatopv) | [8 Pico side](#8-pico-side) |
[9 Tests](#9-tests) | [10 Running on hardware](#10-running-on-hardware) |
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
                     Fpga/UartEcho.sv = PioEngine + <Name>Rom (+ FIFO glue)
                             |  yosys -> nextpnr-himbaechel -> gowin_pack
                             v
                     Build/FpgaTop.fs  --openFPGALoader-->  Tang Primer 20K Dock
```

Design decisions:

* **One assembler.** `Tools/PioToHex` uses `pio-parser`, the crate behind
  embassy's `pio_file!` macro. The machine code on the FPGA is therefore
  bit-identical to what the Pico loads.
* **Program metadata comes from the program.** Wrap points and side-set
  settings (`.wrap_target`, `.wrap`, `.side_set`) are read from the `.pio` file
  and emitted into the generated ROM module. Settings that the Pico sets in
  Rust (`Config`) are ports of the engine, set by the FPGA top level.
* **Plain Verilog-2005.** The engine has no vendor primitives, so it simulates in
  iverilog and synthesises with yosys unchanged.

## 2. Quick start

Requirements: an [oss-cad-suite](https://github.com/YosysHQ/oss-cad-suite-build)
(yosys, nextpnr-himbaechel, gowin_pack, openFPGALoader, iverilog), Rust, and for
the Pico `picotool`. Set `OSS_CAD_SUITE` to the suite directory; if it is unset
the build uses `~/oss-cad-suite`.

```sh
make sim            # simulate everything (no hardware needed)
make                # synth + place&route + bitstream -> Build/FpgaTop.fs
make prog           # load the bitstream into FPGA SRAM (lost at power-off)
make flash          # write it to the board's flash (persistent)

make picoBuild BIN=PioUartLoopback     # build Pico firmware
make picoFlash BIN=PioUartLoopback     # flash (hold BOOTSEL while plugging in USB)

make pioHex         # assemble the .pio programs only
make clean
```

Useful overrides, all on the command line:

| Variable | Default | Meaning |
|---|---|---|
| `pioNames` | `UartTx UartRx` | programs to assemble; each is `Pico/src/PioPrograms/<Name>.pio` |
| `src` | top, engine, FIFO, generated ROMs | Verilog files given to yosys |
| `top` | `FpgaTop` | top module (also names `Build/<top>.fs` and `Fpga/<top>.cst`) |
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
  UartEcho.sv            UART echo from two engines (the core of FpgaTop)
  FpgaTop.sv             board top level: UartEcho with the board pins only
  FpgaTop.cst            pins used by FpgaTop
  PioLoadTop.sv/.cst     board top level for the UART-programmed engine (6.6, 6.7)
  Hdmi/                  HDMI colour bar and UART text terminal demos
  Sim/
    PioEngineTb.sv       runs the engine test modules below side by side
    Pio{Isa,Auto,UartLoop,FrameErr,Spi}Test.sv   the engine test modules
    SpiSlaveModel.sv     behavioural SPI slave (CPHA 0 or 1)
    HostUartRxTb, HostUartTxTb, ProgramLoaderTb, DataPushTb, HostResponderTb,
    PioLoadTb, PioI2cTb, PioLoadTopTb    UART link testbenches, from one module up to the board top level
    I2cSlaveModel.sv     behavioural I2C slave (register file, optional clock stretching)
    FrameBuild.svh       frame helpers for the byte-level testbenches
    TbCheck.svh          shared `check` task for the test modules
    FpgaTopTb.sv         FpgaTop echo testbench at real timing
    Programs/*.pio       test programs (simulation only)
Pico/                    Rust/embassy firmware (own README, Makefile, Cargo.toml)
  src/PioPrograms/       UartTx.pio, UartRx.pio, SpiCpha0.pio, SpiCpha1.pio, I2c.pio, Ps2.pio, Swd.pio  <- shared with the FPGA
  src/*.rs, src/bin/     drivers and example binaries
  Docs/                  cycle-by-cycle explanations of the UART programs
Tools/PioToHex/          host-side assembler front end (Rust): .hex, .v ROM, .json settings
Tools/PioLoad.py         assemble + load a program into the FPGA over UART (6.6)
Tools/PioSpi.py          SPI transfers and the T7 loopback test through the loaded program
Tools/PioI2c.py          I2C transactions through the loaded I2c program;  I2cTransaction.py builds them
Tools/SpiPicoCheck.py    SPI check against the Pico as a slave (T9)
Tools/BuildSite.py       builds the documentation website in Site/ (make docSite)
Tools/PioTimingFigures.py  makes the website's timing diagrams from the simulation (make timingFigures)
Tools/PioFrame.py        builds and parses the host-link frames;  PioFrameTest.py = unit tests
Tools/PioLink.py         serial link: send frames, read acknowledgements and data;  PioLinkTest.py
Tools/SerialTest.py      laptop-side serial tester: loop / serve / list (pyserial)
Tools/StreamCompare.py   byte-stream comparison used by SerialTest.py
src/, test/, info.yaml   Tiny Tapeout ASIC project (separate from the FPGA flow)
Build/                   generated, git-ignored
```

File and folder names are UpperCamelCase, variables and functions camelCase,
constants UPPER_CASE (organisation convention). Each hardware file holds one
module and stays under 250 lines; split a module rather than grow a file past that.

All hand-written hardware, including the testbenches, is SystemVerilog
(`Fpga/**/*.sv`). `make sv2v` converts each file with `sv2v` to plain
Verilog-2005 in `Build/Sv/` (same sub-path, `.v` extension). Only that generated
Verilog is simulated with iverilog and synthesised with yosys; it is git-ignored
and must not be edited. The generated ROM modules from `PioToHex` (`Build/*.v`)
are the other generated Verilog. `sv2v` drops `` `timescale ``, so the simulation
targets compile a generated `Build/Sv/Timescale.v` (1 ns / 1 ps) first. To lint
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
| `FrameIf` | the pieces of a host frame (start, type, length, payload byte and index, end, status) | `FrameParser` to `ProgramLoader`, `DataPush`, `PioLoadCore` |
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
`HostUartRx`, `TextDisplay`) uses a `state_t` enum.

`PioEngine`, `PioExecute`, `PioPinUpdate`, `PioBlock` and `PioConfigRegs` take the interfaces above, so
their port lists are short. A generated ROM has plain ports, so `PioRomConfig` fills the
four configuration interfaces from the ROM's wrap and side-set outputs plus parameters
(pin mapping, shift control, initial pins); `UartEcho` and the engine testbenches use it.
The registers of one state machine (pc, X, Y, OSR, ISR, their counts, delay, EXEC, IRQ
wait) are one `pioState_t` struct from `PioStatePkg`: `PioEngine` holds `st`, `PioExecute`
computes `nst` from it, and the reset value is `STATE_RESET`. The small combinational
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
    input  wire [4:0]  addr,
    output reg  [15:0] instr,        // asynchronous read
    output wire [4:0]  wrapBottom,   // .wrap_target
    output wire [4:0]  wrapTop,      // .wrap
    output wire [2:0]  sideSetCount, // includes the enable bit when optional
    output wire        sideSetOpt,
    output wire        sideSetPindirs
);
```

The ROM is an inline `case` (no file path baked into the Verilog) and returns
`jmp 0` for unused addresses. A program is limited to 32 instructions, the size
of PIO instruction memory. Errors (parse failures, unknown program name) exit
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

1. Create `Pico/src/PioPrograms/Foo.pio` (at most 32 instructions, labels on
   their own line).
2. Use it from Rust with `pio_file!` (see `CustomPioUartTx.rs`).
3. Add `Foo` to `pioNames` and instantiate `FooRom` + a `PioEngine` in the FPGA
   top level, wiring the engine's configuration ports the way the Rust `Config`
   does (table in 6.3).

## 6. PioEngine (`Fpga/Pio/PioEngine.sv`)

One PIO state machine, single clock domain, parameters `SM_ID` (used by
relative IRQ indices) and `FIFO_DEPTH` (power of two, default 4).

### 6.1 Structure

`PioEngine` holds the registers and wires the pieces together; everything
else is combinational or a small helper, one module per file in `Fpga/Pio/`:

| Module | Role |
|---|---|
| `PioEngine` | registers (pc, X, Y, OSR, ISR, counts, delay, EXEC, pins, IRQ flags) and wiring |
| `PioExecute` | next-state logic for one tick: JMP, WAIT, IN, OUT, PUSH/PULL, MOV, IRQ, SET |
| `PioOperands` | field decode, IN/MOV source, MOV transform, IN/OUT shift results and autopull decision |
| `PioDecode`, `PioSourceMux`, `PioShiftIn`, `PioShiftOut` | pieces of `PioOperands` |
| `PioPinUpdate`, `PioPinMerge` | apply OUT/MOV, SET and side-set writes to the pin level and direction vectors |
| `PioClockDivider` | 16.8 fractional divider producing `tick` |
| `PioInputSync` | two-flop input synchroniser |
| `PioFifo` | TX and RX FIFOs |
| `PioProgramRam` | 32 x 16-bit program memory with a host write port |
| `PioRomConfig` | fills the configuration interfaces for an engine whose program comes from a generated ROM (`UartEcho`, testbenches) |
| `PioBlock` | generic block: `PioProgramRam` + `PioEngine`, no protocol built in (see 6.5) |
| `HostUartRx`, `HostUartTx`, `FrameParser`, `ProgramLoader`, `PioConfigRegs`, `DataPush`, `HostResponder`, `PioLoadCore` | the UART host link (see 6.6) |
| `PioPads`, `PulseStretch` | pad cells for the low PIO pins; LED pulse stretcher |


```
 pinsIn -> 2-flop sync -> pinsSync
 clk -> clock divider ---- tick --------------------------+
                                                           v
 instrAddr = pc -> ROM (async) -> instr      +-------------------------------+
                  (or execInstr if EXEC)  -> | always @*  next-state logic   | -> nst (next state)
 TX FIFO <- CPU     TX FIFO -> OSR  ------>  | decode, execute, stall, side- |
 RX FIFO -> CPU     ISR -> RX FIFO  <------  | set, pc/wrap, FIFO push/pop   |
                                             +-------------------------------+
                                                           | registered on clk
                                                           v
                              pc x y osr isr osrCount isrCount delayCnt execValid
                              irqFlags pinsOut pinsDir ...
```

* **Fetch** is combinational: `instrAddr = pc`, and the ROM answers in the same
  cycle, so one instruction completes per tick.
* **Tick.** A fractional divider generates `tick`; the state machine advances
  only on ticks. With `clkDivInt`/`clkDivFrac` the divide ratio is
  `clkDivInt + clkDivFrac/256`; the period alternates between `int` and `int+1`
  using an 8-bit phase accumulator. Between ticks nothing changes except the
  input synchroniser and FIFOs.
* **Next-state logic** is one `always @*` block that computes the next state `nst`
  (the `pioState_t` struct held as `st` in `PioEngine`) and the FIFO push/pop strobes from the current state; one clocked block
  registers them. Keeping all state updates in one place makes stalls and
  autopush/pull easy to reason about.
* **Stall.** A stalled instruction changes nothing (PC, delay and registers stay)
  and is retried on the next tick. Side-set is still applied every cycle the
  instruction is active, as on silicon.
* **Delay.** When an instruction completes, `delayCnt` is loaded from the delay
  field and the following ticks are spent counting it down. Delay bits are
  `5 - sideSetCount` wide.
* **PC.** After a completed instruction: taken jump -> target; otherwise
  `wrapTop` -> `wrapBottom`, else `pc + 1`.
* **Disabled / reset.** While `enable` is low the engine holds `pc = 0`, clears
  X, Y, OSR, ISR and both FIFOs, marks the OSR empty (`osrCount = 32`) and drives
  `pinsOut`/`pinsDir` from `pinsOutInit`/`pinsDirInit`. This stands in for the
  Pico's `set_pins`/`set_pin_dirs` calls before `set_enable(true)`.

### 6.2 Instruction set

Encoding is the RP2040/RP2350 one: `[15:13]` opcode, `[12:8]` delay/side-set,
`[7:0]` operands.

| Opcode | Instruction | Behaviour in the engine |
|---|---|---|
| `000` | `JMP` | conditions: always, `!x`, `x--` (decrements even when not taken), `!y`, `y--`, `x!=y`, `pin` (via `jmpPin`), `!osre` |
| `001` | `WAIT` | polarity + source: GPIO (absolute), PIN (`inBase`-relative), IRQ (waiting for 1 clears the flag), JMPPIN. Stalls until satisfied |
| `010` | `IN` | sources pins (rotated by `inBase`), X, Y, NULL, ISR, OSR; shifts into ISR left or right; autopush at `pushThresh` |
| `011` | `OUT` | destinations pins, X, Y, NULL, PINDIRS, PC, ISR, EXEC; shifts from OSR; autopull at `pullThresh` |
| `100` | `PUSH` / `PULL` | `IfFull` / `IfEmpty`, block / noblock. Non-blocking PULL on an empty FIFO copies X into OSR; non-blocking PUSH on a full FIFO discards and clears ISR |
| `101` | `MOV` | destinations pins, X, Y, PINDIRS, EXEC, PC, ISR, OSR; sources pins, X, Y, NULL, STATUS, ISR, OSR; operations none, invert, bit-reverse |
| `110` | `IRQ` | set / clear / wait, index 0-7, bit 4 = relative (adds `SM_ID` to the low 2 bits) |
| `111` | `SET` | destinations pins, X, Y, PINDIRS (5-bit immediate) |

Bit counts of 0 mean 32. `MOV STATUS` compares the TX or RX FIFO level
(`statusSel`) against `statusN`.

### 6.3 Ports and the matching Pico `Config`

The ports below are grouped as the engine sees them. In the SystemVerilog the settings arrive through
`PioProgramCfgIf`, `PioClockCfgIf`, `PioPinCfgIf` and `PioShiftCfgIf`, the pads through `PioPinsIf` and the
FIFOs through `TxPortIf` / `RxPortIf`; the signal names are the same.

| Group | Ports | Pico (embassy) equivalent |
|---|---|---|
| Run | `clk`, `rstN`, `enable` | `set_enable` |
| Divider | `clkDivInt[15:0]`, `clkDivFrac[7:0]` | `clock_divider_x256` = `int << 8 \| frac` |
| ROM | `instrAddr`, `instr`, `wrapBottom`, `wrapTop`, `sideSetCount`, `sideSetOpt`, `sideSetPindirs` | `use_program` (from the generated ROM) |
| Pin mapping | `inBase`, `outBase`+`outCount`, `setBase`+`setCount`, `sideBase`, `jmpPin` | `set_in_pins`, `set_out_pins`, `set_set_pins`, side-set pins, `set_jmp_pin` |
| Shifting | `inShiftRight`, `outShiftRight`, `autoPush`, `autoPull`, `pushThresh`, `pullThresh` | `shift_in` / `shift_out` (direction, auto_fill, threshold); thresholds of 0 mean 32 |
| Status | `statusSel`, `statusN` | `status_sel`, `status_n` |
| Pads | `pinsIn[31:0]`, `pinsOut`, `pinsDir`, `pinsOutInit`, `pinsDirInit` | GPIO function select, `set_pins`, `set_pin_dirs` |
| CPU FIFOs | `txWrEn/txWrData/txFull/txLevel`, `rxRdEn/rxRdData/rxEmpty/rxLevel` | `sm.tx().push`, `sm.rx().pull` |
| IRQ | `irqFlags[7:0]`, `irqClear[7:0]` | PIO IRQ flags, `irq_clear` |

### 6.4 Differences from silicon

None of these affect the UART programs; they matter if you port other programs.

* TX/RX FIFOs cannot be joined; each is `FIFO_DEPTH` words (default 4, the Pico's
  `FifoJoin::TxOnly` gives 8).
* Autopull refills **lazily**, when an `OUT` needs data, rather than right after
  the `OUT` that emptied the OSR. `jmp !osre` can therefore read "empty" one
  instruction earlier than on silicon.
* An `IN` that would autopush into a full RX FIFO stalls **before** shifting
  and leaves the ISR and its count untouched, so the retry shifts exactly once,
  when the push can happen. Silicon shifts and then stalls; the pushed word is the
  same. (Until this was fixed the stalled `IN` shifted the ISR on every clock and
  pushed a corrupted word; `PioAutopushStallTest` guards it.)
* IRQ index bit 3 is ignored. On the RP2350, bits [4:3] of the index select a mode:
  direct, previous PIO block, relative, or next PIO block. Only direct and relative
  (bit 4) are implemented, so an index with bit 3 set behaves as if it were clear.
  There is one state machine per `PioEngine` instance, its flags are not shared with
  any other instance, and there is no neighbouring PIO block for the previous and
  next modes to address.
* `PioEngine` reads its program from outside; `PioBlock` (6.5) supplies a writable
  program memory. The UART demo top levels still use generated ROMs.
* The input synchroniser (two flops, always on) has no bypass, so a program that
  samples a pin in the same cycle the slave reacts to its own clock sees the
  data one bit late at divider 1. Silicon has the same latency unless input sync
  bypass is set; use a divider of 2 or more for SPI (see 9.4).

### 6.5 PioBlock: the generic module

`PioBlock` is `PioEngine` plus `PioProgramRam`. It has no protocol in it:

1. With `enable` low, write the 32-word program through `progWrEn` /
   `progWrAddr` / `progWrData`.
2. Set the program-dependent inputs (`wrapBottom`, `wrapTop`, `sideSetCount`,
   `sideSetOpt`, `sideSetPindirs`), which a generated ROM module would otherwise
   supply, plus the clock divider, pin mapping, shift and threshold settings, and
   the initial pin levels and directions (`pinsOutInit` / `pinsDirInit`).
3. Raise `enable`, push TX words, read RX words.

Dropping `enable` resets the state machine and clears both FIFOs, after which a
different program can be loaded. There is one state machine; the ports match
`PioEngine`, so more can be added behind the same interface. The host interface
that fills it from a laptop is the UART loader (6.6).

### 6.6 The UART host link: load a program, feed it data, read results

`PioLoadCore` is `PioBlock` with a UART front end, so a laptop controls the whole
engine over one serial line. No protocol is built in.

```
uartRx -> HostUartRx -> FrameParser -+-> ProgramLoader -> program memory + PioConfigRegs + run
                                     +-> DataPush      -> engine TX FIFO
uartTx <- HostUartTx <- HostResponder <- acknowledgements, engine RX FIFO
```

* `HostUartRx` / `HostUartTx` are plain RTL UARTs (8N1, 115200 baud at 27 MHz =
  234 clocks per bit, 0.16 % off), not PIO programs, so they work before
  anything is loaded. The receiver rejects start-bit glitches shorter than half a
  bit, samples mid-bit, and after a bad stop bit waits for the line to go high, so
  a break reports one error rather than a stream of bytes.
* `FrameParser` splits the byte stream into frames and checks them; the two
  frame handlers below consume the pieces.
* `ProgramLoader` handles load frames: the engine stops as soon as a load frame's
  type arrives, the settings and instruction words are written as they come, and
  it restarts only when the checksum is good. A bad or truncated frame leaves it
  stopped. Words after the program keep their old contents.
* `DataPush` handles data frames: the words are held until the checksum is good,
  then pushed into the TX FIFO one per clock. A frame is refused whole when the
  engine is not running or the FIFO cannot take all of it.
* `HostResponder` sends the replies and the engine's RX words.
* `PioConfigRegs` holds the settings; reset values are the RP2040 defaults.

**Which pins carry what.** The host link uses both UART pins of the BL702
USB-serial bridge. They are independent lines (UART is full duplex):

| Pin | Direction | Carries |
|---|---|---|
| `uartRx` (T13) | host to FPGA | load frames (`01`) and data frames (`02`), decoded by `HostUartRx` |
| `uartTx` (M11) | FPGA to host | acknowledgements (`81`) and RX data frames (`82`), sent by `HostUartTx` |

Loading alone would work over `uartRx` only. `uartTx` is needed for the load
status, the error codes, and the words the program receives (for SPI, the bytes
read on MISO). The SPI signals themselves (MOSI, SCK, MISO) are on the PMOD J5
pins, not on the UART. In the T7 loopback the bytes go in over `uartRx`, out on
MOSI, back in on MISO, and return to the laptop over `uartTx`.

**Frames.** Every frame starts `A5 5A`; the checksum byte makes the sum of every
byte from the type through the checksum 0 modulo 256. Noise before a magic, a
stray `A5`, and a frame that stalls for 10 ms (`TIMEOUT_CLKS`) are all handled.

| Direction | Type | Layout after `A5 5A type` | Meaning |
|---|---|---|---|
| host to FPGA | `01` | `len`, 26 settings bytes, `len` x 2 bytes (little endian), checksum | load a program; `len` = 1..32 words, written from address 0 |
| host to FPGA | `02` | `n`, `n` x 4 bytes (little endian), checksum | push `n` = 1..8 words into the TX FIFO |
| FPGA to host | `81` | `01`, `status`, checksum | acknowledgement, one per host frame |
| FPGA to host | `82` | `n`, `n` x 4 bytes (little endian), checksum | words the engine pushed to its RX FIFO |

**Acknowledgement status:** 0 ok, 1 bad checksum, 2 unknown frame type, 3 bad
length, 4 timeout, 5 engine not running (data frame), 6 TX FIFO full (data frame,
nothing pushed). The protocol is stop-and-wait: send a frame, read its
acknowledgement, then send the next. `HostResponder` can hold one extra
acknowledgement, so a host that does this never loses one. RX data frames carry
whatever is in the RX FIFO when they start (at most 8 words), so one engine
output can arrive split over several frames; the host counts words.

**How the status reaches the host.** Each acknowledgement is the 6-byte frame
`A5 5A 81 01 status checksum`, sent on `uartTx`.

1. `FrameParser` checks the checksum, the type and the length of every host
   frame. `ProgramLoader` checks that a load frame fits the program RAM.
   `DataPush` reports 5 (engine not running) and 6 (TX FIFO full). A stalled
   frame gives 4.
2. When a frame ends, good or bad, the module that handled it raises `ackValid`
   with the 3-bit `ackStatus`.
3. `HostResponder` builds the frame and hands the bytes to `HostUartTx`. An
   acknowledgement always goes out before any RX data frame, so data never
   overtakes it.
4. On the laptop `Tools/PioLink.py` reads the frame, checks its checksum and
   returns the status. It raises an error if no acknowledgement arrives or if
   another frame type comes first.

**Knowing that a load is complete.** Status 0 in the acknowledgement of the load
frame means the checksum was good, the program and settings are in place, and
the engine has been restarted (led2 lit). Any other status means the load was
rejected: the engine stays stopped and led3 lights until the next good load.
`Tools/PioLoad.py` waits for the acknowledgement and prints the status.

**Settings bytes** (offset from the start of the 26; `PioConfigRegs` is the
reference):

| Index | Field | Index | Field |
|---|---|---|---|
| 0 | wrapBottom | 13 | shift flags: bit 0 inShiftRight, 1 outShiftRight, 2 autoPush, 3 autoPull |
| 1 | wrapTop | 14 | pushThresh (0 = 32) |
| 2 | side-set: bits 2:0 count (includes the enable bit when optional), bit 3 optional, bit 4 pindirs | 15 | pullThresh (0 = 32) |
| 3-4 | clkDivInt, little endian | 16-19 | pinsOutInit, little endian |
| 5 | clkDivFrac | 20-23 | pinsDirInit, little endian |
| 6 | inBase | 24 | status: bit 0 statusSel, bits 4:1 statusN |
| 7 | outBase | | |
| 8 | outCount | | |
| 9 | setBase | | |
| 10 | setCount | | |
| 11 | sideBase | | |
| 12 | jmpPin | 25 | padOeInvert: bit n inverts the output enable of pad n (open drain, see 6.8) |

**Host tools** (Python, pyserial for the serial port):

* `Tools/PioToHex` also writes `Build/<Name>.json` (wrap points, side-set, origin).
* `Tools/PioLoad.py` assembles a `.pio` file (or takes a prebuilt `Build/<Name>`),
  builds the load frame and sends it, then waits for the acknowledgement. It takes
  the settings the Pico SDK would set in C:

  ```
  python3 Tools/PioLoad.py Pico/src/PioPrograms/SpiCpha0.pio --port /dev/ttyUSB1 \
          --clkDiv 4 --inBase 2 --outBase 0 --outCount 1 --sideBase 1 \
          --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3
  ```

  `--oeInvert MASK` inverts the output enable of the pads in MASK (bit n = pad n).
  Out-of-range values (pin numbers, thresholds, divider below 1, more than 32
  words, a non-zero `.origin`) are rejected before anything is sent. `--dry-run
  FILE` writes the frame as hex text instead of sending it.
* `Tools/PioSpi.py` sends bytes through a loaded SPI master program and prints
  what comes back (`xfer`), or checks a MOSI-to-MISO loopback (`loopback`). Bytes
  are sent left-justified (`byte << 24`) in groups of at most 8, each group
  acknowledged.
* `Tools/PioI2c.py` runs I2C transactions through a loaded I2C program (6.8).
* `Tools/PioFrame.py` builds and parses the frames and `Tools/PioLink.py` wraps
  the serial port; both are unit-tested without hardware. `PioLink` keeps RX data
  frames that arrive while it waits for an acknowledgement, so a program that
  answers late (I2C) never loses a word.

### 6.7 Board top level: `PioLoadTop`

`Fpga/PioLoadTop.sv` (constraints `Fpga/PioLoadTop.cst`, `make loadTop`) is
`PioLoadCore` on the Dock: the BL702 USB-serial pins as the host link, five pad
cells (`PioPads`) on PMOD J5, and four status LEDs.

| PIO pin | J5 pin | FPGA ball | With the SPI programs |
|---|---|---|---|
| 0 | 5 | L9 | MOSI |
| 1 | 6 | N8 | SCK |
| 2 | 7 | N9 | MISO |
| 3, 4 | 8, 9 | N7, N6 | free |

J5 pins 10-12 are in bank 7, whose VCCIO the pin reference does not confirm, so
they are not used. J5 pins 1-2 are +3V3 (do not connect), 3-4 are GND. J5 is
shared with the RGB LCD connector: leave the LCD unplugged. The pads have the
FPGA pull-up enabled and are 3.3 V only.

| LED (lit) | Meaning |
|---|---|
| led2 | a program is running |
| led3 | the last frame was rejected (cleared by the next good load) |
| led4 | a UART framing error was seen (until reset) |
| led5 | serial activity (about 155 ms hold) |

Key 2 resets everything. The synthesised design uses about 4,100 LUT4 (19 %) and
reaches about 40 MHz against the 27 MHz clock.

**Utilisation.** From the final nextpnr builds on the GW2A-18 (20,736 LUT4,
15,552 FF, 46 BSRAM, 648 RAM16SDP4). The multipliers are unused in every design,
and the HDMI designs use 1 of the 4 PLLs.

| Design | LUT4 | ALU | FF | BSRAM | RAM16SDP4 | Max freq (target) |
|---|---|---|---|---|---|---|
| `PioLoadTop` | 4,078 (19 %) | 530 | 933 (5 %) | 0 | 40 (6 %) | ~40 MHz (27) |
| `FpgaTop` | 4,138 (19 %) | 390 | 505 (3 %) | 0 | 10 | ~73-75 MHz (27) |
| `HdmiTextTop` | 4,508 (21 %) | 696 | 762 | 3 (6 %) | 10 | ~76-86 MHz (25) |
| `HdmiBarTop` | 324 (1 %) | 174 | 63 | 0 | 0 | ~140-166 MHz (25) |

In `PioLoadTop` the program RAM, both FIFOs and the data buffer sit in
distributed RAM (40 blocks), so no block RAM is used. An unflattened yosys run
gives a rough ranking only (the per-module sum exceeds the flattened total):
`PioPinMerge` is the largest block, then `PioExecute`, then `PioShiftIn`,
`PioShiftOut` and `PioSourceMux`. The UART link modules are small by comparison.

**Timing note.** The first version of the generic engine missed 27 MHz (25.5 MHz
achieved) because `PioPinMerge` wrote pin bits through a 32-iteration loop with
variable indices; with the program in RAM (not a constant ROM) nothing folds
away. Writing it as a rotate plus a mask, and the input rotate as five mux
stages, took it to about 40 MHz and saved about 1,000 LUTs, with no change in
cycle behaviour (every simulation finishes at the same time).

### 6.8 I2C

`Pico/src/PioPrograms/I2c.pio` is the Pico SDK's `pio_i2c` master program with a
one-instruction start-up stub (`jmp entry_point` at address 0, because the engine
starts at 0 and the SDK starts the program with an `exec`'d jump). It is 19 words
and 32 PIO cycles per bit. It needs three things from the engine and the pads,
all of which now exist:

* **EXEC'd instructions keep their delay and side-set.** Start, stop and repeated
  start are not in the program: the host sends 16-bit instructions in the TX
  FIFO (`out exec, 16`), each with `[7]` of delay and a side-set value for SCL.
  `PioExecute` used to ignore both for an EXEC'd instruction; it now applies them
  like any other instruction.
* **Pads are released while the engine is stopped.** `PioPads` takes the engine's
  `run` signal and lets go of every pad when it is low. A load frame writes the
  initial pin directions before the pad inversion setting, so without this the pads
  were driven low for about 430 us in the middle of every load (the PS/2 testbench
  counted it as a spurious clock inhibit). Reloading a program now also releases the
  lines for as long as the load takes.
* **Open-drain pads with inverted output enable** (`PioPads`, setting 25 of the
  load frame). The program holds every pin value at 0 and moves only the
  *direction*: 1 releases the line (the pull-up takes it high), 0 pulls it low.
  That is the RP2040's "GPIO output-enable override = invert", so a pad with its
  bit set in `padOeInvert` drives when its direction bit is 0. The pad's PULL_MODE=UP
  is a weak internal pull-up; for a real bus at 100 kHz fit external 2.2-4.7 kohm
  pull-ups to 3.3 V.
* **Side-set on the direction (`.side_set 1 opt pindirs`)**, `wait 1 pin, 1` on SCL
  for clock stretching, `jmp pin` on SDA for the ACK, and `irq wait 0 rel` on an
  unexpected NAK. All of these already ran.

Pins: SDA is the OUT/SET/IN/JMP pin and SCL is SDA + 1 (the side-set pin and `in`
pin 1). On the board that is pad 0 = SDA (FPGA pin L9, J5 pin 5) and pad 1 = SCL (FPGA pin N8, J5 pin 6).

```
python3 Tools/PioLoad.py Pico/src/PioPrograms/I2c.pio --port /dev/ttyUSB1 \
        --clkDiv 8.4 --inBase 0 --outBase 0 --outCount 1 --setBase 0 --setCount 1 --sideBase 1 \
        --inShift left --outShift left --autoPush 8 --autoPull 16 --pinsDirInit 0x3 --oeInvert 0x3
python3 Tools/PioI2c.py write 50 10ABCD --port /dev/ttyUSB1       # device at 0x50: register 10 = AB CD
python3 Tools/PioI2c.py writeread 50 10 2 --port /dev/ttyUSB1     # read them back
python3 Tools/PioI2c.py probe 50 --port /dev/ttyUSB1
```

`--clkDiv 8.4` gives about 100 kHz (27 MHz / 8.4 / 32). `Tools/I2cTransaction.py`
holds the encoding. Each TX word is a 16-bit record left-justified in the 32-bit
word (the program shifts left and autopulls at 16):

| 15:10 | 9 | 8:1 | 0 |
|---|---|---|---|
| Instr | Final | Data | NAK |

`Instr = n > 0` means "no data: the next n + 1 words are instructions". Otherwise
the 8 data bits go out MSB first and bit 0 is the ACK slot (1 = release SDA, so
the slave can answer; for a read, 0 = ACK the byte and 1 = NAK the last one).
`Final` makes a NAK acceptable. Start, stop and repeated start use the four
instructions `set pindirs, <sda> side <scl> [7]` (`F780`, `F781`, `FF80`, `FF81`).
A read byte is sent as all ones so that SDA stays released.

**Echo words.** Autopush is on, so every byte put on the bus also comes back as
one RX word (the master reads SDA as it writes). `PioI2c.py` checks each echo
against what it sent (a mismatch means the bus disagrees: a stuck line or
arbitration loss) and returns only the bytes of the reads.

**End marker.** The echo of a byte arrives before its ACK slot, so a NAK cannot be
seen from the echoes. Every transaction therefore ends with an EXEC'd NOP and
`in null, 8` (an escape needs two instructions), which pushes one zero word once
everything before it has run. A NAK halts the program before that, so a missing
marker means "no acknowledge". (An earlier version counted only echoes and reported
`probe` of an absent device as an acknowledge; the board test found it.)

**NAK handling.** A NAK for a byte that is not `Final` (an unanswered address, say)
makes the program raise IRQ 0 and wait; SCL is left low and no stop is sent. The
host sees the echo of that byte and then no end marker, and reports "no acknowledge".
The engine has no way to clear the flag from the host, so load the program again:
a load restarts the engine and releases both lines. `probe` uses this and leaves
the bus released only if the device answered.

Frames are chunked (8 words per data frame). A chunk the TX FIFO cannot take is
refused with status 6 and `PioI2c.py` retries it.

**Status.** Simulated (`PioI2cTb`, 9.5) and run on the board against the Pico as an I2C slave (T8, 10.10).

### 6.9 PS/2 host

`Pico/src/PioPrograms/Ps2.pio` is a PS/2 host: it receives bytes from a keyboard or
mouse and sends commands to it (31 words, one state machine). PS/2 is two open-drain
lines with pull-ups, CLK and DATA; the **device** generates the clock (10 to 16.7 kHz).
It needs the same pad setup as I2C (inverted output enables, `--oeInvert 3`, both
directions starting at 1 = released). Pad 0 is CLK and pad 1 is DATA. One PIO cycle is
1 us (`--clkDiv 27` at 27 MHz); `Tools/PioPs2.py` holds the load arguments
(`LOAD_ARGS`).

* **Receive.** A frame is 11 bits: start (0), 8 data bits LSB first, odd parity, stop (1),
  each sampled while the clock is low (`wait 0 gpio 0`, `in pins, 1`, `wait 1 gpio 0`).
  The program pushes the frame as one word with the shift to the right, so it sits in
  bits 31:21 (`word >> 21`: bit 0 = start, 1..8 = data, 9 = parity, 10 = stop). It does
  not check parity or the stop bit; `PioPs2.py` does.
* **Send.** The host pushes one word: bits 0..7 = data, bit 8 = odd parity, bit 9 = 1
  (stop). The program holds CLK low for 132 us, pulls DATA low (the start bit) while it
  releases CLK, then puts each bit on DATA (`out pindirs, 1`: 1 releases, 0 pulls low) as
  the device clocks it, releases DATA for the stop bit, waits for the device's
  acknowledge (DATA low, then released, and CLK released) and pushes `0xFFFFFFFF`. A
  received frame cannot be `0xFFFFFFFF` (its low 21 bits are zero), so the host can
  tell the marker from a device frame.
* **Polling.** One program does both. With CLK idle high it checks the TX FIFO
  (`pull noblock`, which copies X (0) when the FIFO is empty, then `mov x, osr` and
  `jmp !x`); with CLK low it takes a frame. A clock that goes low is noticed within
  about 6 PIO cycles, well inside the 20 us the first bit's data stays valid.
* **Start-up.** The program first waits for 64 us of continuous idle clock
  (`jmp pin` / `jmp x--`), longer than the high phase of a bit (at most about 50 us), so
  it joins a frame boundary instead of the middle of a frame. The program does no
  further re-synchronisation: a spurious clock pulse shifts every later frame, and a
  reload is the recovery (as with the SPI slave in 10.11).
* **Hazard: loading while a device is attached.** Before the pad release (6.8) the load
  drove the lines low; with it, the lines stay released until the program runs.
* **Electrical.** PS/2 is normally 5 V. The pads are 3.3 V and **not** 5 V tolerant. Use a
  3.3 V device, or level shifting, and power the device separately; do not pull the lines up
  to 5 V.

`Tools/PioPs2.py` sends and receives (`send FF --expect 2`, `recv 8`, `--bad-parity`) and
decodes frames; `Fpga/Sim/Ps2DeviceModel.sv` and the Pico's `Ps2Device.rs` are keyboard
emulators with the same behaviour (reset, LED command, echo, identify, enable reporting
with scan codes, a resend request for bad parity).

### 6.10 SWD master

`Pico/src/PioPrograms/Swd.pio` is a bit shifter for Serial Wire Debug (16 words, one state machine). SWD
is a synchronous two-wire protocol: SWCLK from the host, and SWDIO, bidirectional. Every SWD
transaction is built from two primitives, so the program stays tiny and the protocol logic lives in
`Tools/PioSwd.py`:

* a **command word** in the TX FIFO: bits 4:0 = n - 1 (1 to 32 bits), bit 5 = 1 for WRITE, 0 for READ;
* **WRITE n** is followed by a data word: SWDIO is driven and the n bits go out LSB first, each
  with the clock low then high (the target samples on the rising edge);
* **READ n** releases SWDIO (the pad's pull-up holds it high), samples n bits at the end of each
  low phase of the clock, just before the rising edge (the CMSIS-DAP timing), and pushes one word
  with the first bit read at bit 0 of `word >> (32 - n)`.

The pads are push-pull (no output-enable inversion); SWCLK is the side-set pin (pad 0), SWDIO the
OUT, SET and IN pin (pad 1). A bit takes 9 PIO cycles, so `--clkDiv 2` at 27 MHz gives a 1.5 MHz
SWCLK. A divider of 1 gives 3 MHz; the `[3]` delays leave room for the input synchroniser's two
cycles of latency, but going much faster than that would mean shorter delays in the program (the
RP2040 allows up to 24 MHz on a good connection, 1 MHz on a poor one). SWCLK stays high and still while the
program waits for the next primitive. After a WRITE, SWDIO stays driven (low is the idle level) until
the next READ releases it.

`PioSwd.py` builds the rest:

* **Line reset** (64 clocks of ones, then idle clocks), the **JTAG-to-SWD select sequence**
  (`0xE79E`, 16 bits, between two line resets) and the **dormant wake-up** (the 128-bit selection alert
  and the SWD activation code).
* **Multidrop selection (RP2040).** The RP2040's debug ports share one bus and each answers only
  after a **TARGETSEL** write with its own ID (core 0: `0x01002927`, core 1 `0x11002927`, the rescue
  DP `0xf1002927`; the instance ID is the top 4 bits). A TARGETSEL request has no acknowledge; the
  data goes out after the usual turnaround.
* **The RP2350 is a single debug port that starts dormant.** The Raspberry Pi OpenOCD configuration (sdk-2.2.0
  `rp2350.cfg`) creates one ADIv6 DP with no TARGETSEL (multidrop, `-dp-id 0x0040927 -instance-id 0`, is only an
  option there). On the board (T11) the sequence that worked was the dormant wake-up (the 128-bit selection alert and the
  SWD activation code), a line reset, and a DPIDR read, with no TARGETSEL: `DPIDR 4c013477`, `TARGETID 00040927`. So the
  first thing to send to a Pico 2 is the wake-up, which `SwdPicoCheck.py` tries after the plain attempts.
* **A transaction** is the 8-bit request (start, APnDP, RnW, A[3:2], even parity, stop 0, park 1),
  a turnaround, a 3-bit acknowledge (OK `001`, WAIT `010`, FAULT `100`, LSB first), the data and its
  parity bit, and idle clocks. Because the program cannot branch on the acknowledge, the host does it:
  one exchange sends the request and reads the turnaround and acknowledge (`READ(4)` returns them in one
  word), and only after OK a second exchange moves the data (`READ(32)` and `READ(2)` for a read:
  the second read is the parity bit and the turnaround; `READ(1)`, `WRITE(32)`, `WRITE(1)` for a
  write). WAIT and FAULT get the turnaround and idle clocks, and WAIT is retried. That is two
  round trips on the 115200-baud link (about 7 ms each) per register access.
* `PioSwd.py dpidr`, `read dp|ap <address>` and `write dp|ap <address> <hex>` run it from a laptop.

`Fpga/Sim/SwdTargetModel.sv` is a multidrop debug port (SW-DP v2 behaviour) with DPIDR, ABORT,
CTRL/STAT (the power-up requests are echoed as acknowledge bits), SELECT and RDBUFF, WAIT injection
and the protocol's turnaround timing.

## 7. FPGA top level (`Fpga/FpgaTop.sv`, `Fpga/UartEcho.sv`)

A UART echo built from two engines running the Pico's programs. It serves two
serial ports with the same engines: the Dock's USB-UART bridge (for a PC) and
PMOD J5 (for a Pico).

```
BL702 USB-UART --uartRx--> [PioEngine + UartRxRom] --RX FIFO--+
                                                               | one byte per cycle
 PC <--uartTx-- [PioEngine + UartTxRom] <--TX FIFO-------------+  (when RX non-empty and TX not full)
```

* Divider: `27 MHz / (8 * 115200) = 29.296875 = 29 + 76/256`, exact in the 16.8
  format (`CLK_DIV_INT = 29`, `CLK_DIV_FRAC = 76`).
* RX engine: in/jmp pin = bit 0 of `pinsIn` (the `uartRx` pad); autopush off.
* TX engine: set/out pin = bit 0 of `pinsOut`; `pinsOutInit = pinsDirInit = 1`
  so the line idles high; `uartTx = pinsDir[0] ? pinsOut[0] : 1`.
* Two ports: the engine's RX line is `uartRx & pmodRx` (both idle high, both
  pulled up) and the echo is driven onto `uartTx` and `pmodTx`. Use one port at
  a time; if both receive pins carry traffic at once the frames are merged.
* Echo glue: `echo = !rxEmpty && !txFull` pops one RX word and pushes `word[31:24]`
  to the TX FIFO in the same cycle.
* A power-on counter holds both engines in reset for 15 cycles; the reset key is
  synchronised and also holds them in reset while pressed.
* LEDs show the low nibble of the last echoed byte (active low).

Pins (`Fpga/FpgaTop.cst`):

| Port | Ball | Notes |
|---|---|---|
| `clk` | H11 | 27 MHz oscillator |
| `keyRstN` | T3 | key 2, idle high, low = restart engines (LVCMOS15, pull-up) |
| `ledN[3:0]` | N16 N14 L14 L16 | LEDs 2-5, active low |
| `uartTx` | M11 | to BL702 UART bridge |
| `uartRx` | T13 | from BL702 UART bridge (pull-up) |
| `pmodRx` | L9 | PMOD J5 pin 5 (net `RGB_LCD_R0`), 3.3 V, pull-up |
| `pmodTx` | N8 | PMOD J5 pin 6 (net `RGB_LCD_R1`), 3.3 V |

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
| `src/bin/PioUartLoopback.rs` | PIO TX on GP2 -> PIO RX on GP3 (jumper, FPGA, or laptop adapter); each round sends a 4-byte frame and checks the echo; LED shows pass/fail (T2, T4) |
| `src/bin/HwUartFpgaLink.rs` | hardware UART0 (GP0 TX, GP1 RX) against the FPGA's PIO UART; same frames and LED indication (T3) |
| `src/bin/SpiSlaveCounter.rs` | SPI0 slave, mode 1 (SCK GP18, MOSI GP16, MISO GP19, CSn GP17 held low), the partner of the FPGA's SPI master (T9, 10.11) |
| `src/bin/I2cSlaveRegisters.rs` | I2C0 slave at 0x50 (SDA GP4, SCL GP5) with a 256-byte register file, the partner of the FPGA's I2C master (T8, 10.10) |
| `src/StatusLed.rs` | onboard LED (GP25): off = idle, steady = all pass, blinking = failure seen |
| `src/bin/PioUartCustom.rs`, `UartCompare.rs`, `PicoUart.rs` | earlier comparison binaries (hardware UART vs PIO UART) |

Pin map (Pico 2): GP0/GP1 hardware UART0 TX/RX, GP2 PIO UART TX, GP3 PIO UART RX,
GP4/GP5 I2C0 SDA/SCL (`I2cSlaveRegisters`), GP16-GP19 SPI0 RX/CSn/SCK/TX (`SpiSlaveCounter`).
Baud rate 115200, payload `AU`, 10 ms interval (`src/Board.rs`).

## 9. Tests

All tests are simulation, run with **`make sim`** (iverilog, `-g2005`). They
need no hardware. Expected final output:

```
PASS: FpgaTop echo (8 bytes)
PASS: PioEngine testbench
```

Any failure prints `FAIL <check>: got <x> want <y>` and a `FAILED: n error(s)`
summary line.

### 9.1 `Fpga/Sim/PioEngineTb.sv`

`PioEngineTb` releases reset and runs six independent test modules in
parallel, each with its own engines, generated ROMs and result checks:
`PioIsaTest` (the `isaSet` rows), `PioAutoTest` (`au`), `PioUartLoopTest`
(`pair`, TX monitor), `PioFrameErrTest` (`fe`), `PioSpiTest` (9.4) and
`PioAutopushStallTest`. It prints one PASS line only
if all six finish without errors. A monitor in each module drains the RX FIFOs
into an array.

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
tests also exercise the assembler and the generated ROM modules.

### 9.2 `Fpga/Sim/FpgaTopTb.sv`

Instantiates the real `FpgaTop` with a 27 MHz clock and sends eight bytes at
115200 baud (8680.56 ns per bit): `41 55 0F C3` into `uartRx` (the USB bridge
port), then `5A 00 FF 96` into `pmodRx` (the PMOD port). It decodes the frames on
`uartTx` and checks: the line idles high after reset, all eight bytes come back
in order with a valid stop bit, `uartTx` and `pmodTx` are identical at every
instant, and the LEDs show the low nibble of the last byte.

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
section 10.8.

### 9.4 SPI on the generic block (`Fpga/Sim/PioSpiTest.sv`)

SPI master programs from `Pico/src/PioPrograms/` (`SpiCpha0.pio`, mode 0;
`SpiCpha1.pio`, mode 1; 4 PIO cycles per bit, SCK on the side-set pin) are
written into a `PioBlock` through its program write port and run against
`SpiSlaveModel` (`Fpga/Sim/SpiSlaveModel.sv`, 32-bit message, selectable CPHA).
Pins: MOSI 0 (OUT), SCK 1 (side-set), MISO 2 (IN); chip select is a testbench
signal. Frames are 8 bits, MSB first (shift left, autopush/autopull threshold 8).

Four runs reuse the same block, reloading the program and configuration between
them: mode 0 and mode 1 at divider 4, then at divider 2, sending four bytes each
time. Each run checks that the four RX words equal the bytes the slave sent, that
the slave received the four bytes the master sent, and that SCK is idle low
afterwards. Loading the wrong program makes the test fail.

At divider 1 the MISO bytes come back shifted by one bit (the input synchroniser
delay, see 6.4), so the test uses dividers 2 and 4. The SPI programs also run on the board (T7 loopback, 10.9), and
`Pico/src/bin/SpiSlaveCounter.rs` is the Pico's SPI slave for T9 (10.11).

### 9.5 The UART host link (`make loaderSim`, `make toolsTest`)

Tests build up from one module to the board top level:

| Test | Level | What it checks |
|---|---|---|
| `HostUartRxTb` | receiver, 27 MHz / 115200 | back-to-back bytes; transmitters 3 % slow and 3 % fast; a bad stop bit (one error, no byte, next byte fine); a 20-bit break (one error); a quarter-bit glitch (ignored) |
| `HostUartTxTb` | transmitter | start/data/stop levels at 234 clocks per bit, `ready` low while a byte is on the wire, back-to-back bytes decoded by an independent receiver |
| `ProgramLoaderTb` | `FrameParser` + `ProgramLoader` + `PioConfigRegs` + `PioProgramRam`, bytes fed directly, frames built by hand (`FrameBuild.svh`) | a good load frame (all 26 settings and the words); reload while running (run drops when the load type arrives); status 1 bad checksum, 2 bad type, 3 bad length, 4 timeout; noise and a stray magic byte before a frame; a 32-word program |
| `DataPushTb` | `FrameParser` + `ProgramLoader` + `DataPush` | refused with status 5 while stopped; pushed words and order; a data frame leaves the running program alone; status 6 when the FIFO is too full (and the exact-fit case); nothing pushed for a bad checksum, length or timeout; the largest frame (8 words) |
| `HostResponderTb` | `HostResponder` with a stub FIFO | exact acknowledgement and data frame bytes and checksums; the cap on words per frame; acknowledgement before waiting data; a slow transmitter loses nothing |
| `PioLoadTb` | `PioLoadCore` end to end, real UART timing, nothing but the two serial lines | frames made by `PioLoad.py` and `PioSpi.py` go in bit by bit; data before any program (status 5); `SpiCpha0` loads and a 4-byte transfer matches the slave both ways; `SpiCpha1` loads over it; a corrupted load frame (status 1, engine stopped, data refused); bad type and bad length; a slow program makes a second data frame fail with status 6; reload and transfer again |
| `PioI2cTb` | `PioLoadCore` + `PioPads` (inverted output enables) + two `I2cSlaveModel`s on a `tri1` open-drain bus, real UART timing | the I2c program and every transaction come from `PioLoad.py` and `PioI2c.py`; write 0x50 `[10 AB CD]` (every byte echoes, registers hold the data, one start and one stop); write the pointer, repeated start, read 3 (echoes and data, the master's NAK ends the read); every transaction ends with the zero end marker word; an unanswered address (the echo arrives, then the program halts with SCL low, no stop and no end marker); reload recovers; the same against 0x51, which stretches SCL after every byte; the lines are released between transactions; the start hold and stop setup times are at least 500 ns (8 PIO cycles, so an EXEC'd instruction's delay is really applied) |
| `PioPs2Tb` | `PioLoadCore` + `PioPads` + a `Ps2DeviceModel` keyboard on a `tri1` open-drain bus, real UART timing | the Ps2 program and every byte come from `PioLoad.py` and `PioPs2.py`; FF -> FA AA; ED then 02 -> FA, FA (the LED command takes a second byte); EE -> EE; F2 -> FA AB 83; F4 -> FA and eight scan codes (1C F0 1C E0 75 E0 F0 75); a byte with bad parity -> FE; every device frame has start 0, odd parity and stop 1 and the low 21 bits clear; the keyboard receives each byte intact (the host's clock inhibit, start bit, data, parity and stop bit), the inhibit lasts at least 100 us, and there is exactly one clock inhibit per byte sent, so no glitch while the program loads; the lines are released between transactions |
| `PioSwdTb` | `PioLoadCore` + `PioPads` + a `SwdTargetModel` multidrop debug port on a pulled-up bus, real UART timing | the Swd program and the script (`PioSwd.py scriptPhases`, frames in `Build/Frames/Swd_*.hex` and `Swd_rx.txt`): line reset, JTAG-to-SWD, line reset and TARGETSEL (the target model ignores everything until it sees its ID); a DPIDR read that gets WAIT first (the model's first answer), the abort, then OK and the IDCODE `0BC12477` with its parity; a CTRL/STAT write of `50000000` and its read-back `F0000000`; a SELECT write; every word that comes back (14), the acknowledge codes, the target's counts (2 line resets, the select sequence read as one bad request, 1 TARGETSEL, 6 requests, 1 WAIT, 4 OK, no data parity errors) and the values the debug port ended up with; SWCLK idles high, SWDIO is released (pulled up) after the load and driven low after the last write phase |
| `PioLoadTopTb` | the board top level `PioLoadTop` with a MOSI-to-MISO jumper on the pad nets | load `SpiCpha0`, send eight bytes, all come back unchanged through the pins (the T7 loopback); a released pad floats high; the status LEDs |
| `PioFrameTest.py`, `PioLinkTest.py`, `PioI2cTest.py`, `PioPs2Test.py`, `Ps2PicoCheckTest.py`, `PioSwdTest.py`, `SwdPicoCheckTest.py`, `SwdCaptureTest.py` | Python | exact frame bytes, checksum for 200 random frames, divider encoding, threshold 32, bad-input rejection, response parsing (split reads, noise, bad checksum), acknowledgement and word reading with a fake serial port (data before an acknowledgement is kept); the SDK's start/stop/address/data words, the end marker, echo checking, a missing marker reported as no acknowledge, retry on a full FIFO; the PS/2 odd parity bit, the word that makes the program send a byte, decoding of a device frame and each framing fault, waiting for the send-done marker, and the expected replies of the keyboard emulator; the SWD request bytes (`A5` DPIDR read, `81` ABORT write, `8D`/`A9` CTRL/STAT read/write, `B1` SELECT write, `BD` RDBUFF read, `99` TARGETSEL write), primitive words, the grouping into frames, WAIT retried and FAULT and parity errors reported against a fake multidrop target, a wrong TARGETSEL leaving the target silent, and the DPIDR decoding |

The hand-built frames (`ProgramLoaderTb`, `DataPushTb`) and the tool-built frames
(`PioLoadTb`) are independent, so a layout or byte-order mismatch between the
Python tools and the Verilog fails the end-to-end test. `PioLoadTb` and
`PioLoadTopTb` read the frames written by the Makefile into `Build/Frames/`.

## 10. Hardware test plan

Goals: (1) the same PIO programs run on the Pico and on the FPGA, (2) the Pico
and the FPGA talk to each other, (3) the PIO UART behaves like a real hardware
UART, (4) the FPGA talks to a laptop. The tests use **real UARTs as the far
end** (the Dock's BL702 bridge, the RP2350's UART0, a USB-serial adapter), so a
pass means the PIO UART is a normal 8N1 UART, not merely compatible with itself.

| # | Test | Shows | Equipment |
|---|---|---|---|
| T1 | laptop <-> FPGA PIO | FPGA PIO UART works against a real UART | `make prog`, pyserial |
| T2 | Pico PIO <-> FPGA PIO | the same programs on both targets interoperate | 3 wires |
| T3 | Pico **hardware** UART0 <-> FPGA PIO | FPGA PIO is a normal UART as seen by UART silicon | 3 wires |
| T4 | Pico PIO <-> laptop | Pico PIO is a normal UART too | 3.3 V USB-serial adapter |
| T5 | waveform comparison | PIO frames look like hardware UART frames | scope or logic analyser |
| T6 | block streaming | no drops or framing errors under load | pyserial |
| T7 | UART-programmed SPI loopback | a program loaded over USB runs on the pins and SPI data comes back | one jumper wire, `make loadTop` |

### 10.0 Setup

* **Build everything first:** `make sim` (must print both PASS lines), `make`,
  then `make picoBuild BIN=<name>` per test.
* **Serial permission:** `sudo usermod -aG dialout $USER`, then log in again.
* **Find ports:** `python3 Tools/SerialTest.py list`. With the Dock plugged in the
  BL702 shows two USB serial ports; the first is normally JTAG (used by
  `openFPGALoader`), the second the UART (for example `/dev/ttyUSB1`).
* **Pico results over USB:** `PioUartLoopback` and `HwUartFpgaLink` also print a
  summary line once a second on a USB serial port (`/dev/ttyACM0`):
  `python3 -m serial.tools.miniterm /dev/ttyACM0 115200`. This works on a Pico 2 W,
  whose LED is not on GP25. `PASS` means every round so far passed.
* **Pico status LED:** the Pico test binaries drive the onboard LED (GP25 of a
  Pico 2; a Pico 2 W has no such LED). **Off** = no round finished yet, **steady
  on** = every round so far passed, **blinking 2 Hz** = at least one round
  failed (sticky until reset). No debug probe is needed to read the result. With
  a probe, change the runner in `Pico/.cargo/config.toml` to
  `probe-rs run --chip RP235x` to also see the defmt log.
* **Pico test frames:** each round sends `A`, `U`, a rotating printable character
  and its mirror in the printable range (`Board::testFrame`: 0x20 with 0x7E, 0x21
  with 0x7D, ...), so over 95 rounds every printable ASCII character crosses the
  link in both roles. All bytes are printable so the traffic reads cleanly on the
  HDMI text terminal. Non-printable byte values (and bit patterns such as 0x00 or
  0xFF) are covered by the laptop tests T1 and T6 (`--pattern all`), not by the
  Pico tests.
* **Flash a Pico binary:** hold BOOTSEL while plugging in USB, then
  `make picoFlash BIN=<name>`.
* **Wiring conventions:** share ground between boards; power each board from its
  own USB port; everything is 3.3 V logic.

`Tools/SerialTest.py` has three commands: `list`, `loop` (send bytes, expect the
same bytes back) and `serve` (echo everything). It exits 0 on pass, 1 on a
failed test, 2 on a usage or port error, and reports lost, extra and corrupted
bytes with their positions. `--port loop://` runs it against itself with no
hardware (used to validate the script).

### 10.1 T1: laptop to FPGA (PC to PIO UART)

1. `make` then `make prog` (SRAM) or `make flash` (persistent).
2. Interactive check: `python3 -m serial.tools.miniterm /dev/ttyUSB1 115200`,
   type characters; each one is echoed back by PIO code on the FPGA and its low
   4 bits light LEDs 2-5 (a lit LED is a 1). Key 2 restarts both engines.
3. Automated check:

```sh
python3 Tools/SerialTest.py loop --port /dev/ttyUSB1 --pattern all    --bytes 1024
python3 Tools/SerialTest.py loop --port /dev/ttyUSB1 --pattern random --bytes 8192 --block 64 --gapMs 5
python3 Tools/SerialTest.py loop --port /dev/ttyUSB1 --pattern aa55   --bytes 2048
```

Pass: `PASS: every byte came back unchanged` and exit status 0.

If nothing comes back: confirm `make prog` loaded `Build/FpgaTop.fs`, that you
opened the UART port and not the JTAG one, and that nothing else (for example
ModemManager) holds the port. Remember that `pmodRx` is ANDed with `uartRx`, so
leave the PMOD receive pin unconnected or idle high for this test.

### 10.2 T2: Pico PIO to FPGA PIO

Wiring (PMOD J5; pin 1 is marked on the board, check the silkscreen):

```
Pico 2                         Tang Primer 20K Dock (PMOD J5)
GP2 (pin 4)  PIO UART TX  ---> pin 5  pmodRx   (FPGA L9)
GP3 (pin 5)  PIO UART RX  <--- pin 6  pmodTx   (FPGA N8)
GND (e.g. pin 3)          ---  pin 3 or 4  GND
                               pins 1-2 are +3V3 outputs: leave unconnected
```

```
J5 (pin 1 is marked on the board)
 col A   col B
  1 3V3   2 3V3      <- do not connect
  3 GND   4 GND
  5 RX    6 TX       <- pmodRx (from Pico GP2), pmodTx (to Pico GP3)
  7 R2    8 R3
  9 R4   10 G0
 11 G1   12 G2
```

Unplug any LCD from J7 (its nets are shared). Flash the FPGA (`make flash`),
then the Pico: `make picoBuild BIN=PioUartLoopback` and
`make picoFlash BIN=PioUartLoopback`.

Pass: the Pico LED goes **steady on** and stays on. A scope shows a frame on GP2
and the same frame on GP3 about one frame time (87 microseconds) later. If the
FPGA is missing or not echoing the rounds time out and the LED blinks. Without
the FPGA, a jumper from GP2 to GP3 runs the same binary Pico-only (a useful
baseline that isolates the Pico side).

Both ends run the same `UartTx.pio` and `UartRx.pio`: the Pico clocks them at
`sysclk / (8 * 115200)` and the FPGA at `27 MHz / (8 * 115200)`. The receiver
samples mid-bit, so a small baud mismatch is tolerated.

### 10.3 T3: Pico hardware UART to FPGA PIO

Same FPGA bitstream as T2 and the same PMOD J5, but the Pico side uses the
**hardware UART0** (no PIO on the Pico):

```
Pico 2                          Tang Primer 20K Dock (PMOD J5)
GP0 (pin 1)  UART0 TX  -------> pin 5  pmodRx
GP1 (pin 2)  UART0 RX  <------- pin 6  pmodTx
GND                      -----  pin 3 or 4
```

Flash `make picoFlash BIN=HwUartFpgaLink`. Pass: LED steady on. This is the
strongest equivalence check: real UART silicon sends frames that the FPGA's PIO
receiver decodes correctly, and decodes the FPGA's PIO-transmitted frames
correctly, in both directions, for all printable characters (rotating test
character). A UART
error (framing or overrun) on the Pico is counted as a failure.

### 10.4 T4: Pico PIO to laptop

Use a 3.3 V USB-serial adapter (FTDI, CP2102, CH340 at 3.3 V):

```
Pico 2                          USB-serial adapter
GP2 (pin 4)  PIO UART TX  ----> RX
GP3 (pin 5)  PIO UART RX  <---- TX
GND                       ----- GND      (do not connect the adapter's 5 V or 3V3 pin)
```

Run the echo server on the laptop, then flash the Pico with the same binary as T2:

```sh
python3 Tools/SerialTest.py serve --port /dev/ttyUSB2        # the adapter's port
make picoFlash BIN=PioUartLoopback
```

Pass: Pico LED steady on, and `serve` reports a growing `echoed N byte(s)`. This
shows the Pico's PIO UART talks to an ordinary USB-serial UART in both directions.

**T4 without an adapter.** Run the Pico's PIO UART against its own hardware UART0
instead of a USB-serial adapter. Wire two jumpers on the Pico (no FPGA needed):

```
GP2 (pin 4)  PIO UART TX  ---->  GP1 (pin 2)  UART0 RX
GP0 (pin 1)  UART0 TX     ---->  GP3 (pin 5)  PIO UART RX
```

Flash `make picoFlash BIN=PioUartVsHwUart` and read `/dev/ttyACM0`. Each round the
PIO transmitter sends a frame, UART0 checks every byte and sends it back, and the
PIO receiver checks the echo. Pass: `PioUartVsHwUart: PASS ... fail=0`. This shows
the PIO UART's frames are decoded by real UART silicon and vice versa, but both
ends share one chip and clock, so it does not test tolerance to a different baud
clock (T3 does, against the FPGA's 27 MHz clock).

### 10.5 T5: waveform comparison

Probe GP0 (hardware UART TX), GP2 (PIO UART TX) and the FPGA's `pmodTx`
(J5 pin 6) with a scope or logic analyser. Flash `PioUartCustom`, which sends
`AU` on GP0 and GP2 together; for the FPGA, send bytes from the laptop (T1) or
the Pico (T2) while probing `pmodTx`.

Check on all three: idle high; a low start bit; 8 data bits LSB first (`A` =
`0x41` = `1000 0010` as seen on the wire after the start bit, `U` = `0x55`
alternating); a high stop bit; **bit time 8.68 microseconds** (115200 baud) and
frame time 86.8 microseconds. The FPGA divider gives exactly 8.6806 microseconds
per bit. A logic analyser with sigrok or PulseView can decode the UART directly:
choose UART, 115200, 8N1, LSB first, and compare the decoded bytes.

### 10.6 T6: block streaming

```sh
python3 Tools/SerialTest.py loop --port /dev/ttyUSB1 --pattern random --bytes 65536 --block 64 --gapMs 5
python3 Tools/SerialTest.py loop --port /dev/ttyUSB1 --pattern random --bytes 65536 --block 64 --gapMs 0
```

The first must pass. `--gapMs` is a real idle gap on the line: the script first
waits out each block's own transmit time (64 bytes = 5.56 ms at 115200), then
the gap. The second run sends flat out and is informational: the echo path has
only about 8 bytes of FIFO slack (4 RX plus 4 TX), so if the sender's clock is
even slightly faster than the FPGA's transmit rate, a long unbroken stream
eventually overflows it and the script reports lost and corrupted bytes. A
hardware UART without flow control behaves the same way.

Measured on the Dock: the BL702 bridge sends at about 115,430 baud (+0.2 %)
while the FPGA echo transmits at 115,220 (PC clock, within 0.02 % of nominal; the
FPGA divider is exact). The 0.18 % difference adds one byte of backlog per ~560
bytes, so a continuous stream first fails near byte 4,800 and again every few
hundred bytes. A bare `uartTx = uartRx` wire design passes the same stream, which
shows the bridge and host are fine and the PIO engines are not at fault. An
earlier version of the script slept only `gapMs` between blocks, which at 5 ms is
less than a block's line time, so the "gapped" test was in fact continuous and
failed this way.

### 10.7 Troubleshooting

| Symptom | Likely cause |
|---|---|
| `permission denied` opening the port | not in the `dialout` group (10.0) |
| T1 silent | opened the JTAG port, bitstream not loaded, or another program holds the port |
| T2/T3 LED blinks, log says timeout | wiring (TX/RX swapped, no common ground), FPGA not programmed, LCD plugged into J7, pin 1 orientation of J5 wrong |
| T2/T3 wrong bytes, not timeouts | bank voltage or signal integrity (long wires, no ground), wrong baud |
| Only some byte values fail | check wiring noise first; the rotating test character makes failures periodic every 95 rounds |
| T4 `serve` shows no bytes | adapter TX/RX swapped, or adapter is 5 V (do not use) |
| LED stays off | Pico 2 W (no GP25 LED), wrong binary flashed, or the first round has not finished |

### 10.8 Results (measured on hardware)

Run on 2026-11-26 with a Tang Primer 20K Dock, a Pico 2 W, and a Saleae Logic
(8 channel) read with sigrok. All six tests passed.

| # | Test | Result |
|---|---|---|
| T1 | laptop to FPGA | PASS: `all`, `random` (8192 bytes) and `aa55` loops return every byte |
| T2 | Pico PIO to FPGA PIO | PASS: `PioUartLoopback`, 0 failures over more than 1,000 rounds |
| T3 | Pico hardware UART to FPGA PIO | PASS: `HwUartFpgaLink`, 0 timeouts, mismatches or UART errors |
| T4 | Pico PIO to real UART | PASS, adapter-free variant: `PioUartVsHwUart` (PIO UART against the Pico's UART0) |
| T5 | waveform comparison | PASS, see below |
| T6 | block streaming | PASS for 65,536 bytes with 5 ms gaps; the flat-out run fails as expected (10.6) |
| T7 | UART-programmed SPI loopback | PASS, see 10.9 (run 2026-11-26, Dock only, one jumper wire) |

T5 measurements (24 MS/s capture, UART decode of `A` then `U`, 8N1, LSB first):

| Transmitter | Bit time | `A` start to `U` start |
|---|---|---|
| Pico hardware UART | 8.681 us | 86.81 us |
| Pico PIO UART | 8.681 us | 86.83 us |
| FPGA PIO UART (`pmodTx`) | 8.684 us | 86.82 us |
| ideal at 115200 baud | 8.681 us | 86.81 us |

All three agree within 0.04 %, about the resolution of a 24 MS/s capture, so
differences smaller than roughly 0.05 % cannot be excluded. The Pico and FPGA
traces were captured separately, not in one trace, and the bytes were decoded by
a script sampling mid-bit rather than by the sigrok UART decoder.

Notes: T4 as originally specified (a USB-serial adapter) was not run; its
adapter-free variant tests the same claim, that real UART silicon decodes the PIO
transmitter's frames and the PIO receiver decodes real UART frames, but both ends
share one chip and clock, so it does not test a different baud clock (T3 does).
The Pico tests send printable ASCII only; full byte-value coverage comes from T1
and T6 (`--pattern all`).

### 10.9 T7: SPI loopback through a program loaded over USB

Shows that a `.pio` program loaded from the laptop runs on real pins and that SPI
data goes out through MOSI and comes back through MISO, using only the USB serial
port and one wire. The simulation of the same flow (`PioLoadTopTb`) passes, and
the test **passed on the board on 2026-11-26** (bitstream from `make loadTopProg`,
UART on `/dev/ttyUSB1`, J5 pin 5 wired to J5 pin 7):

| Step | Result |
|---|---|
| load `SpiCpha0` | acknowledged with status 0, program started |
| `loopback --bytes 256` and `--bytes 512 --seed 7` | PASS, every byte unchanged |
| load `SpiCpha1` (mode 1), `loopback --bytes 256` | PASS |
| `xfer` of the bytes 00..07 and `a55a0ff0ff00` | returned unchanged |
| MOSI moved to the unwired pin 3 (`--outBase 3 --pinsDirInit 0xA`) | FAIL as expected: `sent 44, got ff` (pull-up), so the test really depends on the pins |
| corrupted load frame | status 1 (bad checksum), engine stopped |
| data frame while stopped / bad type / bad length | status 5 / 2 / 3 |
| reload `SpiCpha0`, `loopback --bytes 512` | PASS, recovered |

Steps 6 and 7 below were done from software (moving MOSI to an unwired pin and
sending bad frames) instead of removing the wire. The SPI clock was 1.7 MHz
(`--clkDiv 4`); it was not measured with a logic analyser.

1. `make loadTop`, then load the bitstream: `make loadTopProg` (SRAM; use
   `loadTopFlash` to keep it).
2. Wire **PMOD J5 pin 5 (MOSI) to J5 pin 7 (MISO)**. Leave the LCD unplugged.
3. Find the UART port (10.0), then load the SPI program:

   ```
   python3 Tools/PioLoad.py Pico/src/PioPrograms/SpiCpha0.pio --port /dev/ttyUSB1 \
           --clkDiv 4 --inBase 2 --outBase 0 --outCount 1 --sideBase 1 \
           --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3
   ```

   Expect `loaded: the FPGA accepted the program and started it`, led2 lit.
4. Send data through the loop: `python3 Tools/PioSpi.py loopback --port /dev/ttyUSB1 --bytes 256`.
   Expect `PASS: 256 byte(s) came back unchanged through SPI`.
5. Mode 1: load `SpiCpha1.pio` the same way and repeat step 4.
6. Take the wire off MISO: `loopback` should now FAIL (the pad is pulled up, so
   the bytes read back as `ff`), which shows the test really goes through the pins.
7. Error paths: `PioSpi.py xfer 00 --port ...` before loading anything reports
   `engine not running`; loading a corrupted frame lights led3.

SCK is about 1.7 MHz at `--clkDiv 4` (27 MHz / (4 x 4)). A divider of 1 is not
used: the input synchroniser delays MISO by two clocks, so SPI reads one bit late
(see 6.4).

### 10.10 T8: FPGA I2C master against the Pico as an I2C slave

Passed on 2026-11-27 (FPGA bitstream in SRAM). The Pico runs `I2cSlaveRegisters` (`Pico/src/bin/I2cSlaveRegisters.rs`): an I2C
device at 0x50 with a 256-byte register file, register `i` starting at `(7 i + 3) mod 256`.
The FPGA runs `PioLoadTop` with the `I2c.pio` program (6.8) and the laptop drives it with
`PioI2c.py`.

Wiring (all 3.3 V):

| Pico | FPGA (PMOD J5) |
|---|---|
| GP4 (pin 6) SDA | pin L9 (J5 pin 5, PIO pad 0) |
| GP5 (pin 7) SCL | pin N8 (J5 pin 6, PIO pad 1) |
| GND | GND |

Both sides have weak internal pull-ups (about 50 kohm each), so start at 20 kHz. For 100 kHz fit
4.7 kohm pull-ups from each line to 3.3 V.

1. FPGA: `make loadTop`, then `make loadTopProg`.
2. Pico: hold BOOTSEL while plugging in USB, then `make -C Pico flash BIN=I2cSlaveRegisters`.
   Open `/dev/ttyACM0`; it prints `I2cSlaveRegisters: address 0x50 ...` and a counter line every second.
3. Load the I2C program at 20 kHz (`--clkDiv 42` = 27 MHz / 42 / 32 PIO cycles per bit):
   ```
   python3 Tools/PioLoad.py Pico/src/PioPrograms/I2c.pio --port /dev/ttyUSB1 \
           --clkDiv 42 --inBase 0 --outBase 0 --outCount 1 --setBase 0 --setCount 1 --sideBase 1 \
           --inShift left --outShift left --autoPush 8 --autoPull 16 --pinsDirInit 0x3 --oeInvert 0x3
   ```
   led2 lights (running).
4. Checks, each from the laptop:

| Command | Expected |
|---|---|
| `PioI2c.py probe 50 --port /dev/ttyUSB1` | `50: ack` |
| `PioI2c.py writeread 50 10 4 --port /dev/ttyUSB1` | `737a8188` (registers 0x10..0x13 as initialised) |
| `PioI2c.py write 50 20AABBCC --port /dev/ttyUSB1`, then `writeread 50 20 3` | `aabbcc` |
| `PioI2c.py roundtrip 50 --reg 20 --bytes 32 --port /dev/ttyUSB1` | `PASS: 32 byte(s) ... read back unchanged` |
| the Pico's USB serial log | `writes` and `reads` counters rise, `errors 0` |
| `PioI2c.py probe 52 --port /dev/ttyUSB1` | `52: no answer (reload the program to recover)`; SCL stays low; led2 stays on; any further command says the TX FIFO stayed full |
| load the program again (step 3), then `probe 50` | `50: ack`: the reload recovered the bus |

5. Repeat steps 3 and 4 with `--clkDiv 16` (about 53 kHz) and `--clkDiv 8.4` (about 100 kHz).

**Result.** At `--clkDiv 42` (20 kHz): `probe 50` ack; `writeread 50 10 4` returned
`737a8188`; `write 50 20AABBCC` then `writeread 50 20 3` returned `aabbcc`; round trips of
32 bytes (register 0x20) and of 40 and 60 bytes (register 0x40, seeds 2 to 4) passed; `probe 52`
reported no answer and left the engine halted; loading the program again recovered it
(`probe 50` ack, round trips pass); the Pico log showed `errors 0`. At `--clkDiv 16` and
`--clkDiv 8.4` `probe 50`, `writeread 50 10 4` and a 48-byte round trip passed with only the
internal pull-ups. SCL and SDA were not measured with a logic analyser.

**Known limit of the Pico firmware.** A plain `read` (no write before it) does not continue
exactly where the previous read stopped: the slave driver cannot tell how many bytes the
master took out of its TX FIFO, so after `writeread 50 20 3` a `read 50 2` returned
`a8af` (registers 0xF3, 0xF4) instead of the registers after 0x22. Use `writeread`, as
the tests do.

What it shows beyond simulation: the open-drain pads with the inverted output enable on real
pins, and clock stretching by silicon (the RP2350's I2C slave holds SCL low while it prepares
each answer, which the program's `wait 1 pin, 1` has to ride out). If `probe 50` gets no answer,
check SDA/SCL are not swapped and that both boards share ground; a logic analyser on the two
lines shows the start condition, the address byte `A0` (write) or `A1` (read), and the ACK.

### 10.11 T9: FPGA SPI master against the Pico as an SPI slave

**Passed on the board on 2026-11-29** (results below). The Pico runs `SpiSlaveCounter` (`Pico/src/bin/SpiSlaveCounter.rs`): its hardware SPI0
in slave mode, mode 1 (CPOL 0, CPHA 1). The FPGA runs `PioLoadTop` with `SpiCpha1.pio`.
It is mode 1 only: the FPGA's SPI programs do not drive a chip select (section 11) and the Pico's
PL022 in mode 0 needs CSn to rise between words, so CSn stays asserted (GP17 has its internal
pull-down on) and the stream is continuous, which mode 1 allows.

Without a chip select the slave finds byte boundaries only by counting clock edges, so a single stray
edge (a program load, a pin test) shifts every later byte. The first board run showed exactly that
(MISO read 3 bits out of step, MOSI 5). The firmware therefore resets SPI0 whenever SCK has been idle
for 2 ms, which realigns it, and restarts its counter at 0x80; a burst must not pause longer than 2 ms
between clock edges. The host sends the data in chunks of 8 with a gap between them.

The Pico returns a counter on MISO (00 80 81 82 ... in every burst: see Results) and counts every byte received on MOSI,
keeping the last 16. Its USB serial log prints
`SpiSlaveCounter: rx=<count> last=<16 bytes oldest first> tx=<next byte> pins=<levels> resync=<n>` five times a second.

Wiring (all 3.3 V; take off the I2C wires first):

| Signal | FPGA | Pico |
|---|---|---|
| MOSI | pin L9 (J5 pin 5, pad 0) | GP16 (pin 21) |
| SCK | pin N8 (J5 pin 6, pad 1) | GP18 (pin 24) |
| MISO | pin N9 (J5 pin 7, pad 2) | GP19 (pin 25) |
| GND | GND | GND |
| CSn | not connected | GP17 (pin 22), left open |

1. FPGA: `make loadTopProg` (the bitstream from `make loadTop`).
2. Pico: BOOTSEL, then `make -C Pico flash BIN=SpiSlaveCounter`; `/dev/ttyACM0` prints the line above.
3. Load the SPI program (mode 1, 1.7 MHz):
   ```
   python3 Tools/PioLoad.py Pico/src/PioPrograms/SpiCpha1.pio --port /dev/ttyUSB1 \
           --clkDiv 4 --inBase 2 --outBase 0 --outCount 1 --sideBase 1 \
           --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3
   ```
4. `python3 Tools/SpiPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0 --bytes 64` sends random
   bytes and checks both directions. Expected: `PASS: 64 byte(s) both ways ...`. MISO: each chunk of 8
   bytes read is 00 80 81 ... 86. MOSI: the Pico's count rose by exactly 64 and its last 16 bytes equal
   the last 16 sent. Repeat with other `--bytes` and `--seed`, and with `--clkDiv 2` (about 3.4 MHz)
   and `--clkDiv 20`.
5. A mode 0 program (`SpiCpha0.pio`) is not expected to work with this slave.

**Results (2026-11-29).** `SpiPicoCheck.py` passed, both directions, in every case below
(program `SpiCpha1.pio` at the given `--clkDiv`, which is the number of system clocks per PIO cycle, so
SCK = 27 MHz / (4 x clkDiv)):

| clkDiv | SCK | bytes (seed) | result |
|---|---|---|---|
| 2 | about 3.4 MHz | 64 (5), 200 (6) | pass |
| 3 | 2.25 MHz | 64 (11) | pass |
| 4 | 1.7 MHz | 1 (1), 8 (2), 64, 100 (3), 256 (4) | pass |
| 8 | 0.84 MHz | 33 (9) | pass |
| 20 | 340 kHz | 64 (7), 100 (8) | pass |
| 1 | 6.75 MHz | 64 (11) | **fails as documented**: MISO reads one bit late (`80` comes back as `40`; 6.4 and 11) |

* **The Pico's first byte of every burst is 00.** A PL022 slave with CSn held low never sees a frame
  start, so after each idle reset it shifts out its empty shift register first and the FIFO's counter
  follows: every 8-byte chunk reads `00 80 81 82 83 84 85 86`. The check expects exactly that.
  A chip select edge would avoid it (the chip-select item in section 11).
* **MOSI** was exact every time: the Pico's received count rose by the bytes sent and its last 16 bytes
  equalled the last 16 sent.
* **Divider 1** confirms the limit in 6.4: the always-on input synchroniser puts MISO one bit late at
  that speed. Use 2 or more.
* **Earlier run, before the idle resync** (2026-11-28): MISO read 3 bits out of step and MOSI 5, which is
  what the resync and the per-chunk restart fixed.

### 10.12 T10: FPGA PS/2 host against the Pico as a PS/2 keyboard

**Passed on the board on 2026-11-29** (results below). The Pico runs `Ps2Device` (`Pico/src/bin/Ps2Device.rs`), a keyboard emulator
bit-banged on two GPIOs, and the FPGA runs `PioLoadTop` with `Ps2.pio` (6.9). It needs the
bitstream with the pad release (6.8): rebuild with `make loadTop`.

The clock is 12.5 kHz (40 us low, 40 us high). The Pico's report line, five times a second on
`/dev/ttyACM0`:
`Ps2Device: rx=<bytes received> last=<16 bytes oldest first> parityErrors=<n> sent=<n> inhibits=<n>`.

Wiring (all 3.3 V). These are the same two wires as T9 (MOSI and SCK), so the SPI wiring can stay
as it is; the MISO wire (pad 2, GP19) is simply unused:

| Signal | FPGA | Pico |
|---|---|---|
| CLK | pin L9 (J5 pin 5, pad 0) | GP16 (pin 21) |
| DATA | pin N8 (J5 pin 6, pad 1) | GP18 (pin 24) |
| GND | GND | GND |

Both sides have weak internal pull-ups, enough at 12.5 kHz. The emulator bit-bangs plain GPIOs, so it
could use any pins; GP16 and GP18 are only chosen to avoid rewiring.

1. FPGA: `make loadTopProg`.
2. Pico: BOOTSEL, then `make -C Pico flash BIN=Ps2Device`.
3. `python3 Tools/Ps2PicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0 --load` loads `Ps2.pio` (the
   same as `python3 Tools/PioLoad.py Pico/src/PioPrograms/Ps2.pio --port /dev/ttyUSB1` followed by the
   arguments in `LOAD_ARGS` of `Tools/PioPs2.py`) and sends FF, ED, 02, EE, F2, F4, 55 (wrong parity),
   10 and A7. Expected: `PASS: 9 command(s) sent, every reply correct, and the Pico saw exactly those
   bytes`. Each reply is checked (FA AA / FA / FA / EE / FA AB 83 / FA and eight scan codes / FE / FA / FA),
   with start, parity and stop bits, and the Pico's counters must show nine bytes received, the last
   16 equal to those sent, one parity error, 25 bytes sent back and nine clock inhibits.
4. By hand: `python3 Tools/PioPs2.py send F2 --port /dev/ttyUSB1 --expect 3` prints `faab83`;
   `send F4 --expect 9` prints `fa1cf01ce075e0f075`.
5. Loading a new program while the Pico is connected must not make the Pico count an extra
   clock inhibit (the pad release, 6.8): the `inhibits` counter changes only when a byte is sent.
   (One exception: a *previous* program that was driving CLK low, such as the SPI program's idle
   MOSI, leaves the Pico waiting out one long inhibit that ends at the load. `Ps2PicoCheck.py --load`
   therefore loads first and takes its starting counters afterwards.)

**Results (2026-11-29).** The Pico was wired as in the table (GP16 and GP18, the SPI wires).
* `Ps2PicoCheck.py --load` passed on the first full run, and again five more times without
  `--load`: nine commands, every reply correct (including the eight scan codes of F4 and the FE
  resend for the byte with wrong parity), every frame with the right start, parity and stop bits, and the
  Pico's counters exactly as expected (nine bytes received, one parity error, 25 bytes sent, nine inhibits).
* 100 random bytes that are not commands were each sent and answered FA: no wrong reply, the Pico
  received exactly 100 bytes, no parity error, one inhibit per byte, and its last 16 bytes equalled the last 16 sent.
* Three reloads of the program on an idle bus added no inhibit and no byte on the Pico: the pad release
  works on the board.
* By hand: `PioPs2.py send F2 --expect 3` printed `faab83`.
* The first run, straight after the SPI test, showed 10 inhibits for 9 bytes sent. That was the
  stale CLK-low state of the SPI program (above), not the PS/2 program; the check now avoids it.

### 10.13 T11: FPGA SWD master against the Pico's debug port

**Not working yet on the board** (2026-11-29): see Status below. The FPGA runs `PioLoadTop` with `Swd.pio` (6.10) and talks to the **Pico's SWD debug port**
(the RP2350 on a Pico 2, or the RP2040): there is no firmware to flash, the debug port is always there.
It needs the bitstream with the pad release (6.8).

Wiring (all 3.3 V): the Pico's three debug pins, labelled SWCLK, GND and SWDIO (a 3-pin JST-SH footprint
or three pads at the edge of the board, usually not populated; you may have to solder to them):

| Signal | FPGA | Pico |
|---|---|---|
| SWCLK | pin L9 (J5 pin 5, pad 0) | SWCLK debug pin |
| SWDIO | pin N8 (J5 pin 6, pad 1) | SWDIO debug pin |
| GND | GND | GND debug pin |

SWDIO needs a pull-up; the pad has its internal one and the Pico's debug port has its own, which is
enough at 1.5 MHz.

1. FPGA: `make loadTopProg`.
2. `python3 Tools/SwdPicoCheck.py --port /dev/ttyUSB1 --load` loads `Swd.pio` and tries, in order, no
   TARGETSEL (the RP2350 is a single debug port) and the RP2040's core 0 TARGETSEL `01002927`, then, if
   nothing answered, the same after the dormant wake-up. Expected: `DPIDR` printed (an RP2040 gives
   `0bc12477`; the RP2350's is expected to be `00040927`), CTRL/STAT `f0000000` after the power-up
   request, `PASS: the debug port answered ...`. `--clkDiv 64` loads a slower SWCLK (about 47 kHz) for
   poor wiring.
3. By hand: `python3 Tools/PioSwd.py dpidr --port /dev/ttyUSB1 --targetsel 0x01002927`.

**Result (2026-11-29): passed on two targets. First an Arduino Due (SAM3X8E, Cortex-M3), TCK to pad 0 and TMS to pad 1.**
`python3 Tools/SwdPicoCheck.py --port /dev/ttyUSB1` (no TARGETSEL, the Due's debug port is a plain single-drop SW-DP):
`DPIDR 2ba01477` (version 1, part ba, revision 2, designer 23b = ARM), then after the ABORT write that clears the sticky
errors and the power-up request in CTRL/STAT, `CTRL/STAT f0000000` (CDBGPWRUPACK and CSYSPWRUPACK set), and a second
DPIDR read gives the same value. Three runs in a row passed.

**Also passed on a Pico 2 (RP2350), its debug pins wired by hand: `DPIDR 4c013477`** (version 3, part c0, revision 4, designer
23b = ARM), `CTRL/STAT f0000000` and `TARGETID 00040927` (the ID the Raspberry Pi OpenOCD configuration expects, so that
value is the TARGETID and the DPIDR is `4c013477`). What it needed, found by trying the combinations:
* **The dormant wake-up first.** The RP2350's debug port starts in the dormant state and ignores everything until it sees
  the selection alert and the SWD activation code (`dormantToSwd()`); the attempt without it got no answer. After the wake-up
  no TARGETSEL is needed: by default the RP2350 is a single debug port (the OpenOCD configuration makes multidrop an option).
* **A slow SWCLK on these wires.** With the debug pins reached by hand-held leads the port answered at about 47 kHz and below
  (`--clkDiv 64`: 47 kHz, 96: 31 kHz, 128: 23 kHz, three repeats, 256: 12 kHz) and not at 94 kHz and above (clkDiv 32, 16, 8, 4,
  2). The Due, on ordinary jumper wires, worked at 1.5 MHz, so the limit is the contact and wiring (a poor contact and
  the wire capacitance form an RC lowpass) and not the chip; soldered wires should allow the faster clock.
  `SwdPicoCheck.py --load --clkDiv 128` loads that slower clock.

**What was wrong, and how it was found.** The first board runs got no answer (acknowledge `111`: SWDIO stayed high) from a
Pico 2 or from the Due, at 1.5 MHz and at about 47 kHz. The checks that narrowed it down: with pad 1 tied to GND every
acknowledge read `000` (the FPGA releases SWDIO and reads it); and a logic analyser (a Saleae Logic captured with
`sigrok-cli -d fx2lafw --config samplerate=12m --time 4s -O vcd`, decoded by `SwdCapture.py --vcd`, which finds SWCLK and
SWDIO on its own) at the target's end of the wires showed a 1.50 MHz SWCLK and SWDIO changing exactly on the falling clock
edge (about 250 ns before the rising edge where the target samples) with every field right, except the order: **the first
line reset was followed by 8 idle zeros before the select sequence `E79E`**. The ones and `E79E` must follow each other
directly: a Cortex-M debug port (an SWJ-DP) starts in JTAG mode and reads SWDIO as TMS, the ones put its TAP in
Test-Logic-Reset and the pattern has to arrive from there; idle zeros in between move the TAP to Run-Test/Idle and the
switch to SWD never happens. `jtagToSwd()` now sends ones, `E79E`, ones, idle, and a unit test pins the order. Two other fixes
came from the first successful runs: a damaged frame on the USB serial link (status 1 bad checksum, 4 timeout, 6 FIFO
full) is now resent, safe because the FPGA acts on a data frame only when its checksum is good; and the check writes
`0x1E` to ABORT before the power-up request, since a debug port that has seen garbage answers FAULT until its sticky
errors are cleared.

If a target does not answer, in the order to look at things: no answer at all (check the wiring, continuity with a
multimeter, and that the Pico is powered; try a lower SWCLK with a larger `--clkDiv`), an answer only after the dormant
wake-up (the RP2350 may start dormant), a DPIDR whose parity or fields are wrong (a sampling timing problem,
the first thing to adjust is the `[3]` delay in `Swd.pio`).

## 11. Limitations and future work

* One state machine per engine, no FIFO joining. The UART host link (6.6) loads
  one program and its settings; there is no run-time register read-back.
* **I2C** (6.8) passed on the board against the Pico as a slave (T8, 10.10), at up to about
  100 kHz with only the weak internal pull-ups, but no real I2C device other than that and no
  logic-analyser capture yet. A NAK halts the program and only a reload recovers (the host
  cannot clear IRQ flags). The program is the SDK's, so there is no 10-bit
  addressing and no multi-master arbitration beyond the echo check. Long
  transactions are sent as 8-word frames, so the host has to keep the FIFO fed.
* **SPI chip select** is not driven by the SPI programs. The T7 loopback needs
  none; a real device needs CS from a program variant (for example a second
  side-set bit) or another PIO pin.
* **SPI at divider 1** reads MISO one bit late: the always-on two-flop input
  synchroniser has no bypass (6.4). Use a divider of 2 or more.
* The data path moves whole 32-bit words (an SPI byte costs 4 bytes each way) and
  the loader link is 115200 baud; a faster rate needs a fractional bit clock in
  `HostUartRx`/`HostUartTx` (921600 baud is about 3 % off with an integer divide).
* T7 passed on the board with a loopback jumper only; no real SPI device and no
  logic-analyser capture of SCK yet.
* Wrap the engine in a Tiny Tapeout `tt_um_*` module so it also targets the ASIC
  flow; `src/project.v` is still the template stub and is not part of the FPGA
  build.
* Match silicon more closely: eager autopull, shift-then-stall on autopush (the
  engine stalls before shifting, which gives the same pushed word), a
  saturating 6-bit shift count (32 + 32 wraps to 0), joined FIFOs, multiple
  state machines sharing IRQ flags and instruction memory.
