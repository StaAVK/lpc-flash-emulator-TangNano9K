# build.tcl - build one top-level design with Gowin EDA. Run it through build.cmd.
# Usage: gw_sh build.tcl <top>
# Result: fpga/build/<top>/impl/pnr/<top>.fs
set top  [lindex $argv 0]
if {$top eq ""} { puts "usage: build.tcl <top>"; exit 2 }
set root [file normalize [file join [file dirname [info script]] ..]]
set out  $root/build/$top
file mkdir $out
cd $out

set_device -device_version C GW1NR-LV9QN88PC6/I5
foreach f [concat [glob $root/src/*.sv] [glob $root/diag/*.sv]] { add_file -type verilog $f }

# Gowin EDA uses only one .cst file: join the board pins with those of the design, if it has any.
set cst [open $out/$top.cst w]
foreach f [list $root/constr/board.cst $root/constr/$top.cst] {
    if {[file exists $f]} { set in [open $f]; puts $cst [read $in]; close $in }
}
close $cst
add_file -type cst $out/$top.cst

# A design with more clocks than the oscillator has its own timing constraints.
set sdc $root/constr/$top.sdc
if {![file exists $sdc]} { set sdc $root/constr/board.sdc }
add_file -type sdc $sdc

set_option -top_module $top
set_option -output_base_name $top
set_option -verilog_std sysv2017
set_option -print_all_synthesis_warning 1
set_option -gen_text_timing_rpt 1
# The default placement leaves the LPC inputs too far from their pins.
set_option -place_option 1
run all
puts "BUILD OK: $out/impl/pnr/$top.fs"
