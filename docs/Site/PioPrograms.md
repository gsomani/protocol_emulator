---
title: PIO programs
group: What runs
order: 3
---

{.lead}
UART, SPI, I2C, PS/2, SWD, JTAG, USB low speed and a 10BASE-T MAC: each program is a handful of PIO instructions, and the same files run on the Pico and on the FPGA engine (except the Ethernet MAC, which needs our PHY, and `UsbHostNrziRx` and `UsbHostNrziCrc`, which are over 32 instructions: those run on the FPGA engine and the chip only).

{.crumb}
**Level 1 · System.** The workload of the design: [the same program on two targets](Design.md#goals). Each program section explains the protocol first, then the instructions.

## PIO in two minutes {#pioBasics}

A PIO state machine executes one instruction per tick of a divided clock. Each instruction can carry a **delay** (extra idle cycles) and a **side-set** value (pins written in the same cycle). That makes cycle-exact timing trivial: a UART bit is ten cycles, so every instruction's cost plus its delay adds up to ten.

<div class="callout">

**Reading the timing diagrams.** The diagrams on this page are made from the simulation of the engine (`Tools/PioTimingFigures.py`), not drawn by hand. Time runs to the right and one column is one PIO cycle. The **instruction** lane shows what executes: a box is one instruction and as wide as 1 + its delay, and a dashed box is a cycle in which the instruction stalled. A pin changes at the *end* of the cycle in which its instruction executes. Green triangles mark the cycles in which a read or write happens.

</div>

<div class="why"><b class="whyTitle">Why these programs</b>

They stress the engine in different ways. UART needs exact timing from the divider, the FIFO handshake and a framing-error IRQ. SPI shifts in and out at the same time and exists in two clock phases. I2C needs open-drain pins, which the engine gets from the direction bit, instructions injected through the FIFO with `out exec`, clock stretching and an acknowledge check. PS/2 has a clock the device generates, so the program follows edges instead of keeping time, and it receives and sends in one polling loop. SWD changes the direction of one pin in the middle of a transaction and is built from two primitives, with the protocol decisions made on the host. JTAG is the plainest bit shifter of all (one primitive, four wires), and USB low speed asks for the opposite of a UART: a 1.5 Mbps differential pair whose symbols, NRZI coding and bit stuffing are built on the host, while the program only puts symbols on the pins and samples the answer. Its later variants move the NRZI coding, the bit stuffing and the CRC16 into the engine, which takes two engines or the 64-word memory.

</div>

| Resource | Role |
|---|---|
| `X`, `Y` | 32-bit scratch registers, used as loop counters (`jmp x--`) |
| `OSR` + TX FIFO | Output shift register: `pull` loads it from the TX FIFO, `out` shifts bits out of it |
| `ISR` + RX FIFO | Input shift register: `in` shifts bits in, `push` sends the word to the RX FIFO |
| Pins | `in pins`, `out pins`, `set pins`, side-set and `wait`/`jmp pin` read and write them |

<details class="detail" data-level="1"><summary>Instruction summary</summary><div class="detailBody">

| Instruction | Effect |
|---|---|
| `jmp cond, label` | Conditional jump: always, `!x`, `x--`, `!y`, `y--`, `x!=y`, `pin`, `!osre` |
| `wait pol src idx` | Stall until a pin, an input pin, an IRQ flag or the jmp pin has the given level |
| `in src, n` / `out dst, n` | Shift n bits into the ISR from a source / out of the OSR to a destination |
| `push` / `pull` | Move ISR to RX FIFO / TX FIFO to OSR, optionally blocking |
| `mov dst, op src` | Copy with optional invert (`~`) or bit reverse (`::`) |
| `irq` | Set, clear or wait on one of eight flags |
| `set dst, value` | Write a 5-bit constant to pins, pindirs, X or Y |

The engine implements all of them: see [PioExecute](Engine.md#execute).

</div></details>

## UartTx.pio: UART transmitter <span class="tag">8N1, LSB first</span> {#uartTx}

Idles high, blocks on `pull` until the CPU pushes a byte, then sends start bit, eight data bits and stop bit, each exactly {{uartTx.bitCycles}} cycles.

<include src="docs/Site/Figures/UartTxTiming.html"></include>

<details class="detail" data-level="1"><summary>Cycle-by-cycle walkthrough</summary><div class="detailBody">

An 8N1 frame on the wire, data least-significant bit first. At 115200 baud one bit lasts 1/115200 = 8.68 µs (at the chip's 3 Mbaud host link, 0.33 µs).

<pre class="plain">idle (high) | start (0) | d0 d1 d2 d3 d4 d5 d6 d7 | stop (1) | idle (high)</pre>

The program is the listing below (`UartTx.pio`). Each instruction takes 1 cycle plus its `[delay]`:

1. `pull block` stalls with the line high until a word arrives in the TX FIFO, then moves it to the OSR.
2. `set pins, 0 [8]` drives the start bit low. It costs 1 cycle plus 8 delay = 9 cycles.
3. `set x, 7` takes the 10th cycle of the start bit and loads the bit counter. It does not touch the pin, so the line stays low.
4. `out pins, 1 [8]` shifts the next OSR bit (LSB first) to the pin for 9 cycles, then `jmp x--` adds the 10th. The loop runs 8 times (X = 7 down to 0).
5. `set pins, 1 [8]` drives the stop bit for 9 cycles. `.wrap` jumps back to `pull block`.

| Bit | Instructions | Cycles |
|---|---|---|
| Start bit | `set pins, 0 [8]` + `set x, 7` | 9 + 1 = 10 |
| Data bit | `out pins, 1 [8]` + `jmp x-- bitLoop` | 9 + 1 = 10, eight times |
| Stop bit | `set pins, 1 [8]` + the `pull` after the wrap | 9 + 1 = 10 |

The wrap from the last instruction back to `pull block` costs no cycle; the `pull` that follows takes one cycle, which completes the stop bit, so back-to-back bytes keep exact timing. While the FIFO is empty the `pull` blocks and the pin stays high (idle) until the next byte arrives. A byte pushed while the stop bit is still being sent follows it with no gap.

The clock divider is `sysclk / (10 * baud)`. It is a 16.8 fixed-point number (8 fractional bits), so the Pico code computes `sysclk * 256 / (10 * baud)`. At the chip's 30 MHz core clock and 115200 baud this is 26.04, and the FPGA tools load the whole number 26 (`Tools/PioUart.py`): 115385 baud, 0.16 % fast, with no fractional divider. At the Pico 2's 150 MHz system clock it is about 130.21; the fractional part keeps the baud rate within a small fraction of a percent. `CYCLES_PER_BIT` (10) in `CustomPioUartTx.rs` and `CustomPioUartRx.rs` must be changed together with the delays in the `.pio` files. (The programs counted 8 cycles a bit while the board ran at 27 MHz; the hardware results of T1 to T3 below are from that build.)

Settings in `CustomPioUartTx::new` (the same settings go to the FPGA in the load frame, see [how a program is set up in Rust](PicoFirmware.md#pioSetup)):

| Setting | Why |
|---|---|
| `set_set_pins` and `set_out_pins` = the TX pin | `set pins` (start and stop bits) and `out pins` (data bits) must drive the same pin |
| `shift_out.direction = Right` | the OSR shifts out LSB first, as UART requires |
| `shift_out.auto_fill = false` | autopull off: the program pulls with its own `pull block` |
| `fifo_join = TxOnly` | merges the RX FIFO into the TX FIFO: 8 entries instead of 4 (Pico only) |
| `set_pins(High)` and `set_pin_dirs(Out)` | the pin is high and an output before the program starts, so there is no false start bit |

Using it (from `PioUartCustom`, on GP2):

<snip src="Pico/src/bin/PioUartCustom.rs" from="let Pio \{" to="pioUart.write" title="PioUartCustom.rs: creating and using CustomPioUartTx" open></snip>

`write` waits only while the 8-entry FIFO is full. It returns when the bytes are queued, not when they have left the pin.

To compare with the hardware UART, run `PioUartCustom` (or `UartCompare` for embassy's stock PIO UART) and capture GP0 and GP2 together ([T3](HardwareTests.md#hwT3)). The frames should look identical: same start bit, same bit timing, same stop bit. Small differences in the bit period come from the different clock dividers (the hardware UART has its own).

</div></details>

<snip src="Pico/src/PioPrograms/UartTx.pio" title="UartTx.pio"></snip>

## UartRx.pio: UART receiver <span class="tag">8N1, framing-error IRQ</span> {#uartRx}

Waits for the start bit, jumps to the middle of bit 0, samples one bit per {{uartRx.bitCycles}} cycles, then checks the stop bit. A low stop bit raises IRQ flag `4 + SM` and the byte is dropped.

<include src="docs/Site/Figures/UartRxTiming.html"></include>

<details class="detail" data-level="1"><summary>Cycle-by-cycle walkthrough: why the first sample comes 1.5 bits after the edge</summary><div class="detailBody">

The program is the listing below (`UartRx.pio`). Every bit lasts {{uartRx.bitCycles}} PIO cycles, so the state machine clock is `sysclk / (10 * baud)`, the same divider as the transmitter.

Let cycle 0 be the cycle in which `wait 0 pin 0` first sees the line low (the two-flop synchroniser makes that two clocks after the edge; the diagram above uses divider 1, where that is two whole cycles, but at a real baud divider it is a small fraction of one). `set x, 7 [13]` takes 1 + 13 = {{uartRx.setLength}} cycles. The first `in pins, 1` therefore runs at cycle {{uartRx.firstSample}}, which is **{{uartRx.firstSampleBits}} bit times** after the engine saw the edge: the middle of data bit 0. Each following `in` (1 cycle) plus `jmp x-- bitLoop [8]` (9 cycles) takes {{uartRx.bitCycles}} cycles, so every sample sits mid-bit. Sampling in the middle tolerates a clock mismatch of several percent between sender and receiver.

| Cycle | Event |
|---|---|
| 0 | `wait 0 pin 0` sees the line low |
| 1 to 14 | `set x, 7 [13]`: 1 cycle + 13 delay |
| {{uartRx.firstSample}} | first `in pins, 1`: {{uartRx.firstSampleBits}} bit times in, the middle of data bit 0 |
| 15 + 10k | `in` for data bit k (`in` 1 cycle + `jmp x-- bitLoop [8]` 9 cycles = 10) |
| {{uartRx.stopCheck}} | `jmp pin goodStop`: {{uartRx.stopCheckBits}} bit times in, the middle of the stop bit |
| 96 | `push` (good stop bit) or `irq 4 rel` (the error path) |

After the 8th bit, `jmp pin goodStop` checks the stop bit through the jmp pin. `push` on the good path has no delay: that leaves slack, so the next `wait 0 pin 0` is already armed when the next start bit arrives even if the sender's clock is slightly fast.

**Framing errors.** If the stop bit is low, `jmp pin` falls through to `irq 4 rel`, which sets the sticky PIO flag `4 + state machine number`; `wait 1 pin 0` then waits for the line to return to idle and `jmp start` restarts without pushing the bad byte. A break (line held low) is handled the same way, so it does not produce a stream of zero bytes.

**The FIFO word.** UART sends the least significant bit first. The ISR shifts **right**, so each new bit enters at bit 31 and earlier bits move down. After 8 bits the first bit received (d0) is at bit 24 and the last (d7) at bit 31: the byte is in bits **31:24** of the word pushed to the RX FIFO, and software shifts it right by 24 (`CustomPioUartRx::read()` returns `word >> 24`). `push` is explicit (autopush off, the program pushes only after a good stop bit), so the ISR is cleared on every push.

Settings in `CustomPioUartRx::new` (see [how a program is set up in Rust](PicoFirmware.md#pioSetup)):

| Setting | Why |
|---|---|
| `pio_file!` + `load_program` | assembles `UartRx.pio` at compile time and places it in instruction memory |
| `set_pull(Pull::Up)` on the RX pin | an unconnected line reads as idle (high) |
| `set_in_pins` = the RX pin | pin 0 of `in pins` and `wait ... pin` |
| `set_jmp_pin` = the RX pin | the pin `jmp pin` tests (the stop bit) |
| `shift_in`: `direction = Right`, `auto_fill = false`, `threshold = 32` | LSB first, byte in bits 31:24, explicit `push` |
| `fifo_join = RxOnly` | an 8-deep RX FIFO (Pico only) |
| `clock_divider_x256 = sysclk * 256 / (10 * baud)` | 10 cycles per bit, 16.8 fixed point |

`read()` awaits the RX FIFO and returns the top byte.

**Testing.** On the Pico, `PioUartVsHwUart` feeds `CustomPioUartTx` (GP2) into the Pico's UART0 and checks the echo on `CustomPioUartRx` (GP3), with two jumpers ([T2](HardwareTests.md#hwT2)). The engine runs this same program in `make sim`: [PioEngineTb](Testing.md#engineTests) (`runUartLoop`, `runFrameErr`) and `PioUartTb` ([UART host link tests](Testing.md#linkTests)).

</div></details>

<snip src="Pico/src/PioPrograms/UartRx.pio" title="UartRx.pio"></snip>

## SpiCpha0.pio and SpiCpha1.pio: SPI master {#spi}

Both take {{spi.bitCycles}} PIO cycles per bit with SCK on the side-set pin. Set the divider to `sysclk / ({{spi.bitCycles}} * sckHz)`. Chip select is the caller's job. Autopush and autopull at the frame size (8) keep the programs tiny: they stall with SCK low when the TX FIFO is empty.

<div class="cards">

<div class="card">

#### Mode 0 (CPOL 0, CPHA 0)

Data changes while SCK is low; the slave samples on the rising edge. Two instructions, each with delay 1.

</div>

<div class="card">

#### Mode 1 (CPOL 0, CPHA 1)

Data changes on the rising edge; the slave samples on the falling edge. Three instructions, using `out x` then `mov pins, x`.

</div>

</div>

<include src="docs/Site/Figures/SpiMode0Timing.html"></include>

<include src="docs/Site/Figures/SpiMode1Timing.html"></include>

<snip src="Pico/src/PioPrograms/SpiCpha0.pio" title="SpiCpha0.pio"></snip>

<snip src="Pico/src/PioPrograms/SpiCpha1.pio" title="SpiCpha1.pio"></snip>

<details class="detail" data-level="1"><summary>Pin mapping and why mode 1 uses <code>mov pins</code></summary><div class="detailBody">

MOSI is the OUT pin, SCK the side-set pin, MISO the IN pin. In mode 1 the MOSI bit must be presented in the same cycle as the rising SCK edge. `out pins` cannot also carry the side-set in a way that fits three instructions, so the bit is first read into X (`out x, 1 side 0`, which is the stall point on an empty FIFO) and then written with `mov pins, x side 1 [1]`, which uses the OUT pin mapping. `in pins, 1 side 0` then lowers SCK and samples MISO. The FPGA test `PioSpiTest` runs both modes at dividers 2 and 4 against `SpiSlaveModel`.

At divider 1, MISO is read one bit late because of the engine's 2-flop input synchroniser. Silicon has the same latency, so use a divider of 2 or more.

</div></details>

## I2c.pio: I2C master {#i2c}

This is the Pico SDK's `pio_i2c` program plus a one-instruction start-up stub: 19 words and {{i2c.bitCycles}} PIO cycles per bit. It is driven by 16-bit records pushed through the TX FIFO. Starts, stops and repeated starts are not hard-wired: the host sends instruction words that the program runs with `out exec`.

It needed three things from the engine and the pads that a UART or SPI program does not, and all three now exist:

- **EXEC'd instructions keep their delay and side-set.** Each start or stop instruction carries `[7]` of delay and a side-set value for SCL. `PioExecute` used to ignore both for an EXEC'd instruction ([the bug](Design.md#history)); it now applies them like any other instruction.
- **Open-drain pads with inverted output enable** (`padOeInvert`, setting 25 of the load frame, [PioPads](TopLevel.md#pioPads)): the program moves only the pin directions.
- **Pads released while the engine is stopped.** A load frame writes the initial pin directions before the pad inversion setting, so without the release the pads were driven low for about 430 µs in the middle of every load (the PS/2 testbench counted it as a spurious clock inhibit). Reloading a program now releases the lines for as long as the load takes.

Side-set on the direction (`.side_set 1 opt pindirs`), `wait 1 pin, 1` on SCL for clock stretching, `jmp pin` on SDA for the acknowledge and `irq wait 0 rel` on an unexpected NAK already ran on the engine.

<include src="docs/Site/Figures/I2cOverviewTiming.html"></include>

<include src="docs/Site/Figures/I2cBitTiming.html"></include>

### Record format {#i2cWord}

<table class="bytes">
<tr><th>Bits</th><td>15:10</td><td>9</td><td>8:1</td><td>0</td></tr>
<tr><th>Field</th><td>Instr</td><td>Final</td><td>Data</td><td>NAK</td></tr>
</table>

- **Instr = n > 0:** no data. The next n + 1 FIFO words are 16-bit PIO instructions executed with their own delay and side-set.
- **Instr = 0:** send the 8 data bits MSB first, then the ACK slot. **NAK** = 1 releases SDA in the ACK slot so the slave can answer (writes); on a read, 0 ACKs the byte and 1 NAKs the last one. **Final** makes a NAK acceptable. Without it, a NAK raises IRQ 0 and the program stops.
- A **read byte** is sent as all ones, so that SDA stays released while the slave drives it.
- Start, stop and repeated start are the four instructions `set pindirs, <sda> side <scl> [7]`: `F780`, `F781`, `FF80` and `FF81` (the directions of SCL and SDA 0 and 0, 0 and 1, 1 and 0, 1 and 1; 1 releases the line).

The record is left-justified in the 32-bit FIFO word: the program shifts left and autopulls at 16. Autopush is at 8, so every byte put on the bus comes back as one RX word (the master reads SDA as it writes it); the host checks these **echo words** and ends each transaction with an **end marker** ([how the host uses both](HostTools.md#i2cTransaction)).

**An unexpected NAK** (an unanswered address, say) makes the program raise IRQ 0 and wait, with SCL left low and no stop sent. The host cannot clear the flag, so the recovery is to load the program again: a load restarts the engine and releases both lines. `PioI2c.py probe` relies on this and leaves the bus released only if the device answered.

**Status:** simulated (`PioI2cTb`, [the link tests](Testing.md#linkTests)) and run on the board against the Pico as an I2C slave ([T5](HardwareTests.md#hwT5)).

<details class="detail" data-level="1"><summary>Pin conventions and the open-drain trick</summary><div class="detailBody">

SDA is the OUT, SET, IN and JMP pin and SCL is SDA + 1 (side-set pin, and IN pin 1 for clock stretching). On the board that is pad 0 = SDA (FPGA pin L9, PMOD J5 pin 5) and pad 1 = SCL (FPGA pin N8, J5 pin 6). The pad output enables are inverted (`--oeInvert 3`) and the output levels held at 0: a pin *direction* of 1 releases the line (the pull-up takes it high) and 0 pulls it low, so a pad with its bit set in `padOeInvert` drives when its direction bit is 0. That is the RP2040's GPIO output-enable override "invert". All writes therefore use `out pindirs`, `set pindirs` and side-set with `pindirs`. See [PioPads](TopLevel.md#pioPads) for the inversion in hardware.

The pad's `PULL_MODE=UP` is only a weak internal pull-up: for a real bus at 100 kHz fit external 2.2 to 4.7 kΩ pull-ups to 3.3 V.

Timing is {{i2c.bitCycles}} PIO cycles per data bit and per ACK slot. The first bit of the next byte follows the ACK's SCL rise after {{i2c.ackGapCycles}} cycles, because the program has to unpack the next record first. `wait 1 pin, 1` after every SCL rise waits for a slave that holds SCL low (clock stretching). The final instruction of each byte, `jmp pin do_nack side 0`, tests SDA while SCL falls.

Address 0 holds `jmp entry_point`, because the engine starts at 0 while the SDK starts the program with an `exec`'d jump to `entry_point`, where the wrapped loop begins.

Loading it at about 94 kHz (30 MHz / 10 / 32; the T5 runs on the earlier 27 MHz board used `--clkDiv 8.4` for about 100 kHz):

<pre class="plain">PioLoad.py Pico/src/PioPrograms/I2c.pio --port /dev/ttyUSB1 \
           --clkDiv 10 --inBase 0 --outBase 0 --outCount 1 --setBase 0 --setCount 1 --sideBase 1 \
           --inShift left --outShift left --autoPush 8 --autoPull 16 --pinsDirInit 0x3 --oeInvert 0x3</pre>

</div></details>

<snip src="Pico/src/PioPrograms/I2c.pio" title="I2c.pio"></snip>

<details class="detail" data-level="1"><summary>The main loop, line by line</summary><div class="detailBody">

| Instruction | Meaning |
|---|---|
| `out x, 6` | Unpack the instruction count (OSR holds the 16-bit record, shift left, autopull 16) |
| `out y, 1` | Unpack Final, kept in Y; `jmp y--` in `do_nack` consumes it |
| `jmp !x do_byte` | Count 0: a data byte follows |
| `out null, 32` | Count above 0: discard the rest of this OSR |
| `out exec, 16` / `jmp x--` | Execute n + 1 FIFO words as instructions; each carries its own delay and side-set, so start/stop timing is host-controlled |
| `do_byte` / `bitloop` | 8 data bits: `out pindirs, 1` puts the bit on SDA, `nop side 1` raises SCL, `wait 1 pin, 1` waits for stretching, `in pins, 1` samples, `jmp x-- bitloop side 0` lowers SCL |
| ACK pulse | Same with the ACK bit: on reads the master drives it, on writes it samples the slave |
| `do_nack` | If Final was set the program continues, otherwise `irq wait 0 rel` stops and asks for help |

The Python side of this encoding is in [I2cTransaction.py](HostTools.md#i2cTransaction).

</div></details>

## Ps2.pio: PS/2 host <span class="tag">device-generated clock, open drain</span> {#ps2}

PS/2 is two open-drain lines with pull-ups, CLK and DATA. The **device** (keyboard or mouse) generates the clock, at 10 to 16.7 kHz, so the host program is driven by the clock's edges, not by its own timing. The program receives bytes from the device and sends it commands: 31 words, one state machine. It uses the same pad setup as I2C (inverted output enables, `--oeInvert 3`, both directions starting at 1 = released), with CLK on pad 0 and DATA on pad 1. One PIO cycle is 1 µs (`--clkDiv 30` at 30 MHz); `Tools/PioPs2.py` holds the load arguments (`LOAD_ARGS`).

<div class="why"><b class="whyTitle">Why one polling program for both directions</b>

There is one state machine, so receive and send share one program. With CLK idle high it looks at the TX FIFO (`pull noblock` copies X, which is 0, when the FIFO is empty, then `mov x, osr` and `jmp !x`); with CLK low it takes a frame. A clock that goes low is noticed within about 6 PIO cycles, well inside the 20 µs that the first bit's data stays valid.

</div>

- **Receive:** 11 bits (start, 8 data LSB first, odd parity, stop), each sampled while CLK is low (`wait 0 gpio 0`, `in pins, 1`, `wait 1 gpio 0`). The frame is pushed as one word with the shift to the right, so it sits in bits 31:21 (`word >> 21`: bit 0 = start, 1 to 8 = data, 9 = parity, 10 = stop). The program does not check parity or the stop bit; `PioPs2.py` does.
- **Send:** the host pushes one word (bits 0..7 data, bit 8 odd parity, bit 9 = 1 for the stop bit). The program holds CLK low for 132 µs (4 × 33 cycles), pulls DATA low (the start bit) while it releases CLK, puts each bit on DATA (`out pindirs, 1`: 1 releases, 0 pulls low) as the device clocks it, releases DATA for the stop bit, waits for the device's acknowledge (DATA low, then released, and CLK released) and pushes `0xFFFFFFFF`. A received frame can never be `0xFFFFFFFF` (its low 21 bits are zero), so the host can tell the marker from a device frame.
- **Start-up:** the program first waits for 64 µs of continuous idle clock (`jmp pin` and `jmp x--`), longer than the high phase of a bit (at most about 50 µs), so it joins a frame boundary and not the middle of a frame. It does no further re-synchronisation: a spurious clock pulse shifts every later frame, and a reload is the recovery (as with the SPI slave in [T6](HardwareTests.md#hwT6)).
- **Loading while a device is attached:** before the [pad release](TopLevel.md#pioPads) a load drove the lines low; with it, the lines stay released until the program runs.

<include src="docs/Site/Figures/Ps2SendTiming.html"></include>

<details class="detail" data-level="1"><summary>Numbers and the 5 V warning</summary><div class="detailBody">

The simulated keyboard clocks at {{ps2.clockPeriodUs}} µs per bit (12.5 kHz) and sees CLK held low for {{ps2.inhibitUs}} µs before the request to send (the program's own count is 132 µs; the instructions around the loop add the rest); the spec asks for at least 100 µs. PS/2 is normally 5 V, but the FPGA pads are 3.3 V and **not** 5 V tolerant: use a 3.3 V device or level shifting, power the device separately, and never pull the lines up to 5 V.

The device emulators `Fpga/Sim/Ps2DeviceModel.h` (simulation, [models](Testing.md#models)) and the Pico's `Ps2Device.rs` (board test [T7](HardwareTests.md#hwT7)) are keyboards with the same behaviour: reset, the LED command, echo, identify, enable reporting with scan codes, and a resend request for a bad parity. The host side is [PioPs2.py](HostTools.md#pioPs2).

</div></details>

<snip src="Pico/src/PioPrograms/Ps2.pio" title="Ps2.pio"></snip>

## Swd.pio: SWD master <span class="tag">a bit shifter, the protocol is on the host</span> {#swd}

Serial Wire Debug is a synchronous two-wire protocol: SWCLK from the host and SWDIO, which both sides drive in turn. Every SWD transaction is built from two primitives, so the program is 16 words and the protocol lives in `Tools/PioSwd.py`. Each primitive is one TX word (the command), optionally followed by a data word:

<table class="bytes">
<tr><th>Command word</th><td>bit 5</td><td>bits 4:0</td></tr>
<tr><th>Field</th><td>1 = WRITE, 0 = READ</td><td>n − 1 (1 to 32 bits)</td></tr>
</table>

- **WRITE n** drives SWDIO and sends the n bits of the next TX word, LSB first. Each bit is set while SWCLK goes low and the target samples on the rising edge.
- **READ n** releases SWDIO (the pad's pull-up holds it high) and samples n bits at the end of each low phase of SWCLK, just before the rising edge, as CMSIS-DAP does. One word comes back, with the first bit at bit 0 of `word >> (32 − n)`.

<div class="why"><b class="whyTitle">Why the host decides, not the program</b>

A transaction is request, turnaround, a 3-bit acknowledge, then data only if the target said OK. The program cannot branch on the acknowledge without growing, so the host does it: one exchange sends the request and reads the turnaround and acknowledge (`READ 4`), and only after OK a second exchange moves the data. WAIT is retried by the host. That costs two round trips on the host link per register access (each mostly the serial adapter's USB latency), which is slow but keeps the program tiny and lets `PioSwd.py` build the line reset, the JTAG-to-SWD sequence, the RP2040 multidrop TARGETSEL and the RP2350's dormant wake-up without changing the bitstream or the program.

</div>

The pads are push-pull (no output-enable inversion). SWCLK is the side-set pin (pad 0), SWDIO the OUT, SET and IN pin (pad 1). A bit takes {{swd.bitCycles}} PIO cycles, so `--clkDiv 2` at the 30 MHz core clock gives a {{swd.clockMHz}} MHz SWCLK. A divider of 1 gives 3.3 MHz: the `[3]` delays leave room for the input synchroniser's two cycles of latency, but much faster would need shorter delays in the program (the RP2040 allows up to 24 MHz on a good connection, 1 MHz on a poor one). SWCLK stays high and still while the program waits for the next primitive. After a WRITE, SWDIO stays driven (low is the idle level) until the next READ releases it.

How [PioSwd.py](HostTools.md#pioSwd) builds a transaction, the mode-select sequences and the RP2040 and RP2350 specifics out of the two primitives is on the host tools page. In simulation the target is `Fpga/Sim/SwdTargetModel.h`, a multidrop debug port with SW-DP v2 behaviour ([models](Testing.md#models)).

<include src="docs/Site/Figures/SwdRequestTiming.html"></include>

<details class="detail" data-level="1"><summary>SwdCapture.pio: a logic analyser for the same bus (Pico only)</summary><div class="detailBody">

`SwdCapture.pio` runs on the Pico, not the FPGA. It waits for the falling edge of SWCLK, lets the line settle for about 90 ns and samples SWDIO once per SWCLK cycle, 32 samples per word (autopush 32). The firmware `SwdCapture.rs` sends the words as text over USB and `Tools/SwdCapture.py` decodes the traffic. [T8](HardwareTests.md#hwT8) describes how this found the real bug in the first board runs: eight idle zeros between the line reset and the select sequence, which keeps a Cortex-M debug port in JTAG mode.

</div></details>

<snip src="Pico/src/PioPrograms/Swd.pio" title="Swd.pio"></snip>

<snip src="Pico/src/PioPrograms/SwdCapture.pio" title="SwdCapture.pio"></snip>

<details class="detail" data-level="1"><summary>SwdTarget.pio: the Pico as the other end</summary><div class="detailBody">

The Pico can also be the target of this program (`SwdTargetPio`): `SwdTarget.pio` samples SWDIO at every rising edge of SWCLK and drives or releases it with the word the CPU answers, and the debug port (`Pico/src/SwdTargetCore.rs`, a port of `SwdTargetModel.h`) runs on core 1. `PioSwdTargetPioTb` runs that program on a separate PIO block of the FPGA's engine, with a stand-in for core 1, against this master at a divider of 4 (SWCLK 0.83 MHz), with the script and checks of `PioSwdTb` ([the link tests](Testing.md#linkTests)).

</div></details>

<snip src="Pico/src/PioPrograms/SwdTarget.pio" title="SwdTarget.pio (the Pico's debug port emulator)"></snip>

## Jtag.pio: JTAG master <span class="tag">one primitive, the TAP walk is on the host</span> {#jtag}

JTAG (IEEE 1149.1) is a synchronous four-wire protocol: TCK, TMS and TDI from the host and TDO from the target. Every operation, the reset, a walk through the 16-state TAP controller and the scan of an instruction or data register, is a sequence of TMS values with TDI data, so the program has one primitive (8 words) and the protocol lives in `Tools/PioJtag.py`. A primitive is two TX words and one RX word:

<table class="bytes">
<tr><th>Command word</th><td>bits 4:0</td></tr>
<tr><th>Field</th><td>n − 1 (1 to 16 clocks)</td></tr>
</table>

- The **data word** holds one bit pair per clock, first clock in the low bits: bit 2k is TDI and bit 2k + 1 is TMS for clock k (`out pins, 2` with TDI and TMS as the two OUT pins).
- The **RX word** has TDO sampled at every clock, the first sample at bit 32 − n (`word >> (32 − n)` holds the samples with the first at bit 0, like the SWD reads).

TCK is the side-set pin (pad 0), TDI and TMS the OUT pins (pads 1 and 2), TDO the IN pin (pad 3); the pads are push-pull. A clock takes {{jtag.bitCycles}} PIO cycles (4 + 4 + the `jmp`), so `--clkDiv 2` at the 30 MHz core clock gives a {{jtag.clockMHz}} MHz TCK. TDI and TMS change while TCK goes low and the target samples them on the rising edge; TDO is sampled in the last cycles of the low phase, just before the rising edge, as OpenOCD does, so a target that changes TDO on the falling edge, as the standard says, has settled, even with the input synchroniser's two cycles of latency. TCK stays high and still while the program waits for the host.

<include src="docs/Site/Figures/JtagScanTiming.html"></include>

<details class="detail" data-level="1"><summary>What PioJtag.py builds from the primitive</summary><div class="detailBody">

Test-Logic-Reset is five clocks of TMS high, then one low for Run-Test/Idle. A **scan** from Run-Test/Idle is TMS 1, (1 for the instruction register), 0, 0 to reach Shift, the bits with TMS high on the last one, then 1, 0 through Update back to Idle, which is what the figure shows. The first TDO sample that counts is the first clock in Shift, so a scan of n bits returns the n samples after the three or four walk clocks. The details are on the host tools page: [PioJtag.py](HostTools.md#pioJtag).

The testbench `PioJtagTb` uses `JtagTapModel.h`: the full TAP state machine, a 4-bit instruction register that captures `0001`, an IDCODE register (`1BA00477`, IR 1, selected by reset), a 32-bit scratch register (IR 2) and a 1-bit BYPASS register (any other IR), with TDO changing on the falling edge and released outside the shift states.

On the board ([T9](HardwareTests.md#hwT9)) the target is an Arduino Due's debug port or the Pico, which emulates a TAP (`JtagTapPio`) with `JtagTap.pio`, the target-side program (7 words): it puts TDO on the pin at every falling edge of TCK and hands TDI and TMS to the CPU at every rising edge, and the TAP (`Pico/src/JtagTapCore.rs`) runs on core 1, one clock behind. `PioJtagTapPioTb` runs that program on a PIO block of the FPGA's engine against this master, at a divider of 8 (TCK 0.42 MHz) ([the link tests](Testing.md#linkTests)).

</div></details>

<snip src="Pico/src/PioPrograms/Jtag.pio" title="Jtag.pio"></snip>

<snip src="Pico/src/PioPrograms/JtagTap.pio" title="JtagTap.pio (the Pico's TAP emulator, Pico only)"></snip>

## UsbHost.pio: USB low-speed host <span class="tag">a symbol shifter, packets are built on the host</span> {#usb}

Low-speed USB is 1.5 Mbps on a differential pair. The idle state is J (D+ low, D- high), the other symbol is K, and SE0 (both low) makes the EOP and the bus reset. A bit is exactly {{usb.bitCycles}} cycles of the 30 MHz engine clock (divider 1): 20 cycles at 30 MHz are 1.5 Mbit/s exactly. (The programs counted 18 cycles a bit at the 27 MHz of the earlier board build.) The program (31 words, one state machine) only puts symbols on the pins and samples the answer; SYNC, the NRZI coding, bit stuffing, CRC5, CRC16 and the transactions are built by `Tools/PioUsb.py`.

- D+ is pad 1 and D- pad 2 (the OUT, SET and IN pins; D+ is also the JMP pin), so a symbol is two bits: bit 0 = D+, bit 1 = D-. J is `10`, K `01`, SE0 `00`. The pins are driven only while sending, so the pull-downs and the device's pull-up hold the idle state.
- The **command word**, then its data words: bits 3:0 = data words to send (0 = send nothing, up to 15), 7:4 = words to receive afterwards (0 = receive nothing), 31:8 = the time-out for the start of the answer, in steps of 2 cycles. A data word is 16 symbols, first symbol in bits 1:0.
- The **receiver** waits for D+ to go high (the K that starts the device's SYNC), samples from the middle of that bit every {{usb.bitCycles}} cycles and pushes words of 16 symbols (autopush 32), as many as the command says; the rest of the last word is idle J. On a time-out it pushes one word of 16 SE1 symbols (`ffffffff`), which a device cannot send. The sampling point is not critical: the testbench passes with the first sample anywhere in the first bit and fails when it lands in the next one (delays 0 to 12 pass, 16 and 20 fail; the program uses `nop [5]`).
- The **bus reset** is SE0 for 12 ms, made by starving the sender: it is told to send 7 words, given one of SE0, and holds the last symbol it drove until the other 6 arrive.

<include src="docs/Site/Figures/UsbTokenTiming.html"></include>

<div class="why"><b class="whyTitle">Why the padding is in front of the packet</b>

A word is always sent whole, so a packet of 35 symbols goes out in three words of 16. The 13 spare symbols are idle J *before* the packet: the EOP then ends on the end of the last word and the program releases the bus at once. Padding behind the EOP would keep the host driving J while the device starts to answer.

</div>

<include src="docs/Site/Figures/UsbAnswerTiming.html"></include>

<details class="detail" data-level="1"><summary>Limits, stated plainly</summary><div class="detailBody">

A primitive sends up to 15 data words (240 symbols), and the engine's TX FIFO (64 words) and a data frame (64 words) are larger, so a SETUP or OUT token and its data packet go out back to back in one primitive, 8 idle symbols apart, and the device's answer is received by the same primitive. The largest low-speed packet, 8 data bytes of `ff` with all its stuffed zeros, is 111 symbols (7 words). The answers to a packet (the ACK of a SETUP data packet, the data of an IN) are therefore received at full speed. What stays slow is the host's ACK after a data packet from the device: it is a primitive of its own, milliseconds later. The Pico's emulated device accepts that; a real low-speed device would resend its data. The host waits 250 µs for an answer to start (a real host about 24 µs; the Pico's device takes 50 to 60) and repeats a transaction that gets none, up to three attempts. The receiver samples at a fixed rate from the start of SYNC, so a device clock more than about 1 % off drifts out of the bit over a long packet; a crystal clock, like the Pico's, is fine.

</div></details>

<details class="detail" data-level="1"><summary>The device side: UsbDevice.pio on the Pico, and the models</summary><div class="detailBody">

The Pico's own USB controller is full speed only, so it cannot be a low-speed device. `UsbDevice.pio` uses two state machines on D+ and D- with the clock divided by 4 (37.5 MHz, 25 cycles a bit): a receiver that samples a window of 256 symbols after each K and pushes it as 16 words, and a transmitter. The protocol runs on core 1 (`UsbDeviceCore.rs`), which handles every packet it finds in the window (a token and its data packet back to back, or a lone packet) and answers as soon as the packet that needs an answer has ended. In simulation the device is `Fpga/Sim/UsbDeviceModel.h`, a low-speed device in C++ clocked at 30 MHz (20 clocks a bit) that decodes the host's packets and answers them: the twin of `Tools/UsbDeviceModel.py` (the reference) and of the Rust core. `PioUsbTb` compares every RX word the engine returns with the Python model's prediction and `make toolsTest` replays the same frames through the Rust core, so the three agree bit for bit. The board test is [T11](HardwareTests.md#hwT11); the host side, including `enumerate`, is [PioUsb.py](HostTools.md#pioUsb).

</div></details>

<snip src="Pico/src/PioPrograms/UsbHost.pio" title="UsbHost.pio"></snip>

<snip src="Pico/src/PioPrograms/UsbDevice.pio" title="UsbDevice.pio (the Pico's device emulator, Pico only)"></snip>

## UsbHostNrzi.pio: NRZI and bit stuffing in the program {#usbNrzi}

`UsbHost.pio` sends line symbols, so `PioUsb.py` does the NRZI coding and the bit stuffing. `UsbHostNrzi.pio` is the transmit side with both done in the program, plus the bus reset, in 32 words (all of them). It was written to see whether NRZI and stuffing fit in the cycles of a low-speed bit without any new instruction (18 at the 27 MHz it was written for, 20 at the chip's 30 MHz). They do.

- **Words.** One command word per packet (bit 0 = 0 for a packet; bit 1 = "an answer is expected", see [the two engines](#usbTwoEngines)), then one TX word per byte, bit 8 set on the last byte: SYNC `80`, the PID byte, the payload with its CRC. The host ([PioUsbNrzi.py](HostTools.md#pioUsbNrzi)) sends the bits of the packet as they are.
- **NRZI.** The program toggles the line for every 0 with `mov pins, ~pins`, which reads the pads back, so they must show what is driven.
- **Stuffing.** It counts the 1s in `y` and after six sends a 0 that is not a data bit. It ends with the EOP (SE0 SE0 J) and releases the bus.
- **The last byte.** OUT shifts right with autopull at 8 bits. After the eighth bit of a byte the OSR holds the rest of the word, which is the last-byte flag (`mov x, osr`), so the program never looks at the FIFO and the command of the next packet can already be in it.

Every pass through the bit loop is exactly 20 cycles, for a data 0, a data 1, the sixth 1 and the stuffed 0 alike, and the pins change in the third cycle of every pass (the comments in the file count the paths). Padding is done with delays, not with extra words: the cost of the loop test at a byte end (`mov`, `jmp`) is paid by a `nop [1]` on the other path.

**The bus reset** is a command word of its own: bit 0 = 1 and bits 31:1 the number of cycles of SE0 less one (12 ms = 360000 cycles at 30 MHz). The program drives J, then SE0, counts the cycles down one per round, goes back to J for one bit time (it joins the EOP's last step there) and releases the bus; no byte words follow and nothing is expected back. The host has to wait for the reset and for the device to recover (up to 10 ms) before it sends the next command, because the transmitter would start a queued command the moment the reset is over (`TwoEngineUsbHost.reset` sleeps; the simulation script does not).

**The idle time before a packet is fixed:** 40 clocks of J (2 bit times) after the J bit time of the previous EOP, so about 3 bit times between packets, inside what USB asks of a host (2 to 6.5). It used to be set per packet in the command word; the reset needed those bits, and 3.4 bit times is closer to the specification than the 8 symbols the host used to send between a token and its data packet.

<details class="detail" data-level="1"><summary>Test and limits</summary><div class="detailBody">

`PioUsbNrziTb` runs the program at real timing on a bus with no device: 23 packets (tokens, handshakes, empty and 8-byte data packets, runs of ones, 31 stuffed bits, three packets that end in a stuffed 0). It checks that every run on the bus is a whole number of 20-clock bits and that the symbols are exactly `PioUsb.encode(packet)`. Changing one delay by one cycle (the stuffing pass, the loop test) or stuffing after five 1s instead of six makes it fail, as it should. It also checks two resets of 12 ms in the script: SE0 for 3 clocks more than asked (the program's own), then J for exactly 20 clocks. On its own the transmitter is only simulated; on the board it runs as half of the [two-engine host](#usbTwoEngines).

**Limits.** There is no receiver in this program: it and the receiver of `UsbHost.pio` do not fit together in 32 words. The receiver is a second program on the other engine ([the two engines](#usbTwoEngines)), which needs the IRQ flags the two engines share to know when the bus is free. A byte takes a TX word (8 bit times per word), so a packet needs about twice the words that `UsbHost.pio` needs for the same symbols (16 symbols per word); the 64-word TX FIFO and the 64-word frame are large enough for the packets of the tests. The CRC is still computed by the host here; [UsbHostNrziCrc.pio](#usbCrc) is the variant in which the engine computes the CRC16 of a data packet.

</div></details>

<snip src="Pico/src/PioPrograms/UsbHostNrzi.pio" title="UsbHostNrzi.pio"></snip>

## UsbHostRx.pio: the receiver on the second engine {#usbTwoEngines}

The receiver of the NRZI transmitter goes on the other engine. The two programs fit in 32 words each (32 and 18), so both use absolute jumps and would also run on silicon, and they hand over the bus through IRQ flag 0, which the two engines share (`PioLoadCore`):

- **Engine 0, `UsbHostNrzi.pio`**, after the EOP and the release of the bus: if bit 1 of the command word said that an answer is expected, `irq set 0`. A token that is followed by its data packet, and an ACK, say no.
- **Engine 1, `UsbHostRx.pio`**, never drives a pin. It waits with `wait 1 irq 0` (which clears the flag), then listens for the K that starts the device's SYNC. If none comes within a fixed time it pushes one word of all ones (16 symbols of `11`, which a device cannot send) and waits again. Otherwise it samples both pins every 20 cycles from the middle of that bit and pushes **8 words of raw symbols**, 128 symbols, more than the longest low-speed packet (a data packet of 8 bytes with all its stuffed zeros is 111). Its first instruction clears flag 0 once, so that a flag left set by an earlier run (the flags survive a reload) does not start a listen nobody wants.
- **The time-out** is 128 rounds of 32 polls of 2 cycles, about 282 µs at 30 MHz; the Pico's slow device answers 51 to 66 µs after the EOP. The count of 127 is made from the OSR (`mov osr, ~null` and `out y, 7`), because a `set` only reaches 31 and a pause in the polling could miss the start of SYNC.

<div class="why"><b class="whyTitle">Why the receiver has no command word</b>

The receive settings are fixed: the time-out and the number of words are the same for every answer, and the laptop decodes the first packet in the 8 words (`PioUsb.decode`: NRZI, unstuffing, PID, CRC) and ignores the rest. That keeps the receiver short. The price is that an ACK after a SETUP data packet also returns 8 words, and that the time-out suits one speed of device. A command word for the receiver would need the laptop to queue it before the transmitter finishes, and the answer comes microseconds after the EOP while a frame over the serial link takes milliseconds.

</div>

`PioUsbTwoTb` loads both engines and replays an enumeration (41 data frames, 200 RX words, the bus reset in front) against the C++ device model at real timing. It checks every RX word against the prediction of `TwoEngineBusModel` ([PioUsbNrzi.py](HostTools.md#pioUsbNrzi)), that the device ends at address 5, configuration 1, with three reports acknowledged and no packet it could not decode, and that the device saw exactly one bus reset. Cutting the flag from the transmitter to the receiver makes it fail (the receiver never wakes). On the board the pair passed [T12](HardwareTests.md#hwT12).

**Limits.** The receiver cannot be given a different time-out or size without loading another program, and the transmitter has no spare word left.

<snip src="Pico/src/PioPrograms/UsbHostRx.pio" title="UsbHostRx.pio"></snip>

## UsbHostNrziRx.pio: transmitter and receiver in one engine {#usbOneEngine}

`UsbHostNrziRx.pio` puts the transmitter of [UsbHostNrzi.pio](#usbNrzi) and the receiver of [UsbHost.pio](#usb) in one engine. That is 42 words, so it needs the 64-word memory and [relative jumps](Engine.md#relativeJumps); it declares that with the line `; PioToHex: relative`. Every jump is local: the two jumps back to the start of the program are forward jumps (+14 and +7) to the last word, a `nop`, where the wrap returns to the command.

The command word is that of `UsbHost.pio` with the first field changed: bits 3:0 = idle J bit times before the packet minus 1, 7:4 = words to receive, 31:8 = the time-out. The byte words are those of `UsbHostNrzi.pio`. What it receives is raw symbols, as before, so the decoding and the CRC stay on the host. There is no bus reset (12 ms of SE0) in this program.

`PioUsbNrziRxTb` replays an enumeration (40 data frames, 140 RX words) against the C++ device model at real timing: GET_DESCRIPTOR, SET_ADDRESS, both descriptors, SET_CONFIGURATION and three polls. Every RX word is the one `NrziBusModel` predicts, and the device, which checks SYNC, bit stuffing, PID, CRC5 and CRC16 of what the program transmits, ends at address 5, configuration 1, with three reports acknowledged and no packet it could not decode. With the `relativeJumps` bit cleared in the load frame the same test fails (148 errors), so the mode bit is what makes it work. On the board this program passed [T13](HardwareTests.md#hwT13).

<snip src="Pico/src/PioPrograms/UsbHostNrziRx.pio" title="UsbHostNrziRx.pio"></snip>

## UsbHostNrziCrc.pio: the CRC16 computed in the engine {#usbCrc}

`UsbHostNrziCrc.pio` is the transmitter of [UsbHostNrzi.pio](#usbNrzi) with the [CRC unit](Engine.md#extensions) doing the CRC16 of a data packet, so the host sends the data bytes and **no CRC**. It has 43 words and uses relative jumps; it has no bus reset (the two-engine transmitter does that), and the receiver stays `UsbHostRx.pio` on engine 1. The CRC unit is set up for CRC-16/USB, fed by `OUT`: `--crcWidth 16 --crcPoly 0xA001 --crcInit 0xFFFF --crcXorOut 0xFFFF --crcResidue 0xB001 --crcReflected --crcFeed out`.

The bit loop is unchanged, so every `out x, 1` of a data bit feeds the unit when it is on, and a stuffed 0 (put on the pins with `mov pins`, never shifted) does not. **At the end of every byte the program jumps where the byte's TX word says:** `mov x, osr` reads what is above the byte (bits 13:8 of the word) and `mov pc, x` is an absolute jump (6 bits, relative jumps being on). The decision is two instructions whatever the number of cases, and each case is a block of its own that ends in the same cycle of the 20-cycle pass:

| Bits 13:8 | Block | What it does |
|---|---|---|
| 32 | `cont` | Another byte follows |
| 19 | `crcStart` | The PID byte is out: `set crc, 3` (reset, feed from the next bit on), so SYNC and the PID are not in the CRC |
| 13 | `append` | The last data byte is out: `set crc, 0`, `mov osr, crc`, `out x, 8` (the low CRC byte), `pull` the host's placeholder word, `xor osr, x`. The byte is now in the OSR and goes out through the loop, bit stuffing and all |
| 7 | `hiPrep` | The low CRC byte is out: the same for the high byte (the stopped register still holds the CRC) |
| 34 | `last` | The packet is over: EOP, J, release the bus, `irq set 0` if the command word asked for an answer |

The words of a data packet are the command word, SYNC (32), PID (19), the data bytes (32, the last one 13), a placeholder word (data bits 0, 7) and one more (data bits 0, 34). Any other packet is its bytes with 32 and the last one 34. A data packet with no data bytes has a CRC of `0000`, and the host sends those two zero bytes itself. The host side is `crcPacketWords` and `CrcUsbHost` in [PioUsbNrzi.py](HostTools.md#pioUsbNrzi).

**Tests.** `PioUsbCrcTb` sends 23 packets (those of `PioUsbNrziTb`: tokens, handshakes, empty and 8-byte data packets, runs of ones, a stuffed 0 as the last bit) and checks the bus symbol by symbol against `PioUsb.encode(packet)`, which includes the CRC16 that `PioUsb.crc16` computes: 1,500 symbols, every pass 20 clocks. A wrong polynomial in the load frame makes 12 of the 23 packets fail. On the board ([T14](HardwareTests.md#hwT14)) the Pico accepts every data packet of an enumeration with the CRC16 from the engine.

**Limits.** The CRC unit cannot do a token's CRC5: it covers 11 bits, which is not a whole number of bytes, so the host still computes it. The idle J before a packet is 38 clocks (about 1.9 bit times), and there is no bus reset in this program.

<snip src="Pico/src/PioPrograms/UsbHostNrziCrc.pio" title="UsbHostNrziCrc.pio"></snip>

## EthMacTX.pio and EthMacRXFcs.pio: 10BASE-T MAC <span class="tag">MII nibbles, the frame built on the host, the FCS checked on the chip</span> {#ethMac}

Ethernet at 10 Mb/s splits into a PHY, which puts bits on the wire (Manchester coding, link pulses, clock recovery), and a MAC, which builds and checks frames. The PHY is RTL on the chip's 60 MHz clock ([ours](TopLevel.md#ethernetPhy); on the FPGA in `ChipFpgaTop` the same, or the Dock's RTL8201F in [PioLoadTopRMII](TopLevel.md#pioLoadTopRMII), which is not converted to the chip's clocks yet), and the two engines are the MAC. They meet at the **MII**, as a real MAC and PHY do: a nibble at a time, at 2.5 MHz, with a clock from the PHY for each direction. Both programs need a PHY (the Pico has none). The transmitter (`EthMacTX.pio`) fits in 32 words with absolute jumps; the receiver the chip uses (`EthMacRXFcs.pio`) takes 51 words with relative jumps (the 27 MHz RMII demo still uses the short `EthMacRX.pio`).

| Engine pin | Signal | Direction |
|---|---|---|
| 8–11 | TXD[3:0] | engine 0 out (`out pins, 4`) |
| 12 | TX_EN | engine 0 out (side-set) |
| 13 | TX_CLK | from the PHY |
| 14–17 | RXD[3:0] | from the PHY |
| 18 | RX_DV | from the PHY (engine 1's `jmp pin`) |
| 19 | RX_CLK | from the PHY |

**The link is the bottleneck.** The host link carries about 11 kB/s at 115200 baud (about 300 kB/s at the chip's 3 Mbaud) and the line 1.25 MB/s, so neither program can stream: a frame goes out only once it is all in the TX FIFO, and a received frame waits in the RX FIFO until the host has read it. On the chip the TX FIFO is 64 words, so a frame sent is at most 244 bytes with its FCS. Engine 1 runs with its FIFOs joined (`--joinRx`, the RP2040's FJOIN_RX): its RX FIFO is then the TX FIFO's 64-word macro, not its own 16 words of flops, and it can take no data from the host, which a receiver does not need.

### EthMacTX.pio: transmit, engine 0 {#ethMacTX}

The host ([PioEthernet.py](HostTools.md#pioEthernet)) builds everything the line carries: 7 bytes of preamble, the start delimiter `D5`, the frame and its FCS (CRC-32). It sends a header word (the number of nibbles less one) and the bytes four to a word, low nibble first as the MII sends them. Then it sends an [IRQ frame](HostLink.md#protocol) that sets flag 0: the go.

The program pulls the header, clears flag 0 (a go left over from before this frame must not start it), loads the count and waits for the go. Then for each nibble it waits for TX_CLK to rise and puts the nibble on TXD with TX_EN on (side-set), autopulling a word every 8 nibbles. One TX_CLK period after the last nibble it drops TX_EN, and the PHY ends the frame. The loop is four instructions, two of them waits on TX_CLK; a nibble period is 12 engine clocks at 30 MHz (10.8 at the earlier board's 27 MHz), so the loop never falls behind. The PHY takes TXD about 390 ns after TX_CLK rises; the nibble is there about 250 ns after (measured at 27 MHz).

### EthMacRXFcs.pio: receive, engine 1 {#ethMacRX}

The PHY gives one RX_CLK rise per nibble of the frame, with RX_DV high (it keeps the preamble and the delimiter to itself), and one more at the end with RX_DV low. At every rise with RX_DV high the program shifts the nibble into the ISR (`in pins, 4`, shift right) and pushes a word every 8 nibbles, so the words hold the frame's bytes in order, little endian. The same `in` feeds the [CRC unit](Engine.md#crcRegister), set for CRC-32, so the engine checks the FCS as the nibbles go by.

Every frame gives one **record of 64 words**, the size of the joined FIFO, so the host always knows where a frame ends:

| Words | What |
|---|---|
| 0–62 | The frame's nibbles, 8 to a word; the word with the last ones has them at its top. Then zero words up to word 62. Nibbles past 63 words (252 bytes) are not stored: the frame is *cut* |
| 63 | Status: bits 3:0 = 7 − the nibbles in the last word (15 when cut), bits 9:4 = the zero words of padding, bit 10 = FCS good (the CRC register at the residue, `mov y, status` with `statusSel 2`) |

A cut frame still feeds every nibble to the CRC unit, so the FCS of a frame of any length is checked; only its first 252 bytes reach the host. Between frames the program waits for RX_DV low, so a frame it joins in the middle is skipped. It is 51 instructions with relative jumps.

The earlier `EthMacRX.pio` (5-bit samples, six to a word, no FCS check) stays for [PioLoadTopRMII](TopLevel.md#pioLoadTopRMII), the side demo on the Dock's own PHY.

<details class="detail" data-level="1"><summary>Tests and limits</summary><div class="detailBody">

**Simulation.** `PioAsicEthernetTb` runs the chip's top with our PHY at 60 MHz and the core at 30 MHz, TD looped into RD: five frames of 25, 64, 101, 244 and 70 bytes (the last with a bad FCS) go out bit for bit, nothing goes on the line before the go, TXD and TX_EN change at most `MAX_MII_DELAY` PHY clocks after TX_CLK rises (TX_CLK rises every 24 PHY clocks), and all five frames come back nibble for nibble, their FCS checked by `PioEthernet.py decode` in `make sim`. (The earlier checks, on the board top level with the PHY at 120 MHz, were made by `PioLoadTopEthernetTb`, which is retired; `PioLoadTopRMIITb` did the same through the Dock's PHY, and is not built any more because that top is not converted to the chip's clocks yet.) `PioEthernetTest.py` checks the frame tool (FCS, words, the decoder) in `make sim`.

**On the board.** Through the Dock's PHY and a router ([T16](HardwareTests.md#hwT16), with `EthMacRX`): frames from the network received with a good FCS, and a frame sent seen by tcpdump on the laptop. Through our PHY with TD wired to RD ([T19](HardwareTests.md#hwT19)): 120 of 120 frames back unchanged at 120 MHz, 100 of 100 (twice) on the chip's own top at 60 MHz with `EthMacRX` (frames up to 47 bytes), and on 2026-12-20 with `EthMacRXFcs` 100 of 100 frames of 26 to 244 bytes, every FCS checked good on the chip, and 4 of 4 frames with a broken FCS reported bad.

**Limits.** The addresses and what the frames mean are on the host (the FCS is checked on the chip, and the host can check it again for a frame that was not cut). The FIFO holds one record, which the host link drains in about 1 ms; nothing is filtered, so on a busy network the program waits on a full FIFO and loses nibbles: that frame (or two run together) reads FCS bad, and the records stay 64 words. Frames longer than 252 bytes arrive cut. One frame at a time: the next is pushed after the go of the last. The engines run on 30 MHz while the PHY's clocks come from 60 MHz (on the chip and in `ChipFpgaTop` alike), so the programs rely on TX_CLK and RX_CLK through the engines' input synchronisers, which is why the timing above leaves a margin.

</div></details>

<snip src="Fpga/Ethernet/EthMacTX.pio" title="EthMacTX.pio"></snip>

<snip src="Fpga/Ethernet/EthMacRXFcs.pio" title="EthMacRXFcs.pio"></snip>

## What runs in the FPGA and what stays on the host {#hostVsFpga}

None of the protocols runs without the host: every transaction starts with a command or data word from the laptop ([the frame protocol](HostLink.md#protocol)), and the link is 3 Mbaud, about a third of a microsecond a bit and many microseconds a round trip, so the host can never answer inside a protocol's turnaround window. What differs is how much of the protocol the PIO program itself does. This table comes from the header of each program in `Pico/src/PioPrograms` and its tool in `Tools/`.

| Protocol (program) | In the PIO program | Left to the host |
|---|---|---|
| UART (`UartTx`, `UartRx`) | 8N1 framing, bit timing; the receiver drops a byte with a low stop bit and raises IRQ flag 4 + the state machine number | Which bytes to send; what to do with the received bytes. There is no parity. |
| SPI (`SpiCpha0`, `SpiCpha1`) | Clocking, shifting out and in, autopull and autopush of the frame | The chip select ("left to the caller") and what the words mean |
| PS/2 (`Ps2`) | The 11-bit receive frame (start, 8 data, parity, stop), the send handshake with the device's acknowledge, the idle check at start-up | **The odd parity**: the program does not check parity or the stop bit on receive, and the host puts the parity bit in a word it sends |
| I2C (`I2c`) | The 8 data bits and the ACK slot; start, stop and repeated start are 16-bit instructions that the host sends and the engine executes (`out exec, 16`) | The address and data bytes and the start/stop sequence. An unexpected NAK raises IRQ 0 and stops the program, unless the word's `Final` bit allows it. |
| SWD (`Swd`) | A generic shifter: write or read of 1 to 32 bits, one command word per primitive | **Everything about the protocol**: the request packet, its parity, the turnaround, the acknowledge and the data parity. The program cannot branch on the acknowledge, so the host reads it and decides. |
| JTAG (`Jtag`) | A generic shifter: 1 to 16 clocks of TDI and TMS, TDO sampled once per clock | The walk through the TAP state machine (the TMS bits), the IR and DR values, and reading the result |
| USB low speed (`UsbHostNrzi`, `UsbHostRx`) | NRZI coding, bit stuffing, the EOP, the bus reset, and a receiver with a fixed 282 µs window that captures 8 words of raw symbols | **SYNC, the PID byte and its check nibble, the CRC5 and CRC16**, and decoding the answer (NRZI, unstuffing, PID, CRC) from the raw symbols. A bad CRC is therefore rejected by the laptop, not the FPGA. The variant [UsbHostNrziCrc.pio](#usbCrc) computes the CRC16 of a data packet in the engine; the CRC5 of a token is still the host's. |
| 10BASE-T (`EthMacTX`, `EthMacRXFcs`) | Pacing the nibbles to the PHY's TX_CLK and RX_CLK, TX_EN, framing the received nibbles into 64-word records, **the FCS check on receive** (the CRC unit) | **The frame on transmit**: preamble, delimiter, addresses, padding and the FCS; decoding the records on receive. The Manchester coding, link pulses and clock recovery are in the PHY (RTL), not in a program |

Three groups come out of this:

- **The program owns the protocol bits** (UART, SPI, I2C data and ACK slot, PS/2 framing): the host supplies bytes and reads bytes.
- **The program is only a bit shifter** (SWD, JTAG): the host builds the whole protocol, including parity, acknowledge handling and state walking, and every decision that depends on a received value is made on the laptop.
- **The program owns the line coding but not the check values** (USB): the CRC is computed and checked outside the FPGA, except for the CRC16 that `UsbHostNrziCrc.pio` appends to a data packet. The receive side (checking a CRC with the residue) is done for Ethernet (`EthMacRXFcs.pio` checks the FCS), not for USB.

The [CRC and XOR extensions](Engine.md#extensions) are what let a program compute or check a CRC or a parity bit itself. They have been verified against a reference model (`Tools/CrcHwCheck.py`, on the board and in simulation), and two protocol programs use them: `UsbHostNrziCrc.pio` ([T14](HardwareTests.md#hwT14) on the board) computes the CRC16 of every USB data packet it sends, and `EthMacRXFcs.pio` ([T19](HardwareTests.md#hwT19)) checks the CRC-32 FCS of every Ethernet frame it receives. It needed the 64-word memory and [relative jumps](Engine.md#relativeJumps): with the CRC handling added, the transmitter does not fit in 32 words. Not done: the CRC5 of a token (it covers 11 bits, not whole bytes), a USB receiver that checks the CRC (`mov x, status` after the packet, as `EthMacRXFcs.pio` does with `mov y, status`) and rejects a bad packet inside the engine, the PS/2 and SWD parity bits, and the bus reset in the CRC transmitter.

## Adding a program {#addingProgram}

1. Create `Pico/src/PioPrograms/Foo.pio`, with labels on a line of their own. To run on the Pico too it must fit in 32 instructions; the engine takes up to 64 with [relative jumps](Engine.md#relativeJumps), which the Pico does not have.
2. Use it from Rust with `pio_file!` (see `CustomPioUartTx.rs` and [how a program is set up in Rust](PicoFirmware.md#pioSetup)).
3. Load it into the FPGA over the UART with [`Tools/PioLoad.py`](HostTools.md#pioLoad), giving the pin and shift settings the way the Rust `Config` does ([the mapping from `Config` to the FPGA settings](PicoFirmware.md#pioSetup), [the settings of a load frame](HostLink.md#configRegs)).
