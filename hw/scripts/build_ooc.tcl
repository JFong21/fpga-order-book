# Out-of-context synthesis, place and route of the order_book core, for timing
# and utilization without any board I/O in the way.
#
#   vivado -mode batch -source hw/scripts/build_ooc.tcl
#   vivado -mode batch -source hw/scripts/build_ooc.tcl -tclargs -clk_ns 8.0 -part xc7a100tcsg324-1
#
# Reports land in hw/build/ooc/: timing_summary.rpt, timing_paths.rpt (worst 20),
# utilization.rpt, ram_utilization.rpt, and summary.txt with the headline numbers.

set root  [file normalize [file join [file dirname [info script]] .. ..]]
set part  xc7a100tcsg324-1
set clk_ns 10.0
set top   order_book
foreach {k v} $argv {
  switch -- $k {
    -part   { set part $v }
    -clk_ns { set clk_ns $v }
    -top    { set top $v }
  }
}
set out [file join $root hw build ooc]
file mkdir $out

set rtl [file join $root hw src rtl]
read_verilog -sv [list \
  [file join $rtl order_book_pkg.sv] \
  [file join $rtl util bram_2p.sv] \
  [file join $rtl best_tracker.sv] \
  [file join $rtl order_book.sv]]

# constraint with the requested period
set xdc [file join $out clk.xdc]
set f [open $xdc w]
puts $f "create_clock -period $clk_ns -name clk \[get_ports clk\]"
close $f
read_xdc -mode out_of_context $xdc

synth_design -top $top -part $part -mode out_of_context -flatten_hierarchy rebuilt
report_utilization -file [file join $out synth_utilization.rpt]
opt_design
place_design
phys_opt_design
route_design

report_timing_summary -max_paths 10 -file [file join $out timing_summary.rpt]
report_timing -max_paths 20 -nworst 1 -sort_by group -file [file join $out timing_paths.rpt]
report_utilization -file [file join $out utilization.rpt]
report_ram_utilization -file [file join $out ram_utilization.rpt]

set wns [get_property SLACK [get_timing_paths -setup -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -hold  -max_paths 1]]
set worst [get_timing_paths -setup -max_paths 1]
set cells [get_cells -hier -filter {IS_PRIMITIVE}]
set luts  [llength [get_cells -hier -filter {PRIMITIVE_GROUP == LUT}]]
set ffs   [llength [get_cells -hier -filter {PRIMITIVE_GROUP == FLOP_LATCH}]]
set bram  [llength [get_cells -hier -filter {PRIMITIVE_GROUP == BLOCKRAM}]]
set s [open [file join $out summary.txt] w]
foreach ch [list stdout $s] {
  puts $ch "part $part, clock $clk_ns ns"
  puts $ch "WNS $wns ns, WHS $whs ns"
  puts $ch "LUTs $luts, FFs $ffs, BRAM primitives $bram"
  puts $ch "worst path: [get_property STARTPOINT_PIN $worst] -> [get_property ENDPOINT_PIN $worst], [get_property LOGIC_LEVELS $worst] logic levels"
}
close $s
write_checkpoint -force [file join $out ${top}_routed.dcp]
