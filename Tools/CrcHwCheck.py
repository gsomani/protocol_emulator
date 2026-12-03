#!/usr/bin/env python3
"""Test of the engine's CRC unit and XOR instruction (docs/PioEngine.md 6.14) on the board, and the same run in simulation.

  CrcHwCheck.py run --port /dev/ttyUSB1                    on the board: load each program, send messages, compare every answer with the reference model
  CrcHwCheck.py script --dry-run Build/Frames/CrcHw_       write the frames and the expected words for the simulation testbench PioCrcHwTb

No wiring is needed: only the Dock's USB-serial port and a bitstream with the extensions (`make loadTopProg`). Each CRC is computed by CrcOffload.pio in the FPGA over bytes the
laptop sends, one word to a byte, and the answer (the CRC value, and the status `CRC good`) is compared with Tools/PioCrcModel.py, which PioCrcModelTest.py checks against
zlib, binascii and the USB CRC functions. Every CRC is also run over a message that ends with its own CRC, which must leave the register at the residue: the status all ones.
XorProbe.pio does the same for the XOR instruction with random 32-bit pairs.

  CRC-16/USB, CRC-32 (zlib), CRC-5/USB (over whole bytes), an odd parity bit, and CRC-16/XMODEM, which is MSB first (OUT shifts left, the CRC is read left-aligned).
"""

import argparse
import random
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

import PioCrcModel as m
from PioFrame import buildDataFrame, frameToHex

TOOLS = Path(__file__).resolve().parent
PROGRAMS = TOOLS.parent / "Pico" / "src" / "PioPrograms"
MESSAGES = 24                      # random messages per CRC, each also run with its CRC appended where that is a whole number of bytes


@dataclass(frozen=True)
class Scenario:
    name: str
    program: str                   # in Pico/src/PioPrograms
    config: object = None          # a PioCrcModel.CrcConfig, or None for the XOR probe
    msbFirst: bool = False         # OUT shifts left: the bytes are in the high bits of their words, the CRC is read left-aligned
    appendCrc: bool = False        # also run each message followed by its own CRC (whole bytes only)

    @property
    def loadArgs(self):
        if self.config is None:
            return "--clkDiv 1"
        c = self.config
        args = (f"--clkDiv 1 --statusSel 2 --crcFeed out --crcWidth {c.width} --crcPoly {c.poly:#x} --crcInit {c.init:#x} "
                f"--crcXorOut {c.xorOut:#x} --crcResidue {c.residue:#x}")
        return args + (" --crcReflected" if c.reflected else "") + (" --outShift left" if self.msbFirst else "")


ODD_PARITY = m.CrcConfig(1, 1, 0, 1, 0, True)
SCENARIOS = [
    Scenario("CRC-16/USB", "CrcOffload.pio", m.CRC16_USB, appendCrc=True),
    Scenario("CRC-32", "CrcOffload.pio", m.CRC32, appendCrc=True),
    Scenario("CRC-16/XMODEM (MSB first)", "CrcOffload.pio", m.CRC16_XMODEM, msbFirst=True, appendCrc=True),
    Scenario("CRC-5/USB over bytes", "CrcOffload.pio", m.CRC5_USB),
    Scenario("odd parity bit", "CrcOffload.pio", ODD_PARITY),
    Scenario("XOR", "XorProbe.pio"),
]


def registerAfter(scenario, data):
    c = scenario.config
    register = c.init & c.mask
    for byte in data:
        register = m.feed(c, register, byte, 8, shiftRight=not scenario.msbFirst)
    return register


