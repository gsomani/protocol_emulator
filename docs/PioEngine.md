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
| `000` | `JMP` | conditions: always, `!x`, `x--` (decrements even when not taken), `!y`, `y--`, `x!=y`, `pin` (via `jmpPin`), `!osre`. The 5-bit address is absolute, or a signed offset when `relativeJumps` is set (6.13) |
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
  There is one state machine per `PioEngine` instance, its flags are not shared with
  any other instance, and there is no neighbouring PIO block for the previous and
  next modes to address.
* The program memory is 64 words, not 32, and a program longer than 32 words runs with relative jumps (6.13). A program of up to 32 words
  with absolute jumps behaves exactly as on silicon. Programs that use the extra words or relative jumps run only here.
* `PioEngine` reads its program from outside; `PioBlock` (6.5) supplies a writable
  program memory. The UART demo top levels still use generated ROMs.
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
| host to FPGA | `01` (`11` engine 1) | `len`, 26 settings bytes, `len` x 2 bytes (little endian), checksum | load a program; `len` = 1..64 words (more than 32 only with `relativeJumps`), written from address 0 |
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
15,552 FF, 46 BSRAM, 648 RAM16SDP4). The multipliers are unused in every design.

| Design | LUT4 | ALU | FF | BSRAM | RAM16SDP4 | Max freq (target) |
|---|---|---|---|---|---|---|
| `PioLoadTop` | 4,078 (19 %) | 530 | 933 (5 %) | 0 | 40 (6 %) | ~40 MHz (27) |
| `FpgaTop` | 4,138 (19 %) | 390 | 505 (3 %) | 0 | 10 | ~73-75 MHz (27) |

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

The Pico can be the other end of this program too (`SwdTargetPio`): `Pico/src/PioPrograms/SwdTarget.pio` samples SWDIO at every
rising edge of SWCLK and drives or releases it with the word the CPU answers, and the debug port (`Pico/src/SwdTargetCore.rs`, a
port of `SwdTargetModel.sv`) runs on core 1. `PioSwdTargetPioTb` runs that program on the FPGA's engine against this master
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

`Fpga/Sim/JtagTapModel.sv` is a TAP with the full state machine, a 4-bit instruction register that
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
transmit side with both done in the program (23 words), to see whether they fit in the 18 cycles of a low-speed bit without any new instruction. They do.
`Tools/PioUsbNrzi.py` sends the bits of a packet as they are: a command word (the idle J bit times before the packet, minus 1) and one TX word
per byte, bit 8 set on the last byte (SYNC `80`, the PID byte, the payload with its CRC). The program toggles the line for every 0 (`mov pins, ~pins`
reads the pads back, so they must show what is driven), counts the 1s in `y` and, after six, sends a 0 that is not a data bit, and ends with the EOP (SE0 SE0 J)
and the release of the bus. `OUT` shifts right with autopull at 8 bits; after the eighth bit of a byte the OSR holds the rest of the word, which is the last-byte flag
(`mov x, osr`), so the program never looks at the FIFO and the command of the next packet can already be in it.

Every pass through the bit loop is exactly 18 cycles, a data 0, a data 1, the sixth 1 and the stuffed 0 alike, and the pins change in the third cycle of every pass
(the comments in the file count the paths). Padding is done with delays, not with extra words: the cost of the loop test at a byte end (`mov`, `jmp`) is
paid by a `nop [1]` on the other path.

`PioUsbNrziTb` runs it at real timing on a bus with no device: 23 packets (tokens, handshakes, empty and 8-byte data, runs of ones, 31 stuffed bits, three packets that end in
a stuffed 0, idle times of 1 to 5 bit times) and checks that every run on the bus is a whole number of 18-clock bits and that the symbols are exactly
`PioUsb.encode(packet)`. Changing one delay by one cycle (the stuffing pass, the loop test) or stuffing after five 1s instead of six makes it fail, as it should.
Only simulated so far: not run on the board.

**Limits, plainly.** There is no receiver in this program: it and the receiver of `UsbHost.pio` do not fit in the 32 words of silicon (6.12.2 does it with relative jumps), and the two engines of the loader cannot
signal each other (their IRQ flags are not connected, and each sees the pads on its own), so a transmitter on one and a receiver on the other cannot hand over the bus.
A byte takes a TX word (8 bit times per word), so a packet needs about twice the words that `UsbHost.pio` needs for the same symbols (16 symbols per word); the 512-word FIFO and the 64-word frame
are large enough for the packets of the test. The bus reset (12 ms of SE0) is not here. The CRC is still computed by the host.

#### 6.12.2 Transmitter and receiver in one engine (`UsbHostNrziRx.pio`)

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

Not here: the bus reset (12 ms of SE0), and anything on the board. The idle gap before a packet, the receive time-out and the words to receive are set by the command word, as before.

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

**Tests.** `PioEngineTb` `runRel` runs `TestRel.pio`, 57 words: forward jumps of +15 and +9 across the boundary at 32, a backward loop from 35 to 29, a conditional jump at 37, `OUT PC` with the address 46 and a wrap from 54 to 50; every region a jump must
skip is filled with `set x, 31`, so a wrong target changes a pushed word. Relative mode off, a base of pc + 1, and a 5-bit `OUT PC` each make it fail. `ProgramLoaderTb` loads 64 words (the upper half read back),
a wrap point of 37 and the `relativeJumps` bit, and refuses 65 words. `PioToHexTest.py` checks the conversion against the absolute words of the same program and the error cases, `PioFrameTest.py` the config byte, the limits and the shared constant.
