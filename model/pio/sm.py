from collections import deque
from dataclasses import dataclass
from .decode import decode

@dataclass
class SMConfig:                      # models PINCTRL / EXECCTRL / SHIFTCTRL
    sideset_bits: int = 1
    sideset_opt: bool = True
    sideset_base: int = 0
    out_base: int = 0
    out_count: int = 1
    out_shift_right: bool = True         # SHIFTCTRL.OUT_SHIFTDIR (LSB first)
    set_base: int = 0
    set_count: int = 1
    wrap_bottom: int = 0
    wrap_top: int = 31

class StateMachine:
    FIFO_DEPTH = 4

    def __init__(self, imem, cfg=SMConfig()):
        self.imem, self.cfg = imem, cfg
        self.pc = cfg.wrap_bottom
        self.x = self.y = 0
        self.osr, self.osr_count = 0, 32        # OSR starts empty
        self.tx_fifo = deque()
        self.delay = 0
        self.pins = 0                           # 32 GPIO output values

    def push_tx(self, word):                    # host side
        if len(self.tx_fifo) >= self.FIFO_DEPTH:
            return False
        self.tx_fifo.append(word & 0xFFFFFFFF)
        return True

    def step(self):                             # one clock-divider enable tick
        if self.delay:                          # DELAY
            self.delay -= 1
            return "DELAY"
        ins = decode(self.imem[self.pc], self.cfg.sideset_bits, self.cfg.sideset_opt)
        if ins.side is not None:                # side-set applies even if stalled
            self._write_pins(self.cfg.sideset_base, self.cfg.sideset_bits, ins.side)
        stalled, jump = getattr(self, "_op_" + ins.op.lower(), self._unimpl)(ins)
        if stalled:                             # STALL: retry same PC next tick
            return "STALL"
        self.pc = jump if jump is not None else self._next_pc()   # ADVANCE (same tick)
        self.delay = ins.delay
        return "EXEC"

    def _next_pc(self):
        return self.cfg.wrap_bottom if self.pc == self.cfg.wrap_top else (self.pc + 1) & 31

    def _write_pins(self, base, count, value):
        for i in range(count):
            b = (base + i) & 31
            self.pins = (self.pins & ~(1 << b)) | (((value >> i) & 1) << b)

    # ---- opcodes: each returns (stalled, jump_target or None) ----
    def _op_pushpull(self, ins):
        if not ins.f3 & 0b100:                       # PUSH: not yet
            return self._unimpl(ins)
        block = ins.f3 & 0b001
        if not self.tx_fifo:
            if block:
                return True, None                    # STALL
            self.osr, self.osr_count = self.x, 0     # non-blocking: OSR <- X
        else:
            self.osr, self.osr_count = self.tx_fifo.popleft(), 0
        return False, None

    def _op_set(self, ins):
        if ins.f3 == 0b000:
            self._write_pins(self.cfg.set_base, self.cfg.set_count, ins.f5)
        elif ins.f3 == 0b001:
            self.x = ins.f5
        elif ins.f3 == 0b010:
            self.y = ins.f5
        else:
            return self._unimpl(ins)
        return False, None

    def _op_out(self, ins):
        n = ins.f5 or 32
        mask = (1 << n) - 1
        if self.cfg.out_shift_right:
            data, self.osr = self.osr & mask, self.osr >> n
        else:
            data, self.osr = (self.osr >> (32 - n)) & mask, (self.osr << n) & 0xFFFFFFFF
        self.osr_count = min(32, self.osr_count + n)
        dest = ins.f3
        if dest == 0b000:
            self._write_pins(self.cfg.out_base, min(n, self.cfg.out_count), data)
        elif dest == 0b001:
            self.x = data
        elif dest == 0b010:
            self.y = data
        elif dest == 0b011:
            pass                                     # NULL
        else:
            return self._unimpl(ins)
        return False, None

    def _op_jmp(self, ins):
        c, take = ins.f3, None
        if   c == 0: take = True
        elif c == 1: take = self.x == 0
        elif c == 2: take = self.x != 0; self.x = (self.x - 1) & 0xFFFFFFFF
        elif c == 3: take = self.y == 0
        elif c == 4: take = self.y != 0; self.y = (self.y - 1) & 0xFFFFFFFF
        elif c == 5: take = self.x != self.y
        elif c == 7: take = self.osr_count < 32      # !OSRE (pull threshold = 32)
        else: return self._unimpl(ins)               # JMP PIN: needs IN pins
        return False, (ins.f5 if take else None)

    def _unimpl(self, ins):
        raise NotImplementedError(ins.op)
