# PIO on Pico and on FPGA: design, implementation, tests

This project runs the **same PIO programs** on two targets:

* a Raspberry Pi **Pico 2** (RP2350), which executes them on its hardware PIO block;
* a **Tang Primer 20K Dock** FPGA (Gowin GW2A-18), which executes them on
  `Fpga/PioEngine.v`, a Verilog implementation of the PIO state machine.

You write a protocol once in PIO assembly (`.pio`). The Pico build and the FPGA
build both start from that one source file, so the two cannot drift apart.
Two programs exist today: an 8N1 UART transmitter and receiver.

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
                     Fpga/FpgaTop.v = PioEngine + <Name>Rom (+ FIFO glue)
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
  PioEngine.v            the PIO state machine
  PioFifo.v              32-bit FIFO used for the TX and RX FIFOs
  FpgaTop.v              board top level: UART echo from two engines
  FpgaTop.cst            pins used by FpgaTop
  Sim/
    PioEngineTb.v        engine testbench
    FpgaTopTb.v          FpgaTop echo testbench at real timing
    Programs/*.pio       test programs (simulation only)
Pico/                    Rust/embassy firmware (own README, Makefile, Cargo.toml)
  src/PioPrograms/       UartTx.pio, UartRx.pio  <- shared with the FPGA
  src/*.rs, src/bin/     drivers and example binaries
  Docs/                  cycle-by-cycle explanations of the UART programs
Tools/PioToHex/          host-side assembler front end (Rust)
src/, test/, info.yaml   Tiny Tapeout ASIC project (separate from the FPGA flow)
Build/                   generated, git-ignored
```

File and folder names are UpperCamelCase, variables and functions camelCase,
constants UPPER_CASE (organisation convention).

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

## 6. PioEngine (`Fpga/PioEngine.v`)

One PIO state machine, single clock domain, parameters `SM_ID` (used by
relative IRQ indices) and `FIFO_DEPTH` (power of two, default 4).

### 6.1 Structure

```
 pinsIn -> 2-flop sync -> pinsSync
 clk -> clock divider ---- tick --------------------------+
                                                           v
 instrAddr = pc -> ROM (async) -> instr      +-------------------------------+
                  (or execInstr if EXEC)  -> | always @*  next-state logic   | -> n* values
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
* **Next-state logic** is one `always @*` block that computes every `n*` value
  and the FIFO push/pop strobes from the current state; one clocked block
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
* An `IN` that would autopush into a full RX FIFO stalls **before** shifting;
  silicon shifts and then stalls.
* The delay of an EXEC'd instruction is ignored.
* IRQ index bit 3 (previous/next state machine) is not supported; there is one
  state machine per `PioEngine` instance and flags are not shared between
  instances.
* No instruction memory write port: the program is fixed at build time.

## 7. FPGA top level (`Fpga/FpgaTop.v`)

A UART echo built from two engines running the Pico's programs.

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

Check the bank voltage of the key pin against `IO_TYPE` for your board
revision; the pin reference notes it could not be confirmed from the schematic.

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
| `src/bin/PioUartLoopback.rs` | PIO TX on GP2 -> PIO RX on GP3; sends `AU`, checks what comes back, logs via defmt |
| `src/bin/PioUartCustom.rs`, `UartCompare.rs`, `PicoUart.rs` | earlier comparison binaries (hardware UART vs PIO UART) |

Pin map (Pico 2): GP0/GP1 hardware UART0 TX/RX, GP2 PIO UART TX, GP3 PIO UART RX.
Baud rate 115200, payload `AU`, 10 ms interval (`src/Board.rs`).

## 9. Tests

All tests are simulation, run with **`make sim`** (iverilog, `-g2005`). They
need no hardware. Expected final output:

```
PASS: FpgaTop echo (4 bytes)
PASS: PioEngine testbench
```

Any failure prints `FAIL <check>: got <x> want <y>` and a `FAILED: n error(s)`
summary line.

### 9.1 `Fpga/Sim/PioEngineTb.v`

Several engines run side by side against generated ROMs; a monitor drains each
RX FIFO into an array.

| Block | Program | What it checks |
|---|---|---|
| `isaSet[0]` | `TestIsaA.pio` | `mov` (plain, invert `~`, bit-reverse `::`), `in` with right shift, `jmp x--` loop, `jmp pin`, `jmp !x`, `jmp x!=y`, `set`, `push`. Expects 7 words: `00000015`, `FFFFFFEA`, `A8000000`, `01230000`, `FFFFFFFF`, `A5000000`, `00000007` |
| `isaSet[1]` | `TestIsaB.pio` | `pull` block / `ifempty` / noblock, `out` to X/Y/pins, `out exec` (runs `set x, 9`), `push iffull` no-op, `irq set/clear/wait`, `wait gpio`, side-set, `set pins`, `set pindirs`. Expects words `0000BEEF`, `0000DEAD`, `00123456`, `00000009`, `00000011`; `pinsOut = 0000017F`, `pinsDir = 00000003`, IRQ flags `0x40` |
| `au` | `TestAuto.pio` | autopush at threshold 16 (`1A1A0000`) and autopull across two TX words (`BE`, `BA`, `44`) |
| `pair[0]` | `UartTx` + `UartRx` | loopback `Hello\x55` at divider 1.0; no IRQ flags |
| `pair[1]` | `UartTx` + `UartRx` | same at the real divider 29 + 76/256 |
| TX monitor | `UartTx` | independent of the RX engine: start bit low, byte `0x48` (`H`) LSB first with 8 clocks per bit, stop bit high |
| `fe` (`SM_ID=1`) | `UartRx` | good byte, byte with low stop bit (dropped, RX level unchanged, IRQ flag 5 = 4 + `SM_ID`), good byte |

The test programs are ordinary `.pio` files assembled by the same tool, so the
tests also exercise the assembler and the generated ROM modules.

### 9.2 `Fpga/Sim/FpgaTopTb.v`

Instantiates the real `FpgaTop` with a 27 MHz clock, sends four bytes
(`41 55 0F C3`) into `uartRx` at 115200 baud (8680.56 ns per bit), decodes the
frames on `uartTx`, and checks: the line idles high after reset, all four bytes
come back in order with a valid stop bit, and the LEDs show the low nibble of
the last byte.

### 9.3 Confidence

The engine testbench was validated by **mutation**: deliberately breaking the
engine (ignoring delays, bit-reverse, IN shift direction, `jmp x--` decrement,
relative-IRQ numbering) made it fail every time. One gap was found and closed:
a delay bug that affects TX and RX equally was invisible to the loopback, so the
independent TX waveform monitor was added.

Not covered: expected values were derived from the PIO instruction set
documentation, not compared against silicon; WAIT with JMPPIN source, MOV STATUS,
MOV to PINDIRS and `PUSH` noblock on a full FIFO are implemented but not
exercised; neither the bitstream nor the Pico firmware has been run on hardware
by these tests (see section 10).

## 10. Running on hardware

### 10.1 FPGA echo

1. `make` then `make prog` (SRAM) or `make flash` (persistent). The Dock's
   USB-C port carries both programming and the BL702 serial bridge.
2. Open the board's serial port at **115200 8N1**. The BL702 usually shows up
   as two ports; the UART is normally the second (for example `/dev/ttyUSB1`).
   `picocom -b 115200 /dev/ttyUSB1` works; disable local echo so you only see the FPGA's echo.
3. Type characters: each one is echoed back by PIO code running on the FPGA, and
   the low 4 bits of the last character light LEDs 2-5 (a lit LED is a 1).
4. Key 2 restarts both engines.

If nothing comes back: check `Build/FpgaTop.fs` was loaded (`make prog` output),
that you opened the UART port rather than the JTAG one, and the baud rate.

### 10.2 Pico loopback

1. Jumper GP2 (pin 4) to GP3 (pin 5).
2. `make picoBuild BIN=PioUartLoopback`, then hold BOOTSEL, plug in USB and
   `make picoFlash BIN=PioUartLoopback`.
3. The firmware logs `round N: loopback ok` every 100 rounds, or an error with the
   received byte. defmt output travels over RTT, so reading it needs a debug
   probe: change the runner in `Pico/.cargo/config.toml` to
   `probe-rs run --chip RP235x`. Without a probe you can still scope GP2 / GP3
   (`AU` = `0x41 0x55` frames at 115200 baud).

### 10.3 Same program, both targets

Connect the Pico's PIO TX (GP2) to the FPGA's `uartRx` and the FPGA's `uartTx`
to the Pico's PIO RX (GP3), sharing ground, to run a Pico-to-FPGA PIO UART link.
The pin headers for this are not defined in `FpgaTop.cst`; add the constraints
for the pads you wire (see `TangPrimer20KDock.cst`).

## 11. Limitations and future work

* One state machine per engine, no FIFO joining, no CPU-visible register file
  (configuration is wired in the top level).
* Wrap the engine in a Tiny Tapeout `tt_um_*` module so it also targets the ASIC
  flow; `src/project.v` is still the template stub and is not part of the FPGA
  build.
* Reduce area: 32-bit barrel shifters and the pin-mapping loops dominate.
* Match silicon more closely: eager autopull, shift-then-stall on autopush,
  joined FIFOs, multiple state machines sharing IRQ flags and instruction
  memory.
* Hardware verification of the bitstream and of the Pico loopback, and more
  protocols (SPI, I2C, WS2812) as `.pio` programs run on both targets.
