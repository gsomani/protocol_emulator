from dataclasses import dataclass

OPS = ["JMP", "WAIT", "IN", "OUT", "PUSHPULL", "MOV", "IRQ", "SET"]

@dataclass
class Instr:
    op: str      # [15:13]
    side: int | None  # side-set value, None if not used
    delay: int   # [n]
    f3: int      # [7:5]  "where"
    f5: int      # [4:0]  "how much"

def decode(word, sideset_bits=1, sideset_opt=True):
    ds = (word >> 8) & 0x1F
    n_side = sideset_bits + sideset_opt          # bits taken from the 5-bit field
    delay = ds & ((1 << (5 - n_side)) - 1)
    side_raw = ds >> (5 - n_side)
    if sideset_opt:
        en, val = side_raw >> sideset_bits, side_raw & ((1 << sideset_bits) - 1)
        side = val if en else None
    else:
        side = side_raw if sideset_bits else None
    return Instr(OPS[word >> 13], side, delay, (word >> 5) & 7, word & 0x1F)

