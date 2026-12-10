---
title: SystemVerilog interfaces
group: Hardware, top down
order: 8
---

{.lead}
SystemVerilog interfaces bundle related signals into one port, so a module with thirty wires needs one line to connect it. Each has two **modports** that fix the direction of every signal for each side.

{.crumb}
**Level 4 · Supporting.** Used by the [host link](HostLink.md), the [engine](Engine.md) and the [top level](TopLevel.md). Read it when a port list in the source looks unfamiliar.

## Why interfaces? {#why}

The host-link modules pass frames, byte streams, FIFO ports and 26 configuration values to each other. Without interfaces every instantiation would list each signal by hand. Here, a connection looks like `.frame(frame)`, and the modport (`FrameIf.parser` vs `FrameIf.sink`) lets the compiler check directions.

<div class="callout">

yosys (through yosys-slang) and Verilator read the interfaces as they are; `sv2v`, which makes the ASIC's plain Verilog (see [Build flow](BuildFlow.md#makefiles)), inlines each into the modules that use it. They carry no logic.

</div>

## Where interfaces are used and where not {#plainPorts}

- **Interface ports:** `PioEngine`, `PioExecute`, `PioBlock`, `PioConfigRegs` and `PioPinUpdate` take the interfaces above, so their port lists are short. `PioPinUpdate` takes the pin mapping as `PioPinCfgIf.user` and the writers' requests as `PinWriteIf.target`.
- **Plain-port helpers:** the other small combinational modules below `PioExecute` (`PioOperands`, `PioFifo`, ...) keep plain ports.
- **PioPads** keeps plain ports (`pad`, `oeInvert`, `pinsOut`, `pinsDir`, `pinsIn`) because it has an `inout`. `sv2v` (the ASIC's `src/`) inlines a module with an interface port into its parent and then turns an `inout` into a one-way connection, which would stop the pad level (and the pull-up) from reaching `pinsIn`. The parent connects the members of its `PioPinsIf` to the pads, so the `pads` modport is unused.

<details class="detail" data-level="1"><summary>sv2v and interface ports</summary><div class="detailBody">

`sv2v` cannot convert a module with an interface port on its own. It inlines the module into whatever instantiates it, which then refers to the signals hierarchically. The Makefile passes the interfaces, the packages and every module with an interface port (found with the pattern `If.modport name`) to each conversion. Those modules' own `.v` files are empty and their logic appears inside the generated parent. Because of the inlining, a testbench instance of an interface should not share a name with a testbench variable (for example `frame` or `out`).

</div></details>

## The interfaces and packages {#summary}

| Interface | Carries | Sides (modports) | Used between |
|---|---|---|---|
| [ByteStreamIf](#byteStreamIf) | One byte with `valid`/`ready` | `source`, `sink` | `HostUartRx` → `FrameParser`; `HostResponder` → `HostUartTx` |
| [FrameIf](#frameIf) | The pieces of a parsed host frame | `parser`, `sink` | `FrameParser` → `ProgramLoader`, `DataPush`, `PioLoadCore` |
| [WritePortIf](#writePortIf) | `wrEn`, `addr`, `data` (parameterised widths) | `writer`, `target` | Loader → config registers (6/8 bit), loader → program RAM (`PROG_ADDR_BITS` = 6 / 16 bit) |
| [PioProgramCfgIf](#pioConfigIfs) | Wrap bounds and side-set layout (what the assembler reports) | `regs`, `user` | `PioConfigRegs` → `PioEngine`, `PioExecute` |
| [PioClockCfgIf](#pioConfigIfs) | Clock divider `clkDivInt`, `clkDivFrac` | `regs`, `user` | → `PioEngine` |
| [PioPinCfgIf](#pioConfigIfs) | Pin mapping (in/out/set/side-set bases and counts, JMP pin), initial pin values and directions, pad inversion | `regs`, `user` | → `PioEngine`, `PioExecute`; `padOeInvert` → `PioPads` |
| [PioShiftCfgIf](#pioConfigIfs) | Shift direction, autopush/autopull, thresholds, STATUS source | `regs`, `user` | → `PioEngine`, `PioExecute` |
| [PinWriteIf](#pinWriteIf) | One pin vector's write requests from the three writers (OUT/MOV, SET, side-set): an enable and data each, plus the side-set count | `requester`, `target` | `PioExecute` → `PioPinUpdate` in `PioEngine`, one for the levels and one for the directions |
| [PioPinsIf](#pioPinsIf) | 32 pin in/out/direction signals | `engine`, `pads` | `PioBlock`, `PioLoadCore`, the top level and the testbenches. `PioPads` takes the members as plain ports ([why](#plainPorts)) |
| [TxPortIf](#txPortIf) | CPU side of the TX FIFO | `producer`, `fifo` | `DataPush` → `PioBlock` |
| [RxPortIf](#rxPortIf) | CPU side of the RX FIFO | `consumer`, `fifo` | `PioBlock` → `HostResponder` |

Three **packages** in the same folder hold shared definitions: [HostProtocolPkg](#hostProtocolPkg) (frame constants), [PioIsaPkg](#pioIsaPkg) (the instruction encodings and the program memory size) and [PioStatePkg](#pioStatePkg) (the state-machine registers as one struct).

### ByteStreamIf {#byteStreamIf}

A byte moves when `valid` and `ready` are both high on the same clock. `HostUartRx` is a source that cannot wait (it ignores `ready`); `FrameParser` always accepts (`ready = 1`); `HostUartTx` lowers `ready` for the ten bit times it needs to send a byte.

<snip from="^interface" src="Fpga/Interfaces/ByteStreamIf.sv" title="Source"></snip>

### FrameIf {#frameIf}

The parser's outputs as pulses: `frameStart` (type accepted), `payloadValid` per byte with its `payloadIdx`, then exactly one of `endOk` or `endBad` (with a `status` code). Payload bytes are passed on before the checksum is known, so consumers must not act on them until `endOk`.

<snip from="^interface" src="Fpga/Interfaces/FrameIf.sv" title="Source"></snip>

### WritePortIf {#writePortIf}

The generic "write `data` to `addr` when `wrEn`" port. Parameters set the widths: configuration bytes use 5-bit address and 8-bit data; the program memory uses 5-bit address and 16-bit data.

<snip from="^interface" src="Fpga/Interfaces/WritePortIf.sv" title="Source"></snip>

### The four configuration interfaces {#pioConfigIfs}

All the settings the Pico sets in Rust (`Config`) and the assembler reports (wrap, side-set) are split by purpose into four interfaces. `PioConfigRegs` drives them from a load frame (the testbenches drive them from C++); `PioBlock` and `PioEngine` read them. `padOeInvert` sits in `PioPinCfgIf` but is used by `PioPads`, not by the engine.

<snip from="^interface" src="Fpga/Interfaces/PioProgramCfgIf.sv" title="PioProgramCfgIf"></snip>

<snip from="^interface" src="Fpga/Interfaces/PioClockCfgIf.sv" title="PioClockCfgIf"></snip>

<snip from="^interface" src="Fpga/Interfaces/PioPinCfgIf.sv" title="PioPinCfgIf"></snip>

<snip from="^interface" src="Fpga/Interfaces/PioShiftCfgIf.sv" title="PioShiftCfgIf"></snip>

### PinWriteIf {#pinWriteIf}

The requests to update one 32-bit pin vector in one cycle. `PioExecute` fills two of them, `levelReq` for the output levels and `dirReq` for the directions, and `PioPinUpdate` applies OUT/MOV, then SET, then side-set, so a later writer overrides an earlier one on the same pin. Where each writer's data lands comes from the `PioPinCfgIf` bases and counts.

<snip from="^interface" src="Fpga/Interfaces/PinWriteIf.sv" title="PinWriteIf"></snip>

### PioPinsIf {#pioPinsIf}

<snip from="^interface" src="Fpga/Interfaces/PioPinsIf.sv" title="Source"></snip>

### TxPortIf and RxPortIf {#txPortIf}

The CPU side of the engine's FIFOs. For the TX FIFO the CPU pushes with `wrEn` and watches `full`/`level`. For the RX FIFO `rdData` always shows the oldest word and `rdEn` pops it.

<snip from="^interface" src="Fpga/Interfaces/TxPortIf.sv" title="TxPortIf"></snip>

### RxPortIf {#rxPortIf}

<snip from="^interface" src="Fpga/Interfaces/RxPortIf.sv" title="RxPortIf"></snip>

## Packages {#packages}

### HostProtocolPkg {#hostProtocolPkg}

The frame constants (magic bytes `A5 5A`, frame types `01 02 81 82`, `TYPE_ENGINE1` that makes them `11 12 91 92` for engine 1, the 43-byte header size `HEADER_BYTES` and the six status codes) live in one place, imported by `FrameParser`, `ProgramLoader`, `DataPush` and `HostResponder`. `Tools/PioFrame.py` holds the same values on the Python side.

<snip from="^package" src="Fpga/Interfaces/HostProtocolPkg.sv" title="HostProtocolPkg"></snip>

### PioIsaPkg {#pioIsaPkg}

Named encodings of the instruction fields (opcodes, sources, destinations, conditions), used by the decode and execute logic instead of raw binary numbers, and the program memory size: `PROG_ADDR_BITS` = 6, so 64 words per engine. `Tools/PioToHex` and `Tools/PioFrame.py` hold the same value and `PioFrameTest.py` checks that they agree. See [relative jumps](Engine.md#relativeJumps) for programs longer than 32 words.

<snip from="^package" until="typedef enum" src="Fpga/Interfaces/PioIsaPkg.sv" title="PioIsaPkg: the program memory size"></snip>

### PioStatePkg {#pioStatePkg}

The registers of one state machine as a single packed struct, `pioState_t`. `PioEngine` holds the current value `st`, `PioExecute` computes the next value `nst`, and after reset or while the engine is disabled the state becomes `STATE_RESET`.

<snip from="^package" src="Fpga/Interfaces/PioStatePkg.sv" title="PioStatePkg"></snip>
