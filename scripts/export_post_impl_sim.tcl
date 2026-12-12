# Export Post-Implementation Functional & Timing Netlists + SDF from post_route.dcp
# Usage:
#   vivado -mode batch -source scripts/export_post_impl_sim.tcl

set variant "V1"
set dcp     "./build_ooc_${variant}/post_route.dcp"
set out_dir "./build_ooc_${variant}/sim_netlist"
file mkdir $out_dir

open_checkpoint $dcp

# 1. Post-Implementation Functional netlist
write_verilog -mode funcsim -force "${out_dir}/ascon_axil_wrapper_funcimpl.v"

# 2. Post-Implementation Timing netlist + SDF delay file
write_verilog -mode timesim -nolib -sdf_anno true -force "${out_dir}/ascon_axil_wrapper_timeimpl.v"
write_sdf -force "${out_dir}/ascon_axil_wrapper_timeimpl.sdf"

close_design
puts "Exported Post-Implementation Functional & Timing netlists to: $out_dir"
