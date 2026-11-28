# NEXTUP — PIO emulator (`baby-tx-uart`)

_Last updated: 2026-11-25_

## ▶ Now: C1 — SV decoder

`src/pio_decode.sv` (pure `always_comb`) + cocotb test comparing it to `model/pio/decode.py`.

- [ ] Module ports: `instr[15:0]`, side-set config in → `op, side_en, side, delay, f3, f5` out
- [ ] cocotb test: all 4 + 6 program words, then random 16-bit words vs `decode()`
- [ ] Runs under `make SIM=verilator` (and Icarus)

## ⏭ Up next

1. **C2** — SV control (`cnt`, `stall`, `next_pc`) + datapath for `uart_tx`
2. **C3** — cocotb TB: RTL vs golden model, cycle by cycle
3. **Clock divider** — fractional `clkdiv` → `tick` enable (model + RTL); turns ticks into real time: baud = f_sys / (clkdiv × 8)

## 🅿 Parked

- Bake OSS CAD Suite + `liblz4-dev` + `PATH` into the template Dockerfile (then FST traces)
- `CLAUDE.md` for the repo (layout, commands, conventions)
- Hardcaml track (later)

## ✅ Done

- Codespace env: Verilator 5.055 (OSS CAD Suite in `~`), `make SIM=verilator` passes
- Golden model `model/`: decode, `step()`, pull/set/out/jmp, checker, trace script — 264 tests
- Docs: opcodes, 2-state Mealy control FSM, datapath (`docs/pio_uart_tx_opcodes.md`)
- Lesson 2: `uart_tx_noside` (6 instr, latched `set pins`) in `programs.py` + tests — **521 tests pass**
- WaveDrom timing diagram for one `uart_tx` frame (gap = arbitrary idle; final stop = stall, not `pull [7]`)

## Conventions

- FSMs: Mermaid state diagram → inputs | outputs table → **Legend** for macros (`"advance"`, `"hold"`)
- Golden model is the spec; RTL must match it cycle for cycle
