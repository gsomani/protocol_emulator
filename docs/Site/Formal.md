---
title: Formal proofs
group: Verification
order: 13
---

{.lead}
Formal proofs check properties for *every* input, not only for the stimuli a testbench picks. `make formal` runs 40 SymbiYosys tasks in a few minutes; most are unbounded proofs. `make formalEthernet` runs four more, the 10BASE-T PHY's round trip at 120 MHz and at the chip's 60 MHz, which take up to about 20 minutes each, so the workflow gives each its own job. An equivalence check (`make formalNetlist`) links the SystemVerilog to the cells on the chip.

{.crumb}
**Level 1 · System.** Beside [the simulation tests](Testing.md): the FIFO, the clock divider, the whole instruction set, the SRAM program memory, both sides of the host link and the 10BASE-T PHY's round trip, each against a reference model or a set of properties.

## Overview {#formalOverview}

<div class="flow">
<div class="node sw"><b>make formal</b></div><span class="arrow">→</span>
<div class="node sw"><b>PioFifo</b><small>12 tasks</small></div>
<div class="node sw"><b>PioClockDivider</b><small>3 tasks</small></div>
<div class="node sw"><b>PioExecute</b><small>11 tasks</small></div>
<div class="node sw"><b>PioProgSram</b><small>2 tasks</small></div>
<div class="node sw"><b>HostLink</b><small>3 tasks</small></div>
<div class="node sw"><b>HostTx</b><small>9 tasks</small></div>
<div class="node sw"><b>EthernetLoop</b><small>3 tasks, make formalEthernet</small></div>
<div class="node sw"><b>PairInputEquiv</b><small>1 task, make formalEthernet</small></div>
</div>

Each checker is a SystemVerilog module in `Formal/` (`<Name>Formal.sv`) with a SymbiYosys file beside it (`<Name>.sby`) that lists its tasks; results and logs go to `Build/Formal/`. Three kinds of task:

| Task | What it shows |
|---|---|
| `prove` | The property holds for ever (k-induction). The checker states the invariants that make the induction go through. |
| `bmc` | The property holds for the first N clocks after reset. A failure gives a readable trace. |
| `cover` | The interesting cases are reachable, so a proof is not vacuous (an assumption that ruled everything out would make any assertion pass). |

The checkers read the design with the oss-cad-suite's yosys-slang frontend (`read_slang`). It takes the [interfaces](Interfaces.md) as they are written and lets a checker read the design's internal signals by hierarchical reference (`dut.wrPtr`), so nothing in `Fpga/` is there only for the proofs.

<snip from="^# Formal: SymbiYosys" src="Makefile" title="The formal rule in the Makefile" to="^\tdone"></snip>

<div class="why"><b class="whyTitle">Why proofs as well as simulations</b>

A testbench checks the cases someone thought of. The three bugs the proofs found were all outside them: a clock divider of 65535 with a fraction (a 16-bit register wrapped to 0, so a period lasted one clock instead of 65536), an `out exec` with a delay, and an EXEC'd instruction that was itself an EXEC. Every simulation passed with all three in the design. All three are fixed.

</div>

## What each checker proves {#formalCheckers}

