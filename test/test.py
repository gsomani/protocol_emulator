# SPDX-License-Identifier: Apache-2.0
# Drives the ASIC top level (tt_um_pioEmulator) over its UART pin the way Tools/PioLoad.py drives the FPGA:
# a load frame goes in on ui[0], the acknowledgement comes back on uo[0], and the loaded PIO program runs on uio[0].

import sys
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "Tools"))
from PioFrame import LoadConfig, ProgramMeta, buildFrame, parseResponses  # noqa: E402

CLOCKS_PER_BIT = 520         # chip clocks: the core runs on half of them, (30 MHz + 115200 / 2) / 115200 = 260 core clocks, as in HostUartRx
UART_RX = 0                  # ui_in bit
UART_TX = 0                  # uo_out bit
RUN_LED, REJECTED_LED = 1, 2  # uo_out bits

# set pins 1; set pins 0; (wraps): pin 0 toggles every two engine cycles
BLINK = ProgramMeta(words=[0xE001, 0xE000], wrapBottom=0, wrapTop=1)
BLINK_CFG = LoadConfig(setBase=0, setCount=1, pinsDirInit=0x1)


async def startUp(dut):
    cocotb.start_soon(Clock(dut.clk, 16666, unit="ps").start())  # 60 MHz (60.002: an even number of ps); the core runs on 30 MHz
    dut.ena.value = 1
    dut.ui_in.value = 1          # UART idles high
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 30)           # the core's reset comes after the divided clock has run (ClockHalf)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 60)


async def sendByte(dut, value):
    for bit in [0] + [(value >> i) & 1 for i in range(8)] + [1]:     # start, 8 data bits LSB first, stop
        dut.ui_in.value = bit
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
