# Open findings

What the documentation audit and the code reviews of `Tools/`, `Pico/`, `Fpga/`, `Formal/` and `Asic/` found
and was **not** fixed (2026-12-25). For triage: delete a row once it is fixed or dropped.

**Summary: no known bug in the chip.** Nothing below is a fault found in the RTL that is taped out. The design freeze
blocks only the first table; the other items were left for other reasons (lower value, side demo, not yet asked for).

Columns: *Seen* is **yes** when the lines were read again and the fault confirmed from them, **review** when only the
reviewer's reading supports it. Nothing here was reproduced on hardware. *Priority* is a suggestion.

## 1. Blocked by the design freeze (RTL)

| Priority | Where | Finding | Seen |
|---|---|---|---|
| Low | `src/PioAsicTop.sv:7` | A comment says the MII takes engine pins 8 to 19; it is 8 to 20. No effect on the netlist. | yes |
| Low | `Fpga/Ethernet/EthRecorder.sv:60` | Just after arming, the recorder may trigger on the previous recording's trigger selection. FPGA only, used by the RMII demo; not in the chip. | review |

## 2. Worth a look: verification and build gaps

| Priority | Where | Finding | Seen |
|---|---|---|---|
| Medium | `Formal/PioFifo.sby` | The chip's TX FIFO (staged, SRAM macro) has no formal proof, and the netlist equivalence treats the macro as a black box. Only the `<Name>SramTb` and FIFO simulations cover it. | yes |
| Medium | `Asic/OdbStripes.py:89` | A power stripe that really crosses an SRAM obstruction would be taken for the harmless gap band and only warned about. Later IR-drop and LVS checks should catch it, and the current build passes them. | review |
| Low | `Makefile` (`phy60Sim`) | The 60 MHz Ethernet receiver and recording benches run by hand only, not in CI. | yes |

## 3. Host tools

These matter to someone who uses the tools or writes new programs. No RTL involved.

| Priority | Where | Finding | Seen |
|---|---|---|---|
| Low | `Tools/PioEthernet.py` (`RecordDecoder`) | `receive` can misread records if it starts while one is in flight. | review |
| Low | `Tools/SpiPicoCheck.py` | May read an old report line and report a false FAIL. | review |
| Low | `Tools/SwdCapture.py` (`--pico`) | Can decode a truncated capture as complete. | review |
| Low | `Tools/AsicSynth.sh:126` | A missing area report ends the script before its fallback. | review |
| Low | `Tools/EthRecorder.py`, `GateLevelXCensus.py`, `SwdCapture.py`, `PioLoad.py`, `PioTimingFigures.py` | Five small ones: a traceback for an oversized payload; unfound flops not listed; `--clk` without `--dio` overridden; a mistyped `--crcFeed` silently off; a misspelled figure name reports "up to date". | review |

## 4. Pico test partner

The Pico stands in for the other end in the board tests. A fault here can make a good chip look bad.

| Priority | Where | Finding | Seen |
|---|---|---|---|
| Low | `Pico/src/UsbDeviceCore.rs` (`SET_CONFIGURATION`), `Tools/UsbDeviceModel.py` and the C++ model | The interrupt endpoint's data toggle is not reset, as USB requires. | review |
| Low | `Pico/src/bin/I2cSlaveRegisters.rs:115` | The error LED can freeze instead of blinking, which may read as a pass. | review |
| Low | `Pico/src/bin/Ps2Device.rs` | A new host command does not discard queued replies; the queue has no overflow check. | review |
| Low | `Pico/src/Core1.rs:96` | The average step time wraps after long traffic. | yes |
| Low | `Pico/src/UsbLog.rs` | The notes say output is dropped with no terminal open; it may not be. | review |

## 5. RMII side demo (`PioLoadTopRMII`)

Kept as a 27 MHz demo by decision; low priority as a group.

| Where | Finding | Seen |
|---|---|---|
| `Tools/PioEthernet.py receive` | Cannot decode the words of `EthMacRX.pio`, which this demo uses. | yes |
| `Fpga/Sim/PioLoadTopRMIITb.cpp:327` | Not built, and out of date: expects 2 frames where the script now writes more. | yes |
| `Fpga/PioLoadTopRMII.sv:3`, `:22` | Comments say the tools work as they are, and name led3 where led4 blinks. | yes |

## 6. Stale comments and small documentation gaps

No effect on behaviour. Several `.pio` comments are shown on the website.

| Where | Finding | Seen |
|---|---|---|
| `Fpga/Ethernet/EthMacTX.pio`, `EthMacRX.pio` | 115200 baud, a 512-word FIFO, 27 MHz timing, a `RxDecoder` that no longer exists. | yes |
| `Pico/src/PioPrograms/Ps2.pio`, `Swd.pio`, `Jtag.pio` | Rates for the 27 MHz board. | yes |
| `Pico/src/PioPrograms/UsbHostRx.pio:3` | Says about 273 µs where the pages say 282 µs. | review |
| `Makefile:210`, `:217`; `Tools/JtagDueCheck.py`, `JtagPicoCheck.py`, `SwdTargetCheck.py` | SWCLK and TCK rates of 27 MHz in comments and help text. | yes |
| `Fpga/Sim/PioAsicEthernetTb.cpp:5` and other `Fpga/` comments | Name `PIO_TARGET`, `Build/FramesAsic` and `PioLoadTop`, which are gone. | yes |
| `docs/Site/Diagrams/TopLevelBlocks.svg` | Its caption mentions the PLL and the chip wrapper, which the diagram does not show. | review |

## Not defects, but open

- **Not tried on a board:** today's tool and Pico fixes. T5 (I2C) and T11 (USB) would exercise the main ones.
- **Timing margin:** the 30 MHz core clock has 11.7 % at the slow corner (`33b45cb`), the tightest figure.
- **Warnings left:** max slew, capacitance and fanout; LibreLane does not fail on them (decided 2026-12-20 not to chase).
- **Board tests not planned:** T8 against a real debug port, and the others listed in `docs/Writeup.md` section 8.
