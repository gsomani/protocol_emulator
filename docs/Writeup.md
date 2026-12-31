# A programmable protocol engine on Tiny Tapeout: write-up

Entry to the Jane Street protocol emulator ASIC competition (IHP SG13CMOS5L, 8x4 tiles, deadline 2027-01-18 AoE).

> **The design is frozen (2026-12-21).** The submitted RTL is that of `33b45cb`. Nothing here claims silicon: the chip is
> simulated, formally checked and hardened in CI, and its protocols have run on an FPGA against a Pico 2 and other devices.
> What is not done is listed in section 11.

**Contents:** [2. Design and reasoning](#2-design-and-reasoning) ·
[3. Technical specification](#3-technical-specification) ·
[4. Architecture](#4-architecture) ·
[5. Flexibility](#5-flexibility) ·
[6. Methodology](#6-methodology) ·
[7. Testing](#7-testing) ·
[8. Formal verification](#8-formal-verification) ·
[9. The debugging that steered the project](#9-the-debugging-that-steered-the-project) ·
[10. Implementation results](#10-implementation-results) ·
[11. Limits](#11-limits) ·
[12. How to reproduce](#12-how-to-reproduce)

## 1. The idea

A PIO (Programmable I/O) state machine is a tiny processor with nine instructions, two shift registers, two FIFOs and direct
control of pins. You write a protocol such as UART, SPI, I2C, PS/2, SWD, JTAG or USB low speed once in PIO assembly. This
project runs the very same machine code on a Raspberry Pi Pico 2, on a Tang Primer 20K FPGA and on a Tiny Tapeout chip,
with a laptop loading programs over a serial line, and no re-synthesis. The chip adds a 10BASE-T PHY.

![One .pio file takes two routes: built into the Pico firmware, or assembled and loaded into the engine over UART](Images/PioRoutes.svg)

One assembler (`pio-parser`) serves both routes, so for programs that use only the silicon's instructions the words on our
engine are bit-identical to the ones on the Pico. That makes the Pico an independent reference: if the two disagree, our
engine is wrong.

## 2. Design and reasoning

The design follows from one goal: **emulate protocols, including ones nobody had in mind when the chip was made.** Each
step below answers a question and raises the next. Read the bold answers for the outline, and open a step for as much depth
as you want.

```mermaid
%%{init: {"flowchart": {"rankSpacing": 18, "padding": 6}}}%%
flowchart TB
    goal["Goal: protocols not known in advance"] --> a["1. A processor, not protocol blocks"]
    a --> b["2. The PIO instruction set"]
    b --> c["3. Programs loaded at run time"]
    c --> d["4. Two engines, small additions"]
    d --> e["5. A PHY for what programs cannot do"]
    e --> f["6. Fit it in silicon"]
    f --> g["7. Make it believable"]
```

### Step 1. Fixed protocol blocks, or a processor?

**A processor. The chip has no UART, SPI or I2C block, only engines that run short programs.**

<details markdown="1">
<summary>Why, and what it costs</summary>

- A fixed block can only do what it was designed for. A program can be written after the chip is made.
- A protocol is mostly moving bits on pins at exact times, so the processor has to be built for that, not for arithmetic.
- **Cost:** every protocol needs a program and its settings, and a host that knows them.

<details markdown="1">
<summary>Evidence and detail</summary>

- SWD and JTAG were added with no change to the hardware (section 5 has the list for every protocol).
- The engine has no ALU. Decisions that need arithmetic go to the host, or later to the CRC unit (step 4).

</details>
</details>

*↓ Which processor?*

### Step 2. Design an instruction set, or take one?

**Take the RP2040/RP2350 PIO, unmodified. A Raspberry Pi Pico 2 then becomes a free, independent reference.**

<details markdown="1">
<summary>Why, and what it costs</summary>

- Nine instructions, each able to delay and to set pins in the same cycle, so timing is exact and visible in the source.
- The same assembler serves the Pico and our engine, so the machine code cannot drift apart.
- If the two disagree, our engine is wrong. No instruction set of our own could give that.
- **Cost:** we must reproduce silicon details, such as side-set during a stall, and accept PIO's limits.

<details markdown="1">
<summary>Evidence and detail</summary>

- **One instruction per tick, no pipeline.** A stalled instruction changes nothing and is retried, which makes stalls safe
  by construction. All state updates sit in one place.
- The first generic engine reached only 25.5 MHz against 27: a pin writer written as a loop. Rewritten, it reached about 40.
- The input synchroniser is always on, so SPI needs a clock divider of 2 or more.
- I2C showed that our engine ignored the delay and side-set of an injected instruction, unlike silicon. Fixed.
- Section 4 builds the instruction set up [one dimension at a time](#the-instruction-set-one-dimension-at-a-time).

</details>
</details>

*↓ A processor needs its program. How does it get there?*

### Step 3. How is a protocol changed?

**Over one UART pin, in checksummed frames, with no synthesis. The host link is plain hardware.**

<details markdown="1">
<summary>Why, and what it costs</summary>

- The chip holds no protocol, so one bitstream or one die serves all of them.
- The loader cannot itself be a PIO program: it has to work before any program exists.
- A frame is accepted whole or refused whole, and every frame is acknowledged. A load stops the engine and only a good
  checksum restarts it, so a cut-off load cannot leave half a program running.
- Pads are released while nothing runs, so a half-loaded configuration cannot pull a bus low.
- **Cost:** a second UART next to the PIO one, and a host that is many microseconds away from the pins.

<details markdown="1">
<summary>Evidence and detail</summary>

- The load frame carries the program and 43 settings bytes ([Host link](Site/HostLink.md)).
- The link went from 115200 baud to 3 Mbaud, exactly 10 core clocks a bit. The faster rate exposed a stray start bit at
  reset that had been invisible before.
- Proved: well-formed frames only, loading only while stopped, whole-frame data push.

</details>
</details>

<details markdown="1">
<summary>How the frame got its shape</summary>

Start with a bare stream of bytes on a serial line, and add one thing for each problem it has.

| Problem | So the frame gets | Result |
|---|---|---|
| Where does a message start, especially after noise? | Two magic bytes, `A5 5A` | A repeated `A5` keeps the receiver in step |
| Is this a program, data, or a command? | A **type** byte | One parser hands each payload to its consumer |
| Where does it end? | A **length** byte | The payload is bounded; no byte value has to be reserved |
| Did it arrive intact? | A **checksum**: every byte from the type on sums to 0 | A running sum is very cheap in hardware |
| The sender stops half way | A **10 ms timeout** | The parser gives up and waits for the next frame |
| A bad load must not run | A load **stops the engine**; only a good checksum restarts it | No half-written program ever runs |
| The checksum comes last, after the data | Words go into the TX FIFO out of the engine's sight, then are **committed or dropped** | Whole or nothing, with no separate frame buffer |
| Did the chip take it? | An **acknowledgement** with a status for every frame | The host never guesses, and can resend the same chunk |
| How fast may the host send? | **Stop and wait:** one frame, then its acknowledgement | Acknowledgements are sent ahead of received data |
| Two engines on one wire | Engine 1's types are engine 0's plus `10h` | Existing tools and frames did not change |
| 10 Mb/s Ethernet cannot wait for a serial line | A third frame type that **sets IRQ flags** | Load all the data first, then say go |

<details markdown="1">
<summary>Byte layout, types, status codes and costs</summary>

```
 A5   5A   type   len   payload ...   checksum
```

| Type (engine 0 / 1) | Direction | Meaning | `len` counts |
|---|---|---|---|
| `01` / `11` | to chip | Load: 43 settings bytes, then the program | Instruction words, 1 to 64 |
| `02` / `12` | to chip | Data for the TX FIFO | 32-bit words, 1 to 64 |
| `03` / `13` | to chip | Set IRQ flags | 1 |
| `81` / `91` | to host | Acknowledgement | 1 |
| `82` / `92` | to host | Words from the RX FIFO | 32-bit words |

| Status | Meaning |
|---|---|
| 0 | OK |
| 1 | Bad checksum |
| 2 | Bad frame type |
| 3 | Bad length |
| 4 | Timeout |
| 5 | Engine not running |
| 6 | TX FIFO cannot take the whole frame |

**What this simple design costs**

- A byte sum is weaker than a CRC: it misses swapped bytes and errors that cancel.
- There are no sequence numbers. If an acknowledgement is lost, the host cannot tell whether a data frame was taken.
- Stop and wait spends a round trip on every frame.

**How it is checked:** the parser, the loader, the data push and the responder are proved against a model of this format
(section 8). The end-to-end benches send frames built by the host tools, bit by bit. Full description:
[Host link](Site/HostLink.md#protocol).

</details>
</details>

*↓ Some protocols did not fit one small engine. What is missing?*

### Step 4. What did real protocols demand?

**A second engine with shared flags, a longer program memory and a CRC unit. Each was added when a protocol needed it.**

<details markdown="1">
<summary>Why, and what it costs</summary>

- A transmitter and a receiver at once need two engines. Shared IRQ flags let one wake the other, as in a real PIO block.
- PIO cannot compute a CRC cheaply. A small programmable unit folds in bits as they are shifted.
- The CRC handling did not fit in 32 instructions, so the memory grew to 64 words with relative jumps.
- **Cost:** programs that use these additions no longer run on a Pico, so the Pico cannot referee them.

<details markdown="1">
<summary>Evidence and detail</summary>

- USB host runs on one engine or two; full-duplex UART on two.
- The same CRC unit computes the USB CRC16 and checks the Ethernet FCS.
- In place of the Pico, the additions are checked against a software model (252 of 252 answers on the board).

</details>
</details>

*↓ What about a protocol too fast for any program?*

### Step 5. What cannot be a program?

**10BASE-T line coding. A small PHY in hardware does it, and the Ethernet MACs stay programs.**

<details markdown="1">
<summary>Why, and what it costs</summary>

- Manchester coding and clock recovery at 10 Mb/s are too fast for an engine at this clock.
- Framing and the frame check are slow enough to be programs on the PHY's MII, as with a real MAC and PHY.
- The PHY needs 6 clocks a bit (60 MHz), the engine's longest path is about 30 ns, so the engines run on half that clock.
- **Cost:** a second clock domain, and analog parts (line driver, magnetics) that stay off the chip.

<details markdown="1">
<summary>Evidence and detail</summary>

- Dividing 60 MHz by 6 for the core was rejected: USB needs engines at 27 to 30 MHz.
- Sampling once a clock lost every long frame from a partner more than 50 ppm fast. Sampling on both edges fixed it.
- The FPGA's differential input did not work with the open toolchain, so the receiver reads two ordinary inputs.
- The receiver and transmitter are checked against recordings of a real PHY, and by a formal round trip.

</details>
</details>

*↓ Now it has to fit the tiles.*

### Step 6. What goes in SRAM, and what in flip-flops?

**Program memories and TX FIFOs in SRAM macros. RX FIFOs in flip-flops, joinable when a protocol needs a long one.**

<details markdown="1">
<summary>Why, and what it costs</summary>

- Flip-flops for all the memory cost too much area; macros for all of it did not route.
- A macro answers a clock late, so the engine asks early and the FIFOs read ahead. Programs behave the same.
- A 16-word RX FIFO cannot hold an Ethernet frame. Joining lends it the engine's 64-word TX macro.
- **Cost:** a hand-placed floorplan and flow additions, and an engine with joined FIFOs takes no data from the host.

<details markdown="1">
<summary>Evidence and detail</summary>

- With four FIFO macros, routing demand reached 84 % of resources. The RX FIFOs went back to flip-flops.
- Joining costs about 1,360 µm² (0.4 %) and keeps 252 bytes of a received frame, with the check done on chip.
- A two-flop synchroniser on `rst_n` once reshuffled placement into 6,210 overflowing cells; a new floorplan closed it.
- Flow additions: [`Asic/README.md`](../Asic/README.md).

</details>
</details>

*↓ It fits. Why believe it works?*

### Step 7. How is it checked without silicon?

**Against references we did not write, then by proof, then on the exact netlist that would be made.**

<details markdown="1">
<summary>Why, and what it costs</summary>

- The Pico, real devices and recorded line signals catch what our own models would agree with us about.
- Proofs cover every input, where a testbench covers the cases someone thought of.
- The gate-level run and an equivalence check cover the step from source to cells.
- One source builds the FPGA and the chip, so what ran on the board is what is synthesised.
- **Cost:** no silicon yet, so nothing here shows how the pins behave electrically on the real chip.

<details markdown="1">
<summary>Evidence and detail</summary>

- Proofs found three bugs that every testbench had missed.
- Gate level found flip-flops without a reset that RTL simulation hid.
- The routed netlist is equivalent to its source: 3,087 of 3,087 partitions.
- Sections 7 to 9 give the whole account.

</details>
</details>

The full decision table, including the smaller choices left out here, is in [Design](Site/Design.md#decisions).

## 3. Technical specification

### Chip at a glance

| | |
|---|---|
| Top module | `tt_um_pioEmulator` (`src/PioAsicTop.sv`) |
| Engines | 2, one state machine each, sharing 8 IRQ flags and the pins |
| Instruction set | The nine PIO instructions, with side-set, delay, wrap, autopush, autopull and a 16.8 fractional clock divider |
| Program memory | 64 words × 16 bits per engine, IHP SRAM macro |
| TX FIFO | 64 words × 32 bits per engine, dual-port IHP SRAM macro |
| RX FIFO | 16 words × 32 bits in flip-flops, or 64 words when joined (`joinRx`) |
| Host link | UART, 3 Mbaud 8N1, framed and checksummed, every frame acknowledged |
| Ethernet | On-chip 10BASE-T PHY (Manchester coding, link pulses, clock recovery, squelch), MII to the engines |
| Clocks | 60 MHz in. The PHY runs on it; engines and host link run on half of it (30 MHz) |
| Language and flow | SystemVerilog, one source for FPGA and ASIC, yosys-slang, LibreLane |

### Pins

| Pin | Use |
|---|---|
| `ui[0]` / `uo[0]` | UART RX / TX |
| `uio[7:0]` | PIO pins 0 to 7 (released while no program runs) |
| `uo[1..4]` | Status: running, frame rejected, UART framing error, serial activity |
| `uo[5]`, `uo[6]` | Ethernet TD+, TD− |
| `ui[1]`, `ui[2]` | Ethernet RD+, RD− |
| `ui[7]` | Ethernet enable; low holds the PHY in reset |

The line driver, magnetics and receive bias are analog and stay off the chip.

### Where it differs from the silicon PIO

Listed in full in [Engine](Site/Engine.md#differences). The ones that matter:

- The input synchroniser cannot be bypassed, so SPI needs a clock divider of 2 or more.
- FIFOs join for receive only, and their depths differ.
- **Extensions that run only here:** `xor`, a programmable CRC unit (width 1 to 32), 64-word programs with relative jumps.
  A program that uses them does not run on a Pico.

### Host protocol

Every message is a frame: `A5 5A`, type, length, payload, checksum. The host can load a program (43 settings bytes plus
the instruction words), push data, set IRQ flags, and receives acknowledgements and RX words. A data frame is accepted
whole or refused whole. A load stops the engine, which restarts only on a good checksum, and a frame that stalls for 10 ms
is abandoned. So a bad or cut-off load cannot leave half a program running. Details: [Host link](Site/HostLink.md).

The host link is plain RTL and not a PIO program, because it has to work before any program is loaded.

## 4. Architecture

### The chip from outside

```mermaid
flowchart TB
    host["Host laptop"] <-- "UART 3 Mbaud: programs, data, acks" --> core
    subgraph chip["tt_um_pioEmulator"]
        core["Two PIO engines and host link"]
        phy["10BASE-T PHY"]
        core <-- "MII" --> phy
    end
    core <-- "uio[7:0]" --> dev["Device under test"]
    core --> led["Status LEDs: uo[4:1]"]
    phy <-- "uo[6:5], ui[2:1]" --> mag["Line driver and magnetics (off chip)"]
```

The chip has one control path (the UART) and eight general pins. The host sends a program and its settings, then data, and
reads the answers on the same wire.

### Clocks and the top level

```mermaid
flowchart TB
    subgraph clk60["chip clock clk (60 MHz)"]
        rsync["reset synchroniser<br/>(2 flops)"]
        ch["ClockHalf<br/>toggle flop + reset delay"]
        eth["PioAsicEthernet<br/>EthernetTX, EthernetRX,<br/>PairInput, NLPGen, TXDriver"]
    end
    subgraph clk30["clkHalf (30 MHz)"]
        core["PioLoadCore"]
        pads["PioAsicPads<br/>pads released while no program runs"]
        led["status flops + PulseStretch<br/>(LEDs)"]
    end
    rsync --> ch
    ch -- "clkHalf, rstHalfN" --> core
    core <-- "pins 0-31<br/>(8-20: MII)" --> pads
    pads -- "pins 0-7" --> uio["uio[7:0]"]
    pads -- "pins 8-31" --> eth
    eth -- "MII: TXD, TX_EN (core domain flops)<br/>TX_CLK, RXD, RX_DV, RX_CLK, CRS" --> pads
    core --> led
```

- **One clock crossing.** The PHY needs six clocks a bit, so it runs at 60 MHz. The core's longest path is about 30 ns, so
  it runs on half that clock. The only crossing is the MII on engine pins 8 to 20: flip-flops on the way out, the engines'
  input synchronisers on the way in.
- **Reset.** `rst_n` is synchronised, and the core's reset is released six chip clocks later, so the core sees clock edges
  while still in reset. `ui[7]` low holds the PHY in reset.

### The core: one host link, two engines

```mermaid
flowchart TB
    rxPin["ui[0]"] --> urx["HostUartRx"]
    urx -- "bytes" --> fp["FrameParser<br/>checksum, 10 ms timeout"]
    fp -- "frames" --> s0["PioSlice 0"]
    fp -- "frames" --> s1["PioSlice 1"]
    s0 -- "ack, data" --> resp["HostResponder"]
    s1 -- "ack, data" --> resp
    fp -- "status" --> resp
    resp --> utx["HostUartTx"] --> txPin["uo[0]"]
    s0 <-- "shared IRQ flags (8)" --> s1
    fp -- "host IRQ set (type-03 frame)" --> s0
    fp -- "host IRQ set (type-03 frame)" --> s1
    s0 --> p0["pins, engine 0"]
    s1 --> p1["pins, engine 1"]
```

- **The link is plain RTL.** It has to work before any program exists, because it loads the first one.
- **Frames are accepted whole or refused whole,** and every frame is acknowledged.
- **Two slices share the IRQ flags,** as in a real PIO block, so one engine can signal the other.

### One engine slice

```mermaid
flowchart TB
    frames["Frames from the host link"] --> load["Loader and data push"]
    load -- "program" --> pm[("Program<br/>64 x 16 SRAM")]
    load -- "43 bytes" --> cfg["Settings"]
    load -- "data" --> txf[("TX FIFO<br/>64 x 32 SRAM")]
    pm --> ex["Execute: one instruction per tick"]
    cfg --> ex
    txf --> ex
    ex --> rxf[("RX FIFO<br/>16 x 32")]
    ex <--> pins["Pins (inputs through 2 flops)"]
```

- **One instruction per tick, no pipeline.** The next-state logic (`PioExecute`) is one combinational block and the state is
  one registered structure, so stalls, autopush and autopull are decided in one place. A stalled instruction changes
  nothing and is retried.
- **Synchronous memories, same timing.** SRAM answers a clock late. The engine asks for the next instruction a clock early,
  and each FIFO reads ahead with a bypass, so the oldest word is there when the engine takes it. Section 8 proves that the
  program memory macro changes nothing.
- **No frame buffer.** A data frame is written straight into the TX FIFO, out of the engine's sight, and is committed or
  dropped when its checksum arrives.

### The instruction set, one dimension at a time

Think of an instruction as a point in a space. Start with one axis and add another only when a protocol cannot be said
without it. This is a way to understand the PIO set, not a record of how its designers built it.

| Start with, or add | What could not be said before | In PIO |
|---|---|---|
| **Value**: put this on a pin | (the starting point) | `set pins` |
| **Time**: and hold it | A bit must last a set number of cycles | `[delay]` |
| **Target**: level or direction | Open-drain lines are released, not driven high | `pindirs` |
| **Data**: a value not in the program | The bytes to send are not known when it is written | `out`, `pull`, with a bit count |
| **Input**: read the world | Receive, and wait for the other side | `in`, `push`, `wait` |
| **Choice**: what runs next | Loops over bits, decisions on a pin or a counter | `jmp` with a condition |
| **Transform**: change it on the way | Inversion and bit order | `mov` with an operation |
| **Partner**: another engine | A receiver has to tell the transmitter | `irq` |
| **Parallel**: a second pin in the same cycle | A clock must move together with the data | side-set |
| **Code as data**: the value is an instruction | Rare sequences do not fit the program memory | `out exec`, `mov exec` |

<details markdown="1">
<summary>The axes in the 16-bit word, and where they are not independent</summary>

```
 15  13 12            8 7                  0
+------+----------------+--------------------+
|  op  | delay/side-set |      operands      |
+------+----------------+--------------------+
```

`set pins, 0 [6]` is `op = set`, `delay = 6`, `target = pins`, `value = 0`: the word `E600`.

A true vector space would let every coordinate vary on its own. This one does not quite:

- Delay and side-set share five bits, so each side-set bit halves the longest delay.
- The operand byte is read differently by each operation: a condition and an address for `jmp`, a source and a bit count
  for `in`, a destination, an operation and a source for `mov`.

**Our additions fill unused points instead of adding operations.** All eight opcodes are taken.

| Addition | Point used |
|---|---|
| XOR | The fourth value of the `mov` operation, unused on silicon |
| CRC as a source | Source `100` of `in` and `mov`, unused on silicon |
| CRC control | Destination `101` of `set`, unused on silicon |
| Relative jumps | No new point: a setting makes the `jmp` address a signed offset |

</details>

### Deriving the engine's state machine

Start with the smallest engine: a program counter and the data registers. On every tick it runs the instruction at `pc`.
That is one state. Each further state has to earn its register.

| Try this | What breaks | What it needs |
|---|---|---|
| `wait 1 pin 0`, pin still low | Nothing: hold `pc` and try again | **No state.** A stall is a retry |
| `out pins, 1 [6]`, hold `pc` for the delay | Every retry shifts out another bit, and nothing counts the ticks | `delayCnt` → **DELAY** |
| `irq wait 0`, set the flag and retry | Once the flag is cleared, the retry sets it again, for ever | `irqWaitActive` → **IRQ WAIT** |
| `out exec, 16`, run that word next | `pc` points at the program, not at the word just shifted out | `execValid`, `execInstr` → **EXEC'd** |

<details markdown="1">
<summary>The rules that make this work</summary>

- **A stall may be repeated only because it changes nothing.** No FIFO is popped, no bit is shifted and no CRC is fed until
  the instruction can finish. An `in` that would push into a full FIFO does not shift. Side-set is applied while
  stalled, which is safe because writing the same level again changes nothing.
- **The work and the new `pc` happen on the first tick**, and the delay follows. DELAY only counts, whatever the
  instruction was, even a taken jump.
- **An EXEC'd instruction leaves `pc` alone** unless it is a jump, because `pc` already points past the `exec`. The delay
  of the `exec` itself is ignored and the delay of the injected word counts.
- **An EXEC'd instruction that stalls stays pending:** `execValid` is cleared only when it finishes.

I2C uses the last state: the host sends START and STOP as instruction words through the TX FIFO, so the program needs
no code for them.

</details>

The result, with the whole state of an engine in one structure, `pioState_t`. `PioExecute` computes the next one from
it, the instruction and the settings; on a tick the engine copies it in.

![Engine states: RESET, RUN, DELAY, IRQ WAIT and EXEC'd, with the transitions between them](Images/EngineModes.svg)

<details markdown="1">
<summary>Every field of the state</summary>

| Part | Fields |
|---|---|
| Position | `pc` |
| Data | `x`, `y`, `osr`, `isr` and their shift counts `osrCount`, `isrCount` |
| Mode | `delayCnt`, `irqWaitActive`, `execValid` with `execInstr` |
| CRC unit | `crc`, `crcOn` |

The modes are not a separate state register: they are what the three mode fields say.

</details>

### The 10BASE-T path

```mermaid
flowchart TB
    subgraph core["core, 30 MHz"]
        m0["engine 0<br/>EthMacTX.pio"]
        m1["engine 1<br/>EthMacRXFcs.pio<br/>FIFOs joined"]
    end
    subgraph phy["PHY, 60 MHz"]
        etx["EthernetTX<br/>Manchester, link pulses"]
        drv["TXDriver"]
        pin["PairInput<br/>squelch, sync"]
        erx["EthernetRX<br/>clock recovery, MII align"]
    end
    m0 -- "TXD[3:0], TX_EN<br/>(flops, core domain)" --> etx
    etx -- "TX_CLK" --> m0
    etx --> drv --> td["TD+ / TD-"]
    rd["RD+ / RD-"] --> pin --> erx
    erx -- "RXD[3:0], RX_DV, RX_CLK, CRS" --> m1
```

The PHY does what a program cannot (Manchester at 10 Mb/s, clock recovery). It is eight small modules. The MACs are PIO
programs on the MII, as with a real MAC and PHY; they follow TX_CLK and RX_CLK, so the engine clock speed does not matter
to them. Only the line driver, magnetics and receive bias are off chip.

### Where the memory is

```
       ┌──────────────────────────────────────────────────────────────┐
       │ pins (top edge)                       [ program memory 1 ]   │
       │            standard cells: engines, host link, RX FIFOs      │
       │ [ TX FIFO 0 ]  [ program memory 0 ]  [ TX FIFO 1 ]           │
       └──────────────────────────────────────────────────────────────┘
```

Four SRAM macros: two program memories and two dual-port TX FIFOs. The RX FIFOs are flip-flops. The flow additions that
make this harden are in [`Asic/README.md`](../Asic/README.md).

The RTL under `src/` is about 3,200 lines of SystemVerilog.

## 5. Flexibility

The bitstream and the silicon contain no protocol. Changing protocol means sending a new load frame, not building a new chip.

### What is set at run time

| | Settings |
|---|---|
| Program | Up to 64 instructions per engine, wrap points, side-set, absolute or relative jumps |
| Timing | Clock divider from 1 to 65535 + 255/256 |
| Pins | IN, OUT, SET, side-set and JMP pin mapping, initial levels and directions, inverted output enable for open drain |
| Data | Shift directions, autopush and autopull thresholds, joined RX FIFO |
| CRC unit | Width, polynomial, init, final XOR, residue, reflection, fed by `in` or `out` |

The host can also set IRQ flags, so a program can be loaded with all its data and then started at once. That is how a
frame that arrives over a slow serial link leaves the chip at 10 Mb/s.

### A whole protocol

This is the UART transmitter, all six instructions:

```
.program uartTx
.wrap_target
    pull block          ; line idles high; wait for a byte
    set pins, 0 [8]     ; start bit
    set x, 7
bitLoop:
    out pins, 1 [8]     ; 8 data bits, LSB first, 10 cycles each
    jmp x-- bitLoop
    set pins, 1 [8]     ; stop bit
.wrap
```

Here is the engine running it, sending the byte `0x48`. The diagram is drawn from a simulation of the RTL
(`Tools/PioTimingFigures.py`), one column per cycle of the engine.

![Timing of one byte sent by UartTx.pio: the instruction in each cycle, the TX pin, register x, the FIFO flag and the UART frame](Images/UartTxTiming.svg)

| Instruction | What it does | Cycles |
|---|---|---|
| `pull block` | Moves a word from the TX FIFO to the output shift register. With the FIFO empty it **stalls** (dashed boxes) and the line stays high | 1, or as long as it waits |
| `set pins, 0 [8]` | Drives the pin low: the start bit. `[8]` is a **delay** of 8 idle cycles after the instruction | 1 + 8 |
| `set x, 7` | Loads the loop counter; the pin does not change, so this cycle completes the start bit | 1 |
| `out pins, 1 [8]` | Shifts one bit out of the shift register onto the pin, least significant first | 1 + 8 |
| `jmp x-- bitLoop` | Jumps back while `x` is not zero, then decrements it: 8 passes | 1 |
| `set pins, 1 [8]` | Drives the pin high: the stop bit. The next `pull` adds its tenth cycle | 1 + 8 |
| `.wrap` | Goes back to `.wrap_target` with no jump instruction | 0 |

A pin changes at the **end** of the cycle whose instruction writes it, so the line falls one column after
`set pins, 0` begins. Every bit is exactly 10 cycles, so the baud rate is the engine clock divided by 10 and by the clock
divider: at 30 MHz, a divider of 26 gives 115200 baud (+0.16 %) and a divider of 1 gives 3 Mbaud exactly.

The other instructions are `in` and `push` (the receive side of `out` and `pull`), `wait` (stall on a pin or flag), `mov`
and `irq`. Any instruction can also **side-set** pins in the same cycle, which is how SPI and I2C drive their clock.
More diagrams, including a stall in detail and SPI, are in [PIO programs](Site/PioPrograms.md).

Adding a protocol is: write the `.pio`, assemble it, load it with its pin and shift settings (`Tools/PioLoad.py`), and
exchange words. No synthesis is involved ([Adding a program](Site/PioPrograms.md#addingProgram)).

### What the protocols asked of the hardware

The fair measure of flexibility is how often a new protocol needed new hardware.

| Protocol | RTL change it needed |
|---|---|
| UART, SPI | None beyond the PIO instruction set |
| I2C | Delay and side-set on EXEC'd instructions (a bug against silicon), inverted output enable |
| PS/2 | None to run; we added pad release during loading so a reload cannot pull a shared bus |
| SWD, JTAG | **None** |
| USB low speed | None for the first host. Deeper FIFOs to send a token and its data back to back. **None** for NRZI in the program. Shared IRQ flags for two engines. Relative jumps, 64 words and the CRC unit to move CRC16 into the chip |
| 10BASE-T | A PHY, a host-set IRQ frame, and `joinRx` to keep a whole received frame. Its MACs are ordinary programs |

The additions are general. The CRC unit serves USB CRC16 and the Ethernet FCS from the same settings.

### Who does which part of a protocol

| Group | Protocols | The program does | The host does |
|---|---|---|---|
| Program owns the bits | UART, SPI, I2C, PS/2 | Framing, timing, acknowledge slots | Supplies and reads bytes (and PS/2 parity) |
| Program is a bit shifter | SWD, JTAG | Clocks bits in and out | The whole protocol, including decisions on replies |
| Program owns the line code | USB, 10BASE-T | NRZI and stuffing, or MII pacing; CRC16 and FCS with the CRC unit | Builds packets and frames, decodes replies |

The host is many microseconds away, so it can never answer inside a protocol's turnaround window. A protocol that must
react within a few bit times has to do so in its program.

### Protocols run

| Protocol | Checked against on the FPGA |
|---|---|
| UART, up to 3 Mbaud, full duplex on two engines | Pico PIO and hardware UART; bit time within 0.04 % at 115200 |
| SPI, modes 0 and 1 | Loopback (both modes), Pico slave (mode 1, dividers 2 to 20) |
| I2C master, with clock stretching | Pico, 20 to 100 kHz |
| PS/2 host | Pico as a keyboard |
| SWD master | Arduino Due and Pico 2 debug ports, Pico emulator up to 1.5 MHz |
| JTAG master | Arduino Due, Pico TAP up to 1.5 MHz |
| USB low-speed host, one engine or two | Pico as a device |
| CRC and XOR offload | 252 of 252 answers equal to a software model |
| 10BASE-T MACs through the Dock's own PHY | A router and `tcpdump` |
| 10BASE-T through our PHY | Looped back on the board; in simulation, recordings of real PHYs |

### The envelope

| Limit | Value |
|---|---|
| Instruction rate | 30 million a second per engine at most |
| Pins | 8 bidirectional, shared by the two engines |
| Input latency | 2 clocks (synchroniser) |
| Program | 64 words; 32 if it must also run on a Pico |
| Burst to or from the pins | 64 words per FIFO |
| Sustained host data | About 300 kB/s at 3 Mbaud, less with framing and acknowledgements |

## 6. Methodology

The order mattered more than any single decision: **the reference first, the chip last.**

| When (2026) | Step |
|---|---|
| 26 November to 3 December | Engine and host link on a Tang Primer 20K FPGA; each protocol brought up against the Pico or a real device |
| 3 December | Tiny Tapeout top level; the program memory tried as an SRAM macro |
| 4 to 9 December | Formal proofs, netlist equivalence, gate-level test in CI |
| 10 to 12 December | 10BASE-T on the FPGA, built step by step; SRAM macros for program memory and FIFOs |
| 13 to 15 December | Closing routing with the macros |
| 17 to 18 December | Own PHY moved onto the chip, on a trial branch |
| 19 to 21 December | 3 Mbaud link, FPGA build made identical to the chip's top, joined RX FIFO, final sign-off, freeze |
| 25 December on | Documentation, audit and code review of tools, firmware and scripts; no RTL changes |

The rules we held to:

1. **Compare with something we did not write.** The Pico for protocols, recorded line captures for Ethernet, datasheets
   for the formal instruction-set reference.
2. **Test in layers,** small benches first, so a failure points somewhere.
3. **One source.** The FPGA and the chip build from the same SystemVerilog in `src/`. A converted Verilog copy (sv2v) was
   used at first and then dropped so that no second version could drift. The FPGA build is now the chip's own top.
4. **Gates before work.** A risky change gets a branch and numbers to meet before it may merge. The Ethernet PHY had three
   (jitter margin, area, timing and SDC), a date, and a tagged fallback without it (`cmos5lFallback`).
5. **When a check fails, find the cause.** Section 9 is the result.
6. **Record what was not tested and what was not explained,** next to what passed.

Each design decision, with its price, is in [Design](Site/Design.md).

### Use of AI

Claude Code (Opus 5.5 and Sonnet 5.6) was used to generate the design RTL, the simulation testbenches and the formal
verification code.

## 7. Testing

Each layer catches what the one below cannot.

| Layer | What runs | Catches | Command or place |
|---|---|---|---|
| Python and Rust unit tests | Host tools against fake ports and targets; Pico protocol cores | Framing, encodings, script logic | `make toolsTest` |
| Module benches | UART, frame parser, loader, FIFO, responder, PHY halves | Faults local to one block | `make loaderSim` |
| Engine bench | Ten tests on 19 engine blocks | Instruction semantics | `make sim` |
| Protocol benches | The whole loader, driven only through the serial lines, against C++ device models | End-to-end behaviour, host tools included | `make sim` |
| SRAM builds (`*SramTb`) | The same benches with the chip's memory macros and settings | Errors from the registered memory read | `make sim` |
| Chip top, RTL and gate level | cocotb: load and run, bad checksum, pad input, 10BASE-T through the PHY | Reset and X problems that RTL simulation hides | `make asicTest`; CI on the synthesised and routed netlists |
| Board | Hardware tests T1 to T19 and a smoke set | Electrical behaviour, real devices, timing assumptions | [Hardware tests](Site/HardwareTests.md) |

### Simulation

The benches are Verilator with C++ drivers. In the protocol benches nothing is poked inside the design: the frames are made
by the same Python tools used on the board, sent bit by bit on the UART line, and the answers are decoded from the other
line. A byte-order or layout mismatch between tools and RTL therefore fails a test.

| Device model | What it checks |
|---|---|
| SPI slave | Both clock phases; both directions |
| I2C slaves | Register reads and writes, clock stretching, start and stop timing minima, missing devices |
| PS/2 keyboard | Replies to real commands, parity errors, exactly one clock inhibit per byte |
| SWD debug port | Target selection, WAIT, parity, turnaround |
| JTAG TAP | IDCODE, instruction and data scans, exact TCK count |
| USB low-speed device | A whole enumeration; checks SYNC, stuffing, PID, CRC5 and CRC16, and that both ends never drive at once. All returned words must equal a Python model's prediction |
| UART peer and monitor | Senders 3 % fast and slow, framing errors, glitches, breaks |
| Ethernet line | Partner clock 200 ppm off, jitter, skew between the wires, glitches and noise |

Two PIO programs that run on the Pico side of the board tests (the JTAG TAP and SWD target) are also simulated against our
master, with the Pico's CPU replaced by a delayed stand-in, to measure how much latency it could be allowed.

**The benches were tested too.** The engine, FIFO and Ethernet benches were mutation-checked: the design is broken on
purpose and the bench must fail. This exposed one gap: a delay bug that hit TX and RX equally was invisible to a UART
loopback, so an independent TX monitor was added.

### Ethernet against real hardware

On 12 December the line under the Dock's RTL8201F PHY was sampled on the board at 120 MHz: nine recordings, of 64- and
1000-byte frames that PHY sent and frames of 146 to 1008 bytes that arrived from a network through a router
([recordings](../Fpga/Ethernet/Recordings/README.md)). Our receiver must decode each one, also moved off the sample grid at
±200 ppm and with ±8 ns of jitter. Our transmitter, sending the same frames, must match the real one bit for bit, with its
edges to within a sample. This passes at 120 MHz in CI (`make sim`) and at the chip's 60 MHz (`make phy60Sim`, run by hand;
passed on 31 December).

### Gate level

Four cocotb tests run on the RTL, on the synthesised netlist and on the routed netlist. The Ethernet one loads both MACs
through the UART pin, sends a frame out of the PHY, wires it back in and checks the FCS. A separate tool
(`Tools/GateLevelXCensus.py`) reports every flip-flop that never takes a known value.

### On the board

Every board test follows one method ([in full](Site/HardwareTests.md#hwMethod)):

1. Simulate the same program and tool first, so a board failure points at wiring, timing or electrics.
2. Use a far end we did not design.
3. Keep one bitstream and one shared wiring; change only the loaded program.
4. Run a script with a single pass line, and check the far end's counters as well as the data.
5. Show that the test can fail, then repeat it and raise the speed until it does.
6. Record the date, build and result, including what was not run or not explained.

On failure, the fault is narrowed (loopback, a line held at a known level, a logic-analyser capture) before the design is
touched.

- **18 hardware tests run** (T1 to T17 and T19; T18 was folded into T19), with written wiring, steps and dated results.
  Negative controls are included: SPI with the wire moved must fail, and a broken FCS must be caught.
- **A smoke set on the final RTL.** S1 to S6 (CRC, SPI, UART duplex, I2C, USB, Ethernet loopback) passed on 2026-12-20 on
  the chip's top, on RTL identical to the submitted build.
- **CI on every push:** simulation and FPGA bitstream, formal, cocotb, synthesis with a gate-level run, the full GDS flow
  with precheck and gate-level test, datasheet and site builds.

### Test setup

![Bench wiring: a laptop drives the Tang Primer 20K Dock over USB-serial and flashes the Pico 2 over USB; four PIO pads and ground on PMOD J5 go to the Pico; two jumpers on PMOD J6 loop the Ethernet transmit pair into the receive pair](Images/HardwareWiring.svg)

| Part | Role |
|---|---|
| Laptop | Loads the bitstream, runs the host tools, flashes the Pico and reads its results |
| Tang Primer 20K Dock | The chip's own top (`ChipFpgaTop`); its USB-serial bridge is the 3 Mbaud host link |
| Raspberry Pi Pico 2 | The far end for UART, SPI, I2C, PS/2, SWD, JTAG and USB |
| Logic analyser (8 channel, 24 MS/s) | Bit times and captures for debugging |

Two tests need a part beyond wires.

**USB (T11 to T14): one resistor.** Without it D+ floats high between the two boards' weak resistors.

```
 J5 pin 6 (pad 1, D+) ───┬─────────────── Pico GP26
                         │
                      [10 kΩ]
                         │
                        GND

 J5 pin 7 (pad 2, D−) ─────────────────── Pico GP27
```

**Ethernet on a cable (T20): the line side. Designed, not yet built or tested.** The loopback test (T19) needs only the two
jumpers above. A real link needs a transformer, series and termination resistors and a receive bias:

```
 Dock, PMOD J6                                      Breakout (HR911105A)       Cable

                      47 Ω
 pin 7 (B13) TD+ ────[████]──────────────────────── P1 ──┐
                                                         )║(  ──────────── RJ45 1
                                            (open)  P4 ──┤║
                      47 Ω                               )║(  ──────────── RJ45 2
 pin 8 (A14) TD− ────[████]──────────────────────── P2 ──┘

 pin 6 (C12) RD+ ◄─────────────────┬─────────────── P3 ──┐
                                   │                     )║(  ──────────── RJ45 3
                                [100 Ω]         ┌── P5 ──┤║
                                   │            │        )║(  ──────────── RJ45 6
 pin 5 (B12) RD− ◄─────────────────┴────────────│── P6 ──┘
                                                │
 3V3 ────[2.7 kΩ]────┬──────────────────────────┘
                     │
                     ├────[2 kΩ]────┐
                     │              │
                     └────┤├────────┤
                         100 nF     │
 pin 3 or 4 (GND) ──────────────────┴─── GND
```

The values and the steps to check it are in [T20](Site/HardwareTests.md#hwT20).

### The hardware tests

Full wiring, steps and results are in [Hardware tests](Site/HardwareTests.md). Results are from the FPGA; the main ones were
repeated on the chip's own top.

| Test | What it shows | Far end | Result |
|---|---|---|---|
| T1 | UART between the two PIOs, both ways and full duplex | Pico PIO (`PioUartPartner`) | Pass |
| T2 | The Pico's PIO UART is a normal UART | Pico hardware UART (`PioUartVsHwUart`) | Pass |
| T3 | Bit timing of hardware, Pico PIO and FPGA UART | Logic analyser (`PioUartCustom`) | Within 0.04 % (27 MHz build); 0.15 % on the chip's top |
| T4 | A program loaded over USB runs on the pins | Loopback wire | Pass, SPI modes 0 and 1 |
| T5 | I2C master, clock stretching | `I2cSlaveRegisters` | Pass, 20 to 100 kHz |
| T6 | SPI master | `SpiSlaveCounter` | Pass at dividers 2 to 20 |
| T7 | PS/2 host | `Ps2Device` | Pass |
| T8 | SWD against real debug ports | Arduino Due, Pico 2 | Pass (earlier 27 MHz build) |
| T9 | JTAG | Arduino Due; `JtagTapPio` | Pass, TCK up to 1.5 MHz |
| T10 | SWD with WAIT replies | `SwdTargetPio` | Pass, SWCLK up to 1.5 MHz |
| T11 to T14 | USB low-speed host: one and two engines, relative jumps, CRC16 in the engine | `UsbDevicePio` | Pass |
| T15 | CRC and XOR unit | Software model | 252 of 252 |
| T16, T17 | MAC programs through the Dock's PHY; recording the line | Router, `tcpdump` | Pass; nine recordings |
| T19 | Our PHY looped back | A wire from TD to RD | 100 of 100 frames |
| T20 | Live link through a MagJack | A laptop's network card | **Not run** |

### The Pico side

The Pico is the other end of most tests. Its firmware is in [`Pico/`](../Pico/README.md). Some binaries use PIO, others the
Pico's own peripherals or plain GPIO.

| Firmware | Tests | How the Pico does it | PIO programs on the Pico |
|---|---|---|---|
| `PioUartPartner` | T1 | PIO UART, sending and checking | `UartTx.pio`, `UartRx.pio` (the same files the chip runs) |
| `PioUartVsHwUart`, `PioUartCustom` | T2, T3 | PIO UART beside the hardware UART | `UartTx.pio`, `UartRx.pio` |
| `I2cSlaveRegisters` | T5 | Hardware I2C slave | None |
| `SpiSlaveCounter` | T6 | Hardware SPI slave | None |
| `Ps2Device` | T7 | Bit-banged keyboard | None |
| `JtagTapPio` | T9 | TAP emulator: PIO on the pins, CPU core 1 for the state machine | `JtagTap.pio` |
| `SwdTargetPio` | T10 | Debug port emulator, split the same way | `SwdTarget.pio` |
| `UsbDevicePio` | T11 to T14 | Low-speed USB device; the Pico's own USB is full speed only | `UsbDevice.pio` |
| `SwdCapture` | Debugging aid for SWD | Records SWDIO at each SWCLK cycle | `SwdCapture.pio` |

To run one, here T1:

```
make                                      # FPGA bitstream
make prog                                 # load it
make picoFlash BIN=PioUartPartner         # flash the Pico
python3 Tools/UartPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0
```

The wiring is four wires and ground, the same for the tests against the Pico (T6 moves two of them):
[one wiring](Site/HardwareTests.md#hwWiring).

## 8. Formal verification

SymbiYosys, 44 tasks (40 in `make formal`, 4 in `make formalEthernet`). Each checker and its assumptions are in
[Formal](Site/Formal.md).

| Target | What is shown | Strength |
|---|---|---|
| FIFO (12 tasks) | Matches a reference queue: level, flags, and a tracked word in order with its data; staged commit and drop | Unbounded at small depths, plus bounded runs |
| Clock divider (3) | Every tick at the time a phase accumulator predicts, for every setting | Unbounded |
| Instruction set (11) | One step from any state, instruction and setting equals a reference written from the datasheets | Complete (the logic has no registers) |
| SRAM program memory (2) | An engine with the macro behaves like one with flip-flops, every clock | Unbounded |
| Host link (3 + 9) | Frame parsing, loading only while stopped, whole-frame data push; only well-formed frames sent, words in order, exact UART waveform | Unbounded |
| 10BASE-T round trip (3 + 1) | Every nibble sent by the transmitter comes out of the receiver, in order, within a latency bound | Bounded (700 clocks), ideal wires |

**Method.** Each checker is a SystemVerilog module beside the design that reads its internal signals. Three kinds of task
are used: `prove` (k-induction, holds for ever, with the invariants written out), `bmc` (holds for N clocks) and `cover`
(the interesting cases are reachable, so an assumption cannot make a proof pass vacuously).

- **FIFO:** the solver picks one arbitrary word and the proof follows it through, which covers every word without comparing
  whole memories.
- **Instruction set:** all inputs are free (state, instruction, settings, pins, FIFO levels up to 64, flags). The invariants
  assumed about the state are themselves shown to be preserved.
- **SRAM program memory:** two engines run side by side, one on flip-flops and one on the foundry's behavioural SRAM model;
  their pins, FIFO ports and flags must agree on every clock.
- **Host link:** the receive side is checked against a model of the frame format; the transmit side against a reader that
  accepts only whole frames with correct checksums, under any back-pressure.

**Assumptions** the proofs rest on, all guaranteed by the host tools or by another proof: settings are valid and held while
the engine runs; the program is written only while it is stopped (proved in the host link); the host waits for each
acknowledgement; host bytes are at least two clocks apart.

**Making the proofs tractable.** `PioExecute` holds no state, so proving one step for all inputs covers all programs. The
reference uses raw encodings and bit loops instead of the design's names and rotators, so that one mistake is unlikely to
appear in both. For the Ethernet round trip, SMT solving reached about 100 clocks in 15 minutes; ABC's bit-level `bmc3`
reaches 700 in about 7. Falling-edge flops would have forced a multiclock model, so they are replaced by a wire, and a
separate proof shows that the replacement is equivalent for the inputs it sees there.

**From source to cells.** An EQY equivalence check compares the routed netlist of the submitted build with its
SystemVerilog: **all 3,087 partitions prove** (one per flip-flop and output). The SRAM macros are black boxes: everything
going into them and everything done with what comes out is proved, their insides are the foundry's. Flow LVS then ties the
layout to that netlist. Getting it to pass needed the synthesiser's one-hot state encodings mapped back, the macros' pins
turned inside out so both sides are compared at them, and induction over four steps for the UART receiver's counters.

**What is not proved:** the SRAM version of the TX FIFO (simulation only), jitter and clock offset on the Ethernet link
(simulation only), and behaviour under settings the host tools never write (a side-set count of 6 or 7 is undefined).

## 9. The debugging that steered the project

Grouped by the technique that found the fault, because each new technique found a class of fault the earlier ones could
not.

### Found on the FPGA and Pico

| Symptom | Cause | What changed |
|---|---|---|
| First generic engine reached 25.5 MHz against a 27 MHz target | A pin writer written as a 32-iteration loop; with the program in RAM nothing folds away | Rewritten as rotate and mask: about 40 MHz and about 1,000 fewer LUTs |
| I2C `probe` reported an acknowledge from an absent device | The echo of a byte arrives before its ACK slot, so counting echoes cannot see a NAK | Every transaction ends with a marker word; a missing marker means no acknowledge |
| SPI at divider 1 read one bit late | The input synchroniser adds two clocks, as on silicon without bypass | Documented; divider 2 or more |
| SPI against the Pico drifted by 3 to 5 bits | With no chip select, one stray clock edge shifts every later byte | The Pico resynchronises on an idle clock; data sent in chunks |
| SWD got no answer from either target | The JTAG-to-SWD switch had idle zeros between the line reset and the key, found by decoding a logic-analyser capture | Sequence corrected, and a unit test now pins the order |
| USB: first SETUP never answered | The Pico ran its reply from flash and missed the cache | Cache warmed, host waits longer and retries like a real host |
| USB: the device saw a continuous stream of bad packets | D+ floating high between two weak resistors | A 10 kΩ pull-down, part of the test setup |
| Pico JTAG and SWD emulators failed at speed | Loop running from flash; later, the cycle-count instrumentation itself used a quarter of the time budget | Loops moved to RAM, work split across clock phases, instrumentation off |
| Differential Ethernet input always read 0 | The FPGA's LVDS input buffers did not work with the open toolchain | Receive redesigned around two ordinary inputs (`PairInput`), which is what the chip now uses |

### Found by simulation and benches

| Symptom | Cause | What changed |
|---|---|---|
| Pushed word corrupted after a full RX FIFO | A stalled autopush kept shifting | Stall before shifting; a regression test guards it |
| I2C start and stop timing wrong | An EXEC'd instruction ignored its delay and side-set | Both now applied |
| At 60 MHz, every long frame lost from a partner more than 50 ppm fast | Six samples a bit cannot hold both the mid-bit and boundary windows | Sample on both clock edges; this matched the 120 MHz receiver on the recordings, and was the first gate for putting the PHY on the chip |
| A stray `0xFE` before the first reply at 3 Mbaud | The UART output flop is not reset until the half clock starts: a 0.5 µs low pulse, invisible at 115200 | One gate holds the pin high until reset has run |

### Found by formal proofs

The testbenches passed with all three of these in the design (fixed 2026-12-05):

- A clock divider of 65535 with a fraction wrapped a 16-bit period register to zero.
- `out exec` and `mov exec` applied their own delay, which silicon ignores.
- An EXEC'd instruction that was itself an EXEC was dropped.

The Ethernet round-trip proof also showed a limit, not a bug: the receiver needs at least 6 preamble nibbles before the
start delimiter. A real frame has 15.

### Found by the gate-level run

RTL simulation passed every time; the netlist read X. Each was a flip-flop without a reset whose unknown value could never
clear, because the synthesised logic fed it back to itself.

| Date | Flop | How it surfaced |
|---|---|---|
| 9 December | UART receiver counters | `uartError` went X at the first start bit |
| 9 December | UART transmitter counter and shift register | `uo[0]` read X on the first reply |
| 12 December | Frame parser index | The netlist built bit 0's load of zero from bit 0 itself |
| 17 December | Responder index, on the half-clock netlist | X on the UART output; the reset cost no area |

This is why the gate-level test was added early and also runs on the quick synthesis job. After the last fix, every flop of
the routed netlist was checked for values that never become known (`Tools/GateLevelXCensus.py`): 859 of 2,994 never do in
the four tests, all storage and data paths they do not reach, none a counter, pointer, state or flag.

### Found in place and route

The design with macros failed where a reference build without them passed.

1. **All four FIFOs in macros did not route:** demand reached 84 % of routing resources. The RX FIFOs went back to
   flip-flops at 16 words.
2. Area-first synthesis took global routing from about 27,000 overflowing cells to 20.
3. A slightly lower routing adjustment closed the last 20, and IR-drop analysis then showed a VPWR/VGND short in a sliver
   of cell rows beside a macro. A wider macro halo removed the sliver.
4. Magic DRC reported 76,906 errors, all inside the foundry's SRAMs; KLayout DRC, which the precheck uses, replaced it.
5. Synchronising `rst_n` fixed a setup path and reshuffled routing into 6,210 overflowing cells: **a small change can move
   everything.** Tuning density and adjustment did not recover it; a new floorplan did, with the macros in one row and
   their pins facing up.
6. Antenna repair with more passes and margin cleared the last net.

The limit that step 1 created came back later: a 16-word RX FIFO cannot hold an Ethernet frame. Joining an engine's FIFOs
(`joinRx`) reuses the TX macro as a 64-word RX FIFO, so the receiver now keeps 252 bytes and checks the FCS on chip, for
about 0.4 % more area and no new macro.

### Bench faults that looked like design faults

Recorded because they cost time and could mislead someone reproducing this:

- The first session after `openFPGALoader` gets no acknowledgement. The loader's USB access causes it, not the bitstream;
  open and close the port once.
- A Pico GPIO (GP19) stopped working, so the shared wiring moved to GP26 and GP27.
- Check scripts compared against stale serial lines and reported impossible counts; they now wait for two identical lines.

### Seen and not explained

- One full-duplex run at 3 Mbaud counted 280 frames where 100 were sent. It did not recur in 58 clean runs.
- Two slow-clock JTAG runs against the Due returned wrong BYPASS bits; the same wiring passed at the default speed.
- The Dock's USB serial bridge sometimes hung until replugged.

## 10. Implementation results

| | Value (submitted build `33b45cb`) |
|---|---|
| Process, tiles | IHP SG13CMOS5L, 8x4 |
| Synthesis area | 361,561 µm², 25,485 cells (standard cells only; 342,687 µm² before the PHY) |
| After routing | 35,620 standard-cell instances, 500,094 µm², plus 4 SRAM macros of 135,723 µm²; core utilisation 52.6 % |
| Timing, three corners | No setup or hold violations; worst setup slack 3.48 ns, worst hold slack 0.17 ns |
| Highest clock, slow corner | `clk` 126.4 MHz (60 needed); `clkHalf` 33.5 MHz (30 needed, 11.7 % margin, the thinnest figure) |
| Highest clock, typical and fast | `clk` 195.6 and 287.5 MHz; `clkHalf` 53.9 and 84.0 MHz |
| Signoff | KLayout DRC, LVS, antenna clear; Tiny Tapeout precheck passed |
| Gate-level test | 4 of 4 on the synthesised and on the routed netlist |
| Equivalence | 3,087 of 3,087 partitions |
| Warnings left | Max slew (35 slow corner, 3 each other), max capacitance (9 per corner), max fanout (15) |

The flow additions that let SRAM macros harden on this tile, which the stock Tiny Tapeout flow lacks, are in
[`Asic/README.md`](../Asic/README.md).

## 11. Limits

- **No silicon.** Results are simulation, CI and FPGA.
- **Our PHY has not run on a live link.** It is checked against recordings of real hardware (section 7) and by loopback on
  the board. Line levels through a transformer and a real network card accepting our link pulses and frames are untested:
  that test (T20, through a MagJack) is written up and has not been run.
- **Protocols on the chip's RTL at gate level** are limited to the four cocotb tests; the other protocols are covered at
  RTL, by equivalence and on the FPGA.
- **Ethernet frames:** up to 244 bytes sent, the first 252 bytes of a received frame kept. One received frame is buffered
  and there is no address filter, so a busy network loses frames.
- **Clock:** the chip needs 60 MHz. With 30 MHz in, the core runs at 15 MHz and the UART rate and timeout are off by two.
  The [competition announcement](https://blog.janestreet.com/protocol-emulator-asic-competition/) reports that Tiny Tapeout
  confirmed 60 MHz from the demo board, and that the board measured ran at +92 ppm. 10BASE-T allows ±100 ppm, so our
  transmitter would be within it with only 8 ppm to spare, and another board may differ. We have not measured one.
- **Unknown:** what a floating `ui[7]` reads on the board; the pads' input threshold, which sets the receive bias.
- **Not run on the chip's top** (decided 2026-12-20): T8 and the Due variant of T9, the error steps of T4, and SPI and I2C
  clock rates on the analyser.
- **Not looked at:** which nets carry the slew and capacitance warnings.
- Tool and firmware fixes from the later code review have not been tried on a board. What is still open is in
  [Open findings](OpenFindings.md); none of it is a known fault in the chip.

## 12. How to reproduce

From a checkout with the OSS CAD Suite, Rust and the IHP PDK in `~/.ciel` ([ASIC top level](Site/TopLevel.md#asicTop)):

```
make sim             # tool tests and Verilator benches, protocol ones also with the chip's SRAM macros
make asicTest        # cocotb on the RTL chip top
make formal          # 40 SymbiYosys tasks
make formalEthernet  # 4 more: the PHY round trip
make asicSynth       # the GDS flow up to synthesis, about a minute
make gdsNetlist formalNetlist   # equivalence of the latest routed netlist (needs the GitHub CLI; over an hour)
make && make prog    # build the FPGA bitstream (the chip's own top) and load it
python3 Tools/PioLoad.py Pico/src/PioPrograms/SpiCpha0.pio --port /dev/ttyUSB1 --clkDiv 4 --inBase 2 --outBase 0 \
        --outCount 1 --sideBase 1 --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3
python3 Tools/PioSpi.py loopback --port /dev/ttyUSB1 --bytes 256
```

The SPI example needs one jumper, J5 pin 5 to pin 7. All board tests, their wiring and dated results are in
[Hardware tests](Site/HardwareTests.md).
