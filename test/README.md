# ASIC test (cocotb)

[test.py](test.py) drives `tt_um_pioEmulator` (through [tb.v](tb.v)) the way a host does: UART frames in, pins and
acknowledgements out. [Makefile](Makefile) takes the source files from `source_files` in [info.yaml](../info.yaml).

## RTL simulation (Verilator)

From the repository root, as the `test` workflow runs it:

```sh
make asicTest
```

It builds its own Python environment from [requirements.txt](requirements.txt); Verilator comes from the `PATH`.

## Gate-level simulation (Icarus Verilog, the PDK's cell models)

The `synth` and `gds` workflows run it on their netlists. By hand: copy the netlist (`tt_submission/tt_um_pioEmulator.v`
of a `gds` run) to `test/gate_level_netlist.v`, then, with cocotb installed:

```sh
cd test
make clean
GATES=yes PDK_ROOT=<folder that holds ihp-sg13cmos5l> make
```

`make` returns success even when a test fails: check `results.xml`.

## Waveforms

The run writes `tb.fst` (GTKWave: `gtkwave tb.fst tb.gtkw`; or `surfer tb.fst`).