def crcBytes(scenario, data):
    """The CRC of `data` as a message would carry it: low byte first for a reflected CRC, high byte first for an MSB-first one."""
    c = scenario.config
    natural = m.value(c, registerAfter(scenario, data))
    return natural.to_bytes(c.width // 8, "big" if scenario.msbFirst else "little")


def messages(scenario, seed=1):
    """The byte messages to run: the catalogue's check string, random ones, and each with its own CRC appended where it is whole bytes."""
    rnd = random.Random(seed)
    plain = [b"123456789"] + [bytes(rnd.randrange(256) for _ in range(rnd.randrange(1, 25))) for _ in range(MESSAGES)]
    if scenario.appendCrc:
        return plain + [data + crcBytes(scenario, data) for data in plain]
    return plain


def commands(scenario, seed=1):
    """(TX words, the RX words the board must answer with) for every message of the scenario."""
    if scenario.config is None:
        rnd = random.Random(seed)
        pairs = [(rnd.getrandbits(32), rnd.getrandbits(32)) for _ in range(MESSAGES * 2)] + [(0, 0), (0xFFFFFFFF, 0), (0xFFFFFFFF, 0xFFFFFFFF), (0x12345678, 0x0F0F0F0F)]
        return [([a, b], [a ^ b]) for a, b in pairs]
    out = []
    for data in messages(scenario, seed):
        register = registerAfter(scenario, data)
        words = [len(data) - 1] + [(byte << 24) if scenario.msbFirst else byte for byte in data]
        out.append((words, [m.readValue(scenario.config, register), m.good(scenario.config, register)]))
    return out


def runOnBoard(port, baud):
    from PicoSupport import loadProgram
    from PioLink import Link, LinkError
    failures, total = 0, 0
    for scenario in SCENARIOS:
        loadProgram(scenario.program, port, scenario.loadArgs)
        bad, count = 0, 0
        with Link.open(port, baud) as link:
            for words, expected in commands(scenario):
                link.send(buildDataFrame(words))
                link.expectOk("data", engine=0)
                got = link.readWords(len(expected), 2.0)
                count += 1
                if got != expected:
                    bad += 1
                    if bad <= 3:
                        print(f"  {scenario.name}: words {[hex(w) for w in words][:6]}... answered {[hex(w) for w in got]}, expected {[hex(w) for w in expected]}")
        print(f"{'PASS' if not bad else 'FAIL'}: {scenario.name}: {count - bad} of {count} answers as the model says")
        failures, total = failures + bad, total + count
    print(("PASS" if not failures else "FAIL") + f": {total - failures} of {total} answers from the board equal the model's")
    return 0 if not failures else 1


def writeScript(prefix):
    """<prefix>L<k>.hex: the load frame of scenario k; <prefix>D<k>_<n>.hex: its data frames; <prefix>manifest.txt: `L file` and `D file rxWords` lines in the order to send;
    <prefix>exp.txt: every word the board must answer with, in order."""
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    manifest, expected = [], []
    for k, scenario in enumerate(SCENARIOS):
        load = f"{prefix}L{k}.hex"
        result = subprocess.run([sys.executable, str(TOOLS / "PioLoad.py"), str(PROGRAMS / scenario.program), "--dry-run", load] + scenario.loadArgs.split(),
                                capture_output=True, text=True)
        if result.returncode:
            sys.exit(f"loading {scenario.program}: {result.stderr.strip() or result.stdout.strip()}")
        manifest.append(f"L {load}")
        for n, (words, answer) in enumerate(commands(scenario)):
            path = f"{prefix}D{k}_{n}.hex"
            Path(path).write_text(frameToHex(buildDataFrame(words)))
            manifest.append(f"D {path} {len(answer)}")
            expected += answer
    Path(f"{prefix}manifest.txt").write_text("\n".join(manifest) + "\n")
    Path(f"{prefix}exp.txt").write_text("".join(f"{w:08x}\n" for w in expected))
    return len(manifest), len(expected)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run", help="run on the board")
    run.add_argument("--port", required=True, help="serial port of the Dock, e.g. /dev/ttyUSB1")
    run.add_argument("--baud", type=int, default=115200)
    script = sub.add_parser("script", help="write the frames and expected words for the simulation")
    script.add_argument("--dry-run", metavar="PREFIX", required=True)
    args = parser.parse_args()
    if args.command == "script":
        entries, words = writeScript(args.dry_run)
        print(f"{entries} frames, {words} expected words")
        return 0
    return runOnBoard(args.port, args.baud)


if __name__ == "__main__":
    sys.exit(main())
