# PioEngine: design and implementation

Part of the design document: [FpgaPioDesign.md](FpgaPioDesign.md). Section numbers keep the numbering of that document.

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
| `PioProgramRam` | `PROG_WORDS` (64) x 16-bit program memory with a host write port (6.13) |
| `PioRomConfig` | fills the configuration interfaces for an engine whose program comes from a generated ROM (no testbench uses it now) |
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
  using an 8-bit phase accumulator (up to 65536 clocks at `clkDivInt` 65535 with a
  fraction). Between ticks nothing changes except the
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
  `5 - sideSetCount` wide. As on silicon, an `out exec` or `mov exec` ignores its
  own delay (the executed instruction follows on the next tick and counts its own),
  and an EXEC'd instruction that is itself an EXEC passes its instruction on.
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
| `000` | `JMP` | conditions: always, `!x`, `x--` (decrements even when not taken), `!y`, `y--`, `x!=y`, `pin` (via `jmpPin`), `!osre`. The 5-bit address is absolute, or a signed offset when `relativeJumps` is set (6.13) |
| `001` | `WAIT` | polarity + source: GPIO (absolute), PIN (`inBase`-relative), IRQ (waiting for 1 clears the flag), JMPPIN. Stalls until satisfied |
| `010` | `IN` | sources pins (rotated by `inBase`), X, Y, NULL, ISR, OSR, and CRC (extension, 6.14); shifts into ISR left or right; autopush at `pushThresh` |
| `011` | `OUT` | destinations pins, X, Y, NULL, PINDIRS, PC, ISR, EXEC; shifts from OSR; autopull at `pullThresh` |
| `100` | `PUSH` / `PULL` | `IfFull` / `IfEmpty`, block / noblock. Non-blocking PULL on an empty FIFO copies X into OSR; non-blocking PUSH on a full FIFO discards and clears ISR |
| `101` | `MOV` | destinations pins, X, Y, PINDIRS, EXEC, PC, ISR, OSR; sources pins, X, Y, NULL, STATUS, ISR, OSR, and CRC (extension, 6.14); operations none, invert, bit-reverse, and XOR (extension, 6.14) |
| `110` | `IRQ` | set / clear / wait, index 0-7, bit 4 = relative (adds `SM_ID` to the low 2 bits) |
| `111` | `SET` | destinations pins, X, Y, PINDIRS (5-bit immediate), and CRC (extension, 6.14) |

Bit counts of 0 mean 32. `MOV STATUS` compares the TX or RX FIFO level
(`statusSel` 0 or 1) against `statusN`, or, with the extension (`statusSel` 2), tells whether the CRC register is at its residue.

### 6.3 Ports and the matching Pico `Config`

The ports below are grouped as the engine sees them. In the SystemVerilog the settings arrive through
`PioProgramCfgIf`, `PioClockCfgIf`, `PioPinCfgIf` and `PioShiftCfgIf`, the pads through `PioPinsIf` and the
FIFOs through `TxPortIf` / `RxPortIf`; the signal names are the same.

| Group | Ports | Pico (embassy) equivalent |
|---|---|---|
| Run | `clk`, `rstN`, `enable` | `set_enable` |
| Divider | `clkDivInt[15:0]`, `clkDivFrac[7:0]` | `clock_divider_x256` = `int << 8 \| frac` |
| ROM | `instrAddr`, `instr`, `wrapBottom`, `wrapTop`, `sideSetCount`, `sideSetOpt`, `sideSetPindirs`, `relativeJumps` | `use_program` (from the generated ROM); `relativeJumps` has no equivalent |
| Pin mapping | `inBase`, `outBase`+`outCount`, `setBase`+`setCount`, `sideBase`, `jmpPin` | `set_in_pins`, `set_out_pins`, `set_set_pins`, side-set pins, `set_jmp_pin` |
| Shifting | `inShiftRight`, `outShiftRight`, `autoPush`, `autoPull`, `pushThresh`, `pullThresh` | `shift_in` / `shift_out` (direction, auto_fill, threshold); thresholds of 0 mean 32 |
| Status | `statusSel`, `statusN` | `status_sel`, `status_n` |
| Pads | `pinsIn[31:0]`, `pinsOut`, `pinsDir`, `pinsOutInit`, `pinsDirInit` | GPIO function select, `set_pins`, `set_pin_dirs` |
| CPU FIFOs | `txWrEn/txWrData/txFull/txLevel`, `rxRdEn/rxRdData/rxEmpty/rxLevel` | `sm.tx().push`, `sm.rx().pull` |
| IRQ | `irqFlags[7:0]`, `irqClear[7:0]` | PIO IRQ flags, `irq_clear` |

### 6.4 Differences from silicon

None of these affect the UART programs; they matter if you port other programs.

* TX/RX FIFOs cannot be joined; each is `FIFO_DEPTH` words (default 4, the Pico's
  `FifoJoin::TxOnly` gives 8). The loadable engine (`PioLoadCore`) uses 512 words each, in
  block RAM (`PioFifo` with a registered write-to-read bypass; 6 of the 46 block RAMs of the chip
  with the program RAM, 48 MHz against the 27 MHz clock).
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
  There is one state machine per `PioEngine` instance and no neighbouring PIO block for the previous and
  next modes to address. The eight flags are shared between the two engines of `PioLoadCore`, as the flags of the
  state machines of a PIO block are (6.6.1); a single `PioEngine` has its own.
* The program memory is 64 words, not 32, and a program longer than 32 words runs with relative jumps (6.13). A program of up to 32 words
  with absolute jumps behaves exactly as on silicon. Programs that use the extra words or relative jumps run only here.
* `PioEngine` reads its program from outside; `PioBlock` (6.5) supplies a writable
  program memory. The engine testbenches write their programs into `PioBlock`s.
* The input synchroniser (two flops, always on) has no bypass, so a program that
  samples a pin in the same cycle the slave reacts to its own clock sees the
  data one bit late at divider 1. Silicon has the same latency unless input sync
  bypass is set; use a divider of 2 or more for SPI (see 9.4).

### 6.5 PioBlock: the generic module

`PioBlock` is `PioEngine` plus `PioProgramRam`. It has no protocol in it:

