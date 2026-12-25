---
title: The PIO engine
group: Hardware, top down
order: 7
---

{.lead}
`PioEngine` is a SystemVerilog implementation of one PIO state machine. It runs the unmodified RP2040/RP2350 instruction set from a single clock.

{.crumb}
**Level 3 · Generic block.** Part of the [PioBlock](TopLevel.md#pioBlock) design. Opens into level 4: the clock divider, input synchroniser, FIFOs, `PioExecute` and its helpers, and the pin logic.

## Overview {#engineOverview}

The engine splits into **registers** (in `PioEngine`), **next-state logic** (purely combinational, in `PioExecute`) and small helpers. Each clock the divider may produce a **tick**. Only on a tick does the machine advance one instruction. Between ticks nothing changes except the input synchroniser and the FIFOs.

One engine is one PIO state machine in a single clock domain. Its main parameters are `SM_ID` (used by relative IRQ indices), `FIFO_DEPTH` (a power of two, default 4), `RX_FIFO_DEPTH` (the RX FIFO's own depth; the ASIC's is 16), `FIFO_SRAM` (the TX FIFO in an SRAM macro) and `PROG_SRAM` (the program memory has a registered read, see below).

<details class="detail" data-level="1"><summary>The modules, one per file in <code>src/Pio/</code></summary><div class="detailBody">

| Module | Role |
|---|---|
| `PioEngine` | registers (pc, X, Y, OSR, ISR, counts, delay, EXEC, CRC, pins, IRQ flags) and wiring |
| `PioExecute` | next-state logic for one tick: JMP, WAIT, IN, OUT, PUSH/PULL, MOV, IRQ, SET |
| `PioOperands` | field decode, IN/MOV source, MOV transform, IN/OUT shift results and the autopull decision |
| `PioDecode`, `PioSourceMux`, `PioShiftIn`, `PioShiftOut` | pieces of `PioOperands` |
| `PioCrc` | the update of the CRC register ([extensions](#extensions)) |
| `PioPinUpdate`, `PioPinMerge` | apply OUT/MOV, SET and side-set writes to the pin level and direction vectors |
| `PioClockDivider` | 16.8 fractional divider producing `tick` |
| `PioInputSync` | two-flop input synchroniser |
| `PioFifo` | TX and RX FIFOs |
| `PioProgramRam` | `PROG_WORDS` (64) x 16-bit program memory with a host write port ([relative jumps](#relativeJumps), [program RAM](TopLevel.md#programRam)) |
| `PioProgramSram` | the same memory as an IHP SRAM macro for the ASIC (`PROG_SRAM`) |
| `PioBlock` | generic block: program memory + `PioEngine`, no protocol built in ([PioBlock](TopLevel.md#pioBlock)) |
| `HostUartRx`, `HostUartTx`, `FrameParser`, `ProgramLoader`, `PioConfigRegs`, `DataPush`, `HostResponder`, `PioSlice`, `PioLoadCore` | the UART host link ([host link](HostLink.md#protocol), [PioLoadCore](TopLevel.md#pioLoadCore)) |
| `PioPads` (in `Fpga/`), `PioAsicPads` (in `src/`), `PulseStretch` | pad cells for the low PIO pins (board testbenches and RMII top; chip); LED pulse stretcher ([top level](TopLevel.md#pioPads)) |

</div></details>

<details class="detail" data-level="1"><summary>Fetch, tick, stall, delay and the next pc</summary><div class="detailBody">

- **Fetch** is combinational: `instrAddr = pc`, and the memory answers in the same cycle, so one instruction completes per tick. With `PROG_SRAM` (the ASIC's SRAM macro, which reads one clock late) the engine gives the address of the *next* instruction instead and reads the word in the following clock, when its pc has reached that address.
- **Tick.** The divide ratio is `clkDivInt + clkDivFrac/256`, up to 65536 clocks at `clkDivInt` 65535 with a fraction ([divider](#clockDivider)).
- **Next state.** One combinational block computes the next state `nst` and the FIFO push/pop strobes from the current state; one clocked block registers them. Keeping all state updates in one place makes stalls and autopush/autopull easy to reason about.
- **Stall.** A stalled instruction changes nothing (pc, delay and registers stay) and is retried on the next tick. Side-set is still applied while the instruction is active, as on silicon.
- **Delay.** When an instruction completes, `delayCnt` is loaded from the delay field and the following ticks are spent counting it down. The delay is `5 - sideSetCount` bits wide.
- **pc** after a completed instruction: a taken jump goes to its target; otherwise `wrapTop` goes to `wrapBottom`, else `pc + 1`.

</div></details>

<figure class="diagram">
<include src="docs/Site/Diagrams/EngineBlocks.svg"></include>
<figcaption>Block diagram of <code>PioEngine</code>. Registers live in the engine, all next-state logic is in <code>PioExecute</code>. Dashed boxes are outside the engine.</figcaption>
</figure>

<div class="callout">

**Mental model.** The program memory is outside the engine. The engine drives `instrAddr = pc` and reads `instr` combinationally in the same cycle (with `PROG_SRAM`, one clock later), computes the next state `nst`, and on the clock edge copies it into `st`. All the registers of the state machine are one packed struct, `pioState_t` ([PioStatePkg](Interfaces.md#pioStatePkg)), so the next-state logic is written as `nst.pc`, `nst.x`, and so on.

The engine and `PioExecute` take their settings and pins as interfaces ([interfaces page](Interfaces.md)): four configuration interfaces, `PioPinsIf`, `TxPortIf` and `RxPortIf`.

</div>

### The engine’s states {#engineStates}

<figure class="diagram">
<include src="docs/Site/Diagrams/EngineModes.svg"></include>
<figcaption>The modes the engine moves between. Every transition happens on a tick. A completed instruction loads its own delay, so an EXEC'd instruction can lead into DELAY as well. An EXEC'd instruction moves <code>pc</code> only if it is a jump.</figcaption>
</figure>

## PioEngine <span class="tag">src/Pio/PioEngine.sv</span> {#pioEngine}

Holds the architectural state and wires everything together.

<details class="detail" data-level="1"><summary>State registers (the fields of <code>pioState_t</code>)</summary><div class="detailBody">

| Register | Meaning |
|---|---|
| `pc` | `PROG_ADDR_BITS`-wide program counter: 6 bits, 64 instruction words; silicon has 5 bits and 32 ([relative jumps](#relativeJumps)) |
| `x`, `y` | Scratch registers |
| `osr`, `osrCount` | Output shift register; count of bits already shifted out (32 = empty) |
| `isr`, `isrCount` | Input shift register; count of bits shifted in |
| `delayCnt` | Remaining delay cycles of the current instruction |
| `execValid`, `execInstr` | An instruction injected by `OUT EXEC` / `MOV EXEC` that runs instead of the one at `pc` |
| `irqWaitActive` | An `irq wait` has set its flag and is waiting for it to clear |
| `crc`, `crcOn` | The CRC unit's 32-bit register and whether it is folding in the bits of IN and OUT ([extensions](#extensions)) |

Held beside the struct in `PioEngine`: `pins.pinsOut` and `pins.pinsDir` (pin levels and directions, initialised from `pinsOutInit` / `pinsDirInit`) and `irqFlags` (eight flags).

</div></details>

<details class="detail" data-level="1"><summary>Reset and enable</summary><div class="detailBody">

When `enable` is low the engine is held in its reset state: the state becomes `STATE_RESET` (`pc = 0`, registers cleared, `osrCount = 32` meaning OSR empty), pins at their init values, FIFOs cleared. Driving `pinsOut` and `pinsDir` from `pinsOutInit` and `pinsDirInit` stands in for the Pico's `set_pins` / `set_pin_dirs` calls before `set_enable(true)`. The host-link loader exploits this: it drops `enable` while it rewrites program RAM and raises it only after a good frame. IRQ flags survive an `enable` drop but the CPU's `irqClear` still works.

</div></details>

<snip from="^module" src="src/Pio/PioEngine.sv" title="Ports" to="^\);"></snip>

<snip from="state update" src="src/Pio/PioEngine.sv" title="The register update" to="^endmodule"></snip>

<snip src="src/Pio/PioEngine.sv" title="Full source"></snip>

## PioClockDivider <span class="tag">16.8 fractional divider</span> {#clockDivider}

Produces `tick` once every `clkDivInt + clkDivFrac/256` clocks. The period alternates between N and N + 1 so the average matches the fraction (like the silicon).

<div class="why"><b class="whyTitle">Why a fractional divider</b>

Protocols are timed in PIO cycles, and a bit time is rarely a whole number of FPGA clocks. A divider with an 8-bit fraction reproduces the silicon’s, so the same `clock_divider_x256` value gives the same rate on both targets, and any rate the Pico can make the FPGA can make. (The test programs at the chip's 30 MHz core clock no longer need the fraction: UART is 10 cycles a bit at divider 26, USB 20 cycles a bit at divider 1. The earlier 27 MHz board build used 29 + 76/256 clocks per PIO cycle for 115200 baud, 8 cycles a bit.)

</div>

<include src="docs/Site/Figures/TickDelayTiming.html"></include>

<figure class="diagram">
<include src="docs/Site/Diagrams/ClockDividerSteadyState.svg"></include>
<figcaption>Steady state of <code>PioClockDivider</code>. The numbers under the arrows are the periods in clocks.</figcaption>
</figure>

<details class="detail" data-level="1"><summary>How the fraction works</summary><div class="detailBody">

`fracAcc` accumulates `clkDivFrac` on every tick. When the 8-bit sum overflows (`fracSum[8]`), the next period is one clock longer. With `clkDivFrac = 76` the carry occurs 76 times in every 256 ticks. For example, UART at the earlier board's 27 MHz with 8 cycles a bit yielded 29 + 76/256 = 29.296875 clocks per PIO cycle, exact for 115200 baud.

`tick` itself is combinational: `enable && divCnt + 1 >= divPeriod`, so a divider of 1 ticks every clock.

</div></details>

<snip from="^module" src="src/Pio/PioClockDivider.sv" title="Source"></snip>

## PioInputSync <span class="tag">two flops</span> {#inputSync}

Every input pin passes through two flip-flops, as on silicon, protecting the engine from metastability. The price is a latency of two clocks, which is why SPI at divider 1 reads MISO one bit late.

<div class="why"><b class="whyTitle">Why two flops</b>

The pins are asynchronous to the FPGA clock. Two flops give a metastable first stage time to settle, as on silicon. The cost is a fixed delay of two clocks, which is why SPI needs a divider of 2 or more.

</div>

<include src="docs/Site/Figures/SyncTiming.html"></include>

<snip from="^module" src="src/Pio/PioInputSync.sv" title="Source"></snip>

## PioFifo {#fifo}

A synchronous FIFO of 32-bit words with first-word fall-through: while it is not empty, `rdData` always shows the oldest word, so the engine can use it in the same cycle it pops. `level` is a counter (0 to `DEPTH`, 10 bits), so `full` and `empty` are simple compares. `DEPTH` must be a power of two, at most 512. The engine has one FIFO per direction; with `joinRx` the TX FIFO's memory becomes the RX FIFO ([Differences from silicon](#differences)). A single `PioEngine` defaults to 4 words; the chip's loadable engines (and `ChipFpgaTop`, the chip on the FPGA) have a 64-word TX FIFO and a 16-word RX FIFO, 64 when joined. `PioLoadCore`'s own default of 512 words, in block RAM, is left only in the 27 MHz RMII demo.

Two options change where the words are, not what the FIFO does:

- **`SRAM`** (the ASIC's `FIFO_SRAM`): the memory is the IHP dual-port SRAM macro `RM_IHPSG13_2P_64x32_c2` (64 words × 32 bits, 702.8 × 74.9 µm). Port A writes, port B reads every clock at the look-ahead address. That is the same one-clock synchronous read as the flop array and the block RAM, so the look-ahead read and the bypass are unchanged. Two of them, the TX FIFOs of both engines, replace 4,096 bits of flops; the RX FIFOs went back to flops (16 words), because with four FIFO macros the routing did not fit (`Asic/README.md`).
- **`STAGED`** (the TX FIFO of the host link's engines): a write does not become a word of the FIFO at once. It goes into the memory behind the words already there, out of sight (`level`, `empty` and the engine do not see it), until `commit` adds every word written since the last commit or drop, in order, in one clock; `drop` forgets them. `full` then counts the waiting words too. [DataPush](HostLink.md#dataPush) uses this to hold a data frame until its checksum is in, without a buffer of its own. A word written in the commit's own clock to the address being read goes through the bypass. [Proven](Formal.md) against a model that numbers the waiting words.

<div class="why"><b class="whyTitle">Why a look-ahead read and a bypass</b>

An instruction such as `OUT` or `PULL` has to consume the oldest word in the same cycle it completes. A memory with a synchronous read is what a block RAM is, so the FIFO reads ahead: at every clock it reads the address the read pointer will have after this clock, and a pop shows the next word on the following clock with no empty cycle. A word written to the address being read (into an empty FIFO, or the word behind the one being popped) is not in the memory yet and is passed on from the write data (the registered bypass). `rdData` is then a mux of two registers. From a depth of 64 (`BRAM_MIN`) the memory is marked as block RAM; one Gowin B-SRAM holds 512 words.

</div>

<snip from="^module" src="src/Pio/PioFifo.sv" title="Source"></snip>

## PioExecute: the instruction core {#execute}

A big `always_comb` that, given the current state and the instruction, computes the next state `nst`, the FIFO strobes and the pin write requests. It contains no registers.

<div class="why"><b class="whyTitle">Why one combinational block and no registers</b>

Everything that can change in a tick is decided in one place, from the current state and the instruction. A stall is then simply “nothing is written”, and autopush and autopull become ordinary branches. The registers stay in `PioEngine`. The helpers (`PioOperands` and friends) exist to keep each file small, not because they are reused.

</div>

<figure class="diagram">
<include src="docs/Site/Diagrams/ExecuteDataPaths.svg"></include>
<figcaption>What <code>PioExecute</code> computes on every clock. Whichever path is taken, <code>nst</code> is copied into <code>st</code> on the clock edge.</figcaption>
</figure>

<details class="detail" data-level="1"><summary>The shape of one tick</summary><div class="detailBody">

1. **Choose the instruction:** `cur = st.execValid ? st.execInstr : instr`.
2. **Delay:** if `st.delayCnt != 0`, count it down and do nothing else.
3. **Execute** by opcode (`cur[15:13]`). Instructions set `stall` when they cannot finish (empty FIFO, unmet WAIT).
4. **If not stalled:** load the new delay, clear `execValid` if it was an exec'd instruction, and set `nst.pc` to the jump target, or wrap/increment.

**Side-set** is applied on the first cycle of an instruction, even while the instruction stalls: `sideWr = tick && st.delayCnt == 0 && sideEn`. **Exec'd instructions** keep their own delay and side-set field and do not advance `pc`. As on silicon, an `out exec` or `mov exec` ignores its own delay: the executed instruction follows on the next tick and counts its own. An EXEC'd instruction that is itself an EXEC passes its instruction on.

</div></details>

<snip from="function automatic" src="src/Pio/PioExecute.sv" title="Relative IRQ index" to="^    endfunction"></snip>

<snip from="if \(tick\) begin" src="src/Pio/PioExecute.sv" title="Tick, delay and the opcode dispatch" until="---- JMP"></snip>

### The instructions, one by one {#opcodes}

<details class="detail" data-level="1"><summary>JMP: eight conditions</summary><div class="detailBody">

Conditions are always, `!x`, `x--`, `!y`, `y--`, `x!=y`, jmp-pin and `!osre` (OSR not empty). `x--` and `y--` decrement even when the jump is not taken, matching hardware. `!osre` compares `osrCount < pullThr`.

</div></details>

<snip from="---- JMP" src="src/Pio/PioExecute.sv" title="JMP" until="---- WAIT"></snip>

<details class="detail" data-level="1"><summary>WAIT: pin, input pin, IRQ, jmp pin</summary><div class="detailBody">

WAIT stalls until its condition holds. Sources: absolute GPIO, an `inBase`-relative pin, an IRQ flag (waiting for 1 clears the flag), or `jmpPin + n`. Pin reads use the synchronised pins.

</div></details>

<snip from="---- WAIT" src="src/Pio/PioExecute.sv" title="WAIT" until="---- IN$"></snip>

<figure class="diagram">
<include src="docs/Site/Diagrams/InAutopush.svg"></include>
<figcaption><code>IN</code> with autopush. A full RX FIFO stalls the instruction <em>before</em> it shifts; silicon shifts first, but the word that is pushed is the same.</figcaption>
</figure>

<include src="docs/Site/Figures/StallTiming.html"></include>

<details class="detail" data-level="1"><summary>IN and OUT: shifting, autopush, autopull</summary><div class="detailBody">

`IN` shifts `bitCnt` bits from the source mux into the ISR ([PioShiftIn](#shifters)). With autopush, once the count reaches the threshold the ISR is pushed to the RX FIFO and cleared. If the RX FIFO is full the instruction stalls *before* shifting.

`OUT` first autopulls when the OSR is exhausted (`pullNow`) and stalls if the TX FIFO is empty, then shifts bits out to a destination: pins, X, Y, PINDIRS, PC, ISR or EXEC (which stores the low 16 bits as the next instruction).

</div></details>

<snip from="---- IN$" src="src/Pio/PioExecute.sv" title="IN and OUT" until="---- PUSH"></snip>

<details class="detail" data-level="1"><summary>PUSH and PULL</summary><div class="detailBody">

Bit 6 is IfFull / IfEmpty and bit 5 is Block. A blocking PUSH on a full FIFO stalls; a non-blocking one discards the ISR. A non-blocking PULL on an empty FIFO copies X into the OSR, which is what silicon does.

</div></details>

<snip from="---- PUSH" src="src/Pio/PioExecute.sv" title="PUSH / PULL" until="---- MOV"></snip>

<details class="detail" data-level="1"><summary>MOV, IRQ and SET</summary><div class="detailBody">

`MOV` writes the transformed source (none, invert, bit-reverse) to pins, X, Y, PINDIRS, EXEC, PC, ISR or OSR. `IRQ` sets, clears or sets-and-waits flag `flag`; the <i>relative</i> form adds `SM_ID` to the low two bits (used by the framing error flag `4 + SM`). `SET` writes a 5-bit immediate to pins, PINDIRS, X or Y.

</div></details>

<snip from="---- MOV" src="src/Pio/PioExecute.sv" title="MOV, IRQ, SET" until="^                endcase$"></snip>

<snip src="src/Pio/PioExecute.sv" title="Full source"></snip>

### Encoding reference {#opcodeTable}

The encoding is the RP2040/RP2350 one. Entries marked *ext* are the engine's [extensions](#extensions) and do not exist on silicon.

| [15:13] | Instruction | Fields | Behaviour in the engine |
|---|---|---|---|
| 000 | JMP | [7:5] condition, [4:0] target | always, `!x`, `x--` (decrements even when not taken), `!y`, `y--`, `x!=y`, `pin` (via `jmpPin`), `!osre`. The 5-bit field is an absolute address, or a signed offset when `relativeJumps` is set ([relative jumps](#relativeJumps)) |
| 001 | WAIT | [7] polarity, [6:5] source, [4:0] index | GPIO (absolute), PIN (`inBase`-relative), IRQ (waiting for 1 clears the flag), JMPPIN. Stalls until satisfied |
| 010 | IN | [7:5] source, [4:0] bit count (0 = 32) | pins (rotated by `inBase`), X, Y, NULL, ISR, OSR, and CRC (*ext*); shifts into the ISR left or right; autopush at `pushThresh` |
| 011 | OUT | [7:5] destination, [4:0] bit count | pins, X, Y, NULL, PINDIRS, PC, ISR, EXEC; shifts from the OSR; autopull at `pullThresh` |
| 100 | PUSH / PULL | [7] 0 = PUSH, 1 = PULL; [6] IfFull/IfEmpty; [5] Block | a non-blocking PULL on an empty FIFO copies X into the OSR; a non-blocking PUSH on a full FIFO discards and clears the ISR |
| 101 | MOV | [7:5] destination, [4:3] op, [2:0] source | destinations pins, X, Y, PINDIRS, EXEC, PC, ISR, OSR; sources pins, X, Y, NULL, STATUS, ISR, OSR, and CRC (*ext*); operations none, invert, bit-reverse, and XOR (*ext*) |
| 110 | IRQ | [6] clear, [5] wait, [4:0] index | set / clear / wait, index 0 to 7, bit 4 = relative (adds `SM_ID` to the low 2 bits) |
| 111 | SET | [7:5] destination, [4:0] data | pins, X, Y, PINDIRS (5-bit immediate), and CRC (*ext*) |

Bits [12:8] hold the delay and, when the program uses `.side_set`, the side-set value in the top bits ([decoded below](#decode)). Bit counts of 0 mean 32. `MOV ... STATUS` compares the TX or RX FIFO level (`statusSel` 0 or 1) against `statusN`, or, with the extension (`statusSel` 2), tells whether the CRC register is at its residue.

## Ports and the matching Pico `Config` {#picoConfig}

The ports below are grouped as the engine sees them. In the SystemVerilog the settings arrive through `PioProgramCfgIf`, `PioClockCfgIf`, `PioPinCfgIf` and `PioShiftCfgIf`, the pads through `PioPinsIf` and the FIFOs through `TxPortIf` / `RxPortIf` ([interfaces](Interfaces.md#pioConfigIfs)); the signal names are the same. The right-hand column is what sets the same thing on a Pico (embassy-rp), and what `Tools/PioLoad.py` mirrors ([PioLoad](HostTools.md#pioLoad)).

| Group | Ports | Pico (embassy) equivalent |
|---|---|---|
| Run | `clk`, `rstN`, `enable` | `set_enable` |
| Divider | `clkDivInt[15:0]`, `clkDivFrac[7:0]` | `clock_divider_x256` = `int << 8 \| frac` |
| Program | `instrAddr`, `instr`, `wrapBottom`, `wrapTop`, `sideSetCount`, `sideSetOpt`, `sideSetPindirs`, `relativeJumps` | `use_program` (from the generated ROM); `relativeJumps` has no equivalent |
| Pin mapping | `inBase`, `outBase` + `outCount`, `setBase` + `setCount`, `sideBase`, `jmpPin` | `set_in_pins`, `set_out_pins`, `set_set_pins`, side-set pins, `set_jmp_pin` |
| Shifting | `inShiftRight`, `outShiftRight`, `autoPush`, `autoPull`, `pushThresh`, `pullThresh` | `shift_in` / `shift_out` (direction, auto_fill, threshold); thresholds of 0 mean 32 |
| Status | `statusSel`, `statusN` | `status_sel`, `status_n` (`statusSel` 2 has no equivalent) |
| CRC unit | `crcReflected`, `crcFeedIn`, `crcFeedOut`, `crcPoly`, `crcInit`, `crcXorOut`, `crcResidue` | none ([extensions](#extensions)) |
| Pads | `pinsIn[31:0]`, `pinsOut`, `pinsDir`, `pinsOutInit`, `pinsDirInit` | GPIO function select, `set_pins`, `set_pin_dirs` |
| CPU FIFOs | `txWrEn/txWrData/txFull/txLevel`, `rxRdEn/rxRdData/rxEmpty/rxLevel` | `sm.tx().push`, `sm.rx().pull` |
| IRQ | `irqFlags[7:0]`, `irqClear[7:0]` | PIO IRQ flags, `irq_clear` |

## PioOperands and its helpers {#operands}

Everything `PioExecute` needs before it can decide: instruction fields, the source value, the MOV transform and the results of shifting.

<details class="detail" data-level="1"><summary>How the pieces fit</summary><div class="detailBody">

- **Source select:** `IN` and `MOV` use the same 3-bit source encoding. `PioSourceMux` picks pins (rotated right by `inBase` so pin `inBase` is bit 0), X, Y, ISR, OSR or STATUS. STATUS is all ones when the selected FIFO level is below `statusN`.
- **MOV transform:** `cur[4:3]` selects none, invert or bit reverse.
- **Log-depth rotate:** `rotr32` is five mux stages (by 1, 2, 4, 8, 16), much smaller and faster in the FPGA than a 32-way variable shift.
- **OUT with autopull:** if `autoPull` is on and the OSR is exhausted, the shifter is fed the TX FIFO head and a zero count instead of the OSR.

</div></details>

<snip from="^module" src="src/Pio/PioOperands.sv" title="Source"></snip>

### PioDecode {#decode}

The delay/side-set field `cur[12:8]` is shared: with `sideSetCount` side-set bits, the top bits are the side-set value and the remaining `5 - sideSetCount` bits are the delay. With `opt`, the top bit is an enable flag. Thresholds and bit counts of 0 mean 32.

<snip from="^module" src="src/Pio/PioDecode.sv" title="Source"></snip>

### PioSourceMux {#sourceMux}

<snip from="^module" src="src/Pio/PioSourceMux.sv" title="Source"></snip>

### PioShiftIn and PioShiftOut {#shifters}

Both are pure functions of the register, the bit count and the direction. They saturate their counters at 32.

<details class="detail" data-level="1"><summary>Shift directions</summary><div class="detailBody">

**Shift in, right:** new bits enter at the top: `(isr >> n) | (data << (32 - n))`. **Left:** `(isr << n) | data`. A 32-bit shift replaces the register.<br/> **Shift out, right:** the low bits leave first (`osr & mask`), the register shifts right. **Left:** the high bits leave first, right-aligned in `data`.

SPI uses left shifts (MSB first), UART uses right shifts (LSB first). This is why the UART byte ends up in bits 31:24 of the RX word.

</div></details>

<snip from="^module" src="src/Pio/PioShiftIn.sv" title="PioShiftIn"></snip>

<snip from="^module" src="src/Pio/PioShiftOut.sv" title="PioShiftOut"></snip>

## Pin logic: PioPinUpdate and PioPinMerge {#pinLogic}

Three kinds of instruction write pins: OUT/MOV (at `outBase`, `outCount`), SET (`setBase`, `setCount`) and side-set (`sideBase`, `sideCount`). `PioPinUpdate` chains three `PioPinMerge` blocks, so later writers override earlier ones. One `PioPinUpdate` handles levels and one handles directions; side-set goes to the one selected by `sideSetPindirs`.

<div class="why"><b class="whyTitle">Why three writers in a fixed order</b>

One instruction can write the same pin through more than one path, for example an `OUT` with a side-set. The chain defines the result: OUT/MOV first, then SET, then side-set, so the later writer wins. Levels and directions use the same logic, which is why there are two copies.

</div>

<figure class="diagram">
<include src="docs/Site/Diagrams/PinUpdateChain.svg"></include>
<figcaption><code>PioPinUpdate</code> chains three <code>PioPinMerge</code> blocks. The engine has one for pin levels and one for pin directions.</figcaption>
</figure>

<details class="detail" data-level="1"><summary>Why a rotate and a mask?</summary><div class="detailBody">

Writing <i>count</i> bits at pin <i>base</i> with wrap-around could be a per-bit variable-index write, but that synthesises to a big, slow decoder. `PioPinMerge` instead builds an all-ones field of <i>count</i> bits, rotates both the data and the mask left by <i>base</i> in five mux stages, and merges: `(orig & ~rotMask) | rotData`.

</div></details>

<figure class="diagram">
<include src="docs/Site/Diagrams/PinMergeExample.svg"></include>
<figcaption><code>PioPinMerge</code> on a toy 8-pin vector. Shaded cells are the pins being written.</figcaption>
</figure>

<snip from="^module" src="src/Pio/PioPinMerge.sv" title="PioPinMerge"></snip>

<snip from="^module" src="src/Pio/PioPinUpdate.sv" title="PioPinUpdate"></snip>

## Differences from silicon {#differences}

<div class="callout warn">

None of these affect the UART, SPI or I2C programs, but they matter if you port other programs.

<div class="why"><b class="whyTitle">Why these differences are acceptable</b>

None of them affects the UART programs, and the SPI and I2C programs run with them (SPI needs a divider of 2 or more because of the input synchroniser). They matter if you port other programs, which is why they are listed here, and why the stall-before-shift case has its own regression test.

</div>

</div>

- FIFOs join one way only: `joinRx` (byte 13 bit 4 of the load frame, `PioLoad.py --joinRx`, the RP2040's FJOIN_RX) makes the TX FIFO's memory the RX FIFO, so the RX FIFO is `FIFO_DEPTH` words (64 on the ASIC, against its own 16 of flops), and the TX side reads full with level 0 (a data frame to the engine is refused with status 6). There is no FJOIN_TX. Unjoined, each FIFO is `FIFO_DEPTH` words (default 4; the Pico's `FifoJoin::TxOnly` gives 8). On the chip and `ChipFpgaTop` the TX FIFO is 64 words (an SRAM macro on the chip) and the RX FIFO 16 words of flops; `PioLoadCore`'s default of 512 words in block RAM ([PioFifo](#fifo)) is left only in the 27 MHz RMII demo. Measured when the FIFOs moved to block RAM: 6 of the 46 block RAMs of the chip together with the program RAM, and 48 MHz against the 27 MHz clock (measured on the earlier `PioLoadTop` build).
- Autopull refills **lazily**, when an `OUT` needs data, rather than right after the `OUT` that emptied the OSR. `jmp !osre` can therefore read "empty" one instruction earlier than on silicon.
- An `IN` that would autopush into a full RX FIFO stalls **before** shifting and leaves the ISR and its count untouched, so the retry shifts exactly once, when the push can happen. Silicon shifts and then stalls; the pushed word is the same. Until this was fixed the stalled `IN` shifted the ISR on every clock and pushed a corrupted word; `PioAutopushStallTest` guards it ([engine tests](Testing.md#engineTests)).
- IRQ index bit 3 is ignored. On the RP2350, bits [4:3] of the index select a mode (direct, previous PIO block, relative, next PIO block). Only direct and relative (bit 4) exist here, so an index with bit 3 set behaves as if it were clear. There is one state machine per engine and no neighbouring PIO block for the previous and next modes to address. The eight flags are shared between the two engines of [PioLoadCore](TopLevel.md#pioLoadCore), as the flags of the state machines of a PIO block are; a single `PioEngine` has its own.
- The program memory is 64 words, not 32, and a program longer than 32 words runs with [relative jumps](#relativeJumps). A program of up to 32 words with absolute jumps behaves exactly as on silicon. Programs that use the extra words, relative jumps or the [extensions](#extensions) (XOR, the CRC unit) run only here.
- `PioEngine` reads its program from outside; [PioBlock](TopLevel.md#pioBlock) supplies a writable program memory. The engine testbenches write their programs into `PioBlock`s.
- The 2-flop input synchroniser is always on and has no bypass, so a program that samples a pin in the same cycle the slave reacts to its own clock sees the data one bit late at divider 1. Silicon has the same latency unless input sync bypass is set; use a divider of 2 or more for SPI ([engine tests](Testing.md#engineTests), T6 in the [hardware tests](HardwareTests.md#hwT6)).
- An EXEC'd instruction keeps its own delay and side-set field (needed by the I2C program).

## A bigger program memory and relative jumps {#relativeJumps}

Silicon has 32 instruction words, and a JMP carries a 5-bit absolute address. The engine keeps the instruction format and widens everything around it.

- **The program counter, the wrap points and the program memory are `PROG_ADDR_BITS` wide** (`src/Interfaces/PioIsaPkg.sv`, 6 = 64 words). `PioToHex` (`PROG_ADDR_BITS` in `main.rs`) and `Tools/PioFrame.py` have the same constant; `PioFrameTest.py` fails if the three differ. Unwritten words are `jmp 0`. The frame parser accepts load frames of up to `PROG_WORDS` words.
- **`relativeJumps`** (config byte 2, bit 5, `PioProgramCfgIf`) changes what a JMP's 5-bit field means. Off (the reset value): the address, 0 to 31, exactly as on silicon. On: a signed offset, -16 to +15, from the address of the JMP itself, modulo the size of the memory; offset 0 is a jump to itself. The conditions, the delay and the side-set are unchanged. A jump that is taken still replaces the wrap. An EXEC'd JMP takes its offset from the address of the next instruction to fetch.
- **`OUT PC` and `MOV PC`** take the low 5 bits when `relativeJumps` is off (as on silicon) and a full `PROG_ADDR_BITS`-wide absolute address when it is on, so a computed jump reaches the whole memory.
- **The wrap** works at any address: `.wrap_target` and `.wrap` may be above 31. After the last word of the memory the counter goes back to 0.

<div class="why"><b class="whyTitle">Why a mode of the program and not a new instruction</b>

Every encoding of JMP is already in use, so the mode is a property of the loaded program. A program is either all-absolute (up to 32 words, runs on silicon too) or all-relative.

</div>

<snip src="src/Interfaces/PioIsaPkg.sv" from="Program memory" to="PROG_WORDS" title="PROG_ADDR_BITS"></snip>

<details class="detail" data-level="1"><summary>The assembler side</summary><div class="detailBody">

[PioToHex](BuildFlow.md#pioToHex) assembles a program with relative jumps when it is given `--relative` or finds the line `; PioToHex: relative` in the source. `pio-core` resolves a label as 8 bits but encodes it in 5, so a jump to a label above 31 would corrupt the condition; the sources are therefore rewritten first: every `jmp` target becomes its 5-bit offset and the assembler only sees numbers. It refuses a jump that is out of reach (`the label 'top' is -20 words away, a relative jump reaches -16 to +15`), a jump to something that is not a label, and an absolute program of more than 32 words. The `.json` has `relativeJumps`, and `PioLoad.py` sends it.

</div></details>

**The reach of ±16 words** is the constraint to design around: a loop or a branch has to be local. A jump from the end of the program back to the start does not fit; let the wrap do it. The last word is the wrap source, and a forward jump to it ends a path early, as `UsbHostNrziRx.pio` does ([one engine](PioPrograms.md#usbOneEngine)).

**What it costs.** The earlier `PioLoadTop` build (`make loadTop`, removed since: two engines, 512-word FIFOs, place and route for the Tang Primer 20K, 27 MHz), before and after; these figures were measured then, not on `ChipFpgaTop`:

| | Before | After |
|---|---|---|
| LUT4 | 10,411 (50 %) | 12,146 (58 %) |
| MUX2_LUT5 | 2,715 | 3,564 |
| RAM16SDP4 | 16 | 32 |
| Flip-flops | 1,618 | 1,726 |
| Block RAM | 12 of 46 | 12 of 46 |
| Maximum clock (the two clock nets) | 47 and 52 MHz | 42.4 and 45.7 MHz |

The program RAMs are distributed RAM and now twice as deep, read combinationally, so the instruction fetch is a wider mux. Both clocks passed at 27 MHz. A smaller `PROG_ADDR_BITS` gives part of that back.

**Both together** (the 64-word memory, relative jumps, the two engines' shared IRQ flags and the [CRC unit](#extensions)): the `PioLoadTop` build gave LUT4 14,598 (70 %), flip-flops 2,059 (13 %), block RAM unchanged; the maximum clock was 47.1 MHz after routing (44.7 MHz at placement), passing at 27. The two costs add up: about 12,100 LUT4 for the wider memory and about 750 for the CRC unit and its settings on top of the earlier design, plus the doubled program RAMs of both engines.

<details class="detail" data-level="1"><summary>Tests</summary><div class="detailBody">

`PioEngineTb` `runRel` runs `TestRel.pio`, 57 words: forward jumps of +15 and +9 across the boundary at 32, a backward loop from 35 to 29, a conditional jump at 37, `OUT PC` with the address 46 and a wrap from 54 to 50. Every region a jump must skip is filled with `set x, 31`, so a wrong target changes a pushed word. Relative mode off, a base of pc + 1, and a 5-bit `OUT PC` each make it fail. `ProgramLoaderTb` loads 64 words (the upper half read back), a wrap point of 37 and the `relativeJumps` bit, and refuses 65 words. `PioToHexTest.py` checks the conversion against the absolute words of the same program and the error cases, `PioFrameTest.py` the config byte, the limits and the shared constant.

</div></details>

## Extensions: XOR and a CRC unit {#extensions}

PIO has no ALU: only moves, shifts and compares. The engine adds two things that take a few encodings that are free in the instruction format, so that a program can compute a CRC or a parity bit as the bits go through it, and reject a bad packet without the laptop. They are **not on silicon**: a program that uses them runs only here.

| Instruction | Encoding | Meaning |
|---|---|---|
| `xor <dst>, <src>` | `MOV` with operation `11` | `dst ^= src`, for dst X, Y, ISR, OSR (any other destination: a plain move); the shift counts of ISR and OSR are left alone |
| `mov <dst>, crc` (also `~crc`, `::crc`) | `MOV` source `100` | the CRC register XOR `crcXorOut` (right-aligned for a reflected CRC, left-aligned for an MSB-first one, see below) |
| `in crc, <n>` | `IN` source `100` | shifts n bits of that value into the ISR (it does not feed the CRC) |
| `set crc, <n>` | `SET` destination `101` | bit 0: load the register with `crcInit`; bit 1: feeding on (1) or off (0), whichever bit 0 says. `set crc, 3` resets and starts, `set crc, 0` stops, `set crc, 2` resumes without reloading |
| `mov <dst>, status` with `statusSel` 2 | the existing STATUS source | all ones when the register equals `crcResidue`, else 0 |

### The CRC register {#crcRegister}

The CRC register is a shift register beside the ISR and OSR. While it is on, every `in` (if `crcFeedIn`) and every `out` (if `crcFeedOut`) of **1, 2, 4 or 8 bits** folds the bits it shifts into the register, one bit at a time, **in the order they go on the wire**: least significant bit of the chunk first when that direction shifts right, most significant first when it shifts left. An `in` or `out` of any other number of bits leaves the register alone, and so does one that stalls (a full RX FIFO, an empty TX FIFO) until it executes. The definition, per bit, for a width of 1 to 32 bits (`Tools/PioCrcModel.py` is the reference):

- MSB-first (`crcReflected` 0): `feedback = crc[width-1] ^ bit; crc = (crc << 1) & mask; if feedback: crc ^= poly`
- reflected (`crcReflected` 1): `feedback = crc[0] ^ bit; crc = crc >> 1; if feedback: crc ^= poly` (the polynomial in its reflected form)

<div class="why"><b class="whyTitle">Why the hardware keeps the register in its own domain</b>

A first version took any width and any shift of up to 32 bits and did not fit: it used 88 % of the chip's LUTs and reached 21 MHz against the 27 MHz clock of the `PioLoadTop` build. Most of that was shifters and variable indexes, not the CRC itself. So the register lives in one 32-bit domain in which every CRC looks the same, with the feedback always bit 31 and one LUT level per step: an MSB-first CRC of `width` bits is shifted up by `32 - width` (left-aligned), a reflected one is bit-reversed (a reflected CRC is the MSB-first CRC of the reversed register, and reversing is only wiring). One chain of 8 steps serves all counts: its taps after 1, 2, 4 and 8 steps give those shifts, and no per-step enable is needed.

</div>

The load frame carries `crcPoly`, `crcInit`, `crcXorOut` and `crcResidue` in that domain. **`PioFrame.py` / `PioLoad.py` convert them from the numbers a catalogue gives** (`PioCrcModel.engineWords`), so a user never sees the domain, except in one place: `mov x, crc` reads the register in its domain, which is the natural number **right-aligned for a reflected CRC** (ready to be shifted out to the right, least significant bit first) and **left-aligned for an MSB-first one** (ready to be shifted out to the left). A 16-bit XMODEM CRC reads `31C30000`, not `31C3`; `in crc, 16` takes the top 16 bits of it.

<snip src="src/Pio/PioCrc.sv" from="^module" to="^endmodule" title="PioCrc"></snip>

<snip src="src/Pio/PioExecute.sv" from="---- CRC unit" until="assign levelReq.setData" title="Where PioExecute feeds the unit"></snip>

### Settings and common CRCs {#crcSettings}

The settings are part of the load frame (bytes 26 to 42, `PioLoad.py --crcWidth --crcPoly --crcInit --crcXorOut --crcResidue --crcReflected --crcFeed in,out`), not of the instructions, so one engine covers many CRCs:

| CRC | width | poly | init | xorOut | residue | reflected |
|---|---|---|---|---|---|---|
| CRC-16/USB | 16 | `A001` | `FFFF` | `FFFF` | `B001` | yes |
| CRC-5/USB | 5 | `14` | `1F` | `1F` | `06` | yes |
| CRC-32 (Ethernet, zlib) | 32 | `EDB88320` | `FFFFFFFF` | `FFFFFFFF` | `DEBB20E3` | yes |
| CRC-16/XMODEM | 16 | `1021` | 0 | 0 | 0 | no (bytes MSB first: a left-shifting `out`) |
| odd parity bit (PS/2, SWD) | 1 | `1` | 0 | `1` | 0 | yes (for one bit the same as no, and it reads 0 or 1) |

**The residue** is what makes a check one instruction: after the data and its own CRC (as it is sent) have gone through, the register of a good packet is always the same number. So a receiver feeds every bit of a packet, CRC included, through `in`, and ends with `mov x, status` and `jmp !x bad`: a bad packet is rejected inside the FPGA. A transmitter feeds the data through `out`, stops (`set crc, 0`) and sends `mov osr, crc` as the next bits.

```
    ; send a USB data packet's CRC16: a bit at a time, as the transmit loop of UsbHostNrzi.pio shifts it
    set crc, 3            ; reset, start feeding
data:
    out pins, 1 ...       ; each OUT feeds its bit as it goes to the pin (1 bit: it feeds)
    set crc, 0            ; the data is over
    mov osr, crc          ; the CRC, already complemented by xorOut, right-aligned (reflected)
    out pins, 1 ... x16   ; sent least significant bit first (not fed: the unit is off)
```

Bit stuffing needs no special case: a stuffed bit is put on the pin with `set pins` or skipped with a `jmp`, not shifted with `in` or `out`, so it never reaches the register. Two protocol programs use the unit: `UsbHostNrziCrc.pio` ([CRC16 in the engine](PioPrograms.md#usbCrc)) and `EthMacRXFcs.pio`, which checks the Ethernet FCS on receive ([the Ethernet MAC](PioPrograms.md#ethMacRX)); what the other programs leave to the host is listed in [host versus FPGA](PioPrograms.md#hostVsFpga).

**The assembler** ([PioToHex](BuildFlow.md#pioToHex)) knows the forms above. `pio-parser` does not, so they are rewritten to the standard instruction with the same shape (`xor x, y` to `mov x, y`, `mov x, crc` to `mov x, null`, `in crc, 16` to `in null, 16`, `set crc, 3` to `set pindirs, 3`) and the encoding is patched after the assembly. Delays, side-set, labels and comments stay as written. `xor` with a destination other than x, y, isr, osr is an error.

### What it costs {#crcCost}

The earlier `PioLoadTop` build (`make loadTop`, removed since: two engines, 512-word FIFOs, place and route for the Tang Primer 20K, 27 MHz; not re-measured on `ChipFpgaTop`):

| | Without | With the extensions |
|---|---|---|
| LUT4 | 10,918 (52 %) | 11,668 (56 %) |
| Flip-flops | 1,618 | 1,951 |
| Block RAM | unchanged | unchanged |
| Maximum clock | 50.5 and 47.6 MHz | 45.9 and 45.4 MHz |

About 750 LUT4 go to the state, the 17 settings bytes, `xor`, the status mode and the chain, in both engines; the flip-flops are the 33-bit register (`crc` and `crcOn`) and the settings of each engine. Both clocks passed at 27 MHz. The first version (any width, any shift of up to 32 bits) was 18,347 LUT4 (88 %) and 21 MHz, which fails. Synthesis-only counts (yosys) for the loader top show where it went: no extension 3,941; this design 4,750; the first design with a 1-bit feed 5,470, with 8 bits 6,681, with 16 bits 9,226.

<details class="detail" data-level="1"><summary>Tests</summary><div class="detailBody">

`Tools/PioCrcModel.py` is the reference model. `PioCrcModelTest.py` checks it against `zlib.crc32`, `binascii.crc_hqx`, the catalogue's check values (CRC-16/USB B4C8, CRC-5/USB 19), `PioUsb.crc16` and `PioUsb.crc5`, and the residues above, and that the engine's domain (the chain on the left-aligned register, the conversions, the words of the standard CRCs) is the bit-by-bit definition for every width in both modes.

`PioEngineTb` `runCrc` runs five engines at once with the model's expected words:

- CRC-16/USB on `out`: the check value, `CRC good` after the data and its CRC and not after one more byte, `in crc` shifting the value into the ISR without feeding it, a stopped unit that does not move, one that resumes, a reload of init;
- CRC-16/XMODEM on `in` with a left shift: MSB-first, read left-aligned, an `out` that is not fed, the residue 0;
- CRC-5/USB shifted as 8 + 2 + 1 and 4 + 1 bits: a good CRC5 and a wrong one;
- an odd parity bit and a 32-bit `out` that does not feed;
- `xor` on X, OSR (the count of bits used stays) and ISR (so does its count: a `push iffull` still sees 16 bits) and with the pins as a source.

`PioToHexExtensionTest.py` checks the encodings of every form against values worked out from the instruction format, and that delays, side-set and labels survive; `ProgramLoaderTb` and `PioFrameTest.py` the 17 new bytes of the load frame and the two bits of `statusSel`.

Mutations that each make `runCrc` fail: the bits fed in the wrong order, a reflected CRC treated as MSB-first, an `in crc` that feeds itself, `xor` as a plain move, the two bits of `set crc` swapped, `xor` on the ISR resetting its count, `CRC good` ignoring the residue.

The extensions have also been checked against the reference model on the board and in simulation with `Tools/CrcHwCheck.py`, and T14 ([hardware tests](HardwareTests.md#hwT14)) runs the CRC16 of a USB enumeration through them.

</div></details>

<div class="callout warn">

**Limits.** None of this runs on a Pico. Only shifts of 1, 2, 4 and 8 bits feed the register (an 11-bit field is 8 + 2 + 1), and the 16-bit and 32-bit `in`/`out` that a CRC-32 loop might use do not feed: a 32-bit CRC works, one byte or bit at a time. The update of the register is one combinational path of 8 steps in the engine's single clock cycle.

</div>