| Checker | What is proved | Bound |
|---|---|---|
| `PioFifo` | [PioFifo](Engine.md) against a reference model: the level and full/empty always match, and an arbitrary tracked word comes out in order with its data (bypass, look-ahead read, pointer wrap). With `STAGED` (the host link's TX FIFO) the model also numbers the waiting words: a commit makes them words of the FIFO in order, a drop forgets them, and a word written in the commit's own clock still comes out right | unbounded at depths 4 and 8 and in the block-RAM branch, and staged at 4. The chip's TX FIFO, staged in the dual-port SRAM macro, is not proved (and the netlist equivalence treats the macro as a black box): the `<Name>SramTb` simulations cover it and 8; 16 clocks at 2, 4, 8 and staged at 4 |
| `PioClockDivider` | `tick` equals a phase-accumulator reference on every clock (the k-th tick comes `k × int + floor((k − 1) × frac / 256)` clocks after enable), for every setting from 1 to 65535.996 | unbounded |
| `PioExecute` | The instruction set: `PioExecute` and its two `PioPinUpdate` against `PioIsaSpec.sv`, a reference written from the RP2040/RP2350 datasheets and the engine's documented differences. One step from any state, instruction and setting, with FIFO levels up to 64 (the chip's deepest), so a complete proof for every program; the state invariants it assumes are shown to be kept | complete (the logic has no registers) |
| `PioProgSram` | A `PioBlock` with the program in flops (FPGA) against one with it in the IHP SRAM macro (ASIC, registered read): pins, FIFO ports and IRQ flags equal on every clock | unbounded |
| `HostLink` | [FrameParser](HostLink.md) against a model of the frame format (every event, index, byte, status and time-out); `ProgramLoader` writes only while the engine is stopped, never in the clock before it starts, every byte where it belongs; `DataPush` writes every word of a data frame into the staged TX FIFO the clock after its fourth byte (the frame's own word, never into a full FIFO), one `done` per frame with the right status, a commit hands over exactly the frame's words, a refused or failed frame's words are dropped, and nothing waits between frames | unbounded |
| `HostTx` | [HostResponder](HostLink.md) against a reader of the frames it sends, for any byte sink: only whole, well-formed frames with a correct checksum; each acknowledgement sent once with its status and engine; each engine's RX words sent in FIFO order, once, unchanged, a FIFO popped only for the word about to go out; a waiting acknowledgement goes next; data alternates between the engines when both have words; a byte on offer stays until taken. Proved with 2 words per data frame and at the chip's 64. `HostUartTx`: the line is the 8N1 waveform of each byte, `ready` exactly when idle | unbounded (the UART at the chip's 10 clocks per bit, 30 MHz / 3 Mbaud; at 43, the first ASIC's; and at 2 and 3) |
| `EthernetLoop` | The [10BASE-T PHY](TopLevel.md#ethernetLoop): `EthernetTX` into `EthernetRX`, any frame from a MAC model (6 to 15 preamble nibbles, up to 4 data nibbles, link pulses before and after): every data nibble comes out on RXD in order with RX_DV, within 99 + 48 k clocks, then one end rise with RX_DV = 0 within 100 clocks of TX_EN going low, and no other rise of RX_CLK; again at the chip's own settings (60 MHz, 6 clocks a bit, the receiver on both clock edges), within 70 + 24 k clocks | 700 clocks (`abc bmc3`) |
| `PairInputEquiv` | `PairInputIdeal`, which the 60 MHz round trip uses in place of the receiver's input stage, equals the real `PairInput` for wires that change on a rising edge | 20 clocks |

## The instruction set in one step {#formalIsa}

`PioExecute` is the engine's whole next-state logic and holds no registers: the state lives in `PioEngine`. So a check with every input free (the state, the instruction word, every setting, the pins, the FIFO status and the IRQ flags) that compares one step of the design with one step of the reference covers every reachable state and every program at once. The reference uses the datasheet's raw encodings rather than `PioIsaPkg`'s names, and bit loops rather than the design's masks and rotators, so that a mistake in one is unlikely to be repeated in the other.

<snip src="Formal/PioIsaSpec.sv" title="PioIsaSpec.sv: what the reference assumes" until="^`default_nettype"></snip>

<snip from="^module" src="Formal/PioIsaSpec.sv" title="PioIsaSpec.sv: the reference model"></snip>

<snip src="Formal/PioExecuteFormal.sv" title="PioExecuteFormal.sv: the harness, the assumptions and the comparison"></snip>

## The SRAM program memory {#formalMiter}

On the ASIC the program can sit in an IHP SRAM macro, which reads one clock late, so the engine asks for the next instruction a clock early (`PROG_SRAM`). The miter runs a block with each memory side by side on the same inputs. Its invariants say the two engines' registers are equal and that the SRAM's output register holds the word at the pc while the engine runs. The vendor's behavioural model is used as it is, copied by `make formal` to `Build/Formal/Sram/` without `` `celldefine `` (slang keeps a cell's boundary, so the checker could not look inside it).

<snip src="Formal/PioProgSramFormal.sv" title="PioProgSramFormal.sv"></snip>

## The other checkers {#formalOthers}

<snip src="Formal/PioFifoFormal.sv" title="PioFifoFormal.sv: FIFO scoreboard and induction invariants"></snip>

<snip src="Formal/PioClockDividerFormal.sv" title="PioClockDividerFormal.sv: the phase-accumulator reference"></snip>

<snip src="Formal/HostLinkFormal.sv" title="HostLinkFormal.sv: frame-format model, loader and data-push properties"></snip>

<snip src="Formal/HostTxFormal.sv" title="HostTxFormal.sv: the frame reader, the order properties and the responder's invariants"></snip>

<snip src="Formal/HostUartTxFormal.sv" title="HostUartTxFormal.sv: the 8N1 waveform reference"></snip>

## The 10BASE-T round trip {#formalEthernet}

The PHY's transmitter and receiver are joined pad to pad with ideal timing, and a MAC model at 120 MHz changes TXD and TX_EN one clock after each rise of TX_CLK, as the engine's program would. A scoreboard checks every rise of RX_CLK. The bound has to hold a whole frame: 48 clocks a nibble, so 700 clocks is a frame of up to 4 data nibbles with its preamble, the end, and a link pulse after it (scaled down to every 100 clocks). At that depth smtbmc with bitwuzla managed about 100 clocks in 15 minutes, so the `bmc` task uses ABC's bit-level `bmc3` (about 7 minutes; the check fails with 5 preamble nibbles, so it does find faults); the scoreboard is read and written through loops rather than a variable part-select, which would leave `x` in the AIGER model ABC reads. Jitter, skew and clock offset are left to `EthernetRXTb` ([testing](Testing.md)).

The check found how much preamble the receiver needs. With 5 nibbles of `5` before the `D` it fails, in a frame that starts right after a link pulse: the pulse leaves the line reading high, so the frame's first edge is a bit boundary, the receiver loses a bit while it locks, and 16 bits to raise the carrier plus 8 for the delimiter no longer fit. From 6 nibbles on, every frame comes through; a real frame has 15.

### At the chip's settings {#formalEthernet60}

The chip's PHY is not the 120 MHz one: it runs on the 60 MHz chip clock with 6 clocks a bit (`PHY_60` in the checker, the settings of `src/PioAsicEthernet.sv`), so a nibble is 24 clocks, and its receiver samples the pair on both clock edges (`PairInput` with `HALF_SAMPLES`) to place an edge to half a clock. `bmc60` runs the same checker at those settings: it passes at 700 clocks with latency bounds of 70 clocks for the first data nibble and for the end rise (and 90; a bound of 50 fails at clock 245, since a data nibble can take 51 clocks), and a nibble `k` within 70 + 24 `k` clocks. `cover60` (frames of 2 data nibbles at most) reaches a frame with no data (step 232), a whole frame (293) and a link pulse after a frame (326), so `bmc60` cannot pass vacuously.

The falling-edge flops are the one thing the single-clock proof (`abc bmc3`) cannot hold; turning on multiclock made each step take minutes by step 147. So these two tasks read `PairInputIdeal.sv`, the same module with the two falling-edge flops replaced by a wire. In the proof the transmitter's flops drive the wires, which change only just after a rising edge, so a falling-edge sample half a clock later sees what the first rising-edge flop takes one clock after it: at a rising edge the two falling-edge flops hold what `syncA` holds. `PairInputEquiv` proves that against the real `PairInput` for any wires that change on a rising edge (40 steps; a deliberately broken copy fails it).

What the stand-in leaves out is what the falling-edge flops are for: a partner whose clock is not locked to ours, whose edges land at any point in a clock. Jitter tolerance, clock offset and skew are checked by simulation (`EthernetRX60Tb`, `EthernetRecording60Tb` with recordings of a real PHY), not by this proof.

<snip src="Formal/EthernetLoopFormal.sv" title="EthernetLoopFormal.sv: the MAC model and the scoreboard"></snip>

## From the SystemVerilog to the chip {#formalEquiv}

An equivalence check (EQY) covers the step between the code that is proved and simulated and the chip. `Formal/AsicNetlist.eqy` proves the routed gate-level netlist of a GDS run equivalent to that run's `src/`, the SystemVerilog every other check uses too (the files its `info.yaml` lists, read with yosys-slang, as LibreLane does), with the cells' logic taken from the PDK's Liberty file; the flow's own LVS then ties the layout to that netlist. It pairs every flip-flop by name, so each partition is the logic in front of one flip-flop and a pass is an unbounded proof.

Synthesis re-encodes two state machines one-hot (`core.responder.state`, `core.uart.state`). The `[recode]` sections map them back with the table from the synthesis log, and on the RTL side the codes those machines never take are made don't-care (`Formal/FsmStateSanitize.v`), since a partition sees the state register as a free input. Flip-flops that synthesis removed as constant (the pad synchronisers the ASIC ties low, and three registers without a reset that are only ever written one value) are removed from the RTL side too, and a flip-flop that drives an output port is matched by the port's name. The netlist is only as recent as the last GDS run: after a change under `src/` is pushed and the `gds` workflow (which runs on every push) has finished, run `make gdsNetlist formalNetlist`. The quicker `synth` workflow, also on every push, synthesises and places the design in minutes and runs the cocotb tests on the synthesised netlist at gate level.

**The SRAM macros.** The program memories and the TX FIFOs are SRAM macros (`RM_IHPSG13_1P_64x16_c2`, `RM_IHPSG13_2P_64x32_c2`). Both sides read their Liberty files as black boxes and turn their pins inside out (`expose -evert`): the macros' inputs become outputs that are compared, their outputs inputs that both sides share. So the check proves every signal into a macro and every use of what comes out, not the macro itself (that is the foundry's). Four rules make the partitions fit the macros, each commented in the file: the macros' clock pins are one partition with the clock divider (`merge`; as separate partitions each read the divider through a different pin name), a program memory's read enable is in one partition with its address (the netlist picks the address with `A_REN`, the inverse of `A_WEN`), the netlist's name for the Manchester decoder's low phase bits (`edgePhase[0..4]`) is matched to the RTL's `phase[0..4]`, and the host UART receiver's three counters are proved with yosys's own induction over 4 steps (`sat`), where the one-step `sby` induction stops at states the receiver never reaches.

