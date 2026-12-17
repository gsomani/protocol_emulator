# Clock constraints for PioLoadTop built with the PHY at 60 MHz (make phy60Top): as PioLoadTop.sdc, 16.667 ns for the rPLL's
# output (EthernetPLL, 27 * 20 / 9).
create_clock -period 16.667 -name clk120 [get_nets clk120]
