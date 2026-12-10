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

The engine splits into **registers** (in `PioEngine`), **next-state logic** (purely combinational, in `PioExecute`) and small helpers. Each clock the divider may produce a **tick**. Only on a tick does the machine advance one instruction.

<figure class="diagram">
<include src="docs/Site/Diagrams/EngineBlocks.svg"></include>
<figcaption>Block diagram of <code>PioEngine</code>. Registers live in the engine, all next-state logic is in <code>PioExecute</code>. Dashed boxes are outside the engine.</figcaption>
</figure>

<div class="callout">

**Mental model.** The program memory is outside the engine. The engine drives `instrAddr = pc` and reads `instr` combinationally in the same cycle, computes the next state `nst`, and on the clock edge copies it into `st`. All the registers of the state machine are one packed struct, `pioState_t` ([PioStatePkg](Interfaces.md#pioStatePkg)), so the next-state logic is written as `nst.pc`, `nst.x`, and so on.

The engine and `PioExecute` take their settings and pins as interfaces ([interfaces page](Interfaces.md)): four configuration interfaces, `PioPinsIf`, `TxPortIf` and `RxPortIf`.

</div>

### The engine’s states {#engineStates}

<figure class="diagram">
<include src="docs/Site/Diagrams/EngineModes.svg"></include>
<figcaption>The modes the engine moves between. Every transition happens on a tick. A completed instruction loads its own delay, so an EXEC'd instruction can lead into DELAY as well. An EXEC'd instruction moves <code>pc</code> only if it is a jump.</figcaption>
</figure>

## PioEngine <span class="tag">Fpga/Pio/PioEngine.sv</span> {#pioEngine}

Holds the architectural state and wires everything together.

<details class="detail" data-level="1"><summary>State registers (the fields of <code>pioState_t</code>)</summary><div class="detailBody">

| Register | Meaning |
|---|---|
| `pc` | 5-bit program counter (32 instruction slots) |
| `x`, `y` | Scratch registers |
| `osr`, `osrCount` | Output shift register; count of bits already shifted out (32 = empty) |
| `isr`, `isrCount` | Input shift register; count of bits shifted in |
| `delayCnt` | Remaining delay cycles of the current instruction |
| `execValid`, `execInstr` | An instruction injected by `OUT EXEC` / `MOV EXEC` that runs instead of the one at `pc` |
| `irqWaitActive` | An `irq wait` has set its flag and is waiting for it to clear |

Held beside the struct in `PioEngine`: `pins.pinsOut` and `pins.pinsDir` (pin levels and directions, initialised from `pinsOutInit` / `pinsDirInit`) and `irqFlags` (eight flags).

</div></details>

<details class="detail" data-level="1"><summary>Reset and enable</summary><div class="detailBody">

When `enable` is low the engine is held in its reset state: the state becomes `STATE_RESET` (`pc = 0`, registers cleared, `osrCount = 32` meaning OSR empty), pins at their init values, FIFOs cleared. The host-link loader exploits this: it drops `enable` while it rewrites program RAM and raises it only after a good frame. IRQ flags survive an `enable` drop but the CPU's `irqClear` still works.

</div></details>

<snip from="^module" src="Fpga/Pio/PioEngine.sv" title="Ports" to="^\);"></snip>

<snip from="state update" src="Fpga/Pio/PioEngine.sv" title="The register update" to="^endmodule"></snip>

<snip src="Fpga/Pio/PioEngine.sv" title="Full source"></snip>

## PioClockDivider <span class="tag">16.8 fractional divider</span> {#clockDivider}

Produces `tick` once every `clkDivInt + clkDivFrac/256` clocks. The period alternates between N and N + 1 so the average matches the fraction (like the silicon).

<div class="why"><b class="whyTitle">Why a fractional divider</b>

Protocols are timed in PIO cycles, and a bit time is rarely a whole number of FPGA clocks. A divider with an 8-bit fraction reproduces the silicon’s, so the same `clock_divider_x256` value gives the same rate on both targets, and UART at 27 MHz is exact (29 + 76/256 clocks per PIO cycle for 115200 baud).

</div>

<include src="Site/Src/Figures/TickDelayTiming.html"></include>

<figure class="diagram">
<include src="docs/Site/Diagrams/ClockDividerSteadyState.svg"></include>
<figcaption>Steady state of <code>PioClockDivider</code>. The numbers under the arrows are the periods in clocks.</figcaption>
</figure>

<details class="detail" data-level="1"><summary>How the fraction works</summary><div class="detailBody">

`fracAcc` accumulates `clkDivFrac` on every tick. When the 8-bit sum overflows (`fracSum[8]`), the next period is one clock longer. With `clkDivFrac = 76` the carry occurs 76 times in every 256 ticks. For UART at 27 MHz this yields 29 + 76/256 = 29.296875 clocks per PIO cycle, exact for 115200 baud.

`tick` itself is combinational: `enable && divCnt + 1 >= divPeriod`, so a divider of 1 ticks every clock.

</div></details>

<snip from="^module" src="Fpga/Pio/PioClockDivider.sv" title="Source"></snip>

## PioInputSync <span class="tag">two flops</span> {#inputSync}

Every input pin passes through two flip-flops, as on silicon, protecting the engine from metastability. The price is a latency of two clocks, which is why SPI at divider 1 reads MISO one bit late.

<div class="why"><b class="whyTitle">Why two flops</b>

The pins are asynchronous to the FPGA clock. Two flops give a metastable first stage time to settle, as on silicon. The cost is a fixed delay of two clocks, which is why SPI needs a divider of 2 or more.

</div>

<include src="Site/Src/Figures/SyncTiming.html"></include>

<snip from="^module" src="Fpga/Pio/PioInputSync.sv" title="Source"></snip>

## PioFifo {#fifo}

A synchronous FIFO of 32-bit words. The read is *asynchronous*: `rdData` always shows the oldest word, so the engine can use it in the same cycle it pops. `level` is a counter, so `full` and `empty` are simple compares. `DEPTH` must be a power of two. The engine has one FIFO per direction and neither can be joined with the other.

<div class="why"><b class="whyTitle">Why the read is asynchronous</b>

An instruction such as `OUT` or `PULL` has to consume the oldest word in the same cycle it completes. With a registered read the engine would need an extra cycle per pop, or a prefetch stage. The price is that the FIFO memory is built from distributed RAM, which is why the depth stays small.

</div>

<snip from="^module" src="Fpga/Pio/PioFifo.sv" title="Source"></snip>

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

**Side-set** is applied on the first cycle of an instruction, even while the instruction stalls: `sideWr = tick && st.delayCnt == 0 && sideEn`. **Exec'd instructions** keep their own delay and side-set field and do not advance `pc`.

</div></details>

<snip from="function automatic" src="Fpga/Pio/PioExecute.sv" title="Relative IRQ index" to="^    endfunction"></snip>

<snip from="if \(tick\) begin" src="Fpga/Pio/PioExecute.sv" title="Tick, delay and the opcode dispatch" until="---- JMP"></snip>

### The instructions, one by one {#opcodes}

<details class="detail" data-level="1"><summary>JMP: eight conditions</summary><div class="detailBody">

Conditions are always, `!x`, `x--`, `!y`, `y--`, `x!=y`, jmp-pin and `!osre` (OSR not empty). `x--` and `y--` decrement even when the jump is not taken, matching hardware. `!osre` compares `osrCount < pullThr`.

</div></details>

<snip from="---- JMP" src="Fpga/Pio/PioExecute.sv" title="JMP" until="---- WAIT"></snip>

<details class="detail" data-level="1"><summary>WAIT: pin, input pin, IRQ, jmp pin</summary><div class="detailBody">

WAIT stalls until its condition holds. Sources: absolute GPIO, an `inBase`-relative pin, an IRQ flag (waiting for 1 clears the flag), or `jmpPin + n`. Pin reads use the synchronised pins.

</div></details>

<snip from="---- WAIT" src="Fpga/Pio/PioExecute.sv" title="WAIT" until="---- IN$"></snip>

<figure class="diagram">
<include src="docs/Site/Diagrams/InAutopush.svg"></include>
<figcaption><code>IN</code> with autopush. A full RX FIFO stalls the instruction <em>before</em> it shifts; silicon shifts first, but the word that is pushed is the same.</figcaption>
</figure>

<include src="Site/Src/Figures/StallTiming.html"></include>

<details class="detail" data-level="1"><summary>IN and OUT: shifting, autopush, autopull</summary><div class="detailBody">

`IN` shifts `bitCnt` bits from the source mux into the ISR ([PioShiftIn](#shifters)). With autopush, once the count reaches the threshold the ISR is pushed to the RX FIFO and cleared. If the RX FIFO is full the instruction stalls *before* shifting.

`OUT` first autopulls when the OSR is exhausted (`pullNow`) and stalls if the TX FIFO is empty, then shifts bits out to a destination: pins, X, Y, PINDIRS, PC, ISR or EXEC (which stores the low 16 bits as the next instruction).

</div></details>

<snip from="---- IN$" src="Fpga/Pio/PioExecute.sv" title="IN and OUT" until="---- PUSH"></snip>

<details class="detail" data-level="1"><summary>PUSH and PULL</summary><div class="detailBody">

Bit 6 is IfFull / IfEmpty and bit 5 is Block. A blocking PUSH on a full FIFO stalls; a non-blocking one discards the ISR. A non-blocking PULL on an empty FIFO copies X into the OSR, which is what silicon does.

</div></details>

<snip from="---- PUSH" src="Fpga/Pio/PioExecute.sv" title="PUSH / PULL" until="---- MOV"></snip>

<details class="detail" data-level="1"><summary>MOV, IRQ and SET</summary><div class="detailBody">

`MOV` writes the transformed source (none, invert, bit-reverse) to pins, X, Y, PINDIRS, EXEC, PC, ISR or OSR. `IRQ` sets, clears or sets-and-waits flag `flag`; the <i>relative</i> form adds `SM_ID` to the low two bits (used by the framing error flag `4 + SM`). `SET` writes a 5-bit immediate to pins, PINDIRS, X or Y.

</div></details>

<snip from="---- MOV" src="Fpga/Pio/PioExecute.sv" title="MOV, IRQ, SET" until="^                endcase$"></snip>

<snip src="Fpga/Pio/PioExecute.sv" title="Full source"></snip>

### Encoding reference {#opcodeTable}

| [15:13] | Instruction | Notes |
|---|---|---|
| 000 | JMP | [7:5] condition, [4:0] target |
| 001 | WAIT | [7] polarity, [6:5] source (GPIO, PIN, IRQ, JMPPIN), [4:0] index |
| 010 | IN | [7:5] source, [4:0] bit count (0 = 32) |
| 011 | OUT | [7:5] destination, [4:0] bit count |
| 100 | PUSH / PULL | [7] 0 = PUSH, 1 = PULL; [6] IfFull/IfEmpty; [5] Block |
| 101 | MOV | [7:5] destination, [4:3] op, [2:0] source |
| 110 | IRQ | [6] clear, [5] wait, [4:0] index (bit 4 = relative) |
| 111 | SET | [7:5] destination, [4:0] data |

Bits [12:8] hold the delay and, when the program uses `.side_set`, the side-set value in the top bits ([decoded below](#decode)).

## PioOperands and its helpers {#operands}

Everything `PioExecute` needs before it can decide: instruction fields, the source value, the MOV transform and the results of shifting.

<details class="detail" data-level="1"><summary>How the pieces fit</summary><div class="detailBody">

- **Source select:** `IN` and `MOV` use the same 3-bit source encoding. `PioSourceMux` picks pins (rotated right by `inBase` so pin `inBase` is bit 0), X, Y, ISR, OSR or STATUS. STATUS is all ones when the selected FIFO level is below `statusN`.
- **MOV transform:** `cur[4:3]` selects none, invert or bit reverse.
- **Log-depth rotate:** `rotr32` is five mux stages (by 1, 2, 4, 8, 16), much smaller and faster in the FPGA than a 32-way variable shift.
- **OUT with autopull:** if `autoPull` is on and the OSR is exhausted, the shifter is fed the TX FIFO head and a zero count instead of the OSR.

</div></details>

<snip from="^module" src="Fpga/Pio/PioOperands.sv" title="Source"></snip>

### PioDecode {#decode}

The delay/side-set field `cur[12:8]` is shared: with `sideSetCount` side-set bits, the top bits are the side-set value and the remaining `5 - sideSetCount` bits are the delay. With `opt`, the top bit is an enable flag. Thresholds and bit counts of 0 mean 32.

<snip from="^module" src="Fpga/Pio/PioDecode.sv" title="Source"></snip>

### PioSourceMux {#sourceMux}

<snip from="^module" src="Fpga/Pio/PioSourceMux.sv" title="Source"></snip>

### PioShiftIn and PioShiftOut {#shifters}

Both are pure functions of the register, the bit count and the direction. They saturate their counters at 32.

<details class="detail" data-level="1"><summary>Shift directions</summary><div class="detailBody">

**Shift in, right:** new bits enter at the top: `(isr >> n) | (data << (32 - n))`. **Left:** `(isr << n) | data`. A 32-bit shift replaces the register.<br/> **Shift out, right:** the low bits leave first (`osr & mask`), the register shifts right. **Left:** the high bits leave first, right-aligned in `data`.

SPI uses left shifts (MSB first), UART uses right shifts (LSB first). This is why the UART byte ends up in bits 31:24 of the RX word.

</div></details>

<snip from="^module" src="Fpga/Pio/PioShiftIn.sv" title="PioShiftIn"></snip>

<snip from="^module" src="Fpga/Pio/PioShiftOut.sv" title="PioShiftOut"></snip>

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

<snip from="^module" src="Fpga/Pio/PioPinMerge.sv" title="PioPinMerge"></snip>

<snip from="^module" src="Fpga/Pio/PioPinUpdate.sv" title="PioPinUpdate"></snip>

## Differences from silicon {#differences}

<div class="callout warn">

None of these affect the UART, SPI or I2C programs, but they matter if you port other programs.

<div class="why"><b class="whyTitle">Why these differences are acceptable</b>

None of them affects the UART programs, and the SPI and I2C programs run with them (SPI needs a divider of 2 or more because of the input synchroniser). They matter if you port other programs, which is why they are listed here, and why the stall-before-shift case has its own regression test.

</div>

</div>

- FIFOs cannot be joined; each is `FIFO_DEPTH` words (the Pico's `FifoJoin` gives 8).
- Autopull refills **lazily** (when an OUT needs data), so `jmp !osre` can read "empty" one instruction early.
- An `IN` that would autopush into a full RX FIFO stalls before shifting, instead of shifting then stalling.
- IRQ index bit 3 is ignored. On the RP2350, bits [4:3] of the index select a mode (direct, previous PIO block, relative, next PIO block). Only direct and relative (bit 4) exist here, so an index with bit 3 set behaves as if it were clear. There is one state machine per engine and no neighbouring PIO block for the previous and next modes to address.
- The 2-flop input synchroniser has no bypass.
- An EXEC'd instruction keeps its own delay and side-set field (needed by the I2C program).
