#!/usr/bin/env python3
"""UART test between the FPGA and the Pico on the loadable-engine bitstream (Pico/src/bin/PioUartPartner.rs).

  UartPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0

The FPGA runs the ordinary `make prog` bitstream, and the engine has one state machine, so a UART link is checked
as two halves, each with its own program load (see docs/Site/HardwareTests.md#hwT1 and #hwWiring):
  1. Pico -> FPGA: UartRx.pio is loaded (the FPGA's RX is pad 0, wired to the Pico's GP16); the Pico sends test frames
     ('A', 'U', c, 0x9E - c, c going up by one) and the FPGA's receiver hands every byte to this script, which checks the
     frames: none lost, repeated or damaged.
  2. FPGA -> Pico: UartTx.pio is loaded (the FPGA's TX is pad 1, wired to the Pico's GP26); this script sends frames
     through it, and the Pico's own report line must show exactly those bytes and frames received, none bad.
With --duplex the two halves run at the same time on the loader's two engines: the transmitter on engine 0 and the receiver on
engine 1 (they share the pads), the script sending its frames while the Pico's arrive, and both checks apply to the one run.
Both halves run at 115200 baud, 8N1, with the state machine clocked at 30 MHz / 26 (10 PIO cycles a bit).
"""

import argparse
import re
import sys

from PicoSupport import ReportLog, loadProgram, parseCounters
from PioFrame import LINK_BAUD
from PioLink import Link, LinkError
from PioUart import BAUD, checkStream, loadArgsRx, loadArgsTx, receiveBytes, sendBytes, testBytes, uartClkDiv

LINE = re.compile(r"PioUartPartner: sent=(\d+) rxBytes=(\d+) rxFrames=(\d+) rxBad=(\d+) rxSeqBreaks=(\d+)")
FIELDS = ("sent", "rxBytes", "rxFrames", "rxBad", "rxSeqBreaks")
RX_BYTES = 160          # 40 frames from the Pico (about 1 s)
TX_ROUNDS = 100         # 400 bytes to the Pico


def parsePicoLine(text):
    """The counters of a report line as a dict, or None."""
    return parseCounters(LINE, FIELDS, text)


def checkPicoToFpga(data, wanted):
    """Problems with the bytes the FPGA's receiver got from the Pico (empty list = good)."""
    frames, problems = checkStream(data)
    if len(data) != wanted:
        problems.append(f"{len(data)} byte(s) arrived, {wanted} were asked for")
    if frames < wanted // 4 - 1:
        problems.append(f"only {frames} whole frame(s) in {len(data)} byte(s)")
    return problems


def checkFpgaToPico(before, after, rounds):
    """Problems found by comparing the Pico's counters before and after the FPGA sent `rounds` frames. The first frame of
    a run does not follow the one before it (the numbering starts again), so one sequence break is fine."""
    problems = []
    got = {name: after[name] - before[name] for name in FIELDS}
    if got["rxBytes"] != 4 * rounds:
        problems.append(f"the Pico received {got['rxBytes']} byte(s), {4 * rounds} were sent")
    if got["rxFrames"] != rounds:
        problems.append(f"the Pico saw {got['rxFrames']} whole frame(s), {rounds} were sent")
    if got["rxBad"] != 0:
        problems.append(f"the Pico counted {got['rxBad']} bad byte(s)")
    if got["rxSeqBreaks"] > 1:
        problems.append(f"the Pico counted {got['rxSeqBreaks']} sequence break(s): a frame was lost or repeated")
    return problems


def main():
    parser = argparse.ArgumentParser(description="FPGA UART test against the Pico (two halves)")
    parser.add_argument("--port", required=True, help="FPGA serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--pico", required=True, help="Pico USB serial port, e.g. /dev/ttyACM0")
    parser.add_argument("--baud", type=int, default=LINK_BAUD, help="the serial link to the FPGA")
    parser.add_argument("--duplex", action="store_true", help="both directions at once, on the two engines")
    parser.add_argument("--uartBaud", type=int, default=BAUD, help="the PIO UART's baud (the Pico binary must be built for the same one); default %(default)s")
    args = parser.parse_args()
    clkDiv = uartClkDiv(baud=args.uartBaud)

    log = ReportLog(args.pico, parsePicoLine)
    problems = []
    try:
        if log.latest(1.0) is None:
            sys.exit("no report line from the Pico: is PioUartPartner running and the port right?")
        try:
            if args.duplex:
                print(f"duplex: transmitter on engine 0, receiver on engine 1; {TX_ROUNDS} frames out while {RX_BYTES} bytes come in")
                loadProgram("UartTx.pio", args.port, loadArgsTx(clkDiv) + " --engine 0", baud=args.baud)
                loadProgram("UartRx.pio", args.port, loadArgsRx(clkDiv) + " --engine 1", baud=args.baud)
                before = log.latest(1.0)
                with Link.open(args.port, args.baud) as link:
                    sendBytes(link, testBytes(0, TX_ROUNDS), engine=0, pace=0.015)       # the Pico's frames arrive meanwhile
                    data = receiveBytes(link, RX_BYTES, timeout=15.0, engine=1)
                after = log.latest(1.0)
                half1 = checkPicoToFpga(data, RX_BYTES)
                print(f"  received {data[:8].hex()}... {len(data)} bytes while sending: {'ok' if not half1 else '; '.join(half1)}")
                problems += [f"Pico -> FPGA: {p}" for p in half1]
            else:
                print(f"half 1: Pico -> FPGA: loading the receiver (divider {clkDiv}), reading {RX_BYTES} bytes")
                loadProgram("UartRx.pio", args.port, loadArgsRx(clkDiv), baud=args.baud)
                with Link.open(args.port, args.baud) as link:
                    data = receiveBytes(link, RX_BYTES, timeout=15.0)
                half1 = checkPicoToFpga(data, RX_BYTES)
                print(f"  got {data[:8].hex()}... {len(data)} bytes: {'ok' if not half1 else '; '.join(half1)}")
                problems += [f"Pico -> FPGA: {p}" for p in half1]

                print(f"half 2: FPGA -> Pico: loading the transmitter, sending {TX_ROUNDS} frames")
                loadProgram("UartTx.pio", args.port, loadArgsTx(clkDiv), baud=args.baud)
                before = log.latest(1.0)
                with Link.open(args.port, args.baud) as link:
                    sendBytes(link, testBytes(0, TX_ROUNDS))
                after = log.latest(1.0)
        except LinkError as error:
            sys.exit(f"error: {error}")
        if before is None or after is None:
            problems.append("no report line from the Pico around the second half")
        else:
            half2 = checkFpgaToPico(before, after, TX_ROUNDS)
            print(f"  the Pico counted {after['rxBytes'] - before['rxBytes']} bytes, {after['rxFrames'] - before['rxFrames']} frames, "
                  f"{after['rxBad'] - before['rxBad']} bad: {'ok' if not half2 else '; '.join(half2)}")
            problems += [f"FPGA -> Pico: {p}" for p in half2]
    finally:
        log.close()

    if problems:
        print("FAIL: " + "; ".join(problems))
        return 1
    print(f"PASS: {RX_BYTES} bytes from the Pico and {4 * TX_ROUNDS} bytes to it, every frame intact, on one bitstream")
    return 0


if __name__ == "__main__":
    sys.exit(main())
