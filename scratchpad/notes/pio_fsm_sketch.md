# PIO state machine — FSM sketch

Derived from `Fpga/Pio/PioExecute.sv` (next-state `always_comb`, lines 99–240) and the
registers in `Fpga/Pio/PioEngine.sv`. Everything below advances only when `tick` is high;
otherwise all state holds.

```mermaid
stateDiagram-v2
  direction LR
  [*] --> EXEC : rst / !enable
  EXEC --> EXEC : stall / "hold"
  EXEC --> EXEC : !stall and n == 0 / "advance"
  EXEC --> DELAY : !stall and n > 0 / "advance", cnt_d = n
  EXEC --> XEXEC : OUT/MOV EXEC / "advance", ei_d = data
  EXEC --> IRQW : IRQ wait / "commit", set flag, hold pc
  IRQW --> IRQW : flag set / "hold"
  IRQW --> DELAY : flag clear and n > 0 / "advance", cnt_d = n
  IRQW --> EXEC : flag clear and n == 0 / "advance"
  XEXEC --> XEXEC : stall / "hold"
  XEXEC --> EXEC : !stall / "commit", pc = jmp ? target : pc
  DELAY --> DELAY : cnt > 1 / cnt_d = cnt - 1
  DELAY --> EXEC : cnt == 1
```

## State encoding

| State | Encoding (registers in `PioEngine`) |
|---|---|
| EXEC | `delayCnt == 0`, `!execValid`, `!irqWaitActive` |
| DELAY | `delayCnt != 0` |
| XEXEC | `execValid` — runs `execInstr` instead of `imem[pc]` |
| IRQW | `irqWaitActive` |

## Inputs / outputs

| Inputs (combinational) | Outputs (to datapath) |
|---|---|
| `tick`: clock-divider enable | `nPc`: next `pc` (`pc+1`, wrap, or jump target) |
| `stall`: per-opcode (WAIT cond false, PUSH full, PULL empty, IRQ wait, …) | `commit`: apply side effects (X/Y/OSR/ISR, FIFOs, pins) |
| `n`: delay field of `cur` (`PioDecode.delayVal`) | `sideWr`: EXEC and `delayCnt == 0` and `!execValid` — even if stalled |
| `cur = execValid ? execInstr : instr` | `nDelay` (`cnt_d`), `nExecValid`/`nExecInstr` (`ei_d`), `nIrqWait` |

**Legend** for macros
- `"advance"`: `pc` ← wrap/jump/`pc+1`, `commit = 1`, `nDelay = n`
- `"hold"`: `pc` unchanged, no commit
- `"commit"`: side effects applied, but `pc` rule differs (see edge)

## Notes
- XEXEC ignores the delay field (`nDelay = 0`) and gets no side-set (line 89).
  It moves `pc` only if the injected instruction is a JMP.
- IRQW is EXEC re-running the same IRQ instruction; `irqWaitActive` makes it wait for
  the flag to clear instead of setting it again (lines 215–220).
- Not drawn: an injected instruction that is itself an EXEC or an `IRQ wait`.
- Stall is not a stored state — `pc` just doesn't advance, so the instruction re-evaluates.
