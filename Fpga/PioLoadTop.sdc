# Clock constraints for PioLoadTop that nextpnr cannot derive (Fpga.mk passes this file with --sdc when it exists).
# --freq covers the 27 MHz board clock; the rPLL output (EthernetPLL, 27 * 40 / 9) needs its own, or nextpnr checks it
# against 27 MHz too and a PHY that misses 120 MHz would still pass.
create_clock -period 8.333 -name clk120 [get_nets clk120]
