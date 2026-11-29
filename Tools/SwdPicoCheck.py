#!/usr/bin/env python3
"""SWD test against the Pico's debug port (RP2040 or RP2350), through the FPGA's Swd program.

  SwdPicoCheck.py --port /dev/ttyUSB1 --load

The FPGA runs Swd.pio (--load loads it first; see docs/FpgaPioDesign.md 10.13), SWCLK is pad 0 and
SWDIO pad 1, wired to the Pico's SWCLK and SWDIO debug pins. The Pico's debug ports share a
multidrop bus, so each one answers only after a TARGETSEL write with its own ID; the script
tries no TARGETSEL (a single debug port), then the RP2040's ID (or --targetsel values) until a DPIDR read is
acknowledged. Then it checks:
  * the DPIDR has the "read as one" bit set, a plausible designer (ARM 0x23B or Raspberry Pi 0x493) and a valid parity bit;
  * the debug power domains come up: after a write of CTRL/STAT with CDBGPWRUPREQ and CSYSPWRUPREQ the
    DP reports CDBGPWRUPACK and CSYSPWRUPACK;
  * a second DPIDR read gives the same value (the connection is stable).
It also reads TARGETID (DP bank 2) and prints it when the target allows.
"""

import argparse
import subprocess
import sys
from pathlib import Path

from PioLink import Link, LinkError
from PioSwd import (
    DP_ABORT,
    DP_CTRLSTAT,
    DP_DPIDR,
    DP_SELECT,
    LOAD_ARGS,
    SwdError,
    connect,
    readRegister,
    writeRegister,
)

TOOLS = Path(__file__).resolve().parent
PROGRAM = TOOLS.parent / "Pico" / "src" / "PioPrograms" / "Swd.pio"

# What to select, in order: nothing (a single debug port: the Raspberry Pi OpenOCD configuration for the
# RP2350 declares one DP and reaches both cores through APs; on the board a Pico 2 answered this way, after
# the dormant wake-up, with DPIDR 0x4c013477 and TARGETID 0x00040927), then the
# RP2350's multidrop TARGETSEL (the same OpenOCD file's SWD_MULTIDROP branch: -dp-id 0x0040927
# -instance-id 0, so 0x00040927), then the RP2040's TARGETSEL for core 0 (datasheet 2.3.4: 0x01002927).
# None means no TARGETSEL.
CANDIDATES = [None, 0x00040927, 0x01002927]
CTRLSTAT_POWERUP = 0x50000000           # CSYSPWRUPREQ | CDBGPWRUPREQ
ABORT_CLEAR_ERRORS = 0x0000001E         # STKCMPCLR | STKERRCLR | WDERRCLR | ORUNERRCLR
CDBGPWRUPACK, CSYSPWRUPACK = 1 << 29, 1 << 31
ARM_DESIGNER = 0x23B
RASPBERRY_PI_DESIGNER = 0x493          # the designer in the RP2350's TARGETID 0x00040927 (its DPIDR names ARM)


def decodeDpidr(value):
    """The fields of a DPIDR: revision, part number, version, minimum DP, designer, the 'read as one' bit."""
    return {
        "revision": (value >> 28) & 0xF,
        "partno": (value >> 20) & 0xFF,
        "min": (value >> 16) & 1,
        "version": (value >> 12) & 0xF,
        "designer": (value >> 1) & 0x7FF,
        "rao": value & 1,
    }


def checkDpidr(value):
    """Problems with a DPIDR value (empty list = plausible)."""
    fields = decodeDpidr(value)
    problems = []
    if not fields["rao"]:
        problems.append("bit 0 (read as one) is clear")
    if fields["designer"] not in (ARM_DESIGNER, RASPBERRY_PI_DESIGNER):
        problems.append(f"designer {fields['designer']:03x} is neither ARM ({ARM_DESIGNER:03x}) nor Raspberry Pi ({RASPBERRY_PI_DESIGNER:03x})")
    return problems


def checkPowerUp(ctrlStat):
    """Problems with the CTRL/STAT read after the power-up request."""
    problems = []
    if not ctrlStat & CDBGPWRUPACK:
        problems.append("CDBGPWRUPACK did not come up")
    if not ctrlStat & CSYSPWRUPACK:
        problems.append("CSYSPWRUPACK did not come up")
    return problems


