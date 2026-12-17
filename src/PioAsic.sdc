# The chip's constraints: LibreLane's scripts/base.sdc (3.1.0rc1) plus the core's divided clock. The clk port is the 60 MHz chip clock;
# the flop of src/ClockHalf.sv that drives net clkHalf divides it by 2 for the core (30 MHz). Declared as a generated clock, placement,
# CTS and the timing steps treat clkHalf as a clock (its own tree, its paths timed against the 33.3 ns period, the crossings with clk
# against the 16.7 ns one), instead of as an unconstrained data net. Used for placement and routing (PNR_SDC_FILE) and signoff
# (SIGNOFF_SDC_FILE) in src/config.json. The lines changed from base.sdc are marked (clkHalf).

set clock_name __VIRTUAL_CLK__
set port_args ""
if { [info exists ::env(CLOCK_PORT)] && $::env(CLOCK_PORT) ne "" } {
    set port_count [llength $::env(CLOCK_PORT)]

    if { $port_count == "0" } {
        puts "\[WARNING] No CLOCK_PORT found. A dummy clock will be used."
    } elseif { $port_count != "1" } {
        puts "\[WARNING] Multi-clock files are not currently supported by the base SDC file. Only the first clock will be constrained."
    }

    if { $port_count > "0" } {
        set ::clock_name [lindex $::env(CLOCK_PORT) 0]
    }
    
    set port_args [get_ports $clock_name]
    puts "\[INFO] Using clock $clock_name"
    
    set clk_input [get_port $clock_name]
    set clk_indx [lsearch [all_inputs] $clk_input]
    set all_inputs_wo_clk [lreplace [all_inputs] $clk_indx $clk_indx ""]

    # For now, LibreLane doesn't know what port the reset is
    #set rst_input [get_port resetn]
    #set rst_indx [lsearch [all_inputs] $rst_input]
    #set all_inputs_wo_clk_rst [lreplace $all_inputs_wo_clk $rst_indx $rst_indx ""]
    set all_inputs_wo_clk_rst $all_inputs_wo_clk

    if { ![info exists ::env(SYNTH_CLK_DRIVING_CELL)] } {
        set ::env(SYNTH_CLK_DRIVING_CELL) $::env(SYNTH_DRIVING_CELL)
    }

    set_driving_cell \
      -lib_cell [lindex [split $::env(SYNTH_CLK_DRIVING_CELL) "/"] 0] \
      -pin [lindex [split $::env(SYNTH_CLK_DRIVING_CELL) "/"] 1] \
      $clk_input
} else {
    set all_inputs_wo_clk [all_inputs]
    set all_inputs_wo_clk_rst $all_inputs_wo_clk
}
create_clock {*}$port_args -name $clock_name -period $::env(CLOCK_PERIOD)

# (clkHalf) the core's clock: the output of the divider flop, clk / 2
set divPin [get_pins -of_objects [get_nets clkHalf] -filter "direction == output"]
create_generated_clock -name clkHalf -source $port_args -divide_by 2 $divPin

set input_delay_value [expr $::env(CLOCK_PERIOD) * $::env(IO_DELAY_CONSTRAINT) / 100]
set output_delay_value [expr $::env(CLOCK_PERIOD) * $::env(IO_DELAY_CONSTRAINT) / 100]
puts "\[INFO] Setting output delay to: $output_delay_value"
puts "\[INFO] Setting input delay to: $input_delay_value"

set_max_fanout $::env(MAX_FANOUT_CONSTRAINT) [current_design]
if { [info exists ::env(MAX_TRANSITION_CONSTRAINT)] } {
    set_max_transition $::env(MAX_TRANSITION_CONSTRAINT) [current_design]
}
if { [info exists ::env(MAX_CAPACITANCE_CONSTRAINT)] } {
    set_max_capacitance $::env(MAX_CAPACITANCE_CONSTRAINT) [current_design]
} 

# correct resetn
set clocks [get_clocks $clock_name]
set allClocks [get_clocks *]     ;# (clkHalf) both clocks

set_input_delay $input_delay_value -clock $clocks $all_inputs_wo_clk_rst
set_output_delay $output_delay_value -clock $clocks [all_outputs]

set_driving_cell \
    -lib_cell [lindex [split $::env(SYNTH_DRIVING_CELL) "/"] 0] \
    -pin [lindex [split $::env(SYNTH_DRIVING_CELL) "/"] 1] \
    $all_inputs_wo_clk_rst

set cap_load [expr $::env(OUTPUT_CAP_LOAD) / 1000.0]
puts "\[INFO] Setting load to: $cap_load"
set_load $cap_load [all_outputs]

puts "\[INFO] Setting clock uncertainty to: $::env(CLOCK_UNCERTAINTY_CONSTRAINT)"
set_clock_uncertainty $::env(CLOCK_UNCERTAINTY_CONSTRAINT) $allClocks

puts "\[INFO] Setting clock transition to: $::env(CLOCK_TRANSITION_CONSTRAINT)"
set_clock_transition $::env(CLOCK_TRANSITION_CONSTRAINT) $allClocks

puts "\[INFO] Setting timing derate to: $::env(TIME_DERATING_CONSTRAINT)%"
set_timing_derate -early [expr 1-[expr $::env(TIME_DERATING_CONSTRAINT) / 100.0]]
set_timing_derate -late [expr 1+[expr $::env(TIME_DERATING_CONSTRAINT) / 100.0]]

if { [info exists ::env(OPENLANE_SDC_IDEAL_CLOCKS)] && $::env(OPENLANE_SDC_IDEAL_CLOCKS) } {
    unset_propagated_clock [all_clocks]
} else {
    set_propagated_clock [all_clocks]
}

