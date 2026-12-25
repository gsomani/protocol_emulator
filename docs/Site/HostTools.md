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
| `PioFrame.py` | Builds and parses host-link frames, checksum, divider encoding, the 43 configuration bytes | — |
| `PioLink.py` | Serial link: send frames, wait for acknowledgements, collect RX words | `PioFrame` |
| `PioLoad.py` | Assemble a `.pio` and load it with its settings | `PioFrame`, `PioLink`, `PioToHex` |
| `PioSpi.py` | SPI transfers and the T4 loopback | `PioFrame`, `PioLink` |
| `PioI2c.py` | I2C command line: write, read, writeread, probe, roundtrip | `I2cTransaction` |
| `I2cTransaction.py` | Builds I2C transactions as FIFO words and runs them | `PioFrame`, `PioLink` |
| `PioPs2.py` | PS/2 host: send a byte, receive frames, decode and check parity and stop bits | `PioFrame`, `PioLink` |
| `PioSwd.py` | SWD master: builds line reset, JTAG-to-SWD, dormant wake-up, TARGETSEL and register reads and writes out of two primitives | `PioFrame`, `PioLink` |
| `PioJtag.py` | JTAG master: Test-Logic-Reset, instruction and data register scans, IDCODE and SWD-to-JTAG out of one primitive | `PioFrame`, `PioLink` |
| `PioUsb.py` | USB low-speed host: SYNC, NRZI, bit stuffing, CRC5 and CRC16, EOP, SETUP/IN/OUT/ACK transactions and `enumerate`; `UsbDeviceModel.py` is the device it is tested against | `PioFrame`, `PioLink` |
| `PioUsbNrzi.py` | USB host for the NRZI programs: the words of `UsbHostNrzi.pio`, `UsbHostRx.pio`, `UsbHostNrziRx.pio` and `UsbHostNrziCrc.pio`, and `PioUsb.UsbHost` rebuilt for each, so the same enumeration runs on all of them | `PioUsb`, `PioFrame`, `PioLink` |
| `PioUart.py` | UART through the loaded engine: load the receiver (`UartRx.pio`, pad 0) or the transmitter (`UartTx.pio`, pad 1), receive and send bytes; one on each engine makes a full-duplex UART. `UartPicoCheck.py` runs it against the Pico, both directions and `--duplex` ([T1](HardwareTests.md#hwT1)) | `PioFrame`, `PioLink` |
| `CrcHwCheck.py` | Checks the engine's CRC unit and XOR instruction against the reference model `PioCrcModel.py`, on the board or as a simulation script | `PioCrcModel`, `PioFrame` |
| `PioEthernet.py` | 10BASE-T frames through our PHY (the chip, or its FPGA build `ChipFpgaTop`): loads the MACs `EthMacTX.pio` (engine 0) and `EthMacRXFcs.pio` (engine 1, FIFOs joined), builds frames with their FCS, sends, receives (64-word records, the chip's FCS check), loops them back; decodes the simulation's RX words. `PioLoadTopRMII` keeps the earlier `EthMacRX.pio`, whose words this tool no longer decodes | `PioFrame`, `PioLink`, `PioLoad` |
| `EthRecorder.py` | The recorder of `PioLoadTopRMII`: loads `EthRecRead.pio`, arms, reads a recording back, decodes the line (each pair as `PairInput` combines it, each wire alone, Manchester) and the RMII, writes a VCD; for `EthernetRecordingTb`, the list of recordings and the comparison of our transmitter with them | `PioEthernet`, `PioFrame`, `PioLink` |
| `SwdCapture.py` | Decodes an SWD capture (from the Pico's `SwdCapture` firmware, a VCD or a CSV) into requests, acknowledges and data | — |
| `Ps2PicoCheck.py`, `SwdPicoCheck.py` | Board checks: the PS/2 host against the Pico as a keyboard (T7), the SWD master against a Pico or Arduino Due debug port (T8) | `PioPs2`, `PioSwd` |
| `JtagDueCheck.py`, `JtagPicoCheck.py`, `UsbPicoCheck.py` | Board checks: the JTAG master against an Arduino Due or the Pico as a TAP (T9), the USB host against the Pico as a low-speed device (T11) | `PioJtag`, `PioUsb` |
| `SwdTargetCheck.py`, `UsbTwoPicoCheck.py`, `UsbOnePicoCheck.py`, `UsbCrcPicoCheck.py` | Board checks: the SWD master against the Pico as a target (T10), the USB host variants against the Pico (T12 to T14) | `PicoSupport`, `PioSwd`, `PioUsbNrzi` |
| `SpiPicoCheck.py` | Checks both directions of SPI against the Pico as a slave | `PioSpi` |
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
4. `configBytes` produces the 43 bytes in `PioConfigRegs` order (26 engine settings, then 17 of the CRC unit). A threshold of 32 is encoded as 0, and a threshold of 0 means the feature is off.
5. `buildFrame` prepends `A5 5A 01 len`, appends the words (little endian) and the checksum `(-sum(body)) & 0xFF`. It rejects programs that need an origin other than 0, because the loader writes at address 0.

`buildDataFrame(words)` does the same for type `02`. `buildDataFrames(words)` splits a longer message into data frames the target takes, back to back. `parseResponses(data)` decodes acknowledgement and data frames from a byte buffer, tolerating split reads and noise.

</div></details>

<details class="detail" data-level="1"><summary>The target: the chip</summary><div class="detailBody">

There is one target, the chip. The FPGA build (`ChipFpgaTop`) is the same top, so every tool takes these values from `PioFrame.py`, which reads the parameters' defaults in `src/PioAsicTop.sv`:

| | value |
|---|---|
| `CLOCK_HZ`, the engines' clock | 30 MHz (`CLK_HZ` of `tt_um_pioEmulator`) |
| `MAX_DATA_WORDS`, the longest data frame | 64 (`MAX_FRAME_WORDS`) |
| `DEFAULT_DATA_WORDS`, what the protocol tools group by | 8 |
| `LINK_BAUD`, the host link | 3 Mbaud (`BAUD`); the environment variable `PIO_BAUD` overrides it |

A change in `src/PioAsicTop.sv` reaches the frames, the host tools and the testbenches. The dividers that follow the clock are derived from `CLOCK_HZ`: PS/2's 1 µs cycle (30), UART's 10 cycles a bit (divider 26 for 115200 baud: 115385, +0.16 %), USB's 20 cycles a 1.5 Mbit/s bit (divider 1, exact). I2C, SPI, SWD and JTAG keep their integer dividers, so their rates are those of 30 MHz (I2C about 22 kHz at divider 42, SWCLK 1.67 MHz at divider 2). The testbenches' frames are written to `Build/Frames` (`make frames`). The environment variable `PIO_TARGET` and the `fpga`/`asic` split no longer exist.

</div></details>

<snip from="^def configBytes" src="Tools/PioFrame.py" title="configBytes" to="^    return bytes"></snip>

<snip from="^def buildFrame" src="Tools/PioFrame.py" title="buildFrame" to="^def frameToHex"></snip>

<snip src="Tools/PioFrame.py" title="Full source"></snip>

## PioLink.py: the serial link {#pioLink}

`Link` wraps a pyserial port (or any object with `read` and `write`, which is how the unit tests fake it). It sends a frame, waits for the acknowledgement and keeps any RX words that arrive meanwhile, so data arriving before an acknowledgement is not lost. An acknowledgement has to arrive within the timeout as a whole; a read of RX words starts its timeout again with every word of the engine it waits for. What the other engine sends extends neither. `Link` is a context manager (`with Link.open(port, baud) as link:`), so the port is closed even when a tool fails; the tools use it that way. The unit test checks the port is closed on an error.

<snip src="Tools/PioLink.py" title="Full source"></snip>

## PioLoad.py: load a program {#pioLoad}

<pre class="plain">PioLoad.py Pico/src/PioPrograms/SpiCpha0.pio --port /dev/ttyUSB1 \
           --clkDiv 4 --inBase 2 --outBase 0 --outCount 1 --sideBase 1 \
           --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3</pre>

Accepts a `.pio` file (assembled through `PioToHex` into a temporary directory) or the prefix of an already assembled `Build/Name`. `--dry-run FILE` writes the frame as hex text, one byte per line, which the end-to-end testbenches read with `$readmemh`. When sending, it waits for the acknowledgement and reports the status name.

<snip src="Tools/PioLoad.py" title="Full source"></snip>

## PioEthernet.py: 10BASE-T frames {#pioEthernet}

<pre class="plain">PioEthernet.py load --port /dev/ttyUSB1              EthMacTX on engine 0, EthMacRXFcs on engine 1 (load tx / load rx: one)
PioEthernet.py send 48656c6c6f --port /dev/ttyUSB1   a broadcast with this payload (padded to 46 bytes; --dst, --type, --raw)
PioEthernet.py receive 2 --port /dev/ttyUSB1         the next 2 frames, with the chip's FCS check
PioEthernet.py loopback 10 --port /dev/ttyUSB1       10 frames out, each must come back through the receiver</pre>

The tool is the laptop's half of the MAC. To send, it builds the frame (destination, source `02:00:00:00:00:01`, EtherType `88B5` unless given, payload, FCS), pushes it into engine 0's TX FIFO as words and sets IRQ flag 0, which starts `EthMacTX`: the link is slower than the line, so the whole frame waits in the FIFO first (64 words: up to 244 bytes with the FCS). To receive, `EthMacRXFcs` gives one 64-word record per frame ([the format](PioPrograms.md#ethMacRX)) and `RecordDecoder` turns it back into the frame (`ReceivedFrame`: its bytes, up to 252, whether it was cut, and the chip's FCS check). `loopback` sends frames of 26 to 244 bytes and wants each back unchanged with the FCS good. `decode` reads a file of RX words (the simulation's) and, with `--expect`, checks the count and that the chip's FCS check agrees with the bytes.

<snip src="Tools/PioEthernet.py" title="Full source"></snip>

## EthRecorder.py: recording the line {#ethRecorder}

<pre class="plain">EthRecorder.py record --port /dev/ttyUSB1 --trigger tx --send 48656c6c6f --out Build/Rec.txt --vcd Build/Rec.vcd
EthRecorder.py record --port /dev/ttyUSB1 --trigger rx --out Build/RecRX.txt     (waits for a frame from the network)
EthRecorder.py decode --file Fpga/Ethernet/Recordings/TX64Bytes2.txt --check tx --vcd Build/TX64Bytes2.vcd
EthRecorder.py compare --file Fpga/Ethernet/Recordings/TX64Bytes2.txt --ours Build/EthernetRecording/TX64Bytes2Ours.txt</pre>

For [EthRecorder](TopLevel.md#ethRecorder) in `PioLoadTopRMII`. `record` loads `EthRecRead.pio` on engine 1 (unless `--no-load`), arms the recorder for a rise of TX_EN, CRS_DV or either, sends a frame through `EthMacTX` if asked (engine 0 must be loaded: `PioEthernet.py load tx`), reads the recording back and saves it, 32-bit words in hex, one a line. `decode` lists every frame it finds, with its time from the trigger and its FCS: on each pair combined as `PairInput` does, on each wire alone (a wire off its pin still gives the frame), and on the RMII; `--check tx|rx` passes when the line and the RMII have the same frame with a good FCS. The VCD opens in GTKWave or PulseView. `manifest` and `compare` serve `EthernetRecordingTb` ([testing](Testing.md)): the recordings with their frames, and our transmitter's pads against a recording of the same frame (bytes, polarity, bit timing to a sample, start of idle).

<snip src="Tools/EthRecorder.py" title="Full source"></snip>

## PioSpi.py: SPI transfers {#pioSpi}

The SPI programs shift 8-bit frames MSB first with autopush/autopull at 8 bits, so a byte is sent as a left-justified word (`byte << 24`) and returns in the low 8 bits of an RX word. Each step sends at most 8 bytes (`DEFAULT_DATA_WORDS` in `PioFrame.py`, so a frame also fits the 8-word FIFO of the small testbench) and waits for the acknowledgement. `loopback` wires MOSI to MISO and requires every byte to come back.

<snip from="^def toWords" src="Tools/PioSpi.py" title="Word packing and transfer" to="^def runXfer"></snip>

## I2cTransaction.py: building I2C bus traffic {#i2cTransaction}

I2C is built entirely on the host. A `Transaction` collects FIFO words: start, address, data bytes, repeated start and stop, then an **end marker**. Each word is a 16-bit record left-justified in the FIFO word (`record << 16`).

<details class="detail" data-level="1"><summary>Start, stop and the end marker</summary><div class="detailBody">

- **Start, stop and repeated start** are four `set pindirs` instructions that drive SCL (side-set) and SDA, each with a delay of 7. They travel as instruction words after a record whose `Instr` field is `n`.
- **Every byte on the bus echoes back** as one RX word (autopush 8), so a write returns its own bytes as seen on SDA. `run()` compares them with what was sent and reports bus errors.
- **Echo check:** a mismatch between an echo and the byte sent means the bus disagrees (a stuck line or a lost arbitration). `run()` returns only the bytes of the reads.
- **NAK detection:** the echo of a byte arrives before its ACK slot, so a NAK cannot be seen from echoes. Instead each transaction ends with an EXEC'd NOP and `in null, 8` (an escape needs at least two instructions), which pushes a zero word once everything before it has run. A NAK makes the program halt (IRQ 0) before it, so a missing marker means "no acknowledge". An earlier version counted only echoes and reported a `probe` of an absent device as an acknowledge; the board test ([T5](HardwareTests.md#hwT5)) found it.
- **After a NAK** the program waits with SCL low and the flag set, and the host cannot clear the flag, so the tool loads the program again, which restarts the engine and releases both lines ([I2c.pio](PioPrograms.md#i2c)).
- **FIFO-sized chunks:** `sendWords` sends 8 words per data frame (the protocol tools' choice; the loader takes up to 64) and retries a chunk that is refused with status 6 (FIFO full) until the engine has consumed some. A damaged or timed-out frame (status 1 or 4) is sent again too; any other refusal raises an error that names the status.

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

The word layouts of `Ps2.pio` (the send word with its parity bit, the 11-bit frame at bits 31:21) and the load arguments (`LOAD_ARGS`) are in one place, and the tool decodes a frame back into its start, data, parity and stop bits so a bad parity is reported and not hidden.

<pre class="plain">PioPs2.py send FF --expect 2 --port /dev/ttyUSB1   # reset the keyboard, expect FA AA
PioPs2.py recv 8 --port /dev/ttyUSB1               # take 8 frames from the keyboard
PioPs2.py send 55 --bad-parity --dry-run out.hex   # write the frame instead of sending it</pre>

<snip from="^def oddParityBit" src="Tools/PioPs2.py" title="Word layout and decoding" to="^def sendByte"></snip>

## PioSwd.py: an SWD master {#pioSwd}

Because the program only shifts bits, everything about SWD is here: the request packet and its parity, the sequences that bring a debug port to SWD mode, and the retry on WAIT. `exchange` runs one group of primitives and returns the words that came back; `readRegister` and `writeRegister` do the request/acknowledge exchange and then, only after OK, the data exchange.

<pre class="plain">PioSwd.py dpidr --port /dev/ttyUSB1                  # read the IDCODE
PioSwd.py read dp 4 --port /dev/ttyUSB1              # read DP register at address 4
PioSwd.py write dp 8 00000010 --port /dev/ttyUSB1    # write SELECT</pre>

<details class="detail" data-level="1"><summary>What PioSwd.py builds out of the two primitives</summary><div class="detailBody">

- **Line reset** (64 clocks of ones, then idle clocks), the **JTAG-to-SWD select sequence** (`0xE79E`, 16 bits, between two line resets) and the **dormant wake-up** (the 128-bit selection alert and the SWD activation code).
- **Multidrop selection (RP2040).** The RP2040's debug ports share one bus and each answers only after a **TARGETSEL** write with its own ID (core 0 `0x01002927`, core 1 `0x11002927`, the rescue DP `0xf1002927`; the instance ID is the top 4 bits). A TARGETSEL request has no acknowledge; the data goes out after the usual turnaround.
- **The RP2350 is a single debug port that starts dormant.** The Raspberry Pi OpenOCD configuration (sdk-2.2.0 `rp2350.cfg`) creates one ADIv6 DP with no TARGETSEL (multidrop, `-dp-id 0x0040927 -instance-id 0`, is only an option there). On the board ([T8](HardwareTests.md#hwT8)) the sequence that worked was the dormant wake-up, a line reset and a DPIDR read, with no TARGETSEL: `DPIDR 4c013477`, `TARGETID 00040927`. So the first thing to send to a Pico 2 is the wake-up, which `SwdPicoCheck.py` tries after the plain attempts.
- **A transaction** is the 8-bit request (start, APnDP, RnW, A[3:2], even parity, stop 0, park 1), a turnaround, a 3-bit acknowledge (OK `001`, WAIT `010`, FAULT `100`, LSB first), the data and its parity bit, and idle clocks. One exchange sends the request and reads the turnaround and acknowledge (`READ(4)` returns them in one word). Only after OK a second exchange moves the data: `READ(32)` and `READ(2)` for a read (the second read is the parity bit and the turnaround), `READ(1)`, `WRITE(32)`, `WRITE(1)` for a write. WAIT and FAULT get the turnaround and idle clocks, and WAIT is retried. That is two round trips on the host link per register access (each mostly the serial adapter's USB latency).

</div></details>

<snip from="^def packet" src="Tools/PioSwd.py" title="The request packet" to="^def idle"></snip>

<snip from="^def lineReset" src="Tools/PioSwd.py" title="Line reset and the mode-select sequences" to="^def targetSel"></snip>

<snip from="^def readRegister" src="Tools/PioSwd.py" title="Reading a register: request, then data after OK" to="^def writeRegister"></snip>

## PioJtag.py: a JTAG master {#pioJtag}

`Jtag.pio` has one primitive (n clocks of TDI and TMS, TDO sampled at each), so the TAP walk is built here: Test-Logic-Reset (five clocks of TMS high) and then Run-Test/Idle, and a **scan** from Run-Test/Idle (TMS 1, another 1 for the instruction register, 0, 0 to reach Shift, the bits with TMS high on the last one, then 1, 0 through Update back to Idle). The first TDO sample that counts is the first clock in Shift, so a scan of n bits returns the n samples after the three or four walk clocks. `swd-to-jtag` sends an ARM debug port's SWD-to-JTAG select sequence (50 ones, `0xE73C`, a reset). A long scan is cut into primitives of 16 clocks and frames of four primitives, and each frame's RX words are read before the next is sent. The program side is [Jtag.pio](PioPrograms.md#jtag).

<pre class="plain">PioJtag.py idcode --port /dev/ttyUSB1               # reset, then read the IDCODE
PioJtag.py ir &lt;value&gt; &lt;bits&gt; --port /dev/ttyUSB1      # scan the instruction register
PioJtag.py dr &lt;value&gt; &lt;bits&gt; --port /dev/ttyUSB1      # scan a data register
PioJtag.py swd-to-jtag --port /dev/ttyUSB1          # switch an ARM SWJ-DP from SWD to JTAG</pre>

<snip from="^def scanClocks" src="Tools/PioJtag.py" title="A scan as TDI/TMS clocks" to="^def rxCount"></snip>

## PioUsb.py: a USB low-speed host {#pioUsb}

`UsbHost.pio` only puts line symbols on the pins and samples the answer, so this tool builds everything else: SYNC, the NRZI coding and bit stuffing, the CRC5 of a token and the CRC16 of a data packet, the EOP, the transactions (SETUP, IN, OUT, ACK) and the control transfers made of them, and it decodes the raw symbols that come back (`decode`: NRZI, unstuffing, PID, CRC). `PioUsb.py enumerate` does what an operating system does: the bus reset, the device descriptor, SET_ADDRESS, the device and configuration descriptors, SET_CONFIGURATION, and polls of the interrupt endpoint. A transaction that gets no answer within 250 µs is repeated, up to 3 attempts. `UsbDeviceModel.py` is the reference device it is tested against ([the program and its limits](PioPrograms.md#usb)).

<snip from="^def encode" src="Tools/PioUsb.py" title="Encoding and decoding a packet" to="^def tokenPacket"></snip>

## PioUsbNrzi.py: the NRZI programs {#pioUsbNrzi}

The same host for the programs that do the NRZI coding and the bit stuffing themselves. Each class is `PioUsb.UsbHost` with its primitive rebuilt, so the whole enumeration of `PioUsb.py` runs on every variant, and each has a bus model that predicts the RX words for the testbenches.

| Program(s) | Host class | Bus model | Words |
|---|---|---|---|
| [UsbHostNrzi.pio + UsbHostRx.pio](PioPrograms.md#usbTwoEngines) | `TwoEngineUsbHost` | `TwoEngineBusModel` | Packets go to engine 0 (a command word, then one word per byte, bit 8 on the last); the 8 answer words are read from engine 1. `reset()` sends the reset command and sleeps for the 12 ms reset and the 10 ms the device may take to recover. |
| [UsbHostNrziRx.pio](PioPrograms.md#usbOneEngine) | `NrziUsbHost` | `NrziBusModel` | One engine; the command word carries the idle bit times, the words to receive and the time-out (`oneEngineCommandWord`) |
| [UsbHostNrziCrc.pio](PioPrograms.md#usbCrc) with UsbHostRx.pio | `CrcUsbHost` (`TwoEngineUsbHost` with other words) | `TwoEngineBusModel` | `crcPacketWords`: each byte word carries in bits 13:8 the address of the block to jump to (`CRC_CONT` 32, `CRC_START` 19, `CRC_APPEND` 13, `CRC_HI` 7, `CRC_LAST` 34), and a data packet ends in two placeholder words instead of its CRC. `PioUsbNrziTest.py` checks that the words of the assembled program are at those addresses. |

<snip from="^def crcPacketWords" src="Tools/PioUsbNrzi.py" title="crcPacketWords" to="^def crc16Bytes"></snip>
