# ==============================================================================
# Portable Vivado Tcl Script: Recreate Complete Artix-7 MicroBlaze + Ascon SoC
# Works on any machine after `git clone` (100% relative paths, zero hardcoded paths).
#
# Usage:
#   vivado -mode batch -source scripts/create_soc_ascon.tcl
#   (or in Vivado Tcl Console: source scripts/create_soc_ascon.tcl)
#
# Output:
#   build_soc/Ascon_SoC.xpr  (ready for Behavioral Simulation with ascon_bench.elf
#                             and Synthesis/Implementation on xc7a200tfbv676-1)
# ==============================================================================

set repo_root [file normalize [file join [file dirname [info script]] ".."]]
set proj_dir  [file join $repo_root "build_soc"]
set ip_dir    [file join $repo_root "ip_repo"]
set tb_file   [file join $repo_root "sim" "tb_soc_benchmark.sv"]
set elf_file  [file join $repo_root "sw" "ascon_bench.elf"]

puts "=== \[1/6\] Creating Vivado Project in $proj_dir ==="
create_project Ascon_SoC $proj_dir -part xc7a200tfbv676-1 -force
set_property ip_repo_paths [list $ip_dir] [current_project]
update_ip_catalog -rebuild

puts "=== \[2/6\] Creating Block Design soc_ascon ==="
create_bd_design "soc_ascon"

# External ports (4 physical pins total)
create_bd_port -dir I -type clk -freq_hz 100000000 clk_100MHz
create_bd_port -dir I -type rst reset_rtl_0
set_property CONFIG.POLARITY ACTIVE_LOW [get_bd_ports reset_rtl_0]
create_bd_intf_port -mode Master -vlnv xilinx.com:interface:uart_rtl:1.0 uart_rtl_0

# Clocking Wizard (100 MHz MMCM, active-low reset)
create_bd_cell -type ip -vlnv xilinx.com:ip:clk_wiz:6.0 clk_wiz_0
set_property -dict [list CONFIG.RESET_TYPE {ACTIVE_LOW} CONFIG.RESET_PORT {resetn}] [get_bd_cells clk_wiz_0]

# MicroBlaze 32-bit CPU + Local Memory (64 KB) + MDM + Reset Controller
create_bd_cell -type ip -vlnv xilinx.com:ip:microblaze:11.0 microblaze_0
apply_bd_automation -rule xilinx.com:bd_rule:microblaze -config { \
    axi_intc {0} axi_periph {Enabled} cache {None} clk {/clk_wiz_0/clk_out1 (100 MHz)} \
    cores {1} debug_module {Debug Only} ecc {None} local_mem {64KB} preset {None} \
} [get_bd_cells microblaze_0]

# Connect clock & reset external ports (clk_wiz_0/locked -> dcm_locked is auto-connected by apply_bd_automation)
connect_bd_net [get_bd_ports clk_100MHz] [get_bd_pins clk_wiz_0/clk_in1]
connect_bd_net [get_bd_ports reset_rtl_0] [get_bd_pins clk_wiz_0/resetn]
connect_bd_net [get_bd_ports reset_rtl_0] [get_bd_pins rst_clk_wiz_0_100M/ext_reset_in]
if {[llength [get_bd_nets -quiet -of_objects [get_bd_pins rst_clk_wiz_0_100M/dcm_locked]]] == 0} {
    connect_bd_net [get_bd_pins clk_wiz_0/locked] [get_bd_pins rst_clk_wiz_0_100M/dcm_locked]
}

puts "=== \[3/6\] Instantiating Ascon 4-Mode IP, AXI Uartlite, and AXI Timer ==="
create_bd_cell -type ip -vlnv user.org:crypto:ascon_sp800_232_axil:1.0 ascon_sp800_232_axil_0
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_uartlite:2.0 axi_uartlite_0
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_timer:2.0 axi_timer_0
set_property -dict [list CONFIG.enable_timer2 {0}] [get_bd_cells axi_timer_0]

# AXI SmartConnect (1 Slave <- MicroBlaze M_AXI_DP, 3 Masters -> Ascon, UART, Timer)
create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 axi_smc
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {3}] [get_bd_cells axi_smc]

