# Vivado Out-of-Context (OOC) Synthesis & Implementation Script for Artix-7
# Solves I/O pin overutilization ("thiếu cổng / Place 30-415") when evaluating
# LUT/FF/Fmax/Power standalone before integrating into a MicroBlaze SoC.
#
# Usage:
#   vivado -mode batch -source scripts/synth_ooc_artix7.tcl

# Guard against running non-project script while a GUI project is open
if {[current_project -quiet] ne ""} {
    error "Hay dong Project dang mo (File -> Close Project) hoac chay bang PowerShell: vivado -mode batch -source scripts/synth_ooc_artix7.tcl"
}

set part        "xc7a200tfbv676-1" ;# Artix-7 XC7A200T-1FBV676
set variant     "V1"               ;# V1 (1 rnd/clk), V2 (2 rnd/clk), or V3 (4 rnd/clk)
set target_clk  10.0               ;# 10 ns = 100 MHz
set out_dir     "./build_ooc_${variant}"
file mkdir $out_dir

read_verilog -sv [list \
    ./rtl/ascon_pkg.sv \
    ./rtl/register.sv \
    ./rtl/asconp.sv \
    ./rtl/ascon_core.sv \
    ./rtl/ascon_axil_core.sv \
]
read_verilog ./rtl/ascon_axil_wrapper.v

# Out-of-context synthesis (no IOBUFs inserted -> true internal IP area/Fmax/power)
synth_design -top ascon_axil_wrapper -part $part -mode out_of_context -verilog_define $variant

# Apply 100 MHz clock constraint
create_clock -name s_axi_aclk -period $target_clk [get_ports s_axi_aclk]

# Run full Place & Route (Implementation)
opt_design
place_design
phys_opt_design
route_design

# Generate utilization, timing, and power reports
report_utilization    -file "${out_dir}/utilization.rpt"
report_timing_summary -file "${out_dir}/timing_summary.rpt"
report_power          -file "${out_dir}/power.rpt"
write_checkpoint -force "${out_dir}/post_route.dcp"

puts "=================================================================="
puts "OOC Synthesis & Implementation complete! Reports in: $out_dir"
puts "=================================================================="
