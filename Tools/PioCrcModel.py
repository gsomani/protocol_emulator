#!/usr/bin/env python3
"""Reference model of the engine's CRC unit (Fpga/Pio/PioCrc.sv), used by the tests and to compute the words a program must return.

The unit is a shift register of `width` bits (1 to 32) that folds in every bit an `in` or `out` shifts, in the order the bits go on the wire
(least significant bit of the chunk first when that direction shifts right, most significant first when it shifts left):

  MSB-first (reflected = False):  feedback = crc[width-1] ^ bit;  crc = (crc << 1) & mask;  if feedback: crc ^= poly
  reflected (reflected = True):   feedback = crc[0] ^ bit;        crc = crc >> 1;           if feedback: crc ^= poly      (poly in its reflected form)

The status "CRC good" is crc == residue (the register itself, before xorOut): after the data and its CRC have been fed through, a good packet always leaves
the register at the same value.

What the hardware does differently, to be small and fast (PioCrc.sv): the register is kept in one 32-bit domain, left-aligned, with the feedback bit always bit 31
(a reflected register is the bit-reversal of the natural one, an MSB-first register is shifted up by 32 - width), so the polynomial, init, xorOut and residue in the load
frame are given in that domain (`engineWords`: PioFrame.py converts them from the natural form) and no shifter is needed; and only shifts of 1, 2, 4 or 8 bits feed the
register (`HARDWARE_COUNTS`: one chain of 8 steps with a tap at each): an IN or OUT of any other count leaves it alone.
`mov x, crc` reads the register XOR xorOut in that domain: right-aligned for a reflected CRC (`readValue`: the natural value, ready to be shifted out to the right),
left-aligned for an MSB-first one (the natural value << (32 - width), ready to be shifted out to the left).

  CRC-16/USB:  width 16, poly 0xA001 (reflected 0x8005), init 0xFFFF, reflected, xorOut 0xFFFF, residue 0xB001
  CRC-5/USB:   width 5,  poly 0x14   (reflected 0x05),   init 0x1F,   reflected, xorOut 0x1F,   residue 0x06
  CRC-32:      width 32, poly 0xEDB88320, init 0xFFFFFFFF, reflected, xorOut 0xFFFFFFFF, residue 0xDEBB20E3
  parity:      width 1, poly 1, MSB-first: crc = XOR of the bits (init 1 or xorOut 1 for odd parity)
"""

from dataclasses import dataclass


@dataclass(frozen=True)
class CrcConfig:
    width: int = 32
    poly: int = 0
    init: int = 0
    xorOut: int = 0
    residue: int = 0
    reflected: bool = False

    @property
    def mask(self):
        return (1 << self.width) - 1


CRC16_USB = CrcConfig(16, 0xA001, 0xFFFF, 0xFFFF, 0xB001, True)
CRC5_USB = CrcConfig(5, 0x14, 0x1F, 0x1F, 0x06, True)
CRC32 = CrcConfig(32, 0xEDB88320, 0xFFFFFFFF, 0xFFFFFFFF, 0xDEBB20E3, True)
CRC16_XMODEM = CrcConfig(16, 0x1021, 0, 0, 0, False)
PARITY = CrcConfig(1, 1, 0, 0, 0, False)


def step(config, crc, bit):
    """One bit through the register."""
    if config.reflected:
        feedback = (crc & 1) ^ bit
        crc >>= 1
    else:
        feedback = ((crc >> (config.width - 1)) & 1) ^ bit
        crc = (crc << 1) & config.mask
    return crc ^ (config.poly if feedback else 0)


def wireBits(data, count, shiftRight):
    """The bits of an n-bit chunk in the order they go on the wire: LSB first when the direction shifts right, MSB first when it shifts left."""
    indices = range(count) if shiftRight else range(count - 1, -1, -1)
    return [(data >> i) & 1 for i in indices]


HARDWARE_COUNTS = (1, 2, 4, 8)      # the shifts that feed the register: PioCrc's taps (MAX_BITS = 8)


def reverse32(value):
    return int(f"{value & 0xFFFFFFFF:032b}"[::-1], 2)


def toEngine(config, value):
    """A register-sized number (poly, init, xorOut, residue or the register) in the engine's domain: left-aligned, a reflected one bit-reversed."""
    value &= config.mask
    return reverse32(value) if config.reflected else (value << (32 - config.width)) & 0xFFFFFFFF


def fromEngine(config, value):
    return reverse32(value) if config.reflected else value >> (32 - config.width)


def engineWords(config):
    """(poly, init, xorOut, residue) as the load frame carries them."""
    return tuple(toEngine(config, v) for v in (config.poly, config.init, config.xorOut, config.residue))


def feed(config, crc, data, count, shiftRight=True):
    """The register after `count` bits (data holds them right-aligned) have gone through, as the definition above says."""
    for bit in wireBits(data, count, shiftRight):
        crc = step(config, crc, bit)
    return crc


def hardwareFeed(config, crc, data, count, shiftRight=True):
    """What the engine's register does for an IN or OUT of `count` bits: it is fed only for the counts in HARDWARE_COUNTS."""
    return feed(config, crc, data, count, shiftRight) if count in HARDWARE_COUNTS else crc


def feedBytes(config, crc, data, shiftRight=True):
    for byte in data:
        crc = feed(config, crc, byte, 8, shiftRight)
    return crc


def value(config, crc):
    """The natural CRC: the register XOR xorOut."""
    return (crc ^ config.xorOut) & config.mask


def readValue(config, crc):
    """What `mov x, crc` reads: the natural value for a reflected CRC, shifted up by 32 - width for an MSB-first one."""
    natural = value(config, crc)
    return natural if config.reflected else (natural << (32 - config.width)) & 0xFFFFFFFF


def good(config, crc):
    """What `mov x, status` shows in the CRC mode: all ones when the register is at the residue."""
    return 0xFFFFFFFF if (crc & config.mask) == (config.residue & config.mask) else 0


def checksum(config, data, shiftRight=True):
    """The CRC of whole bytes, as `mov x, crc` reads it after `set crc, 3` and the bytes."""
    return value(config, feedBytes(config, config.init & config.mask, data, shiftRight))