connect_bd_intf_net [get_bd_intf_pins microblaze_0/M_AXI_DP] [get_bd_intf_pins axi_smc/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_smc/M00_AXI] [get_bd_intf_pins ascon_sp800_232_axil_0/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_smc/M01_AXI] [get_bd_intf_pins axi_uartlite_0/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_smc/M02_AXI] [get_bd_intf_pins axi_timer_0/S_AXI]
connect_bd_intf_net [get_bd_intf_ports uart_rtl_0] [get_bd_intf_pins axi_uartlite_0/UART]

# Clocks & Resets for AXI peripherals
set clk_net [get_bd_pins clk_wiz_0/clk_out1]
set rst_net [get_bd_pins rst_clk_wiz_0_100M/peripheral_aresetn]
connect_bd_net $clk_net [get_bd_pins axi_smc/aclk]
connect_bd_net $clk_net [get_bd_pins ascon_sp800_232_axil_0/s_axi_aclk]
connect_bd_net $clk_net [get_bd_pins axi_uartlite_0/s_axi_aclk]
connect_bd_net $clk_net [get_bd_pins axi_timer_0/s_axi_aclk]

connect_bd_net $rst_net [get_bd_pins axi_smc/aresetn]
connect_bd_net $rst_net [get_bd_pins ascon_sp800_232_axil_0/s_axi_aresetn]
connect_bd_net $rst_net [get_bd_pins axi_uartlite_0/s_axi_aresetn]
connect_bd_net $rst_net [get_bd_pins axi_timer_0/s_axi_aresetn]

puts "=== \[4/6\] Assigning Fixed SoC Memory Map ==="
set_property range 64K [get_bd_addr_segs {microblaze_0/Data/SEG_dlmb_bram_if_cntlr_Mem}]
set_property range 64K [get_bd_addr_segs {microblaze_0/Instruction/SEG_ilmb_bram_if_cntlr_Mem}]
assign_bd_address -target_address_space /microblaze_0/Data [get_bd_addr_segs ascon_sp800_232_axil_0/S_AXI/reg0] -range 4K  -offset 0x00010000
assign_bd_address -target_address_space /microblaze_0/Data [get_bd_addr_segs axi_uartlite_0/S_AXI/Reg]         -range 64K -offset 0x40600000
assign_bd_address -target_address_space /microblaze_0/Data [get_bd_addr_segs axi_timer_0/S_AXI/Reg]            -range 64K -offset 0x41C00000

regenerate_bd_layout
validate_bd_design
save_bd_design

puts "=== \[5/6\] Generating HDL Wrapper & Output Products ==="
set bd_file [get_files soc_ascon.bd]
make_wrapper -files $bd_file -top
set wrapper_v [get_files -quiet "*soc_ascon_wrapper.v"]
if {[llength $wrapper_v] == 0} {
    set wrapper_v [file join $proj_dir "Ascon_SoC.gen" "sources_1" "bd" "soc_ascon" "hdl" "soc_ascon_wrapper.v"]
}
add_files -norecurse $wrapper_v
set_property top soc_ascon_wrapper [current_fileset]
update_compile_order -fileset sources_1

puts "=== \[6/6\] Adding Full-SoC Benchmark Testbench & Associating ELF ==="
add_files -fileset sim_1 -norecurse $tb_file
set_property top tb_soc_benchmark [get_filesets sim_1]
add_files -fileset sim_1 -norecurse $elf_file
set_property SCOPED_TO_REF soc_ascon [get_files -of_objects [get_filesets sim_1] "*ascon_bench.elf"]
set_property SCOPED_TO_CELLS {microblaze_0} [get_files -of_objects [get_filesets sim_1] "*ascon_bench.elf"]
update_compile_order -fileset sim_1

puts "=========================================================================="
puts " SUCCESS! Portable SoC project created at: $proj_dir/Ascon_SoC.xpr"
puts " Open it in Vivado and click 'Run Simulation -> Run Behavioral Simulation'"
puts " then type 'run all' in Tcl Console to reproduce the 15/15 SW vs HW/SW table!"
puts "=========================================================================="
