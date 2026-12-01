#!/usr/bin/env python3
"""JTAG test against an Arduino Due's debug port (SAM3X8E, Cortex-M3: an ARM SWJ-DP in JTAG mode), through
the FPGA's Jtag program. No firmware: the debug port is always there.

  JtagDueCheck.py --port /dev/ttyUSB1 --load

The FPGA runs Jtag.pio (--load loads it first; see docs/HardwareTests.md 10.14), TCK is pad 0, TDI pad 1, TMS
pad 2 and TDO pad 3, wired to the Due's debug header. The test:
  * sends the SWD-to-JTAG sequence first (an SWD session, such as T11, leaves the debug port in SWD mode);
  * reads the IDCODE: bit 0 set and ARM (0x23B) as the designer (the SAM3 datasheets list 0x4BA00477);
  * scans the 4-bit instruction register with BYPASS: Capture-IR must have loaded 0001;
  * scans 8 bits through BYPASS: the pattern A5 must come back as 4A (one TAP in the chain, one bit of delay);
  * reads the IDCODE again without a reset (IR IDCODE, 0xE);
  * the debug port itself: clears sticky errors through ABORT, writes the power-up request into CTRL/STAT through
    DPACC and checks that the DP acknowledges it (CDBGPWRUPACK and CSYSPWRUPACK set), and that the acknowledges
    of the transfers are OK.
"""

import argparse
import sys

from PicoSupport import loadProgram
from PioJtag import LOAD_ARGS, JtagError, readIdcode, scan, swdToJtag
from PioLink import Link, LinkError

IR_ABORT, IR_DPACC, IR_APACC, IR_IDCODE, IR_BYPASS = 0x8, 0xA, 0xB, 0xE, 0xF
IR_CAPTURE = 0b0001
ARM_DESIGNER = 0x23B
ACK_OK, ACK_WAIT = 0b010, 0b001            # the JTAG-DP's OK/FAULT and WAIT codes
DP_CTRLSTAT, DP_SELECT, DP_RDBUFF = 0x4, 0x8, 0xC
CTRLSTAT_POWERUP = 0x50000000             # CSYSPWRUPREQ | CDBGPWRUPREQ
CDBGPWRUPACK, CSYSPWRUPACK = 1 << 29, 1 << 31
ABORT_CLEAR_ERRORS = 0x0000001E           # STKCMPCLR | STKERRCLR | WDERRCLR | ORUNERRCLR
DEFAULT_CLK_DIV = 8                       # TCK about 0.375 MHz: IDCODE read correctly from 128 down to 8 on jumper wires, not at 4


class DpError(Exception):
    pass


def decodeIdcode(value):
    """The fields of an IDCODE: version, part number, designer (JEDEC code), and the always-one bit 0."""
    return {"version": (value >> 28) & 0xF, "partno": (value >> 12) & 0xFFFF,
            "designer": (value >> 1) & 0x7FF, "rao": value & 1}


def checkIdcode(value):
    """Problems with an IDCODE (empty list = plausible)."""
    fields, problems = decodeIdcode(value), []
    if not fields["rao"]:
        problems.append("bit 0 of the IDCODE is clear")
    if fields["designer"] != ARM_DESIGNER:
        problems.append(f"designer {fields['designer']:03x} is not ARM ({ARM_DESIGNER:03x})")
    return problems


def dpaccRequest(read, address, data=0):
    """The 35 bits shifted into DPACC or APACC: RnW at bit 0, A[3:2] at bits 2:1, the data at bits 34:3."""
    return (data << 3) | (((address >> 2) & 3) << 1) | int(read)


def parseDpacc(value):
    """(acknowledge, data) from the 35 bits a DPACC scan returns: the ack of the previous transfer in bits 2:0
    and the data of the previous read in bits 34:3."""
    return value & 7, value >> 3


def ackName(ack):
    return {ACK_OK: "OK", ACK_WAIT: "WAIT"}.get(ack, f"bad acknowledge {ack:03b}")


def setInstruction(link, instruction):
    capture = scan(link, instruction, 4, True)
    return capture


