# PIO `uart_tx` — raw opcodes and encoding

Reference for the warm-up target: the 4-instruction `uart_tx` program from pico-examples, hand-assembled to 16-bit opcodes.

> Hex values were hand-assembled from the RP2040 instruction encoding. Cross-check against `pioasm` output before using them as test vectors.

## Source

```
.program uart_tx
.side_set 1 opt
    pull       side 1 [7]   ; stop bit / idle high, wait for FIFO data
    set x, 7   side 0 [7]   ; start bit, bit counter = 7
bitloop:
    out pins, 1             ; shift out 1 data bit (LSB first)
    jmp x-- bitloop [6]     ; loop 8 times
```

## Instruction format (all opcodes)

```
 15  13 12        8 7     5 4       0
+------+-----------+-------+---------+
|  op  | delay/ss  |  f3   |   f5    |
+------+-----------+-------+---------+
  3b       5b         3b       5b
```

- `[15:13]` opcode: `000` JMP, `001` WAIT, `010` IN, `011` OUT, `100` PUSH/PULL, `101` MOV, `110` IRQ, `111` SET
- `[12:8]` delay / side-set: shared by every instruction; split set by `.side_set`
- `[7:0]` operands: usually **3-bit "where"** (cond/src/dest) + **5-bit "how much"** (addr/count/data/index). A count of 0 means 32.

### Delay / side-set split

| Directive | Side-set bits | Delay bits | Max `[n]` |
|---|---|---|---|
| (none) | 0 | 5 | 31 |
| `.side_set 1` | 1 | 4 | 15 |
| `.side_set 1 opt` | 1 + 1 enable | 3 | 7 |

With `.side_set 1 opt` (as here): `[12]` = side enable, `[11]` = side value, `[10:8]` = delay.

## Encoded program

| Addr | Instruction | Hex |
|---|---|---|
| 0 | `pull side 1 [7]` | `0x9FA0` |
| 1 | `set x, 7 side 0 [7]` | `0xF727` |
| 2 | `out pins, 1` | `0x6001` |
| 3 | `jmp x-- bitloop [6]` | `0x0642` |

### Field breakdown

```
         op  en sd dly   operands
0x9FA0:  100 1  1  111 | 1 0 1 00000   PULL  side=1 d=7  [7]=pull [6]=IfE=0 [5]=Block=1
0xF727:  111 1  0  111 | 001 00111     SET   side=0 d=7  dest=X(001) data=7
0x6001:  011 0  0  000 | 000 00001     OUT   no side d=0 dest=PINS(000) count=1
0x0642:  000 0  0  110 | 010 00010     JMP   no side d=6 cond=x--(010) addr=2
```

### Operand fields per opcode

| Op | `[7:5]` | `[4:0]` |
|---|---|---|
| JMP | condition | address |
| WAIT | polarity + source | index |
| IN | source | bit count |
| OUT | destination | bit count |
| SET | destination | 5-bit data |
| MOV | destination | op[4:3] + source[2:0] |
| PUSH/PULL | [7] dir, [6] IfF/IfE, [5] Block | 0 |
| IRQ | 0, Clr, Wait | index |

JMP conditions (`[7:5]`): `000` always, `001` `!x`, `010` `x--`, `011` `!y`, `100` `y--`, `101` `x!=y`, `110` `pin`, `111` `!osre`.

## Not in the opcodes (emulator must handle)

1. **Relocation:** JMP addresses are relative to the load offset; the loader adds the offset when writing instruction memory.
2. **Wrap points:** `.wrap_target` = 0, `.wrap` = 3 go in `EXECCTRL`, not the program. The wrap costs zero cycles.
3. **Pin mapping:** OUT base/count and side-set base live in `PINCTRL`. For UART, OUT and side-set both map to the TX pin.
4. **Clock divider:** `clkdiv = f_sys / (8 × baud)`; every UART bit is 8 state-machine cycles.

## Control FSM (2-state Mealy)

```mermaid
stateDiagram-v2
  direction LR
  [*] --> EXEC : rst
  EXEC --> EXEC : stall / "hold"
  EXEC --> EXEC : !stall and n == 0 / "advance"
  EXEC --> DELAY : !stall and n > 0 / "advance", cnt_d = n
  DELAY --> DELAY : cnt > 1 / cnt_d = cnt - 1
  DELAY --> EXEC : cnt == 1
```

| Inputs (combinational) | Outputs (to datapath) |
|---|---|
| `stall`: blocking pull and FIFO empty | `pc_we`: load `pc` ← `next_pc` |
| `n`: delay field of `imem[pc]` | `commit`: apply side effects (X, OSR, pins) |
| **State:** `cnt` (5-bit FF; EXEC iff `cnt == 0`) | `side_en`: = EXEC, even if stalled |
| | `cnt_d`: next value of `cnt` |

**Legend** for macros
- `"advance"`: `pc_we = 1, commit = 1`
- `"hold"`: `pc_we = 0, commit = 0`

**Notes**
- `next_pc = jmp_taken ? addr : (pc == wrap_top ? wrap_bottom : pc + 1)`
- Every transition happens only on a clock-divider enable tick. ADVANCE and STALL are not states: `next_pc` and `stall` are combinational, evaluated in the EXEC tick.

## Datapath

```mermaid
flowchart LR
  HOST([host]) -->|push| FIFO[TX FIFO 4x32]
  FIFO -->|pull| OSR[OSR + count]
  OSR -->|out| PINS[pins]
  PC[pc] --> IMEM[imem 32x16] --> DEC[decoder]
  DEC -->|side-set| PINS
  DEC -->|set x| X[X reg]
  X -->|x_zero| NPC[next_pc]
  NPC --> PC
  FIFO -.->|fifo_empty| CTRL{{control FSM}}
  DEC -.->|n, stall| CTRL
  CTRL -.->|pc_we, commit, side_en| PC
```

Solid = data, dashed = control/status.

| Register | Width | Written when | Next value |
|---|---|---|---|
| `pc` | 5 | `pc_we` | `next_pc` |
| `cnt` | 5 | every tick | `cnt_d` |
| `x` | 32 | `commit` and (`set x` / `out x` / `jmp x--`) | immediate / OSR bits / `x - 1` |
| `osr`, `osr_count` | 32, 6 | `commit` and (`pull` / `out`) | FIFO word, 0 / shifted, `+count` |
| TX FIFO | 4 × 32 | host push; `commit` and `pull` pops | — |
| `pins` | 32 | `commit` and `out pins`; `side_en` and side-set | OSR bits / side value |

| Status (datapath → control) | Meaning |
|---|---|
| `fifo_empty` | feeds `stall` for blocking `pull` |
| `x_zero` | feeds `jmp_taken` for `jmp x--` / `jmp !x` |

### Per-instruction trace (one byte)

| Instruction | Ticks | FSM path | TX |
|---|---|---|---|
| `pull side 1 [7]` | 1 + 7 | EXEC ("hold" while FIFO empty) → "advance" → DELAY×7 | 1 (stop / idle) |
| `set x, 7 side 0 [7]` | 1 + 7 | EXEC → "advance" → DELAY×7 | 0 (start) |
| `out pins, 1` | 1 | EXEC → "advance" | data bit |
| `jmp x-- bitloop [6]` | 1 + 6 | EXEC → "advance" (x≠0: `next_pc` = bitloop) → DELAY×6 | holds bit |

Steady state: 10 bits × 8 ticks = 80 ticks per byte, with no gap between bytes while the FIFO stays non-empty.