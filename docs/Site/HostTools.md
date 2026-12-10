---
title: Host tools (Python)
group: Software
order: 9
---

{.lead}
Python tools (pyserial only) assemble programs, build frames, drive the link and run the protocol tests from the laptop.

{.crumb}
**Level 1 · System.** The laptop side of the [frame protocol](HostLink.md#protocol). The tool map below goes from frame building up to the command-line tools.

## Tool map {#toolMap}

| File | Role | Depends on |
|---|---|---|
| `PioFrame.py` | Builds and parses host-link frames, checksum, divider encoding, the 26 configuration bytes | — |
| `PioLink.py` | Serial link: send frames, wait for acknowledgements, collect RX words | `PioFrame` |
| `PioLoad.py` | Assemble a `.pio` and load it with its settings | `PioFrame`, `PioLink`, `PioToHex` |
| `PioSpi.py` | SPI transfers and the T4 loopback | `PioFrame`, `PioLink` |
| `PioI2c.py` | I2C command line: write, read, writeread, probe, roundtrip | `I2cTransaction` |
| `I2cTransaction.py` | Builds I2C transactions as FIFO words and runs them | `PioFrame`, `PioLink` |
| `PioPs2.py` | PS/2 host: send a byte, receive frames, decode and check parity and stop bits | `PioFrame`, `PioLink` |
| `PioSwd.py` | SWD master: builds line reset, JTAG-to-SWD, dormant wake-up, TARGETSEL and register reads and writes out of two primitives | `PioFrame`, `PioLink` |
| `PioJtag.py` | JTAG master: Test-Logic-Reset, instruction and data register scans, IDCODE and SWD-to-JTAG out of one primitive | `PioFrame`, `PioLink` |
| `PioUsb.py` | USB low-speed host: SYNC, NRZI, bit stuffing, CRC5 and CRC16, EOP, SETUP/IN/OUT/ACK transactions and `enumerate`; `UsbDeviceModel.py` is the device it is tested against | `PioFrame`, `PioLink` |
| `SwdCapture.py` | Decodes an SWD capture (from the Pico's `SwdCapture` firmware, a VCD or a CSV) into requests, acknowledges and data | — |
| `Ps2PicoCheck.py`, `SwdPicoCheck.py` | Board checks: the PS/2 host against the Pico as a keyboard (T7), the SWD master against a Pico or Arduino Due debug port (T8) | `PioPs2`, `PioSwd` |
| `JtagDueCheck.py`, `JtagPicoCheck.py`, `UsbPicoCheck.py` | Board checks: the JTAG master against an Arduino Due or the Pico as a TAP (T9), the USB host against the Pico as a low-speed device (T11) | `PioJtag`, `PioUsb` |
| `SpiPicoCheck.py` | Checks both directions of SPI against the Pico as a slave | `PioSpi` |
| `FontToHex.py` | PSF console font to `Font8x16.hex` | — |
| `*Test.py` | Unit tests of the above | — |

<div class="why"><b class="whyTitle">Why the layers are separate files</b>

`PioFrame` only builds and parses frames, `PioLink` only moves them over the serial port, and the protocol tools (SPI, I2C, PS/2, SWD) sit on top. That keeps the frame format in one place for the tools and for their unit tests, and the link testable without a board.

</div>

## PioFrame.py: the frame builder {#pioFrame}

Single source of truth for the byte layout on the Python side. It is deliberately independent of the SystemVerilog testbenches' hand-built frames, so a layout or byte-order mismatch fails the end-to-end simulation.

<details class="detail" data-level="1"><summary>Building a load frame</summary><div class="detailBody">

1. `loadMeta(prefix)` reads `Build/Name.hex` and `.json` into a `ProgramMeta` (words, wrap, side-set, origin).
2. `LoadConfig` holds the runtime settings the Pico sets in Rust: divider, pin bases and counts, shift directions, autopush/autopull thresholds, init values, `padOeInvert`.
3. `encodeClkDiv` splits the divider into an integer and an 8-bit fraction.
4. `configBytes` produces the 26 bytes in `PioConfigRegs` order. A threshold of 32 is encoded as 0, and a threshold of 0 means the feature is off.
5. `buildFrame` prepends `A5 5A 01 len`, appends the words (little endian) and the checksum `(-sum(body)) & 0xFF`. It rejects programs that need an origin other than 0, because the loader writes at address 0.

`buildDataFrame(words)` does the same for type `02`. `parseResponses(data)` decodes acknowledgement and data frames from a byte buffer, tolerating split reads and noise.

</div></details>

<snip from="^def configBytes" src="Tools/PioFrame.py" title="configBytes" to="^    return bytes"></snip>

<snip from="^def buildFrame" src="Tools/PioFrame.py" title="buildFrame" to="^def frameToHex"></snip>

<snip src="Tools/PioFrame.py" title="Full source"></snip>

## PioLink.py: the serial link {#pioLink}

`Link` wraps a pyserial port (or any object with `read` and `write`, which is how the unit tests fake it). It sends a frame, waits for the acknowledgement and keeps any RX words that arrive meanwhile, so data arriving before an acknowledgement is not lost. `Link` is a context manager (`with Link.open(port, baud) as link:`), so the port is closed even when a tool fails; the tools use it that way. The unit test checks the port is closed on an error.

<snip src="Tools/PioLink.py" title="Full source"></snip>

## PioLoad.py: load a program {#pioLoad}

<pre class="plain">PioLoad.py Pico/src/PioPrograms/SpiCpha0.pio --port /dev/ttyUSB1 \
           --clkDiv 4 --inBase 2 --outBase 0 --outCount 1 --sideBase 1 \
           --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3</pre>

Accepts a `.pio` file (assembled through `PioToHex` into a temporary directory) or the prefix of an already assembled `Build/Name`. `--dry-run FILE` writes the frame as hex text, one byte per line, which the end-to-end testbenches read with `$readmemh`. When sending, it waits for the acknowledgement and reports the status name.

<snip src="Tools/PioLoad.py" title="Full source"></snip>

## PioSpi.py: SPI transfers {#pioSpi}

The SPI programs shift 8-bit frames MSB first with autopush/autopull at 8 bits, so a byte is sent as a left-justified word (`byte << 24`) and returns in the low 8 bits of an RX word. Each step sends at most 8 bytes (the FIFO depth) and waits for the acknowledgement. `loopback` wires MOSI to MISO and requires every byte to come back.

<snip from="^def toWords" src="Tools/PioSpi.py" title="Word packing and transfer" to="^def runXfer"></snip>

## I2cTransaction.py: building I2C bus traffic {#i2cTransaction}

I2C is built entirely on the host. A `Transaction` collects FIFO words: start, address, data bytes, repeated start and stop, then an **end marker**. Each word is a 16-bit record left-justified in the FIFO word (`record << 16`).

<details class="detail" data-level="1"><summary>Start, stop and the end marker</summary><div class="detailBody">

- **Start, stop and repeated start** are four `set pindirs` instructions that drive SCL (side-set) and SDA, each with a delay of 7. They travel as instruction words after a record whose `Instr` field is `n`.
- **Every byte on the bus echoes back** as one RX word (autopush 8), so a write returns its own bytes as seen on SDA. `run()` compares them with what was sent and reports bus errors.
- **NAK detection:** the echo of an address byte arrives before the ACK slot, so a NAK cannot be seen from echoes. Instead each transaction ends with an EXEC'd `in null, 8` that pushes a zero word once everything before it has run. A NAK makes the program halt (IRQ 0) before it, so a missing marker means "no acknowledge".
- **FIFO-sized chunks:** `sendWords` sends 8 words at a time and retries on status 6 (FIFO full) until the engine has consumed some.

</div></details>

<snip from="^def toWord" src="Tools/I2cTransaction.py" title="Word builders" to="^class Transaction"></snip>

<snip from="^def writeTransaction" src="Tools/I2cTransaction.py" title="Transactions" to="^def probeTransaction"></snip>

<snip from="^def sendWords" src="Tools/I2cTransaction.py" title="Sending and running" to="^def runProbe"></snip>

### PioI2c.py {#pioI2c}

<pre class="plain">PioI2c.py write 50 10ABCD --port /dev/ttyUSB1        # write bytes 10 AB CD to the device at 0x50
PioI2c.py writeread 50 10 3 --port /dev/ttyUSB1      # write register, repeated start, read 3
PioI2c.py probe 50 --port /dev/ttyUSB1               # does a device answer?
PioI2c.py roundtrip 50 --reg 20 --bytes 16 --port ... # write random bytes, read them back</pre>

<snip from="^def buildTransaction" src="Tools/PioI2c.py" title="Command to transaction" to="^def writeDryRun"></snip>

## SpiPicoCheck.py {#spiPicoCheck}

The Pico is an SPI slave that returns a counter (`80 81 82 ...`) on MISO and reports over its own USB serial port what it received on MOSI. Two checks: each 8-byte chunk the FPGA reads continues the counter, and the Pico's receive count rose by exactly the bytes sent with the last 16 matching.

<snip from="^def firstCounterBreak" src="Tools/SpiPicoCheck.py" title="The two checks" to="^class PicoLog"></snip>

## PioPs2.py: a PS/2 host {#pioPs2}

The word layouts of `Ps2.pio` (the send word with its parity bit, the 11-bit frame at bits 31:21) are in one place, and the tool decodes a frame back into its start, data, parity and stop bits so a bad parity is reported and not hidden.

<pre class="plain">PioPs2.py send FF --expect 2 --port /dev/ttyUSB1   # reset the keyboard, expect FA AA
PioPs2.py recv 8 --port /dev/ttyUSB1               # take 8 frames from the keyboard
PioPs2.py send 55 --bad-parity --dry-run out.hex   # write the frame instead of sending it</pre>

<snip from="^def oddParityBit" src="Tools/PioPs2.py" title="Word layout and decoding" to="^def sendByte"></snip>

## PioSwd.py: an SWD master {#pioSwd}

Because the program only shifts bits, everything about SWD is here: the request packet and its parity, the sequences that bring a debug port to SWD mode, and the retry on WAIT. `exchange` runs one group of primitives and returns the words that came back; `readRegister` and `writeRegister` do the request/acknowledge exchange and then, only after OK, the data exchange.

<pre class="plain">PioSwd.py dpidr --port /dev/ttyUSB1                  # read the IDCODE
PioSwd.py read dp 4 --port /dev/ttyUSB1              # read DP register at address 4
PioSwd.py write dp 8 00000010 --port /dev/ttyUSB1    # write SELECT</pre>

<snip from="^def packet" src="Tools/PioSwd.py" title="The request packet" to="^def idle"></snip>

<snip from="^def lineReset" src="Tools/PioSwd.py" title="Line reset and the mode-select sequences" to="^def targetSel"></snip>

<snip from="^def readRegister" src="Tools/PioSwd.py" title="Reading a register: request, then data after OK" to="^def writeRegister"></snip>
