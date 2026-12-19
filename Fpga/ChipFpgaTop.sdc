# Clock constraints for ChipFpgaTop. nextpnr's --freq covers the 27 MHz board oscillator; the chip's clocks come from the rPLL (60 MHz) and
# the toggle flop behind the global buffer (clkHalf, 30 MHz), and need their own: without them they would be checked against 27 MHz and a
# design that misses 60 or 30 MHz would still pass. The nets are named as in nextpnr's report (the chip instance's clk and clkHalf).
create_clock -period 16.667 -name clk60 [get_nets chip.clk]
create_clock -period 33.333 -name clk30 [get_nets chip.clkHalf]
