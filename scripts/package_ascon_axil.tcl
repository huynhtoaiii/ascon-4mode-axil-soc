# Vivado Tcl Script: Package Unified 4-Mode Ascon AXI4-Lite IP for Artix-7
# Usage (from Vivado Tcl Console or command line):
#   vivado -mode batch -source scripts/package_ascon_axil.tcl

set ip_name  "ascon_sp800_232_axil"
set version  "v1_0"
set part     "xc7a200tfbv676-1" ;# Artix-7 XC7A200T-1FBV676
set ip_dir   "./ip_repo/${ip_name}_${version}"

create_project $ip_name $ip_dir -part $part -force

# Add RTL files in strict compile order (package first!)
add_files -norecurse -fileset [get_filesets sources_1] [list \
    ./rtl/ascon_pkg.sv \
    ./rtl/register.sv \
    ./rtl/asconp.sv \
    ./rtl/ascon_core.sv \
    ./rtl/ascon_axil_core.sv \
    ./rtl/ascon_axil_wrapper.v \
]

# Select 32-bit variant: V1 (1 rnd/clk), V2 (2 rnd/clk), or V3 (4 rnd/clk)
set_property verilog_define {V1} [get_filesets sources_1]
set_property top ascon_axil_wrapper [current_fileset]
update_compile_order -fileset sources_1

# Package as Vivado IP Catalog Core
ipx::package_project -root_dir $ip_dir -vendor user.org -library crypto -taxonomy /Cryptography -import_files -force
set core [ipx::current_core]
set_property name $ip_name $core
set_property display_name {Ascon NIST SP 800-232 (4 Modes) AXI4-Lite} $core
set_property description {Unified 32-bit AXI4-Lite accelerator for Ascon-AEAD128, Ascon-Hash256, Ascon-XOF128, and Ascon-CXOF128} $core

ipx::create_xgui_files $core
ipx::update_checksums $core
ipx::check_integrity $core
ipx::save_core $core

puts "=================================================================="
puts "IP packaged successfully at: $ip_dir"
puts "Add ./ip_repo in Vivado Settings -> IP -> Repository to use in Block Design."
puts "=================================================================="
