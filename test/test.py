# SPDX-License-Identifier: Apache-2.0
# Drives the ASIC top level (tt_um_pioEmulator) over its UART pin the way Tools/PioLoad.py drives the FPGA:
# a load frame goes in on ui[0], the acknowledgement comes back on uo[0], and the loaded PIO program runs on uio[0].

import sys
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, Timer

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "Tools"))
from PioEthernet import (BROADCAST, DEFAULT_ETHER_TYPE, DEFAULT_SOURCE, RecordDecoder, dataFrames, fcsOk,  # noqa: E402
                         goFrame, withFcs, macWords)
from PioFrame import (ENGINE_BIT, RESP_ACK, RESP_DATA, LoadConfig, ProgramMeta, asicParameter, buildFrame,  # noqa: E402
                      loadMeta, parseResponses)

# chip clocks a bit: the core runs on half of them, (CLK_HZ + BAUD / 2) / BAUD core clocks as in HostUartRx (10 at 30 MHz and 3 Mbaud)
CLOCKS_PER_BIT = 2 * ((asicParameter("CLK_HZ") + asicParameter("BAUD") // 2) // asicParameter("BAUD"))
UART_RX = 0                  # ui_in bit
UART_TX = 0                  # uo_out bit
RUN_LED, REJECTED_LED = 1, 2  # uo_out bits

# set pins 1; set pins 0; (wraps): pin 0 toggles every two engine cycles
BLINK = ProgramMeta(words=[0xE001, 0xE000], wrapBottom=0, wrapTop=1)
BLINK_CFG = LoadConfig(setBase=0, setCount=1, pinsDirInit=0x1)


# what the testbench drives on ui_in: the UART's line (bit 0), the receive pair RD- and RD+ (bits 2 and 1) and the PHY enable
# strap (bit 7); every writer goes through driveUi so that they do not overwrite one another
uiState = {"uart": 1, "plus": 0, "minus": 0, "enable": 0}


def driveUi(dut):
    dut.ui_in.value = (uiState["enable"] << 7) | (uiState["minus"] << 2) | (uiState["plus"] << 1) | uiState["uart"]


async def startUp(dut, enablePhy=False):
    cocotb.start_soon(Clock(dut.clk, 16666, unit="ps").start())  # 60 MHz (60.002: an even number of ps); the core runs on 30 MHz
    dut.ena.value = 1
    uiState.update(uart=1, plus=0, minus=0, enable=int(enablePhy))      # UART idles high; the PHY stays in reset unless enabled
    driveUi(dut)
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 30)           # the core's reset comes after the divided clock has run (ClockHalf)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 60)


async def sendByte(dut, value):
    for bit in [0] + [(value >> i) & 1 for i in range(8)] + [1]:     # start, 8 data bits LSB first, stop
        uiState["uart"] = bit
        driveUi(dut)
        await ClockCycles(dut.clk, CLOCKS_PER_BIT)


async def receiveBytes(dut, count, timeoutClocks=1_200_000):
    """Samples uo_out[0] as a UART receiver: returns `count` bytes."""
    received = []
    waited = 0
    while len(received) < count:
        while int(dut.uo_out.value) & (1 << UART_TX):
            await ClockCycles(dut.clk, 1)
            waited += 1
            assert waited < timeoutClocks, f"only {len(received)} of {count} response bytes arrived"
        await ClockCycles(dut.clk, CLOCKS_PER_BIT + CLOCKS_PER_BIT // 2)      # middle of data bit 0
        value = 0
        for i in range(8):
            value |= (int(dut.uo_out.value) & 1) << i
            await ClockCycles(dut.clk, CLOCKS_PER_BIT)
        received.append(value)
    return received


async def loadProgram(dut, frame):
    reader = cocotb.start_soon(receiveBytes(dut, 5 + 1))       # A5 5A 81 01 status checksum
    for value in frame:
        await sendByte(dut, value)
    responses, _ = parseResponses(bytes(await reader))
    return responses


@cocotb.test()
async def loadAndRun(dut):
    await startUp(dut)
    assert int(dut.uio_oe.value) == 0, "pads must be released before a program runs"

    responses = await loadProgram(dut, buildFrame(BLINK, BLINK_CFG))
    assert responses == [(0x81, [0])], f"expected an ok acknowledgement, got {responses}"
    assert int(dut.uo_out.value) & (1 << RUN_LED), "run LED off after a good load"
    assert int(dut.uio_oe.value) & 1, "pin 0 is not driven"

    levels = set()
    for _ in range(40):
        await ClockCycles(dut.clk, 1)
        levels.add(int(dut.uio_out.value) & 1)
    assert levels == {0, 1}, f"pin 0 did not toggle: {levels}"


@cocotb.test()
async def badChecksum(dut):
    await startUp(dut)
    frame = bytearray(buildFrame(BLINK, BLINK_CFG))
    frame[-1] ^= 0x55
    responses = await loadProgram(dut, bytes(frame))
    assert responses == [(0x81, [1])], f"expected 'bad checksum', got {responses}"
    assert not int(dut.uo_out.value) & (1 << RUN_LED), "a rejected frame must not start the engine"
    assert int(dut.uo_out.value) & (1 << REJECTED_LED), "rejected LED off"
    assert int(dut.uio_oe.value) == 0


@cocotb.test()
async def padInput(dut):
    """A level on a pad reaches the engine: `jmp pin` skips the second set when pin 1 is high."""
    await startUp(dut)
    # 0: jmp pin 2 | 1: set pins 1 | 2: set pins 0 -- with pin 1 high the program goes 0 -> 2 and pin 0 stays low
    program = ProgramMeta(words=[0x00C2, 0xE001, 0xE000], wrapBottom=0, wrapTop=2)
    cfg = LoadConfig(setBase=0, setCount=1, pinsDirInit=0x1, jmpPin=1)
    dut.uio_in.value = 0b10
    responses = await loadProgram(dut, buildFrame(program, cfg))
    assert responses == [(0x81, [0])]
    levels = set()
    for _ in range(40):
        await ClockCycles(dut.clk, 1)
        levels.add(int(dut.uio_out.value) & 1)
    assert levels == {0}, f"pin 1 high should keep pin 0 low: {levels}"


# ---------------------------------------------------------------------------------------------------------------------
# 10BASE-T through the chip: the PHY on (ui[7] high), the transmit pair looped back into the receive pair, the two MAC programs
# loaded over the UART pin, one short frame sent. Mirrors Fpga/Sim/PioAsicEthernetTb.cpp. The programs are Fpga/Ethernet/EthMacTX.pio
# and EthMacRXFcs.pio as assembled (Build/EthMac*.hex and .json); the settings are ethMacTXLoadArgs and ethMacRXLoadArgs of the
# Makefile. The receiver's FIFOs are joined (64 words): it gives one record of 64 words per frame, with the FCS check of the chip.
# When Build/ has the assembled programs, the words below are compared with them.

ETH_MAC_TX = ProgramMeta(words=[0x90A0, 0xC040, 0x6020, 0x20C0, 0x2020, 0x20A0, 0x7804, 0x2020, 0x0045, 0x20A0, 0xB042],
                         wrapBottom=0, wrapTop=10, sideSetCount=2, sideSetOpt=True)
ETH_MAC_TX_CFG = LoadConfig(clkDiv=1.0, inBase=13, outBase=8, outCount=4, sideBase=12, autoPull=32, pinsOutInit=0x0, pinsDirInit=0x1F00)
ETH_MAC_RX = ProgramMeta(words=[0x2024, 0xA04B, 0x4046, 0xA056, 0xA0C3, 0xA0E3, 0xE027, 0xE0A3, 0x2025, 0x21A5, 0x00C2,
                         0x001D, 0x4004, 0x0047, 0xE027, 0x0084, 0xE040, 0x6060, 0x0002, 0x8020, 0x2025, 0x21A5, 0x00D6,
                         0xE0A0, 0x00E2, 0x000B, 0xA0E2, 0xE047, 0x00A2, 0x000A, 0xA047, 0x0082, 0x0004, 0x8020, 0xA0E2,
                         0x0004, 0xA02B, 0xE040, 0xA0E2, 0xA047, 0xA0C3, 0x0082, 0x0003, 0x8020, 0x001D, 0x4024, 0x40E6,
                         0xA045, 0x4041, 0x4075, 0x8020],
                         wrapBottom=0, wrapTop=50, relativeJumps=True)
ETH_MAC_RX_CFG = LoadConfig(clkDiv=1.0, inBase=14, jmpPin=18, pinsDirInit=0x0, joinRx=True, statusSel=2, crcWidth=32,
                            crcPoly=0xEDB88320, crcInit=0xFFFFFFFF, crcXorOut=0xFFFFFFFF, crcResidue=0xDEBB20E3, crcReflected=True,
                            crcFeedIn=True)
TX_ENGINE, RX_ENGINE = 0, 1
PLUS_TD, MINUS_TD = 5, 6        # uo_out bits: the transmit pair


async def uartMonitor(dut, sink):
    """Collects every byte the chip sends on uo_out[0] into `sink`."""
    while True:
        while True:
            level = dut.uo_out.value
            assert level.is_resolvable, f"uo_out is not 0/1: {level}"
            if not int(level) & (1 << UART_TX):
                break
            await ClockCycles(dut.clk, 1)
        await ClockCycles(dut.clk, CLOCKS_PER_BIT + CLOCKS_PER_BIT // 2)
        value = 0
        for i in range(8):
            value |= (int(dut.uo_out.value) & 1) << i
            await ClockCycles(dut.clk, CLOCKS_PER_BIT)
        sink.append(value)


async def loopbackTD(dut, stats):
    """TD+ and TD- go to RD+ and RD-: sampled and driven a quarter clock after the falling edge, so the change comes away from both
    clock edges the receiver samples on. `stats` counts the changes of the pair and the times uo_out was not 0/1."""
    last = (0, 0)
    while True:
        await FallingEdge(dut.clk)
        await Timer(4000, unit="ps")
        value = dut.uo_out.value
        if value.is_resolvable:
            word = int(value)
            pair = ((word >> PLUS_TD) & 1, (word >> MINUS_TD) & 1)
        else:
            stats["unknown"] += 1
            pair = (0, 0)
        if pair != last:
            stats["edges"] += 1
            last = pair
        uiState.update(plus=pair[0], minus=pair[1])
        driveUi(dut)


async def waitUntil(dut, sink, done, timeoutClocks, step=2000):
    """Waits until done(frames) holds for the frames parsed from `sink`; returns them."""
    waited = 0
    while True:
        frames, _ = parseResponses(bytes(sink))
        if done(frames):
            return frames
        assert waited < timeoutClocks, f"timed out after {waited} clocks; frames so far: {frames}"
        await ClockCycles(dut.clk, step)
        waited += step


async def sendAndAck(dut, sink, frame, engine):
    """Sends a frame and waits for its acknowledgement from `engine`; the status must be 0."""
    ackType = RESP_ACK | (ENGINE_BIT * engine)
    before = sum(1 for kind, _ in parseResponses(bytes(sink))[0] if kind == ackType)
    for value in frame:
        await sendByte(dut, value)
    frames = await waitUntil(dut, sink, lambda f: sum(1 for kind, _ in f if kind == ackType) > before, 300_000)
    status = [payload[0] for kind, payload in frames if kind == ackType][before]
    assert status == 0, f"engine {engine} refused a frame with status {status}"


@cocotb.test()
async def ethernetLoopback(dut):
    for name, meta in (("EthMacTX", ETH_MAC_TX), ("EthMacRXFcs", ETH_MAC_RX)):
        built = Path(__file__).resolve().parent.parent / "Build" / name
        if built.with_suffix(".hex").exists():
            assert loadMeta(str(built)).words == meta.words, f"{name}: the words in test.py are not the assembled program's"

    await startUp(dut, enablePhy=True)
    sink, stats = bytearray(), {"edges": 0, "unknown": 0}
    cocotb.start_soon(uartMonitor(dut, sink))
    cocotb.start_soon(loopbackTD(dut, stats))

    await sendAndAck(dut, sink, buildFrame(ETH_MAC_TX, ETH_MAC_TX_CFG, TX_ENGINE), TX_ENGINE)
    await sendAndAck(dut, sink, buildFrame(ETH_MAC_RX, ETH_MAC_RX_CFG, RX_ENGINE), RX_ENGINE)

    frame = withFcs(BROADCAST + DEFAULT_SOURCE + DEFAULT_ETHER_TYPE.to_bytes(2, "big") + b"PioAsic")
    for chunk in dataFrames(macWords(frame)):
        await sendAndAck(dut, sink, chunk, TX_ENGINE)
    edgesBefore = stats["edges"]
    await sendAndAck(dut, sink, goFrame(), TX_ENGINE)

    decoder, received = RecordDecoder(), []

    def gotFrame(frames):
        decoder.words = []
        received.clear()
        for kind, payload in frames:
            if kind == RESP_DATA | ENGINE_BIT * RX_ENGINE:
                for word in payload:
                    received.extend(decoder.feed(word))
        return bool(received)

    await waitUntil(dut, sink, gotFrame, 1_200_000)
    assert received[0].data() == frame and not received[0].cut, f"sent {frame.hex()}, got {received[0].data().hex()}"
    assert fcsOk(received[0].data()), "bad FCS"
    assert received[0].fcsGood, "the chip's FCS check says bad"
    assert stats["edges"] - edgesBefore > 200, f"only {stats['edges'] - edgesBefore} changes on the transmit pair"
    assert stats["unknown"] == 0, f"uo_out was not 0/1 {stats['unknown']} times"