1. With `enable` low, write the program (up to 64 words) through `progWrEn` /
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
uartRx -> HostUartRx -> FrameParser -+-> PioSlice 0: ProgramLoader -> program memory + PioConfigRegs + run
                                     |               DataPush      -> engine TX FIFO, PioBlock
                                     +-> PioSlice 1: the same, for the frames whose type has 10h added
uartTx <- HostUartTx <- HostResponder <- acknowledgements, the RX FIFOs of both engines
```

**Two engines.** `PioLoadCore` holds two engines (`PioSlice`, each with its own program memory, settings, TX and RX FIFOs and one
state machine) behind the one serial link, so a transmitter and a receiver can run at the same time (full duplex), or two different
protocols. The type byte of a frame says which engine it is for: engine 0 uses `01` and `02` exactly as before (every existing tool,
script and frame is unchanged), engine 1 adds `10h` (`11`, `12`), and the answers carry the same tag (`81` and `82` from engine 0,
`91` and `92` from engine 1). Acknowledgements of the two engines never mix: each frame is acknowledged by the engine it was sent to,
and a bad type byte is reported by engine 0. RX data frames alternate between the engines when both have words. The engines
**share the pads** the way the state machines of a Pico share its GPIOs: both read every pad, a pad is driven by the engine that
drives it, and when both drive the same pad engine 1 wins; a stopped engine drives nothing. Both engines share the 115200-baud serial
link (the baud rate is a parameter, `BAUD`, of `PioLoadCore`).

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
| host to FPGA | `01` (`11` engine 1) | `len`, 43 settings bytes, `len` x 2 bytes (little endian), checksum | load a program; `len` = 1..64 words (more than 32 only with `relativeJumps`), written from address 0 |
| host to FPGA | `02` (`12`) | `n`, `n` x 4 bytes (little endian), checksum | push `n` = 1..64 words into the TX FIFO |
| FPGA to host | `81` (`91`) | `01`, `status`, checksum | acknowledgement, one per host frame |
| FPGA to host | `82` (`92`) | `n`, `n` x 4 bytes (little endian), checksum | words the engine pushed to its RX FIFO |

**Acknowledgement status:** 0 ok, 1 bad checksum, 2 unknown frame type, 3 bad
length, 4 timeout, 5 engine not running (data frame), 6 TX FIFO full (data frame,
nothing pushed). The protocol is stop-and-wait: send a frame, read its
acknowledgement, then send the next. `HostResponder` can hold one extra
acknowledgement, so a host that does this never loses one. RX data frames carry
whatever is in the RX FIFO when they start (at most 64 words), so one engine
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
| 2 | side-set: bits 2:0 count (includes the enable bit when optional), bit 3 optional, bit 4 pindirs; **bit 5 relativeJumps** | 15 | pullThresh (0 = 32) |
| 3-4 | clkDivInt, little endian | 16-19 | pinsOutInit, little endian |
| 5 | clkDivFrac | 20-23 | pinsDirInit, little endian |
| 6 | inBase | 24 | status: bit 0 statusSel (low bit), bits 4:1 statusN, bit 5 statusSel (high bit) |
| 7 | outBase | | |
| 8 | outCount | | |
| 9 | setBase | | |
| 10 | setCount | | |
| 11 | sideBase | | |
| 12 | jmpPin | 25 | padOeInvert: bit n inverts the output enable of pad n (open drain, see 6.8) |

Bytes 26 to 42 are the settings of the CRC unit (6.14): byte 26 = bit 5 reflected, bit 6 feedIn, bit 7 feedOut; bytes 27-30 crcPoly, 31-34 crcInit, 35-38 crcXorOut, 39-42 crcResidue, all little endian, in the unit's own domain (6.14; `PioLoad.py` converts them from the numbers a CRC catalogue gives).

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

#### 6.6.1 The two engines share the IRQ flags

On a Pico the state machines of a PIO block share the eight IRQ flags: `irq set` and `irq clear` of one act on the flags the others see, and `wait irq` waits for them, so one state machine can signal another.
The two engines of `PioLoadCore` do the same. Each `PioEngine` keeps a copy of the flags; every clock it tells the other engine which flags it sets and clears (`irqSet`, `irqClr`) and applies
what the other tells it (`irqExtSet`, `irqExtClr`), with one rule for all copies, so they are always equal: a flag that is set and cleared in the same clock ends up set (a signal is not lost to a
simultaneous consume). A stopped engine writes nothing but its copy still follows the one that runs, and stopping or loading an engine does not clear the flags (only the reset does, as on silicon),
so a program that waits for a flag the other engine may have left set clears it first (`irq clear`). A program that wants a flag of its own uses a relative index, `irq 4 rel`, which adds the engine number (0 or 1) to the low two
bits, as `UartRx.pio` and `I2c.pio` do; an absolute index is the same flag in both engines. A single `PioEngine` ties `irqExtSet` and `irqExtClr` to 0 and leaves `irqSet` and `irqClr` open, and behaves as before.

`PioEngineTb` `runShare` tests it with `TestShareA` (engine 0) and `TestShareB` (engine 1): one engine signals the other with an absolute flag and gets its answer on a relative one, a stopped engine's copy follows the running one,
a set and a clear in the very same clock leave the flag set, and the two copies are compared on every clock. Cutting the sharing, letting clear win, or not following while stopped each make it fail.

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
15,552 FF, 46 BSRAM, 648 RAM16SDP4). The multipliers are unused in every design.

| Design | LUT4 | ALU | FF | BSRAM | RAM16SDP4 | Max freq (target) |
|---|---|---|---|---|---|---|
| `PioLoadTop` | 4,078 (19 %) | 530 | 933 (5 %) | 0 | 40 (6 %) | ~40 MHz (27) |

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

Frames are chunked (8 words per data frame, a protocol tool's choice: the loader takes up to 64). A chunk the TX FIFO cannot take is
refused with status 6 and `PioI2c.py` retries it.

**Status.** Simulated (`PioI2cTb`, 9.5) and run on the board against the Pico as an I2C slave (T5, 10.7).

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
  reload is the recovery (as with the SPI slave in 10.8).
* **Hazard: loading while a device is attached.** Before the pad release (6.8) the load
  drove the lines low; with it, the lines stay released until the program runs.
* **Electrical.** PS/2 is normally 5 V. The pads are 3.3 V and **not** 5 V tolerant. Use a
  3.3 V device, or level shifting, and power the device separately; do not pull the lines up
  to 5 V.

`Tools/PioPs2.py` sends and receives (`send FF --expect 2`, `recv 8`, `--bad-parity`) and
decodes frames; `Fpga/Sim/Ps2DeviceModel.h` and the Pico's `Ps2Device.rs` are keyboard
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
  option there). On the board (T8) the sequence that worked was the dormant wake-up (the 128-bit selection alert and the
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

`Fpga/Sim/SwdTargetModel.h` is a multidrop debug port (SW-DP v2 behaviour) with DPIDR, ABORT,
CTRL/STAT (the power-up requests are echoed as acknowledge bits), SELECT and RDBUFF, WAIT injection
and the protocol's turnaround timing.

The Pico can be the other end of this program too (`SwdTargetPio`): `Pico/src/PioPrograms/SwdTarget.pio` samples SWDIO at every
rising edge of SWCLK and drives or releases it with the word the CPU answers, and the debug port (`Pico/src/SwdTargetCore.rs`, a
port of `SwdTargetModel.h`) runs on core 1. `PioSwdTargetPioTb` runs that program on the FPGA's engine against this master
(section 6 of `docs/FpgaPioDesign.md`).

### 6.11 JTAG master

`Pico/src/PioPrograms/Jtag.pio` is a bit shifter for JTAG (IEEE 1149.1; 8 words, one state machine).
JTAG is a synchronous four-wire protocol (TCK, TMS and TDI from the host, TDO from the target), and
the walk through the 16-state TAP controller is just a sequence of TMS values, so the program has one
primitive and the protocol lives in `Tools/PioJtag.py`:

* a **command word** in the TX FIFO: bits 4:0 = n - 1 (1 to 16 clocks);
* a **data word** with one bit pair per clock, the first clock in the low bits: bit 2k is TDI and bit
  2k + 1 is TMS for clock k (`out pins, 2` with TDI and TMS as the two OUT pins);
* one **RX word** comes back with TDO sampled at every clock, the first sample at bit 32 - n
  (`word >> (32 - n)` holds the samples with the first at bit 0, like the SWD reads).

TCK is the side-set pin (pad 0), TDI and TMS the OUT pins (pads 1 and 2), TDO the IN pin (pad 3); the
pads are push-pull. A clock takes 9 PIO cycles (4 + 4 + the `jmp`, as the timing diagram on the documentation site shows), so `--clkDiv 2` at 27 MHz gives a 1.5 MHz TCK. TDI and
TMS change while TCK goes low and the target samples them on the rising edge; TDO is sampled in the last
cycles of the low phase, just before the rising edge (OpenOCD's timing), so a target that changes TDO on
the falling edge, as the standard says, has it settled, even with the input synchroniser's two cycles of
latency. TCK stays high and still while the program waits for the host.

`PioJtag.py` builds the rest: Test-Logic-Reset (five clocks of TMS high) and then Run-Test/Idle, and a
**scan**, from Run-Test/Idle: TMS 1, (1 for the instruction register), 0, 0 to reach Shift, the bits with
TMS high on the last one, then 1, 0 to Update and back to Idle. The first TDO sample that counts is the
first clock in Shift, so a scan of n bits returns the n samples after the three or four walk clocks.
`swd-to-jtag` sends an ARM debug port's SWD-to-JTAG select sequence (50 ones, `0xE73C`, a reset). `PioJtag.py idcode`, `ir <value> <bits>` and `dr <value> <bits>` run it from a laptop; a long scan is cut
into primitives of 16 clocks and frames of four primitives, and each frame's RX words are read before the
next is sent.

`Fpga/Sim/JtagTapModel.h` is a TAP with the full state machine, a 4-bit instruction register that
captures `0001`, an IDCODE register (IR 1, selected by reset), a 32-bit scratch register (IR 2) and a
1-bit BYPASS register (any other IR), with TDO changing on the falling edge and released outside the
shift states.

The Pico's TAP emulator that tests it on a board (`JtagTapPio`) is built on `Pico/src/PioPrograms/JtagTap.pio`, the
target-side counterpart, 7 words that put TDO on the pin at every falling edge of TCK and hand TDI and TMS to the CPU at
every rising edge; the TAP (`Pico/src/JtagTapCore.rs`) runs on core 1, one clock behind. `PioJtagTapPioTb` runs that program
on the FPGA's engine against this master (section 6 of `docs/FpgaPioDesign.md`).

### 6.12 USB low-speed host

`Pico/src/PioPrograms/UsbHost.pio` is a symbol shifter for a USB low-speed bus (31 words, one state machine). Low-speed USB is 1.5 Mbps
on a differential pair, D+ and D-: the idle state J (D+ low, D- high), the symbol K (the opposite) and SE0 (both low, which makes
the EOP and the bus reset). A bit is exactly 18 cycles of the 27 MHz engine clock (divider 1). The packet logic is in
`Tools/PioUsb.py`; the program only puts symbols on the pins and samples the answer, like `Swd.pio` does for SWD.

* D+ is PIO pad 1 and D- pad 2 (the OUT, SET and IN pins, in that order; D+ is also the JMP pin), so a symbol is two bits, bit 0 = D+ and
  bit 1 = D-: J `10`, K `01`, SE0 `00`. The pins are driven only while sending and released after, so the host's pull-downs and the
  device's pull-up hold the idle state.
* One **command word**, then its data words: the low 4 bits are the data words to send (0 = send nothing, up to 15), the next 4 the words to
  receive afterwards (0 = receive nothing) and the other 24 a time-out for the start of the answer, in steps of 2 cycles. A data
  word is 16 symbols, first symbol in bits 1:0. Padding is idle J **in front** of the packet (so that the EOP ends on the end of the
  last word and the host releases the bus then; behind the EOP it would still be driving J when the device starts to answer).
* The **receiver** waits for D+ to go high (the K that starts the device's SYNC), samples from the middle of that bit every 18 cycles and
  pushes words of 16 symbols (autopush 32), as many as the command says; the rest of the last word is idle J. On a time-out it pushes
  one word of 16 SE1 symbols (`ffffffff`), which a device cannot send. The sampling point is not critical: the testbench passes with the
  first sample anywhere in the first bit, and fails when it lands in the next one (delays 0 to 12 pass, 16 and 20 fail; the program uses 5).
* **Bus reset** is SE0 for 12 ms made by starving the sender: it is told to send 7 words, given one of SE0, and holds the last symbol it
  drove until the other 6 arrive.
* `PioUsb.py` builds SYNC, the NRZI coding and bit stuffing, the CRC5 of a token and the CRC16 of a data packet, EOP, and the
  transactions (SETUP, IN, OUT, ACK) and control transfers made of them. `PioUsb.py enumerate` does what an operating system does: reset,
  the device descriptor, SET_ADDRESS, the device and configuration descriptors, SET_CONFIGURATION, and polls of the interrupt endpoint.

**Limits, plainly.** A primitive sends up to 15 data words (240 symbols), and the engine's FIFOs (512 words) and a data frame (64 words)
are larger, so a SETUP or OUT token and its data packet go out back to back in one primitive, 8 idle symbols apart, and the device's
answer is received by the same primitive. The largest low-speed packet, 8 data bytes of `ff` with all its stuffed zeros, is 111
symbols (7 words). What stays slow is the host's ACK after a data packet from the device: it is a primitive of its own, milliseconds
later. The emulated device accepts that; a real low-speed device would resend its data. The answers to a packet (the ACK of a SETUP data
packet, the data of an IN) are received by the same primitive and so are at full speed; the host waits 250 us for an answer to start (a real
host about 24 us, the Pico's takes 50 to 60) and repeats a transaction that gets none, up to 3 attempts. The receiver also samples at a fixed rate from
the start of SYNC, so a device whose clock is off by more than about 1 % would drift out of the bit over a long packet; a crystal clock
(the Pico's) is fine.

`Fpga/Sim/UsbDeviceModel.h` is a low-speed device in C++ clocked at 27 MHz that decodes the host's packets and answers them, the twin of
`Tools/UsbDeviceModel.py` (the reference) and of `Pico/src/UsbDeviceCore.rs` (the Pico's): `PioUsbTb` compares the RX words the engine
returns with the Python model's prediction, `make toolsTest` replays the same frames through the Rust core, so the three agree bit for bit.

The Pico's device (`UsbDevicePio`) is built from `Pico/src/PioPrograms/UsbDevice.pio`, two state machines on D+ and D- with the clock
divided by 4 (37.5 MHz, 25 cycles a bit): a receiver that samples a window of 256 symbols after each K and pushes it as 16 words, and a
transmitter; the protocol runs on core 1, which handles every packet it finds in the window (a token and its data packet
back to back, or a lone packet) and answers as soon as the packet that needs an answer has ended. The Pico's own USB controller is full speed only, so it cannot be a low-speed device.

#### 6.12.1 A transmitter with NRZI and bit stuffing in the program (`UsbHostNrzi.pio`)

`UsbHost.pio` sends line symbols, so `PioUsb.py` does the NRZI coding and the bit stuffing. `Pico/src/PioPrograms/UsbHostNrzi.pio` is the
transmit side with both done in the program, and the bus reset (32 words, all of them), to see whether they fit in the 18 cycles of a low-speed bit without any new instruction. They do.
`Tools/PioUsbNrzi.py` sends the bits of a packet as they are: a command word (bit 0 = 0 for a packet; bit 1 = "an answer is expected", 6.12.2) and one TX word
per byte, bit 8 set on the last byte (SYNC `80`, the PID byte, the payload with its CRC). The program toggles the line for every 0 (`mov pins, ~pins`
reads the pads back, so they must show what is driven), counts the 1s in `y` and, after six, sends a 0 that is not a data bit, and ends with the EOP (SE0 SE0 J)
and the release of the bus. `OUT` shifts right with autopull at 8 bits; after the eighth bit of a byte the OSR holds the rest of the word, which is the last-byte flag
(`mov x, osr`), so the program never looks at the FIFO and the command of the next packet can already be in it.

Every pass through the bit loop is exactly 18 cycles, a data 0, a data 1, the sixth 1 and the stuffed 0 alike, and the pins change in the third cycle of every pass
(the comments in the file count the paths). Padding is done with delays, not with extra words: the cost of the loop test at a byte end (`mov`, `jmp`) is
paid by a `nop [1]` on the other path.

`PioUsbNrziTb` runs it at real timing on a bus with no device: 23 packets (tokens, handshakes, empty and 8-byte data, runs of ones, 31 stuffed bits, three packets that end in
a stuffed 0) and checks that every run on the bus is a whole number of 18-clock bits and that the symbols are exactly
`PioUsb.encode(packet)`. Changing one delay by one cycle (the stuffing pass, the loop test) or stuffing after five 1s instead of six makes it fail, as it should.
Only simulated so far: not run on the board.

**The bus reset** is a command word of its own: bit 0 = 1, and bits 31:1 are the number of cycles of SE0 (12 ms = 324000 cycles at 27 MHz). The program drives J, then SE0, counts the cycles down one a round, goes back to J for one bit time (it joins the EOP's last
step there) and releases the bus; no byte words follow and nothing is expected back. `PioUsbNrziTb` checks two resets of 12 ms in the script: SE0 for 3 clocks more than asked (the program's own), then J for exactly 18 clocks. The host has to wait for the
reset and for the device to recover (up to 10 ms) before it sends the next command, because the transmitter would start a queued command the moment the reset is over (`TwoEngineUsbHost.reset` sleeps; the simulation script does not).

**The idle time before a packet is fixed**: 40 clocks of J (about 2.2 bit times) after the J bit time of the previous EOP, about 3.4 bit times between packets, which is inside what USB asks of a host (2 to 6.5). It used to be set per packet in the command word; the
reset needed the words (and 3.4 bit times is closer to the spec than the 8 the host used to send between a token and its data packet).

**Limits, plainly.** There is no receiver in this program: it and the receiver of `UsbHost.pio` do not fit in the 32 words of one engine. The receiver is a second program on the other engine (6.12.2), which
needs the shared IRQ flags (6.6.1) to know when the bus is free.
A byte takes a TX word (8 bit times per word), so a packet needs about twice the words that `UsbHost.pio` needs for the same symbols (16 symbols per word); the 512-word FIFO and the 64-word frame
are large enough for the packets of the test. The CRC is still computed by the host in this program (6.12.4 is the variant in which the engine computes the CRC16 of a data packet).

#### 6.12.2 The transmitter and the receiver on the two engines (`UsbHostNrzi.pio` and `UsbHostRx.pio`)

The receiver goes on the other engine. The two programs are small enough for 32 words each (32 and 18), so both are absolute-jump programs that would also run on silicon, and they hand over the bus through the IRQ flags the two engines
share (6.6.1):

* **Engine 0, `UsbHostNrzi.pio`**, after the EOP and the release of the bus: if bit 1 of the command word said that an answer is expected, `irq set 0`. A token that is followed by its data packet, and an ACK, say no.
* **Engine 1, `UsbHostRx.pio`**, never drives a pin. `wait 1 irq 0` (which clears the flag), then it listens for the K that starts the device's SYNC; if none comes within a fixed time (128 rounds of 32 polls of 2 cycles, about 313 us: the Pico's slow device answers 51 to 66 us after the EOP; the count of 127 is made from the OSR, `mov osr, ~null` and `out y, 7`, because a `set` only reaches 31 and a pause in the polling could miss the start of SYNC) it pushes one word of
  all ones (16 symbols of 11, which a device cannot send) and waits again. Otherwise it samples both pins every 18 cycles from the middle of that bit and pushes **8 words of raw symbols**, 128 symbols, which is more than the longest low-speed packet
  (a data packet of 8 bytes with all its stuffed zeros is 111). Its first instruction clears flag 0 once, so that a flag left set by an earlier run (the flags survive a reload) does not start a listen nobody wants.

The receive settings are **fixed**: there is no command word for the receiver, the time-out and the number of words are the same for every answer, and the laptop decodes the first packet in the 8 words (`PioUsb.decode`: NRZI, unstuffing, PID, CRC) and ignores the rest.
That is what keeps the receiver short; the price is that an ACK after a SETUP data packet also returns 8 words, and a time-out that suits one speed of device. A command word for the receiver would need the laptop to queue it before the transmitter finishes (the answer
comes microseconds after the EOP, a frame over the serial link milliseconds).

`Tools/PioUsbNrzi.py` has `TwoEngineUsbHost`, `PioUsb.UsbHost` with its primitive rebuilt for the pair, so the whole enumeration of `PioUsb.py` runs on it (packets go to engine 0, the 8 words are read from engine 1), and `TwoEngineBusModel`, which says what the
engines do with the words. `PioUsbTwoTb` loads both engines, replays an enumeration (41 data frames, 200 RX words, the bus reset in front) against the C++ device model at real timing and checks every RX word against the prediction, and that the device ends at address 5, configuration 1, with three reports
acknowledged and no packet it could not decode, and that the device saw exactly one bus reset. Cutting the flag from the transmitter to the receiver makes it fail (the receiver never wakes).

On the board this pair passed T12 (`HardwareTests.md` 10.15). The receiver cannot be pointed at a different time-out or size without loading another program. The transmitter has no spare word left.

#### 6.12.3 Transmitter and receiver in one engine (`UsbHostNrziRx.pio`)

`Pico/src/PioPrograms/UsbHostNrziRx.pio` puts the transmitter of 6.12.1 and the receiver of `UsbHost.pio` in one engine: 42 words, so it needs the 64-word memory and
relative jumps (6.13); it declares that with the line `; PioToHex: relative`. Every jump is local. The two jumps back to the start of the program are forward jumps (+14
and +7) to the last word, a `nop`, where the wrap returns to the command. The command word is that of `UsbHost.pio` with the first field changed: bits 3:0 = idle J bit times before the packet
minus 1, 7:4 = words to receive, 31:8 = the time-out; the byte words are those of 6.12.1. What it receives is raw symbols, as before, so the
decoding and the CRC stay on the host.

`Tools/PioUsbNrzi.py` has `NrziUsbHost`, `PioUsb.UsbHost` with its primitive rebuilt for this program, so the whole enumeration of `PioUsb.py` runs on it, and
`NrziBusModel`, which says what the program does with the words. `PioUsbNrziRxTb` replays an enumeration (40 data frames, 140 RX words) against the C++ device model at real timing:
GET_DESCRIPTOR, SET_ADDRESS, both descriptors, SET_CONFIGURATION and three polls. Every RX word is the predicted one, and the device (which checks SYNC, bit stuffing, PID, CRC5 and CRC16 of
what the program transmits) ends at address 5, configuration 1, with three reports acknowledged and no packet it could not decode. With the `relativeJumps` bit cleared in the load
frame the same test fails (148 errors), so the mode bit is what makes it work.

Not here: the bus reset (12 ms of SE0). On the board this program passed T13 (`HardwareTests.md` 10.16). The idle gap before a packet, the receive time-out and the words to receive are set by the command word, as before.

#### 6.12.4 The CRC16 computed in the engine (`UsbHostNrziCrc.pio`)

`Pico/src/PioPrograms/UsbHostNrziCrc.pio` is the transmitter of 6.12.1 with the CRC unit of 6.14 doing the CRC16 of a data packet, so the host sends the data bytes and **no CRC**. It has no bus reset (the two-engine transmitter does that), 43 words, relative jumps (6.13), and the receiver stays `UsbHostRx.pio` on engine 1. The CRC unit is
set up for CRC-16/USB with `OUT` feeding (`--crcWidth 16 --crcPoly 0xA001 --crcInit 0xFFFF --crcXorOut 0xFFFF --crcResidue 0xB001 --crcReflected --crcFeed out`).

How it works: the bit loop is unchanged, so every `out x, 1` of a data bit feeds the unit when it is on, and a stuffed 0 (put on the pins with `mov pins`, never shifted) does not. **At the end of every byte the program jumps where the byte's TX word says**: `mov x, osr` reads what is above the byte (bits 13:8 of the word) and `mov pc, x` is an absolute jump (6 bits, relative jumps being on), so
the decision is two instructions whatever the number of cases, and each case is a block of its own that ends in the same cycle of the 18-cycle pass:

| bits 13:8 | block | what it does |
|---|---|---|
| 32 | `cont` | another byte follows |
| 19 | `crcStart` | the PID byte is out: `set crc, 3` (reset, feed from the next bit on), so SYNC and the PID are not in the CRC |
| 13 | `append` | the last data byte is out: `set crc, 0`, `mov osr, crc`, `out x, 8` (the low CRC byte), `pull` the host's placeholder word, `xor osr, x`: the byte is in the OSR and goes out through the loop, bit stuffing and all |
| 7 | `hiPrep` | the low CRC byte is out: the same for the high byte (the stopped register still holds the CRC) |
| 34 | `last` | the packet is over: EOP, J, release the bus, `irq set 0` if the command word asked for an answer |

The words of a data packet are the command word, SYNC (32), PID (19), the data bytes (32, the last one 13), a placeholder word (data bits 0, 7) and one more (data bits 0, 34); any other packet is its bytes with 32 and the last one 34. A data packet with no data bytes has a CRC of 0000 and goes out as it is. `Tools/PioUsbNrzi.py` has `crcPacketWords`, `CrcUsbHost` (`TwoEngineUsbHost` with those words) and the addresses `CRC_*`;
`PioUsbNrziTest.py` checks that the words of the assembled program are at those addresses.

**Tests.** `PioUsbCrcTb` sends 23 packets (the packets of `PioUsbNrziTb`: tokens, handshakes, empty and 8-byte data packets, runs of ones, a stuffed 0 as the last bit) and checks the bus symbol by symbol against `PioUsb.encode(packet)`, which includes the CRC16 that `PioUsb.crc16` computes: 1,500 symbols, every pass 18 clocks. A wrong polynomial in the load frame makes 12 of the 23 packets fail.
Hardware test T14: see `HardwareTests.md` 10.17: the Pico accepts every data packet of an enumeration with the CRC16 from the engine.

**Limits.** A packet cannot use the CRC unit for a CRC5: a token's CRC5 covers 11 bits, which is not a whole number of bytes, and the host still computes it. The idle J before a packet is 38 clocks (about 2.1 bit times) and there is no bus reset in this program.

### 6.13 A bigger program memory and relative jumps

Silicon has 32 instruction words, and a JMP carries a 5-bit absolute address. The engine keeps the instruction format and widens everything around it:

* **The program counter, the wrap points and the program memory are `PROG_ADDR_BITS` wide** (`Fpga/Interfaces/PioIsaPkg.sv`, 6 = 64 words). `PioToHex` (`PROG_ADDR_BITS` in `main.rs`) and
  `Tools/PioFrame.py` have the same constant; `PioFrameTest.py` fails if the three differ. Unwritten words are `jmp 0`. The frame parser accepts load frames of up to `PROG_WORDS` words.
* **`relativeJumps`** (config byte 2, bit 5, `PioProgramCfgIf`; `PioRomConfig` has a parameter `RELATIVE_JUMPS`) changes what a JMP's 5-bit field means. Off (the reset value): the address,
  0 to 31, exactly as on silicon. On: a signed offset, -16 to +15, from the address of the JMP itself, modulo the size of the memory; offset 0 is a jump to itself. The conditions, the
  delay and the side-set are unchanged. A jump that is taken still replaces the wrap. An EXEC'd JMP takes its offset from the address of the next instruction to fetch.
* **`OUT PC` and `MOV PC`** take the low 5 bits when `relativeJumps` is off (as on silicon) and a full `PROG_ADDR_BITS`-wide absolute address when it is on, so a computed jump reaches the whole memory.
* **The wrap** works at any address: `.wrap_target` and `.wrap` may be above 31. After the last word of the memory the counter goes back to 0.

The mode is a property of the loaded program, not of the instruction, because every encoding of JMP is already in use. A program is either all-absolute (up to 32 words, runs on silicon too) or all-relative.

**`PioToHex`** assembles a program with relative jumps when it is given `--relative` or finds the line `; PioToHex: relative` in the source. `pio-core` resolves a label as 8 bits but encodes it in 5, so a jump to a label above 31
would corrupt the condition; the sources are therefore rewritten first: every `jmp` target becomes its 5-bit offset and the assembler only sees numbers. It refuses a jump that is out of reach
(`the label 'top' is -20 words away, a relative jump reaches -16 to +15`), a jump to something that is not a label, and an absolute program of more than 32 words. The `.json` has `relativeJumps`, `PioLoad.py` sends it, and the `.v` ROM
modules are 6 bits wide (set `RELATIVE_JUMPS` in `PioRomConfig` for a relative program).

**The reach of ±16 words** is the constraint to design around: a loop or a branch has to be local. A jump from the end of the program back to the start does not fit; let the wrap do it (the
last word is the wrap source, and a forward jump to it ends a path early, as `UsbHostNrziRx.pio` does).

**What it costs.** `make loadTop` (two engines, 512-word FIFOs, place and route for the Tang Primer 20K, 27 MHz) before and after: LUT4 10,411 (50 %) to 12,146 (58 %), MUX2_LUT5 2,715 to 3,564, RAM16SDP4 16 to 32 (the program RAMs are
distributed RAM and now twice as deep, read combinationally, so the instruction fetch is a wider mux), flip-flops 1,618 to 1,726, block RAM unchanged at 12 of 46. The maximum clock goes from 47 and 52 MHz (the two clock nets) to 42.4 and 45.7 MHz; both
pass at 27 MHz. A smaller `PROG_ADDR_BITS` gives part of that back.

**Both together (the 64-word memory, relative jumps, the two engines' shared IRQ flags and the CRC unit).** `make loadTop`: LUT4 14,598 (70 %), flip-flops 2,059 (13 %), block RAM unchanged; the maximum clock is 47.1 MHz after routing (44.7 MHz at placement), passing at 27. The two costs add up: about 12,100 LUT4 for the wider memory and about 750 for the CRC unit and its settings on top of the earlier design, plus the doubled program RAMs of both engines.

**Tests.** `PioEngineTb` `runRel` runs `TestRel.pio`, 57 words: forward jumps of +15 and +9 across the boundary at 32, a backward loop from 35 to 29, a conditional jump at 37, `OUT PC` with the address 46 and a wrap from 54 to 50; every region a jump must
skip is filled with `set x, 31`, so a wrong target changes a pushed word. Relative mode off, a base of pc + 1, and a 5-bit `OUT PC` each make it fail. `ProgramLoaderTb` loads 64 words (the upper half read back),
a wrap point of 37 and the `relativeJumps` bit, and refuses 65 words. `PioToHexTest.py` checks the conversion against the absolute words of the same program and the error cases, `PioFrameTest.py` the config byte, the limits and the shared constant.

### 6.14 Extensions: XOR and a CRC unit

PIO has no ALU: only moves, shifts and compares. The engine adds two things that take a few encodings that are free in the instruction format (and are therefore **not on silicon**: a program that uses them runs only here), so that a program can compute
a CRC or a parity bit as the bits go through it, and reject a bad packet without the laptop.

| Instruction | Encoding | Meaning |
|---|---|---|
| `xor <dst>, <src>` | `MOV` with operation `11` | `dst ^= src`, for dst X, Y, ISR, OSR (any other destination: a plain move); the shift counts of ISR and OSR are left alone |
| `mov <dst>, crc` (also `~crc`, `::crc`) | `MOV` source `100` | the CRC register XOR `crcXorOut` (right-aligned for a reflected CRC, left-aligned for an MSB-first one, see below) |
| `in crc, <n>` | `IN` source `100` | shifts n bits of that value into the ISR (it does not feed the CRC) |
| `set crc, <n>` | `SET` destination `101` | bit 0: load the register with `crcInit`; bit 1: feeding on (1) or off (0), whichever bit 0 says. `set crc, 3` resets and starts, `set crc, 0` stops, `set crc, 2` resumes without reloading |
| `mov <dst>, status` with `statusSel` 2 | the existing STATUS source | all ones when the register equals `crcResidue`, else 0 |

**The CRC register** is a shift register beside the ISR and OSR. While it is on, every `in` (if `crcFeedIn`) and every `out` (if `crcFeedOut`) of **1, 2, 4 or 8 bits** folds the bits it shifts into the register, one bit at a time, **in the order they go on
the wire**: least significant bit of the chunk first when that direction shifts right, most significant first when it shifts left. An `in` or `out` of any other number of bits leaves the register alone, and so does one that stalls (a full RX FIFO, an empty TX FIFO) until it executes.
The definition, per bit (a width of 1 to 32 bits; `Tools/PioCrcModel.py` is the reference):

* MSB-first (`crcReflected` 0): `feedback = crc[width-1] ^ bit; crc = (crc << 1) & mask; if feedback: crc ^= poly`
* reflected (`crcReflected` 1): `feedback = crc[0] ^ bit; crc = crc >> 1; if feedback: crc ^= poly` (the polynomial in its reflected form)

**What is different in the hardware, and why.** A first version took any width and any shift of up to 32 bits and did not fit: it used 88 % of the chip's LUTs and reached 21 MHz against the 27 MHz clock. Most of that was shifters and variable indexes, not the CRC itself. So the register lives in one
32-bit domain in which every CRC looks the same, with the feedback always bit 31 and one LUT level per step: an MSB-first CRC of `width` bits is shifted up by `32 - width` (left-aligned), a reflected one is bit-reversed (a reflected CRC is the MSB-first CRC of the reversed register, and reversing is only wiring).
The load frame carries `crcPoly`, `crcInit`, `crcXorOut` and `crcResidue` in that domain; **`PioFrame.py` / `PioLoad.py` convert them from the numbers a catalogue gives** (`PioCrcModel.engineWords`), so a user never sees it, except in one place: `mov x, crc` reads the register in its domain, which is the natural number
**right-aligned for a reflected CRC** (ready to be shifted out to the right, least significant bit first) and **left-aligned for an MSB-first one** (ready to be shifted out to the left). A 16-bit XMODEM CRC reads `31C30000`, not `31C3`; `in crc, 16` takes the top 16 bits of it.
One chain of 8 steps serves all counts: its taps after 1, 2, 4 and 8 steps give those shifts, and no per-step enable is needed.

**What it costs.** `make loadTop` (two engines, 512-word FIFOs, place and route for the Tang Primer 20K, 27 MHz): LUT4 10,918 (52 %) to 11,668 (56 %), about 750 for the state, the 17 settings bytes, `xor`, the status mode and the chain, in both engines; flip-flops 1,618 to 1,951 (the 33-bit register and the settings
of each engine); block RAM unchanged; maximum clock 50.5 and 47.6 MHz to 45.9 and 45.4 MHz, both passing at 27. The first version (any width, any shift of up to 32 bits) was 18,347 LUT4 (88 %) and 21 MHz, which fails. Synthesis-only counts (yosys) for the loader top, which show where it went:
no extension 3,941; this design 4,750; the first design with a 1-bit feed 5,470, with 8 bits 6,681, with 16 bits 9,226.

The settings are part of the load frame (bytes 26 to 42, `PioLoad.py --crcWidth --crcPoly --crcInit --crcXorOut --crcResidue --crcReflected --crcFeed in,out`), not of the instructions, so one engine covers many CRCs:

| CRC | width | poly | init | xorOut | residue | reflected |
|---|---|---|---|---|---|---|
| CRC-16/USB | 16 | `A001` | `FFFF` | `FFFF` | `B001` | yes |
| CRC-5/USB | 5 | `14` | `1F` | `1F` | `06` | yes |
| CRC-32 (Ethernet, zlib) | 32 | `EDB88320` | `FFFFFFFF` | `FFFFFFFF` | `DEBB20E3` | yes |
| CRC-16/XMODEM | 16 | `1021` | 0 | 0 | 0 | no (bytes MSB first: a left-shifting `out`) |
| odd parity bit (PS/2, SWD) | 1 | `1` | 0 | `1` | 0 | yes (for one bit the same as no, and it reads 0 or 1) |

**The residue** is what makes a check one instruction: after the data and its own CRC (as it is sent) have gone through, the register of a good packet is always the same number. So a receiver feeds every bit of a packet, CRC included, through `in`, and ends with
`mov x, status` and `jmp !x bad`: a bad packet is rejected inside the FPGA. A transmitter feeds the data through `out`, stops (`set crc, 0`) and sends `mov osr, crc` as the next bits.

```
    ; send a USB data packet's CRC16: a bit at a time, as the transmit loop of UsbHostNrzi.pio shifts it
    set crc, 3            ; reset, start feeding
