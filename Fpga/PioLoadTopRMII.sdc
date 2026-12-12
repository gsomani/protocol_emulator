# Clock constraints for PioLoadTopRMII that nextpnr cannot derive (Fpga.mk passes this file with --sdc when it exists).
# --freq covers the 27 MHz board clock; the RTL8201F's 50 MHz REF_CLK comes in on a pin and needs its own. The net is
# the one after the input buffer (clockRMII in PioLoadTopRMII.sv): constraining the port's net (clockREF) leaves the
# flops checked against 27 MHz.
create_clock -period 20 -name clockRMII [get_nets clockRMII]
# EthRecorder's 120 MHz, from the rPLL (EthernetPLL), as in PioLoadTop.sdc
create_clock -period 8.333 -name clk120 [get_nets clk120]
