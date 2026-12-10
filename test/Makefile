# Makefile
# See https://docs.cocotb.org/en/stable/quickstart.html for more info

# defaults
FST ?= -fst # Use more efficient FST format
TOPLEVEL_LANG ?= verilog
SRC_DIR = $(PWD)/../src
# the SystemVerilog that `make asicSrc` copies to src/, in the order of source_files in info.yaml (packages before their users)
PROJECT_SOURCES = $(shell sed -n 's/^    - "\(.*\.sv\)"$$/\1/p' $(PWD)/../info.yaml)

ifneq ($(GATES),yes)

# RTL simulation: Verilator, as Icarus Verilog does not read the interfaces and packages of the sources
SIM ?= verilator
SIM_BUILD				= sim_build/rtl
VERILOG_SOURCES += $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES))
# --timing for the testbench's delays; the waveform as an FST file (tb.v's $$dumpfile), as Icarus writes it; the sources are linted
# by make lint and LibreLane, so no warnings here (the testbench and the cocotb top would only add their own)
EXTRA_ARGS += --timing --trace-fst --trace-structs -Wno-fatal -Wno-lint -Wno-style

else

# Gate level simulation: Icarus Verilog (the PDK's cell models)
SIM ?= icarus
SIM_BUILD				= sim_build/gl
COMPILE_ARGS    += -DGL_TEST
COMPILE_ARGS    += -DFUNCTIONAL
COMPILE_ARGS    += -DSIM
# Cell models for the PDK in $(PDK) (ihp-sg13cmos5l or ihp-sg13g2), e.g. sg13cmos5l_stdcell.v
PDK ?= ihp-sg13cmos5l
PDK_CELL_PREFIX = $(patsubst ihp-%,%,$(PDK))
PDK_LIBS_REF = $(PDK_ROOT)/$(PDK)/libs.ref
VERILOG_SOURCES += $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_io/verilog/$(PDK_CELL_PREFIX)_io.v
# Newer PDK versions ship the UDP (user-defined primitive) models in a separate file
VERILOG_SOURCES += $(wildcard $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_udp.v)
VERILOG_SOURCES += $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_stdcell.v

# this gets copied in by the GDS action workflow
VERILOG_SOURCES += $(PWD)/gate_level_netlist.v

endif

# Allow sharing configuration between design and testbench via `include`:
COMPILE_ARGS 		+= -I$(SRC_DIR)

# Include the testbench sources:
VERILOG_SOURCES += $(PWD)/tb.v
TOPLEVEL = tb

# List test modules to run, separated by commas and without the .py suffix:
COCOTB_TEST_MODULES = test

# include cocotb's make rules to take care of the simulator setup
include $(shell cocotb-config --makefiles)/Makefile.sim