data:
    out pins, 1 ...       ; each OUT feeds its bit as it goes to the pin (1 bit: it feeds)
    set crc, 0            ; the data is over
    mov osr, crc          ; the CRC, already complemented by xorOut, right-aligned (reflected)
    out pins, 1 ... x16   ; sent least significant bit first (not fed: the unit is off)
```

Bit stuffing needs no special case: a stuffed bit is put on the pin with `set pins` or skipped with a `jmp`, not shifted with `in` or `out`, so it never reaches the register.

**The assembler** (`PioToHex`) knows the forms above: `pio-parser` does not, so they are rewritten to the standard instruction with the same shape (`xor x, y` to `mov x, y`, `mov x, crc` to `mov x, null`, `in crc, 16` to `in null, 16`, `set crc, 3` to `set pindirs, 3`)
and the encoding is patched after the assembly. Delays, side-set, labels and comments stay as written. `xor` with a destination other than x, y, isr, osr is an error.

**Tests.** `Tools/PioCrcModel.py` is the reference model; `PioCrcModelTest.py` checks it against `zlib.crc32`, `binascii.crc_hqx`, the catalogue's check values (CRC-16/USB B4C8, CRC-5/USB 19), `PioUsb.crc16` and `PioUsb.crc5`, and the residues above, and that the engine's domain
(the chain on the left-aligned register, the conversions, the words of the standard CRCs) is the bit-by-bit definition for every width in both modes. `PioEngineTb` `runCrc` runs five engines at once with the model's expected words: CRC-16/USB on `out` (the check value, `CRC good` after the data and its CRC and not after one more byte,
`in crc` shifting the value into the ISR without feeding it, a stopped unit that does not move, one that resumes, a reload of init), CRC-16/XMODEM on `in` with a left shift (MSB-first, read left-aligned, an `out` that is not fed, the residue 0), CRC-5/USB shifted as 8 + 2 + 1 and 4 + 1 bits
(a good CRC5 and a wrong one), an odd parity bit and a 32-bit `out` that does not feed, and `xor` on X, OSR (the count of bits used stays) and ISR (so does its count: a `push iffull` still sees 16 bits) and with the pins as a source.
`PioToHexExtensionTest.py` checks the encodings of every form against values worked out from the instruction format, and that delays, side-set and labels survive; `ProgramLoaderTb` and `PioFrameTest.py` the 17 new bytes of the load frame and the two bits of `statusSel`.
Mutations that each make `runCrc` fail: the bits fed in the wrong order, a reflected CRC treated as MSB-first, an `in crc` that feeds itself, `xor` as a plain move, the two bits of `set crc` swapped, `xor` on the ISR resetting its count, `CRC good` ignoring the residue.

**Limits.** None of this runs on a Pico. Only shifts of 1, 2, 4 and 8 bits feed the register (an 11-bit field is 8 + 2 + 1), and the 16-bit and 32-bit `in`/`out` that a CRC-32 loop might use do not feed: a 32-bit CRC works, one byte or bit at a time.
The update of the register is one combinational path of 8 steps in the engine's single clock cycle.

### 6.15 What runs in the FPGA and what stays on the host

None of the protocols runs without the host: every transaction starts with a command or data word from the laptop (6.6), and the link is 115200 baud, so the host can never answer inside a protocol's turnaround window. What differs is how much of the protocol the PIO program itself does. This table comes from the header of each program in `Pico/src/PioPrograms` and its tool in `Tools/`.

| Protocol (program) | In the PIO program | Left to the host |
|---|---|---|
| UART (`UartTx`, `UartRx`) | 8N1 framing, bit timing; the receiver drops a byte with a low stop bit and raises IRQ flag 4 + the state machine number | which bytes to send; what to do with the received bytes. There is no parity. |
| SPI (`SpiCpha0`, `SpiCpha1`) | clocking, shifting out and in, autopull/autopush of the frame | the chip select ("left to the caller") and what the words mean |
| PS/2 (`Ps2`) | the 11-bit receive frame (start, 8 data, parity, stop), the send handshake with the device's acknowledge, the idle check at start-up | **the odd parity**: the program does not check parity or the stop bit on receive, and the host puts the parity bit in a word it sends |
| I2C (`I2c`) | the 8 data bits and the ACK slot; start, stop and repeated start are 16-bit instructions that the host sends and the engine executes (`out exec, 16`) | the address and data bytes and the start/stop sequence. An unexpected NAK raises IRQ 0 and stops the program, unless the word's `Final` bit allows it. |
| SWD (`Swd`) | a generic shifter: write or read of 1 to 32 bits, one command word per primitive | **everything about the protocol**: the request packet, its parity, the turnaround, the acknowledge and the data parity. The program cannot branch on the acknowledge, so the host reads it and decides. |
| JTAG (`Jtag`) | a generic shifter: 1 to 16 clocks of TDI and TMS, TDO sampled once per clock | the walk through the TAP state machine (the TMS bits), the IR and DR values, and reading the result |
| USB low speed (`UsbHostNrzi`, `UsbHostRx`) | NRZI coding, bit stuffing, the EOP, the bus reset, and a receiver with a fixed 313 us window that captures 8 words of raw symbols | **SYNC, the PID byte and its check nibble, the CRC5 and CRC16**, and decoding the answer (NRZI, unstuffing, PID, CRC) from the raw symbols. A bad CRC is therefore rejected by the laptop, not the FPGA. The variant `UsbHostNrziCrc.pio` (6.12.4) computes the CRC16 of a data packet in the engine; the CRC5 of a token is still the host's. |

Three groups come out of this:

* **The program owns the protocol bits** (UART, SPI, I2C data and ACK slot, PS/2 framing): the host supplies bytes and reads bytes.
* **The program is only a bit shifter** (SWD, JTAG): the host builds the whole protocol, including parity, acknowledge handling and state walking, and every decision that depends on a received value is made on the laptop.
* **The program owns the line coding but not the check values** (USB): the CRC is computed and checked outside the FPGA, except for the CRC16 that `UsbHostNrziCrc.pio` appends to a data packet; the receive side (checking a CRC with the residue) is not done in any program yet.

The CRC and XOR extensions (6.14) are what lets a program compute or check a CRC or a parity bit itself. They have been verified against a reference model (`Tools/CrcHwCheck.py`, on the board and in simulation), and one protocol program uses them: `UsbHostNrziCrc.pio` (6.12.4, T14 on the board) computes the CRC16 of every USB data packet it sends. It needed the 64-word memory and relative jumps (6.13): with the CRC handling added the transmitter does not fit in 32 words. Not done: the CRC5 of a token (it covers 11 bits, not whole bytes), a receiver that checks the CRC (`mov x, status` after the packet) and rejects a bad packet inside the FPGA, the PS/2 and SWD parity bits, and the bus reset in the CRC transmitter.
