---
title: UART host link
group: Hardware, top down
order: 6
---

{.lead}
The host link turns the FPGA into two generic PIO engines that a laptop controls over one USB serial port at 8N1: 3 Mbaud on the chip and on `ChipFpgaTop`, and 115200, the default of the `BAUD` parameter, in the benches that do not set it. No protocol is built in: the laptop loads a program and its settings, feeds data and reads results.

{.crumb}
**Level 2 · FPGA top, one box.** Part of [PioLoadCore](TopLevel.md#pioLoadCore), which is part of the [board top level](TopLevel.md). Opens into one module (level 4) per section below, in the order a byte travels.

## Which pins carry what {#hostPins}

The host link uses both UART pins of the BL702 USB-serial bridge on the Dock. They are independent lines (UART is full duplex):

| Pin | Direction | Carries |
|---|---|---|
| `uartRx` (T13) | host to FPGA | load frames (`01`, `11`), data frames (`02`, `12`) and IRQ frames (`03`, `13`), decoded by `HostUartRx` |
| `uartTx` (M11) | FPGA to host | acknowledgements (`81`, `91`) and RX data frames (`82`, `92`), sent by `HostUartTx` |

Loading alone would work over `uartRx` only. `uartTx` is needed for the load status, the error codes, and the words the program receives (for SPI, the bytes read on MISO). The protocol signals themselves (for SPI: MOSI, SCK, MISO) are on the PMOD J5 pads ([pins](TopLevel.md#pioLoadTop)), not on the UART. In the [T7](HardwareTests.md#hwT7) loopback the bytes go in over `uartRx`, out on MOSI, back in on MISO, and return to the laptop over `uartTx`.

## The frame protocol {#protocol}

The constants of this format (magic bytes, types, header size, status codes) are in one SystemVerilog package, [HostProtocolPkg](Interfaces.md#hostProtocolPkg), and in `Tools/PioFrame.py` on the Python side.

Every message, in either direction, is a **frame**: two magic bytes, a type, a length, a payload and a checksum.

<div class="why"><b class="whyTitle">Why frames, and why this shape</b>

A bare byte stream cannot tell a program from data, and cannot tell a complete message from a half-sent one. The two magic bytes let the receiver find a frame start again after noise (a repeated `A5` keeps it in sync). The type says who consumes the payload. The length bounds the payload. The checksum, which makes the sum of every byte from the type on equal 0, is cheap to keep as a running sum in hardware, and it is what lets a load be accepted or rejected as a whole.

</div>

<table class="bytes">
<tr><th>Byte</th><td>0</td><td>1</td><td>2</td><td>3</td><td>4 …</td><td>last</td></tr>
<tr><th>Field</th><td>A5</td><td>5A</td><td>type</td><td>len</td><td>payload</td><td>checksum</td></tr>
</table>

The checksum makes the sum of every byte from the type through the checksum equal 0 modulo 256.

| Type | Direction | Meaning | Payload |
|---|---|---|---|
| `01` (`11` engine 1) | host → FPGA | Load a program, written from address 0 | `len` = 1..64 instruction words. 43 [settings bytes](#configRegs), then 2 bytes (little endian) per word |
| `02` (`12`) | host → FPGA | Push data to the TX FIFO | `len` = 1..64 words, 4 bytes each, little endian |
| `03` (`13`) | host → FPGA | Set IRQ flags ([shared](TopLevel.md#sharedIrq) by the engines) | `len` = 1: one word, its low byte the flags to set (bit n = flag n), the other three bytes 0 |
| `81` (`91`) | FPGA → host | Acknowledgement, one per host frame | `len` = 1: the status code |
| `82` (`92`) | FPGA → host | Words the engine pushed to its RX FIFO | `len` = n = 1..64 words (on the ASIC 1..16 from an engine that is not joined, its RX FIFO's depth; 1..64 with `joinRx`), 4 bytes each, little endian |

The FPGA accepts up to 64 program words (its program memory). More than 32 words, the size of the program memory on silicon, only make sense with [relative jumps](Engine.md#relativeJumps), and `PioFrame.py` refuses a longer program that is not assembled with them. The 64-word limit of a data frame is the `MAX_FRAME_WORDS` parameter of `PioLoadCore`.

An IRQ frame sets the flags in the clock its checksum is found good, whether or not an engine runs, and is acknowledged with status 0 by the engine its type names (the flags are the same for both). It is how the host starts something whose data is already waiting: the link is far slower than most protocols, so a program can take all its data first and then `wait 1 irq n` for the host's go. The 10BASE-T transmitter (`Fpga/Ethernet/EthMacTX.pio`, `Tools/PioEthernet.py`) works this way: a frame goes on the line at 10 Mb/s only once all of its words are in the TX FIFO. The host cannot clear a flag; a program that waits for one clears it first when an old one could be left set.

The protocol is stop-and-wait: send a frame, read its acknowledgement, then send the next. An RX data frame carries whatever is in the RX FIFO when it starts (at most 64 words; on the ASIC 16 unless the engine is joined), so one output of the program can arrive split over several frames; the host counts words, not frames.

### Two engines on one link {#twoEngines}

`PioLoadCore` holds two engines (`PioSlice`, each with its own program memory, settings, TX and RX FIFOs and one state machine) behind the one serial link, so a transmitter and a receiver can run at the same time (full duplex), or two different protocols. The type byte of a frame says which engine it is for: engine 0 uses `01`, `02` and `03`, exactly as when there was one engine, so every existing tool, script and frame is unchanged; engine 1 adds `10h` (`11`, `12`, `13`), and the answers carry the same tag (`81` and `82` from engine 0, `91` and `92` from engine 1).

- Acknowledgements of the two engines never mix: each frame is acknowledged by the engine it was sent to. A frame that fails (bad checksum, bad length, timeout) is reported to the engine its type byte named and stops only that engine. A bad type byte names no engine and is reported by engine 0.
- RX data frames alternate between the engines when both have words.
- Both engines share the one link (the baud rate is the parameter `BAUD` of `PioLoadCore`, 115200 by default). The chip's `BAUD` is 3 Mbaud (10 clocks a bit at its 30 MHz core clock), and the FPGA build, `ChipFpgaTop`, is the same top, so the tools default to 3 Mbaud (`PIO_BAUD` overrides it). The earlier board results at 3 Mbaud ([board results](HardwareTests.md#hwFastUart)) are from the 27 MHz `PioLoadTop` build (9 clocks a bit, exact). On `ChipFpgaTop` (10 clocks a bit at 30 MHz, exact) every board test of 2026-12-19 ran over this link at 3 Mbaud and passed.
- They also share the pads and the IRQ flags, as the state machines of a Pico do ([pads](TopLevel.md#sharedPads), [IRQ flags](TopLevel.md#sharedIrq)).

<figure class="diagram">
<include src="docs/Site/Diagrams/HostSession.svg"></include>
<figcaption>A typical session. Every host frame is acknowledged, and an acknowledgement always goes out before RX data.</figcaption>
</figure>

<include src="docs/Site/Figures/SessionTiming.html"></include>

<details class="detail" data-level="1"><summary>Status codes</summary><div class="detailBody">

| Code | Meaning | Reported by |
|---|---|---|
| 0 | ok | — |
| 1 | bad checksum | FrameParser |
| 2 | bad frame type | FrameParser |
| 3 | bad length | FrameParser |
| 4 | timeout (a frame stalled for 10 ms) | FrameParser |
| 5 | engine not running | DataPush |
| 6 | TX FIFO cannot take the whole frame | DataPush |

</div></details>

<details class="detail" data-level="1"><summary>A frame on the wire: loading a one-word program</summary><div class="detailBody">

The load frame for a program of N words has `len = N` and a payload of 43 + 2N bytes: `A5 5A 01 N cfg[0..42] word0.lo word0.hi ... checksum`. The FPGA answers `A5 5A 81 01 status checksum`. Any received data follows as `A5 5A 82 n ...`. For engine 1 the type bytes are `11`, `91` and `92`.

</div></details>

<details class="detail" data-level="1"><summary>How the status reaches the host</summary><div class="detailBody">

Each acknowledgement is the 6-byte frame `A5 5A 81 01 status checksum` (`91` for engine 1), sent on `uartTx`.

1. `FrameParser` checks the checksum, the type and the length of every host frame. `ProgramLoader` checks that a load frame fits the program RAM. `DataPush` reports 5 (engine not running) and 6 (TX FIFO full). A stalled frame gives 4.
2. When a frame ends, good or bad, the module that handled it raises `ackValid` with the 3-bit `ackStatus`.
3. `HostResponder` builds the frame and hands the bytes to `HostUartTx`. An acknowledgement always goes out before any RX data frame, so data never overtakes it. `HostResponder` can hold one extra acknowledgement, so a host that waits for each one never loses one.
4. On the laptop `Tools/PioLink.py` reads the frame, checks its checksum and returns the status. It raises an error if no acknowledgement arrives or if another frame type comes first.

**Knowing that a load is complete.** Status 0 in the acknowledgement of a load frame means the checksum was good, the program and settings are in place, and the engine has been restarted (led2 lit). Any other status means the load was rejected: the engine stays stopped and led3 lights until the next good load ([LEDs](TopLevel.md#pioLoadTop)). `Tools/PioLoad.py` waits for the acknowledgement and prints the status.

</div></details>

## Module chain {#dataFlow}

<figure class="diagram">
<include src="docs/Site/Diagrams/HostByteFlow.svg"></include>
<figcaption>How a byte travels. Frames flow right through the parser into the loader or data push. Replies come back from the engine's RX FIFO and from the acknowledgement requests.</figcaption>
</figure>

## HostUartRx <span class="tag">byte receiver</span> {#hostUartRx}

A plain-RTL 8N1 UART receiver (not PIO, so it works before any program is loaded). It synchronises the line, requires the start bit to still be low half a bit later (glitch filter), samples each bit at its centre, and pulses `bytes.valid` for one clock. A low stop bit raises `frameError` instead and the receiver waits for the line to go high again, so a break condition gives one error and not a stream of bytes.

<div class="why"><b class="whyTitle">Why plain RTL, and why so defensive</b>

The host link is the only way in. A PIO UART would need a program already loaded, so the link that loads the first program cannot be one. And because a break or a glitch on the line is the first thing a faulty cable produces, the receiver turns it into one reported error instead of a stream of bad bytes.

</div>

The sections below follow this chain, in the order a byte travels: receive, parse, consume, reply.

<figure class="diagram">
<include src="docs/Site/Diagrams/HostUartRxStates.svg"></include>
<figcaption><code>HostUartRx</code> state machine. Orange paths are the error exits.</figcaption>
</figure>

<include src="docs/Site/Figures/HostUartRxTiming.html"></include>

<details class="detail" data-level="1"><summary>State machine</summary><div class="detailBody">

| State | Does |
|---|---|
| `ST_IDLE` | Waits for the synchronised line to go low; loads a counter of half a bit |
| `ST_START` | Half a bit later checks the line is still low (else glitch, back to idle) |
| `ST_DATA` | Every `CLKS_PER_BIT` clocks shifts the sampled line into `shift` from the top (LSB first), 8 times |
| `ST_STOP` | Stop bit high: emit the byte. Low: `frameError` |
| `ST_WAIT_HIGH` | After a framing error, wait until the line is idle |

`CLKS_PER_BIT = (CLK_HZ + BAUD/2) / BAUD = {{hostRx.clocksPerBit}}` at 30 MHz / 115200 (0.16 % off), the figure's bench; the chip's 3 Mbaud gives 10, exact. The testbench checks senders 3 % slow and 3 % fast.

</div></details>

<snip from="^module" src="src/Pio/HostUartRx.sv" title="Source"></snip>

## HostUartTx <span class="tag">byte transmitter</span> {#hostUartTx}

The mirror image with `valid`/`ready`: `ready` is high when idle and drops for the ten bit times (start, 8 data, stop) it takes to send a byte. A 9-bit shift register holds data plus stop bit, and `periodsLeft` counts the remaining bit times.

<div class="why"><b class="whyTitle">Why valid/ready</b>

The transmitter is busy for ten bit times per byte. `ready` lets `HostResponder` simply hold its byte until the line is free, so no buffer is needed between them.

</div>

<figure class="diagram">
<include src="docs/Site/Diagrams/HostUartTxStates.svg"></include>
<figcaption><code>HostUartTx</code> has two states, told apart by <code>periodsLeft</code>. <code>ready</code> is high only in the first.</figcaption>
</figure>

<figure class="diagram">
<include src="docs/Site/Diagrams/UartTxByteA5.svg"></include>
<figcaption>Sending <code>A5</code>: a start bit, the data LSB first, and a stop bit, ten bit times in all. <code>periodsLeft</code> counts down 10 … 1 and <code>ready</code> stays low until it reaches 0. The next byte can start in the clock after.</figcaption>
</figure>

<snip from="^module" src="src/Pio/HostUartTx.sv" title="Source"></snip>

## FrameParser {#frameParser}

Finds frames in the byte stream and hands out their pieces as pulses ([FrameIf](Interfaces.md#frameIf)). It always accepts bytes and does not buffer the frame: payload bytes go straight to the consumers, which hold them until `endOk`.

<div class="why"><b class="whyTitle">Why it does not buffer the frame</b>

The largest load frame carries 171 payload bytes (43 settings bytes plus 64 words of 2 bytes). Instead of storing them, the parser announces each byte to the consumers, and the checksum at the end decides whether the frame counts. `ProgramLoader` can write straight away because the engine is stopped. `DataPush` must not give a running engine the words of a frame that may turn out to be bad, so its words wait in the staged TX FIFO until the checksum is in.

</div>

<figure class="diagram">
<include src="docs/Site/Diagrams/FrameParserStates.svg"></include>
<figcaption><code>FrameParser</code> state machine. Orange paths are the error exits. Every frame ends in <code>ST_MAGIC0</code>.</figcaption>
</figure>

<details class="detail" data-level="1"><summary>States and error handling</summary><div class="detailBody">

1. `ST_MAGIC0`/`ST_MAGIC1`: hunt for `A5 5A`. A repeated `A5` keeps it in sync (so `A5 A5 5A` still works), and noise is ignored.
2. `ST_TYPE`: `01`, `02` or `03` (or `11`, `12`, `13` for engine 1, which sets `frame.engine`) pulses `frameStart`. Anything else ends the frame with status 2.
3. `ST_LEN`: the length must be at least 1 and at most `MAX_LOAD_WORDS` (load: the program memory, 64), `MAX_DATA_WORDS` (data: `MAX_FRAME_WORDS`, 64) or 1 (IRQ). Else status 3. The payload size becomes `43 + 2*len` or `4*len`.
4. `ST_PAYLOAD`: each byte is announced with `payloadValid` and its index.
5. `ST_SUM`: the running sum must be 0: `endOk`, else `endBad` with status 1.

A frame that stalls for `TIMEOUT_CLKS` (300 000 clocks = 10 ms at 30 MHz) is abandoned with status 4. The timeout counter restarts on every byte.

</div></details>

<snip from="^module" src="src/Pio/FrameParser.sv" title="Source"></snip>

## ProgramLoader {#programLoader}

Consumes load frames (each engine's `PioSlice` has its own and sees only the frames addressed to it). The first 43 payload bytes are written to `PioConfigRegs` through a `WritePortIf`; each following pair of bytes is assembled into a 16-bit word and written to program RAM. The engine's `run` flag follows the frame: it drops when a load frame starts and returns only when the checksum is good, so a corrupt or truncated frame leaves the engine stopped. Words are written as they arrive, which is safe because the engine is stopped. Words after the end of the program keep their old contents.

<div class="why"><b class="whyTitle">Why the engine stops first</b>

Stopping the engine when the type byte arrives, and restarting it only on a good checksum, means a corrupt or truncated load can never leave a half-written program running. It also makes writing words as they arrive safe.

</div>

<snip from="^module" src="src/Pio/ProgramLoader.sv" title="Source"></snip>

## PioConfigRegs: the 43 settings bytes {#configRegs}

One byte-wide register file per engine that drives the four configuration interfaces (`PioProgramCfgIf`, `PioClockCfgIf`, `PioPinCfgIf`, `PioShiftCfgIf`). Reset values are the RP2040 defaults (wrap 0..31, shift right, divide 1).

<div class="why"><b class="whyTitle">Why the reset values are the RP2040 defaults</b>

A load that does not set a field then behaves like a freshly configured Pico state machine, so settings only have to be listed where a program differs from the default.

</div>

| Byte | Setting | Byte | Setting |
|---|---|---|---|
| 0 | wrapBottom | 13 | shift flags: [0] inShiftRight, [1] outShiftRight, [2] autoPush, [3] autoPull, [4] joinRx (the RX FIFO in the TX FIFO's memory) |
| 1 | wrapTop | 14 | pushThresh (0 = 32) |
| 2 | side-set: [2:0] count (includes the enable bit when optional), [3] optional, [4] pindirs, [5] relativeJumps ([relative jumps](Engine.md#relativeJumps)) | 15 | pullThresh (0 = 32) |
| 3–4 | clkDivInt (low, high) | 16–19 | pinsOutInit (little endian) |
| 5 | clkDivFrac | 20–23 | pinsDirInit (little endian) |
| 6 | inBase | 24 | status: [0] statusSel (low bit), [4:1] statusN, [5] statusSel (high bit) |
| 7 | outBase | 25 | padOeInvert: bit n inverts the output enable of pad n (open drain, see [I2c.pio](PioPrograms.md#i2c) and [PioPads](TopLevel.md#pioPads)) |
| 8 | outCount | 9–12 | setBase, setCount, sideBase, jmpPin |

Bytes 26 to 42 are the settings of the [CRC unit](Engine.md#extensions): byte 26 = [5] reflected, [6] feedIn, [7] feedOut; bytes 27–30 crcPoly, 31–34 crcInit, 35–38 crcXorOut, 39–42 crcResidue, all little endian, in the unit's own domain (`PioLoad.py` converts them from the numbers a CRC catalogue gives).

<snip from="^module" src="src/Pio/PioConfigRegs.sv" title="Source"></snip>

## DataPush {#dataPush}

Consumes data frames. Each word goes into the TX FIFO as soon as its fourth byte arrives, but that FIFO is *staged* ([PioFifo](Engine.md#fifo)): the words wait in its memory, out of the engine's sight, until the checksum is good. Then `commit` hands the whole frame to the engine in one clock. A frame is refused *whole* (its waiting words are dropped) when the engine is not running (status 5) or a word found the FIFO full (status 6), and a frame the parser rejects (checksum, length, time-out) drops its words too. `done` pulses with the result the clock after the frame ends, and becomes the acknowledgement. There is no frame buffer: the FIFO's own memory holds the frame, which is what lets the ASIC take 64-word frames (a 64-word buffer per engine would be 2,048 flops each).

<div class="why"><b class="whyTitle">Why a frame is refused whole</b>

If part of a frame could be pushed, the host would not know which words arrived and a retry would duplicate them. Refusing the whole frame (status 5 or 6) leaves the FIFO untouched, so the host resends the same chunk. Tools that move long transactions rely on this.

</div>

<snip from="^module" src="src/Pio/DataPush.sv" title="Source"></snip>

## HostResponder {#hostResponder}

Builds the frames sent to the host. An acknowledgement (`A5 5A 81 01 status sum`) goes out for every host frame and always before data. Data frames carry the words in the RX FIFO when the frame starts (at most `MAX_WORDS`, 64 in `PioLoadCore`), popping them as they are sent; when both engines have words the frames alternate between them, tagged `82` or `92`. One acknowledgement can wait while another is sent, so a host that waits for each acknowledgement never loses one.

<div class="why"><b class="whyTitle">Why acknowledgements come first</b>

The host needs the outcome of the frame it just sent before it sends the next one. Letting an acknowledgement overtake RX data, and keeping one acknowledgement pending while another is on the wire, means a host that waits for each acknowledgement never loses one.

</div>

<figure class="diagram">
<include src="docs/Site/Diagrams/HostResponderStates.svg"></include>
<figcaption><code>HostResponder</code> state machine. Every state that sends a byte moves on only when <code>HostUartTx</code> accepts it.</figcaption>
</figure>

<details class="detail" data-level="1"><summary>States</summary><div class="detailBody">

| State | Does |
|---|---|
| `ST_IDLE` | Acknowledgements win over data; otherwise starts a data frame when the RX FIFO is non-empty |
| `ST_ACK` | Sends 6 bytes with the checksum computed on the fly |
| `ST_HDR` | Sends `A5 5A 82 n` |
| `ST_LOAD` | One clock: `rx.rdEn` pops a word into `wordReg` |
| `ST_WORD` | Sends its 4 bytes, little endian, adding to the checksum |
| `ST_SUM` | Sends the checksum byte, `0 - sum` |

</div></details>

<snip from="^module" src="src/Pio/HostResponder.sv" title="Source"></snip>

## The host tools that drive the link {#hostToolsLink}

The laptop side is Python with pyserial for the serial port; the [host tools page](HostTools.md) describes each one.

- `Tools/PioToHex` writes `Build/<Name>.json` next to the hex file: wrap points, side-set, origin, which the load frame needs.
- [`Tools/PioLoad.py`](HostTools.md#pioLoad) takes the settings the Pico SDK would set in C. `--oeInvert MASK` inverts the output enable of the pads in MASK (bit n = pad n). Out-of-range values (pin numbers, thresholds, a divider below 1, too many words, a non-zero `.origin`) are rejected before anything is sent.
- [`Tools/PioSpi.py`](HostTools.md#pioSpi) sends bytes through a loaded SPI program (`xfer`) or checks a MOSI-to-MISO loopback (`loopback`); [`Tools/PioI2c.py`](HostTools.md#pioI2c) runs I2C transactions through `I2c.pio`.
- [`Tools/PioFrame.py`](HostTools.md#pioFrame) builds and parses the frames and [`Tools/PioLink.py`](HostTools.md#pioLink) wraps the serial port; both are unit-tested without hardware. `PioLink` keeps RX data frames that arrive while it waits for an acknowledgement, so a program that answers late (I2C) never loses a word.