**Result (2026-12-21):** the routed netlist of `33b45cb` (the `gds` run that passed with the precheck, joinRx merged) is equivalent to its `src/`: all 3,087 partitions proved, in 1 h 24 min with 8 jobs (`make formalNetlist GDS_DIR=Build/Gds/33b45cb`).

The netlist is only as recent as the last GDS run. For a quicker check, `make asicSynth formalSynth` synthesises the current `src/` locally the way the workflow does and checks that netlist; it covers synthesis only, not place and route ([the ASIC's build and checks](TopLevel.md#asicTop)).

<snip src="Formal/AsicNetlist.eqy" title="AsicNetlist.eqy"></snip>

## Assumptions and limits {#formalAssumptions}

- The settings are valid and are held while the engine runs: side-set count up to 5 (at least 1 when optional), SET count up to 5, OUT count up to 32, STATUS source 0 to 2. The host tools write only such settings. The loader does not check them: a side-set count of 6 or 7 makes `PioDecode` select a bit that does not exist, so side-set is then undefined.
- The program is written only while the engine is stopped, which `ProgramLoader` guarantees (proved in `HostLink`).
- A new acknowledgement is requested only when none is waiting: the host waits for each one, and `HostResponder` holds one request while another frame goes out (a second would overwrite it).
- Host bytes arrive at least 2 clocks apart; the UART gives hundreds. With back-to-back bytes the last program word would be written in the very clock before the engine starts, too late for the SRAM.
- Parameters are scaled down where the real ones would only slow the solver: FIFO depths 2 to 8, a time-out of 5 clocks, 2 words per data frame (`HostTx:proveAsic`: the chip's 64), a link pulse every 100 clocks instead of 16 ms. A load frame keeps its real 43 setting bytes and up to 64 words.
- Three slow tasks pass but are in neither `make formal` nor `make formalEthernet`: `PioProgSram` `bmc` (20 clocks, about 35 minutes), `HostLink` `deep` (70 clocks with back-to-back bytes: a whole load frame, then data frames; about 20 minutes) and the 120 MHz `EthernetLoop` `cover` (a frame with no data at clock 453, a link pulse after a frame at 551, a whole frame of 2 data nibbles at 575; about 20 minutes). The `EthernetLoop` `bmc` cannot pass vacuously: its latency assertions fail unless every frame comes through. The 60 MHz `cover60` is in `make formalEthernet`.
- The 60 MHz round trip has ideal wires and is bounded (700 clocks, a frame of up to 4 data nibbles). Jitter, skew and a partner's clock offset are not in it; `EthernetRX60Tb` and `EthernetRecording60Tb` cover them ([testing](Testing.md)).

<details class="detail" data-level="1"><summary>Running one task by hand</summary><div class="detailBody">

From `Formal/`: `sby -f -d ../Build/Formal/PioExecute_op3 PioExecute.sby op3`. A failing `bmc` or basecase leaves a trace in `engine_0/trace.vcd`; a failing induction step leaves `trace_induct.vcd`, a state that satisfies the invariants but breaks a property one step later (either a bug or a missing invariant). The SRAM tasks need the copied macro model first: `make Build/Formal/Sram/RM_IHPSG13_1P_64x16_c2.v Build/Formal/Sram/RM_IHPSG13_1P_core_behavioral.v`.

</div></details>
