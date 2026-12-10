---
title: PIO programs
group: What runs
order: 3
---

{.lead}
Nine programs, each only a handful of PIO instructions. The same files run on the Pico and on the FPGA engine.

{.crumb}
**Level 1 · System.** The workload of the design: [the same program on two targets](Design.md#goals). Each program section explains the protocol first, then the instructions.

## PIO in two minutes {#pioBasics}

A PIO state machine executes one instruction per tick of a divided clock. Each instruction can carry a **delay** (extra idle cycles) and a **side-set** value (pins written in the same cycle). That makes cycle-exact timing trivial: a UART bit is eight cycles, so every instruction's cost plus its delay adds up to eight.

<div class="callout">

**Reading the timing diagrams.** The diagrams on this page are made from the simulation of the engine (`Tools/PioTimingFigures.py`), not drawn by hand. Time runs to the right and one column is one PIO cycle. The **instruction** lane shows what executes: a box is one instruction and as wide as 1 + its delay, and a dashed box is a cycle in which the instruction stalled. A pin changes at the *end* of the cycle in which its instruction executes. Green triangles mark the cycles in which a read or write happens.

</div>

<div class="why"><b class="whyTitle">Why these programs</b>

They stress the engine in different ways. UART needs exact timing from the divider, the FIFO handshake and a framing-error IRQ. SPI shifts in and out at the same time and exists in two clock phases. I2C needs open-drain pins, which the engine gets from the direction bit, instructions injected through the FIFO with `out exec`, clock stretching and an acknowledge check. PS/2 has a clock the device generates, so the program follows edges instead of keeping time, and it receives and sends in one polling loop. SWD changes the direction of one pin in the middle of a transaction and is built from two primitives, with the protocol decisions made on the host. JTAG is the plainest bit shifter of all (one primitive, four wires), and USB low speed asks for the opposite of a UART: a 1.5 Mbps differential pair whose symbols, NRZI coding and bit stuffing are built on the host, while the program only puts symbols on the pins and samples the answer.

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

<include src="Site/Src/Figures/UartTxTiming.html"></include>

<details class="detail" data-level="1"><summary>Cycle accounting</summary><div class="detailBody">

1. `pull block` stalls with the line high until a word arrives in the TX FIFO.
2. `set pins, 0 [6]` drives the start bit low. It costs 1 cycle plus 6 delay = 7 cycles.
3. `set x, 7` takes the 8th cycle of the start bit and loads the bit counter. It does not touch the pin, so the line stays low.
4. `out pins, 1 [6]` shifts the next OSR bit (LSB first) to the pin for 7 cycles, then `jmp x--` adds the 8th. The loop runs 8 times (X = 7 down to 0).
5. `set pins, 1 [6]` drives the stop bit for 7 cycles. The 8th comes from the next `pull` after the wrap, so back-to-back bytes keep exact timing.

The clock divider is `sysclk / (8 * baud)`. At 27 MHz and 115200 baud this is 29.296875 = 29 + 76/256, exact in the 16.8 fixed point format.

A longer cycle-by-cycle explanation with a timing table lives in `Pico/Docs/PioUartExplained.md`.

</div></details>

<snip src="Pico/src/PioPrograms/UartTx.pio" title="UartTx.pio"></snip>

## UartRx.pio: UART receiver <span class="tag">8N1, framing-error IRQ</span> {#uartRx}

Waits for the start bit, jumps to the middle of bit 0, samples one bit per {{uartRx.bitCycles}} cycles, then checks the stop bit. A low stop bit raises IRQ flag `4 + SM` and the byte is dropped.

<include src="Site/Src/Figures/UartRxTiming.html"></include>

<details class="detail" data-level="1"><summary>Why 11 cycles to the first sample?</summary><div class="detailBody">

Let cycle 0 be the cycle in which `wait 0 pin 0` first sees the line low (the two-flop synchroniser makes that two clocks after the edge; the diagram above uses divider 1, where that is two whole cycles, but at a real baud divider it is a small fraction of one). `set x, 7 [10]` takes 1 + 10 = {{uartRx.setLength}} cycles. The first `in pins, 1` therefore runs at cycle {{uartRx.firstSample}}, which is **{{uartRx.firstSampleBits}} bit times** after the engine saw the edge: the middle of data bit 0. Each following `in` (1 cycle) plus `jmp x-- bitLoop [6]` (7 cycles) takes {{uartRx.bitCycles}} cycles, so every sample sits mid-bit. Sampling in the middle tolerates a clock mismatch of several percent.

After the 8th bit, `jmp pin goodStop` checks the stop bit through the jmp pin. On a framing error `irq 4 rel` sets a sticky flag, `wait 1 pin 0` waits for the line to go idle and the program restarts without pushing. `jmp pin` runs at cycle {{uartRx.stopCheck}}, {{uartRx.stopCheckBits}} bit times in (the middle of the stop bit). `push` on the good path has no delay, so the next `wait 0 pin 0` is already armed even if the sender's clock is slightly fast.

With shift right, the received byte ends in ISR bits 31:24: software reads the RX word and shifts it right by 24. See `Pico/Docs/PioUartRxExplained.md`.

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

<include src="Site/Src/Figures/SpiMode0Timing.html"></include>

<include src="Site/Src/Figures/SpiMode1Timing.html"></include>

<snip src="Pico/src/PioPrograms/SpiCpha0.pio" title="SpiCpha0.pio"></snip>

<snip src="Pico/src/PioPrograms/SpiCpha1.pio" title="SpiCpha1.pio"></snip>

<details class="detail" data-level="1"><summary>Pin mapping and why mode 1 uses <code>mov pins</code></summary><div class="detailBody">

MOSI is the OUT pin, SCK the side-set pin, MISO the IN pin. In mode 1 the MOSI bit must be presented in the same cycle as the rising SCK edge. `out pins` cannot also carry the side-set in a way that fits three instructions, so the bit is first read into X (`out x, 1 side 0`, which is the stall point on an empty FIFO) and then written with `mov pins, x side 1 [1]`, which uses the OUT pin mapping. `in pins, 1 side 0` then lowers SCK and samples MISO. The FPGA test `PioSpiTest` runs both modes at dividers 2 and 4 against `SpiSlaveModel`.

At divider 1, MISO is read one bit late because of the engine's 2-flop input synchroniser. Silicon has the same latency, so use a divider of 2 or more.

</div></details>

## I2c.pio: I2C master {#i2c}

This is the Pico SDK's `pio_i2c` program plus a one-instruction start-up stub. It is driven by 16-bit records pushed through the TX FIFO. Starts, stops and repeated starts are not hard-wired: the host sends instruction words that the program runs with `out exec`.

<include src="Site/Src/Figures/I2cOverviewTiming.html"></include>

<include src="Site/Src/Figures/I2cBitTiming.html"></include>

### Record format {#i2cWord}

<table class="bytes">
<tr><th>Bits</th><td>15:10</td><td>9</td><td>8:1</td><td>0</td></tr>
<tr><th>Field</th><td>Instr</td><td>Final</td><td>Data</td><td>NAK</td></tr>
</table>

- **Instr = n > 0:** no data. The next n + 1 FIFO words are 16-bit PIO instructions executed with their own delay and side-set.
- **Instr = 0:** send the 8 data bits MSB first, then the ACK slot. **NAK** = 1 releases SDA in the ACK slot (reads); **Final** makes a NAK acceptable. Without it, a NAK raises IRQ 0 and the program stops.

<details class="detail" data-level="1"><summary>Pin conventions and the open-drain trick</summary><div class="detailBody">

SDA is the OUT, SET, IN and JMP pin and SCL is SDA + 1 (side-set pin, and IN pin 1 for clock stretching). The pad output enables are inverted (`--oeInvert 3`) and the output levels held at 0: a pin *direction* of 1 releases the line (the pull-up takes it high) and 0 pulls it low. All writes therefore use `out pindirs`, `set pindirs` and side-set with `pindirs`. See [PioPads](TopLevel.md#pioPads) for the inversion in hardware.

Timing is {{i2c.bitCycles}} PIO cycles per data bit and per ACK slot. The first bit of the next byte follows the ACK's SCL rise after {{i2c.ackGapCycles}} cycles, because the program has to unpack the next record first. `wait 1 pin, 1` after every SCL rise waits for a slave that holds SCL low (clock stretching). The final instruction of each byte, `jmp pin do_nack side 0`, tests SDA while SCL falls.

Address 0 holds `jmp entry_point`, because the program counter starts at 0 while the wrapped loop begins later.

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

PS/2 is two open-drain lines with pull-ups, CLK and DATA. The **device** (keyboard or mouse) generates the clock, so the host program is driven by the clock's edges, not by its own timing. It uses the same pad setup as I2C (inverted output enables, both directions starting at 1 = released), with CLK on pad 0 and DATA on pad 1. One PIO cycle is 1 µs (`--clkDiv 27` at 27 MHz).

<div class="why"><b class="whyTitle">Why one polling program for both directions</b>

There is one state machine, so receive and send share a 32-word program. With CLK idle high it looks at the TX FIFO (`pull noblock` copies X, which is 0, when the FIFO is empty, then `mov x, osr` and `jmp !x`); with CLK low it takes a frame. A clock that goes low is noticed within about 6 PIO cycles, well inside the 20 µs that the first bit's data stays valid.

</div>

- **Receive:** 11 bits (start, 8 data LSB first, odd parity, stop), each sampled while CLK is low (`wait 0 gpio 0`, `in pins, 1`, `wait 1 gpio 0`). The frame is pushed as one word, so it sits in bits 31:21. The program does not check parity or the stop bit; `PioPs2.py` does.
- **Send:** the host pushes one word (bits 0..7 data, bit 8 odd parity, bit 9 = 1 for the stop bit). The program holds CLK low, pulls DATA low while it releases CLK, puts each bit on DATA (`out pindirs, 1`: 1 releases, 0 pulls low) as the device clocks it, waits for the device's acknowledge and pushes `0xFFFFFFFF`. A received frame can never be `0xFFFFFFFF` (its low 21 bits are zero), so the host can tell the marker from a device frame.
- **Start-up:** the program first waits for 64 µs of continuous idle clock, longer than the high phase of a bit, so it joins a frame boundary and not the middle of a frame. It does no further re-synchronisation: a spurious clock pulse shifts every later frame, and a reload is the recovery.

<include src="Site/Src/Figures/Ps2SendTiming.html"></include>

<details class="detail" data-level="1"><summary>Numbers and the 5 V warning</summary><div class="detailBody">

The simulated keyboard clocks at {{ps2.clockPeriodUs}} µs per bit (12.5 kHz) and sees CLK held low for {{ps2.inhibitUs}} µs before the request to send; the spec asks for at least 100 µs. PS/2 is normally 5 V, but the FPGA pads are 3.3 V and **not** 5 V tolerant: use a 3.3 V device or level shifting, and never pull the lines up to 5 V.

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

A transaction is request, turnaround, a 3-bit acknowledge, then data only if the target said OK. The program cannot branch on the acknowledge without growing, so the host does it: one exchange sends the request and reads the turnaround and acknowledge (`READ 4`), and only after OK a second exchange moves the data. WAIT is retried by the host. That costs two round trips on the 115200-baud link per register access (about 7 ms each), which is slow but keeps the program tiny and lets `PioSwd.py` build the line reset, the JTAG-to-SWD sequence, the RP2040 multidrop TARGETSEL and the RP2350's dormant wake-up without changing the bitstream or the program.

</div>

The pads are push-pull (no output-enable inversion). SWCLK is the side-set pin (pad 0), SWDIO the OUT, SET and IN pin (pad 1). A bit takes {{swd.bitCycles}} PIO cycles, so `--clkDiv 2` at 27 MHz gives a {{swd.clockMHz}} MHz SWCLK.

<include src="Site/Src/Figures/SwdRequestTiming.html"></include>

<details class="detail" data-level="1"><summary>SwdCapture.pio: a logic analyser for the same bus (Pico only)</summary><div class="detailBody">

`SwdCapture.pio` runs on the Pico, not the FPGA. It waits for the falling edge of SWCLK, lets the line settle for about 90 ns and samples SWDIO once per SWCLK cycle, 32 samples per word (autopush 32). The firmware `SwdCapture.rs` sends the words as text over USB and `Tools/SwdCapture.py` decodes the traffic. The design doc (10.10) describes how this found the real bug in the first board runs: eight idle zeros between the line reset and the select sequence, which keeps a Cortex-M debug port in JTAG mode.

</div></details>

<snip src="Pico/src/PioPrograms/Swd.pio" title="Swd.pio"></snip>

<snip src="Pico/src/PioPrograms/SwdCapture.pio" title="SwdCapture.pio"></snip>

## Jtag.pio: JTAG master <span class="tag">one primitive, the TAP walk is on the host</span> {#jtag}

JTAG (IEEE 1149.1) is a synchronous four-wire protocol: TCK, TMS and TDI from the host and TDO from the target. Every operation, the reset, a walk through the 16-state TAP controller and the scan of an instruction or data register, is a sequence of TMS values with TDI data, so the program has one primitive (8 words) and the protocol lives in `Tools/PioJtag.py`. A primitive is two TX words and one RX word:

<table class="bytes">
<tr><th>Command word</th><td>bits 4:0</td></tr>
<tr><th>Field</th><td>n − 1 (1 to 16 clocks)</td></tr>
</table>

- The **data word** holds one bit pair per clock, first clock in the low bits: bit 2k is TDI and bit 2k + 1 is TMS for clock k (`out pins, 2` with TDI and TMS as the two OUT pins).
- The **RX word** has TDO sampled at every clock, the first sample at bit 32 − n.

TCK is the side-set pin (pad 0), TDI and TMS the OUT pins (pads 1 and 2), TDO the IN pin (pad 3); the pads are push-pull. A clock takes {{jtag.bitCycles}} PIO cycles, so `--clkDiv 2` at 27 MHz gives a {{jtag.clockMHz}} MHz TCK. TDI and TMS change while TCK goes low and the target samples them on the rising edge; TDO is read just before the rising edge, as OpenOCD does, so a target that changes TDO on the falling edge, as the standard says, has settled.

<include src="Site/Src/Figures/JtagScanTiming.html"></include>

<details class="detail" data-level="1"><summary>What PioJtag.py builds from the primitive</summary><div class="detailBody">

Test-Logic-Reset is five clocks of TMS high, then one low for Run-Test/Idle. A **scan** from Run-Test/Idle is TMS 1, (1 for the instruction register), 0, 0 to reach Shift, the bits with TMS high on the last one, then 1, 0 through Update back to Idle, which is what the figure shows. The first TDO sample that counts is the first clock in Shift. A long scan is cut into primitives of 16 clocks and frames of four primitives. `PioJtag.py idcode`, `ir <value> <bits>`, `dr <value> <bits>` and `swd-to-jtag` run it from a laptop.

The testbench `PioJtagTb` uses `JtagTapModel.h`: the full TAP state machine, a 4-bit instruction register that captures `0001`, IDCODE `1BA00477`, a 32-bit scratch register and BYPASS. On the board (T9) the target is an Arduino Due's debug port or the Pico, which emulates a TAP (`JtagTapPio`) with `JtagTap.pio`, the target-side program: it puts TDO on the pin at every falling edge of TCK and hands TDI and TMS to the CPU at every rising edge.

</div></details>

<snip src="Pico/src/PioPrograms/Jtag.pio" title="Jtag.pio"></snip>

<snip src="Pico/src/PioPrograms/JtagTap.pio" title="JtagTap.pio (the Pico's TAP emulator, Pico only)"></snip>

## UsbHost.pio: USB low-speed host <span class="tag">a symbol shifter, packets are built on the host</span> {#usb}

Low-speed USB is 1.5 Mbps on a differential pair. The idle state is J (D+ low, D- high), the other symbol is K, and SE0 (both low) makes the EOP and the bus reset. A bit is exactly {{usb.bitCycles}} cycles of the 27 MHz engine clock (divider 1). The program (31 words, one state machine) only puts symbols on the pins and samples the answer; SYNC, the NRZI coding, bit stuffing, CRC5, CRC16 and the transactions are built by `Tools/PioUsb.py`.

- D+ is pad 1 and D- pad 2 (the OUT, SET and IN pins; D+ is also the JMP pin), so a symbol is two bits: bit 0 = D+, bit 1 = D-. J is `10`, K `01`, SE0 `00`. The pins are driven only while sending, so the pull-downs and the device's pull-up hold the idle state.
- The **command word**: bits 3:0 = data words to send (up to 15), 7:4 = words to receive afterwards, 31:8 = the time-out for the start of the answer, in steps of 2 cycles. A data word is 16 symbols, first symbol in bits 1:0.
- The **receiver** waits for D+ to go high (the K that starts the device's SYNC), samples every {{usb.bitCycles}} cycles and pushes words of 16 symbols. On a time-out it pushes one word of all ones, which a device cannot send.

<include src="Site/Src/Figures/UsbTokenTiming.html"></include>

<div class="why"><b class="whyTitle">Why the padding is in front of the packet</b>

A word is always sent whole, so a packet of 35 symbols goes out in three words of 16. The 13 spare symbols are idle J *before* the packet: the EOP then ends on the end of the last word and the program releases the bus at once. Padding behind the EOP would keep the host driving J while the device starts to answer.

</div>

<include src="Site/Src/Figures/UsbAnswerTiming.html"></include>

<details class="detail" data-level="1"><summary>Limits, stated plainly</summary><div class="detailBody">

A primitive sends up to 15 data words (240 symbols), and the engine's FIFOs (512 words) and a data frame (64 words) are larger, so a SETUP or OUT token and its data packet go out back to back, 8 idle symbols apart, and the device's answer is received by the same primitive. The host's ACK after a data packet from the device is a primitive of its own, milliseconds later: the Pico's emulated device accepts that, a real low-speed device would resend its data. The host waits 250 µs for an answer to start (a real host about 24 µs) and tries a transaction up to three times. The receiver samples at a fixed rate from the start of SYNC, so a device clock more than about 1 % off drifts out of the bit over a long packet; a crystal clock, like the Pico's, is fine.

</div></details>

<details class="detail" data-level="1"><summary>The device side: UsbDevice.pio on the Pico, and the models</summary><div class="detailBody">

The Pico's own USB controller is full speed only, so it cannot be a low-speed device. `UsbDevice.pio` uses two state machines on D+ and D- with the clock divided by 4 (25 cycles a bit): a receiver that samples a window of 256 symbols after each K and a transmitter; the protocol runs on core 1 (`UsbDeviceCore.rs`). In simulation the device is `UsbDeviceModel.h`, a C++ twin of `Tools/UsbDeviceModel.py` and of the Rust core, and `PioUsbTb` compares every RX word with the Python model's prediction. The board test is T11.

</div></details>

<snip src="Pico/src/PioPrograms/UsbHost.pio" title="UsbHost.pio"></snip>

<snip src="Pico/src/PioPrograms/UsbDevice.pio" title="UsbDevice.pio (the Pico's device emulator, Pico only)"></snip>