def loadProgram(port, clkDiv=None):
    loadArgs = LOAD_ARGS.replace("--clkDiv 2", f"--clkDiv {clkDiv}") if clkDiv else LOAD_ARGS
    command = [sys.executable, str(TOOLS / "PioLoad.py"), str(PROGRAM), "--port", port] + loadArgs.split()
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        sys.exit(f"loading Swd.pio failed: {result.stderr.strip() or result.stdout.strip()}")


def tryConnect(link, targetsel, dormant):
    """Connects and reads DPIDR; returns it, or None if the target did not answer."""
    try:
        connect(link, targetsel, dormant)
        return readRegister(link, False, DP_DPIDR, retries=2)
    except SwdError as error:
        print(f"  no answer ({error})")
        return None


def main():
    parser = argparse.ArgumentParser(description="SWD test against the Pico's debug port")
    parser.add_argument("--port", required=True, help="FPGA serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("--load", action="store_true", help="load Swd.pio into the FPGA first")
    parser.add_argument("--clkDiv", type=int, default=None,
                        help="clock divider for --load (default 2: SWCLK 1.5 MHz; 64 gives about 47 kHz, for poor wiring)")
    parser.add_argument("--targetsel", type=lambda t: int(t, 0), action="append", help="TARGETSEL value to try (repeatable)")
    args = parser.parse_args()
    if args.load:
        loadProgram(args.port, args.clkDiv)

    problems, dpidr, used = [], None, None
    try:
        with Link.open(args.port, args.baud) as link:
            for dormant in (False, True):
                for targetsel in args.targetsel or CANDIDATES:
                    label = "no TARGETSEL" if targetsel is None else f"TARGETSEL {targetsel:08x}"
                    print(f"{label}{' (after the dormant wake-up)' if dormant else ''}:")
                    dpidr = tryConnect(link, targetsel, dormant)
                    if dpidr is not None:
                        used = targetsel
                        break
                if dpidr is not None:
                    break
            if dpidr is None:
                sys.exit("FAIL: no debug port answered; check the wiring (SWCLK pad 0, SWDIO pad 1, GND) and that the Pico is powered")
            fields = decodeDpidr(dpidr)
            print(f"DPIDR {dpidr:08x}: version {fields['version']}, part {fields['partno']:02x}, "
                  f"revision {fields['revision']}, designer {fields['designer']:03x}")
            problems += checkDpidr(dpidr)

            writeRegister(link, False, DP_ABORT, ABORT_CLEAR_ERRORS)          # clear sticky error flags first
            writeRegister(link, False, DP_CTRLSTAT, CTRLSTAT_POWERUP)
            ctrlStat = 0
            for _ in range(5):
                ctrlStat = readRegister(link, False, DP_CTRLSTAT)
                if not checkPowerUp(ctrlStat):
                    break
            print(f"CTRL/STAT {ctrlStat:08x}")
            problems += checkPowerUp(ctrlStat)

            again = readRegister(link, False, DP_DPIDR)
            if again != dpidr:
                problems.append(f"a second DPIDR read gave {again:08x}, not {dpidr:08x}")

            if fields["version"] >= 2:                                  # TARGETID is in DP bank 2 of a version 2 or 3 DP
                try:
                    writeRegister(link, False, DP_SELECT, 0x2)
                    print(f"TARGETID {readRegister(link, False, DP_CTRLSTAT):08x}")
                    writeRegister(link, False, DP_SELECT, 0x0)
                except SwdError as error:
                    print(f"TARGETID not read ({error})")
    except (LinkError, SwdError) as error:
        sys.exit(f"error: {error}")

    if problems:
        print("FAIL: " + "; ".join(problems))
        return 1
    how = "without TARGETSEL" if used is None else f"to TARGETSEL {used:08x}"
    print(f"PASS: the debug port answered {how} with DPIDR {dpidr:08x}, powered up, and read back the same")
    return 0


if __name__ == "__main__":
    sys.exit(main())
