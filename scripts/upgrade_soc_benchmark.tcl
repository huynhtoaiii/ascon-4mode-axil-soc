# ==============================================================================
# Vivado Tcl Script: Upgrade soc_ascon.bd for Pure SW vs. HW/SW Benchmarking
# Target Project : D:/DoAn2/Ascon_SoC/Ascon_SoC/Ascon_SoC.xpr
#
# What this script does automatically:
#   1. Expands MicroBlaze Local Memory (ILMB + DLMB BRAM) from 16 KB -> 64 KB
#      (0x0000_0000 .. 0x0000_FFFF, fitting cleanly below Ascon IP @ 0x0001_0000)
#   2. Instantiates Xilinx AXI Timer v2.0 (axi_timer_0, single 32-bit timer)
#   3. Connects axi_timer_0 to axi_smc/M02_AXI @ 100 MHz and maps to 0x41C0_0000
#   4. Validates and saves soc_ascon.bd
#
# Usage in Vivado Tcl Console (after opening Ascon_SoC.xpr):
#   source D:/Antigravity/Ascon/scripts/upgrade_soc_benchmark.tcl
# ==============================================================================

puts "=== \[1/4\] Opening Block Design soc_ascon.bd ==="
set bd_files [get_files -quiet soc_ascon.bd]
if {[llength $bd_files] == 0} {
    error "Cannot find soc_ascon.bd! Please open D:/DoAn2/Ascon_SoC/Ascon_SoC/Ascon_SoC.xpr in Vivado first."
}
open_bd_design [lindex $bd_files 0]

puts "=== \[2/4\] Expanding MicroBlaze Local Memory (DLMB & ILMB) to 64 KB ==="
set_property range 64K [get_bd_addr_segs {microblaze_0/Data/SEG_dlmb_bram_if_cntlr_Mem}]
set_property range 64K [get_bd_addr_segs {microblaze_0/Instruction/SEG_ilmb_bram_if_cntlr_Mem}]

puts "=== \[3/4\] Adding and Connecting AXI Timer (axi_timer_0 @ 0x41C0_0000) ==="
if {[llength [get_bd_cells -quiet axi_timer_0]] == 0} {
    create_bd_cell -type ip -vlnv xilinx.com:ip:axi_timer:2.0 axi_timer_0
    set_property -dict [list CONFIG.enable_timer2 {0}] [get_bd_cells axi_timer_0]

    set cur_mi [get_property CONFIG.NUM_MI [get_bd_cells axi_smc]]
    set new_mi [expr {$cur_mi + 1}]
    set mi_pin [format "M%02d_AXI" $cur_mi]
    set_property -dict [list CONFIG.NUM_MI $new_mi] [get_bd_cells axi_smc]

    connect_bd_intf_net [get_bd_intf_pins axi_smc/$mi_pin] [get_bd_intf_pins axi_timer_0/S_AXI]
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out1] [get_bd_pins axi_timer_0/s_axi_aclk]
    connect_bd_net [get_bd_pins rst_clk_wiz_0_100M/peripheral_aresetn] [get_bd_pins axi_timer_0/s_axi_aresetn]

    assign_bd_address -target_address_space /microblaze_0/Data \
        [get_bd_addr_segs axi_timer_0/S_AXI/Reg] -range 64K -offset 0x41C00000
} else {
    puts "axi_timer_0 already exists in soc_ascon.bd - skipping creation."
}

puts "=== \[4/4\] Validating & Saving soc_ascon.bd ==="
regenerate_bd_layout
validate_bd_design
save_bd_design

puts "=================================================================="
puts " SUCCESS! soc_ascon.bd upgraded (64 KB BRAM + AXI Timer @ 0x41C00000)."
puts " Next in Vivado: Click 'Generate Bitstream', then 'File -> Export -> Export Hardware (Include bitstream)'."
puts "=================================================================="
