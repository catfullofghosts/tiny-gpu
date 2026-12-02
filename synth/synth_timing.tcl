# Out-of-context synth + place of the GPU for timing comparison.
#   vivado -mode batch -source synth/synth_timing.tcl -tclargs <DATA_BITS> <clk_ns> <tag>
set dw   [lindex $argv 0]; if {$dw  eq ""} {set dw 16}
set per  [lindex $argv 1]; if {$per eq ""} {set per 5.0}
set tag  [lindex $argv 2]; if {$tag eq ""} {set tag run}
set root [file normalize [file dirname [info script]]/..]
set out  $root/build/synth_$tag
file mkdir $out
read_verilog -sv [glob $root/src/*.sv] $root/test/vhdl/gpu_flat.sv
set_part xc7z020clg400-1
synth_design -top gpu_flat -mode out_of_context \
  -generic DATA_MEM_DATA_BITS=$dw -generic DATA_MEM_NUM_CHANNELS=8 -generic NUM_CORES=1 \
  -generic THREADS_PER_BLOCK=8 -generic PROGRAM_MEM_DATA_BITS=20
create_clock -period $per -name clk [get_ports clk]
opt_design
place_design
report_timing_summary -max_paths 1 -file $out/timing_summary.rpt
report_timing -max_paths 6 -nworst 1 -unique_pins -file $out/paths.rpt
report_utilization -file $out/util.rpt
puts "DONE $tag"
