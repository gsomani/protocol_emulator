---
title: UART host link
group: Hardware, top down
order: 6
---

{.lead}
The host link turns the FPGA into a generic PIO block that a laptop controls over the USB serial port at 115200 8N1. No protocol is built in: the laptop loads a program and its settings, feeds data and reads results.

{.crumb}
**Level 2 · FPGA top, one box.** Part of [PioLoadCore](TopLevel.md#pioLoadCore), which is part of the [board top level](TopLevel.md). Opens into one module (level 4) per section below, in the order a byte travels.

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
| `01` | host → FPGA | Load a program | `len` = 1..32 instruction words. 26 configuration bytes, then 2 bytes (little endian) per word |
| `02` | host → FPGA | Push data to the TX FIFO | `len` = 1..8 words, 4 bytes each, little endian |
| `81` | FPGA → host | Acknowledgement | `len` = 1: the status code |
| `82` | FPGA → host | Words from the RX FIFO | `len` = n words, 4 bytes each, little endian |

<figure class="diagram">
<include src="docs/Site/Diagrams/HostSession.svg"></include>
<figcaption>A typical session. Every host frame is acknowledged, and an acknowledgement always goes out before RX data.</figcaption>
</figure>

<include src="Site/Src/Figures/SessionTiming.html"></include>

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

The load frame for a program of N words has `len = N` and a payload of 26 + 2N bytes: `A5 5A 01 N cfg[0..25] word0.lo word0.hi ... checksum`. The FPGA answers `A5 5A 81 01 status checksum`. Any received data follows as `A5 5A 82 n ...`.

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

<include src="Site/Src/Figures/HostUartRxTiming.html"></include>

<details class="detail" data-level="1"><summary>State machine</summary><div class="detailBody">

| State | Does |
|---|---|
| `ST_IDLE` | Waits for the synchronised line to go low; loads a counter of half a bit |
| `ST_START` | Half a bit later checks the line is still low (else glitch, back to idle) |
| `ST_DATA` | Every `CLKS_PER_BIT` clocks shifts the sampled line into `shift` from the top (LSB first), 8 times |
| `ST_STOP` | Stop bit high: emit the byte. Low: `frameError` |
| `ST_WAIT_HIGH` | After a framing error, wait until the line is idle |

`CLKS_PER_BIT = (CLK_HZ + BAUD/2) / BAUD = {{hostRx.clocksPerBit}}` at 27 MHz / 115200 (0.16 % off). The testbench checks senders 3 % slow and 3 % fast.

</div></details>

<snip from="^module" src="Fpga/Pio/HostUartRx.sv" title="Source"></snip>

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

<snip from="^module" src="Fpga/Pio/HostUartTx.sv" title="Source"></snip>

## FrameParser {#frameParser}

Finds frames in the byte stream and hands out their pieces as pulses ([FrameIf](Interfaces.md#frameIf)). It always accepts bytes and does not buffer the frame: payload bytes go straight to the consumers, which hold them until `endOk`.

<div class="why"><b class="whyTitle">Why it does not buffer the frame</b>

The largest load frame carries 90 payload bytes (26 settings plus 32 words of 2 bytes). Instead of storing them, the parser announces each byte to the consumers, and the checksum at the end decides whether the frame counts. `ProgramLoader` can write straight away because the engine is stopped. `DataPush` cannot push into a running engine on a frame that may turn out to be bad, so it is the one that buffers.

</div>

<figure class="diagram">
<include src="docs/Site/Diagrams/FrameParserStates.svg"></include>
<figcaption><code>FrameParser</code> state machine. Orange paths are the error exits. Every frame ends in <code>ST_MAGIC0</code>.</figcaption>
</figure>

<details class="detail" data-level="1"><summary>States and error handling</summary><div class="detailBody">

1. `ST_MAGIC0`/`ST_MAGIC1`: hunt for `A5 5A`. A repeated `A5` keeps it in sync (so `A5 A5 5A` still works), and noise is ignored.
2. `ST_TYPE`: `01` or `02` pulses `frameStart`. Anything else ends the frame with status 2.
3. `ST_LEN`: the length must be 1..32 (load) or 1..8 (data). Else status 3. The payload size becomes `26 + 2*len` or `4*len`.
4. `ST_PAYLOAD`: each byte is announced with `payloadValid` and its index.
5. `ST_SUM`: the running sum must be 0: `endOk`, else `endBad` with status 1.

A frame that stalls for `TIMEOUT_CLKS` (270 000 clocks = 10 ms at 27 MHz) is abandoned with status 4. The timeout counter restarts on every byte.

</div></details>

<snip from="^module" src="Fpga/Pio/FrameParser.sv" title="Source"></snip>

## ProgramLoader {#programLoader}

Consumes load frames. The first 26 payload bytes are written to `PioConfigRegs` through a `WritePortIf`; each following pair of bytes is assembled into a 16-bit word and written to program RAM. The engine's `run` flag follows the frame: it drops when a load frame starts and returns only when the checksum is good, so a corrupt or truncated frame leaves the engine stopped. Words are written as they arrive, which is safe because the engine is stopped.

<div class="why"><b class="whyTitle">Why the engine stops first</b>

Stopping the engine when the type byte arrives, and restarting it only on a good checksum, means a corrupt or truncated load can never leave a half-written program running. It also makes writing words as they arrive safe.

</div>

<snip from="^module" src="Fpga/Pio/ProgramLoader.sv" title="Source"></snip>

## PioConfigRegs: the 26 settings {#configRegs}

One byte-wide register file that drives the four configuration interfaces (`PioProgramCfgIf`, `PioClockCfgIf`, `PioPinCfgIf`, `PioShiftCfgIf`). Reset values are the RP2040 defaults (wrap 0..31, shift right, divide 1).

<div class="why"><b class="whyTitle">Why the reset values are the RP2040 defaults</b>

A load that does not set a field then behaves like a freshly configured Pico state machine, so settings only have to be listed where a program differs from the default.

</div>

| Byte | Setting | Byte | Setting |
|---|---|---|---|
| 0 | wrapBottom | 13 | shift flags: [0] inShiftRight, [1] outShiftRight, [2] autoPush, [3] autoPull |
| 1 | wrapTop | 14 | pushThresh (0 = 32) |
| 2 | side-set: [2:0] count, [3] optional, [4] pindirs | 15 | pullThresh (0 = 32) |
| 3–4 | clkDivInt (low, high) | 16–19 | pinsOutInit (little endian) |
| 5 | clkDivFrac | 20–23 | pinsDirInit (little endian) |
| 6 | inBase | 24 | status: [0] statusSel, [4:1] statusN |
| 7 | outBase | 25 | padOeInvert (open-drain pads) |
| 8 | outCount | 9–12 | setBase, setCount, sideBase, jmpPin |

<snip from="^module" src="Fpga/Pio/PioConfigRegs.sv" title="Source"></snip>

## DataPush {#dataPush}

Consumes data frames. Words are held in a byte buffer until the checksum is good, then pushed into the TX FIFO one per clock. A frame is refused *whole* (nothing pushed) when the engine is not running (status 5) or the FIFO cannot take all of it (status 6). `done` pulses with the result, which becomes the acknowledgement.

<div class="why"><b class="whyTitle">Why a frame is refused whole</b>

If part of a frame could be pushed, the host would not know which words arrived and a retry would duplicate them. Refusing the whole frame (status 5 or 6) leaves the FIFO untouched, so the host resends the same chunk. Tools that move long transactions rely on this.

</div>

<snip from="^module" src="Fpga/Pio/DataPush.sv" title="Source"></snip>

## HostResponder {#hostResponder}

Builds the frames sent to the host. An acknowledgement (`A5 5A 81 01 status sum`) goes out for every host frame and always before data. Data frames carry the words in the RX FIFO when the frame starts (at most `MAX_WORDS`), popping them as they are sent. One acknowledgement can wait while another is sent, so a host that waits for each acknowledgement never loses one.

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

<snip from="^module" src="Fpga/Pio/HostResponder.sv" title="Source"></snip>