def dpTransfer(link, read, address, data=0, retries=8):
    """One DP register access; returns the data for a read, None for a write. The acknowledge and the data of a
    transfer come back one scan later, so a request is followed by an RDBUFF read whose scan returns them; WAIT
    sends the request again."""
    setInstruction(link, IR_DPACC)
    for _ in range(retries):
        scan(link, dpaccRequest(read, address, data), 35, False)
        ack, value = parseDpacc(scan(link, dpaccRequest(True, DP_RDBUFF), 35, False))
        if ack == ACK_OK:
            return value if read else None
        if ack != ACK_WAIT:
            raise DpError(f"{'read' if read else 'write'} of DP {address:x}: {ackName(ack)}")
    raise DpError("the debug port kept answering WAIT")


def abortClearErrors(link):
    setInstruction(link, IR_ABORT)
    scan(link, ABORT_CLEAR_ERRORS << 3, 35, False)


def checkPowerUp(ctrlStat):
    problems = []
    if not ctrlStat & CDBGPWRUPACK:
        problems.append("CDBGPWRUPACK did not come up")
    if not ctrlStat & CSYSPWRUPACK:
        problems.append("CSYSPWRUPACK did not come up")
    return problems


def runChecks(link, log=print):
    """Runs the whole test on a connected link; returns (problems, IDCODE)."""
    problems = []
    swdToJtag(link)
    idcode = readIdcode(link)
    fields = decodeIdcode(idcode)
    log(f"IDCODE {idcode:08x}: version {fields['version']:x}, part {fields['partno']:04x}, designer {fields['designer']:03x}")
    problems += checkIdcode(idcode)

    capture = setInstruction(link, IR_BYPASS)
    log(f"Capture-IR: {capture:04b} (expected {IR_CAPTURE:04b})")
    if capture != IR_CAPTURE:
        problems.append(f"Capture-IR loaded {capture:04b}, not {IR_CAPTURE:04b}")

    delayed = scan(link, 0xA5, 8, False)
    log(f"BYPASS: sent a5, got {delayed:02x} (expected 4a)")
    if delayed != 0x4A:
        problems.append(f"BYPASS returned {delayed:02x} for a5, expected 4a (one TAP in the chain, one bit of delay)")

    setInstruction(link, IR_IDCODE)
    again = scan(link, 0, 32, False)
    if again != idcode:
        problems.append(f"a second IDCODE read gave {again:08x}, not {idcode:08x}")

    try:
        abortClearErrors(link)
        dpTransfer(link, False, DP_CTRLSTAT, CTRLSTAT_POWERUP)
        ctrlStat = 0
        for _ in range(5):
            ctrlStat = dpTransfer(link, True, DP_CTRLSTAT)
            if not checkPowerUp(ctrlStat):
                break
        log(f"CTRL/STAT {ctrlStat:08x}")
        problems += checkPowerUp(ctrlStat)
        dpTransfer(link, False, DP_SELECT, 0x00000010)
        selected = dpTransfer(link, True, DP_SELECT)
        log(f"SELECT written 00000010, read {selected:08x}")
        if selected != 0x00000010:
            problems.append(f"SELECT read back {selected:08x}, expected 00000010")
        dpTransfer(link, False, DP_SELECT, 0)
    except DpError as error:
        problems.append(str(error))
    return problems, idcode


def main():
    parser = argparse.ArgumentParser(description="JTAG test against an Arduino Due's debug port")
    parser.add_argument("--port", required=True, help="FPGA serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("--load", action="store_true", help="load Jtag.pio into the FPGA first")
    parser.add_argument("--clkDiv", type=int, default=DEFAULT_CLK_DIV,
                        help=f"clock divider for --load (default {DEFAULT_CLK_DIV}: TCK about 0.375 MHz; 64 gives about 47 kHz, for poor wiring)")
    args = parser.parse_args()
    if args.load:
        loadProgram("Jtag.pio", args.port, LOAD_ARGS.replace("--clkDiv 2", f"--clkDiv {args.clkDiv}"))
    try:
        with Link.open(args.port, args.baud) as link:
            problems, idcode = runChecks(link)
    except (LinkError, JtagError) as error:
        sys.exit(f"error: {error}")
    if problems:
        print("FAIL: " + "; ".join(problems))
        return 1
    print(f"PASS: the debug port answered with IDCODE {idcode:08x}, a one-TAP chain, and accepted DP transfers")
    return 0


if __name__ == "__main__":
    sys.exit(main())
