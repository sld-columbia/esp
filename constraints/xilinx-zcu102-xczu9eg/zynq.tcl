# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0
# Configure ZYNQ MP SoC block: AXI-to-AHB-L adapter (host -> ESP) and
# AXI SmartConnect (ESP memory tile -> PS-side DDR4)

set AHBDW [lindex $argv 0]
# PS DDR4 SODIMM type (make variable ZYNQ_DDR): "preset" or "1rx16"
set ZYNQ_DDR [expr {$argc > 1 ? [lindex $argv 1] : "preset"}]

# Create block design
create_bd_design "zynqmpsoc"

# ZYNQ MP SoC PS
create_bd_cell -type ip -vlnv xilinx.com:ip:zynq_ultra_ps_e:3.5 zynq_ultra_ps_e_0
apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e -config {apply_board_preset "1" }  [get_bd_cells zynq_ultra_ps_e_0]
set_property -dict [list \
			CONFIG.PSU__PSS_REF_CLK__FREQMHZ {33.333333} \
			CONFIG.PSU__MAXIGP0__DATA_WIDTH {32} \
			CONFIG.PSU__USE__S_AXI_GP0 {1} \
			CONFIG.PSU__SAXIGP0__DATA_WIDTH $AHBDW \
			CONFIG.PSU__USE__M_AXI_GP1 {0} \
			CONFIG.PSU__USE__IRQ0 {0} \
			CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ {75} \
		       ] [get_bd_cells zynq_ultra_ps_e_0]

# PS DDR4 SODIMM. The board preset matches the 4 GB 1Rx8 module shipped with
# the ZCU102 (x8, 4 Gbit chips, 2 bank-group bits).
# ZYNQ_DDR=1rx16: 4 GB 1Rx16 module (x16, 8 Gbit chips, 1 bank-group bit,
# 16 row bits). With the preset on such a module, address bit 14 is ignored
# and memory wraps every 16 KB. Speed/timings are kept from the preset (2133P).
switch -- $ZYNQ_DDR {
    preset { }
    1rx16 {
	set_property -dict [list \
				CONFIG.PSU__DDRC__DRAM_WIDTH {16 Bits} \
				CONFIG.PSU__DDRC__DEVICE_CAPACITY {8192 MBits} \
				CONFIG.PSU__DDRC__BG_ADDR_COUNT {1} \
				CONFIG.PSU__DDRC__ROW_ADDR_COUNT {16} \
			       ] [get_bd_cells zynq_ultra_ps_e_0]
    }
    default {
	error "zynq.tcl: unknown ZYNQ_DDR '$ZYNQ_DDR' (expected preset or 1rx16)"
    }
}

# AXI-to-AHB-L
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_ahblite_bridge:3.0 axi_ahblite_bridge_0
connect_bd_intf_net [get_bd_intf_pins axi_ahblite_bridge_0/AXI4] [get_bd_intf_pins zynq_ultra_ps_e_0/M_AXI_HPM0_FPD]
set_property -dict [list \
			CONFIG.C_S_AXI_SUPPORTS_NARROW_BURST {1} \
		       ] [get_bd_cells axi_ahblite_bridge_0]
make_bd_intf_pins_external  [get_bd_intf_pins axi_ahblite_bridge_0/M_AHB]

# ESP memory tile (AXI master) -> SmartConnect -> PS-side DDR4 (S_AXI_HPC0_FPD)
create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 S_AXI_ESP
set_property -dict [list \
			CONFIG.PROTOCOL {AXI4} \
			CONFIG.ADDR_WIDTH {32} \
			CONFIG.DATA_WIDTH $AHBDW \
			CONFIG.ID_WIDTH {4} \
			CONFIG.HAS_REGION {0} \
			CONFIG.HAS_QOS {1} \
			CONFIG.HAS_LOCK {1} \
			CONFIG.HAS_CACHE {1} \
			CONFIG.HAS_PROT {1} \
			CONFIG.ARUSER_WIDTH {0} \
			CONFIG.AWUSER_WIDTH {0} \
			CONFIG.WUSER_WIDTH {0} \
			CONFIG.RUSER_WIDTH {0} \
			CONFIG.BUSER_WIDTH {0} \
			CONFIG.FREQ_HZ {75000000} \
		       ] [get_bd_intf_ports S_AXI_ESP]
create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_esp
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1}] [get_bd_cells smartconnect_esp]
connect_bd_intf_net [get_bd_intf_ports S_AXI_ESP] [get_bd_intf_pins smartconnect_esp/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins smartconnect_esp/M00_AXI] [get_bd_intf_pins zynq_ultra_ps_e_0/S_AXI_HPC0_FPD]

# Connect clock and reset
apply_bd_automation -rule xilinx.com:bd_rule:clkrst -config { Clk {/zynq_ultra_ps_e_0/pl_clk0 (75 MHz)} Freq {75} Ref_Clk0 {} Ref_Clk1 {} Ref_Clk2 {}}  [get_bd_pins zynq_ultra_ps_e_0/maxihpm0_fpd_aclk]
# Clock the ESP->DDR path with pl_clk0 (skip pins the automation already connected)
foreach pin {smartconnect_esp/aclk zynq_ultra_ps_e_0/saxihpc0_fpd_aclk} {
    if {[llength [get_bd_nets -quiet -of_objects [get_bd_pins $pin]]] == 0} {
	connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins $pin]
    }
}
if {[llength [get_bd_nets -quiet -of_objects [get_bd_pins smartconnect_esp/aresetn]]] == 0} {
    connect_bd_net [get_bd_pins rst_ps8_0_75M/peripheral_aresetn] [get_bd_pins smartconnect_esp/aresetn]
}
make_bd_pins_external  [get_bd_pins rst_ps8_0_75M/peripheral_reset]
create_bd_port -dir O -type clk pl_clk0
connect_bd_net [get_bd_pins /zynq_ultra_ps_e_0/pl_clk0] [get_bd_ports pl_clk0]

# Map address space A53 Master, ESP slave (4GB)
assign_bd_address [get_bd_addr_segs {M_AHB_0/Reg }]
set_property offset 0x0400000000 [get_bd_addr_segs {zynq_ultra_ps_e_0/Data/SEG_M_AHB_0_Reg}]
set_property range 4G [get_bd_addr_segs {zynq_ultra_ps_e_0/Data/SEG_M_AHB_0_Reg}]

# Map address space ESP Master, PS-side DDR4 Slave (DDR_LOW, 2GB at 0x0).
# top.vhd moves ESP DRAM (0x8000_0000) to PS DDR 0x4000_0000.
assign_bd_address -target_address_space [get_bd_addr_spaces S_AXI_ESP] -offset 0x00000000 -range 2G [get_bd_addr_segs zynq_ultra_ps_e_0/SAXIGP0/HPC0_DDR_LOW]

# Add ILA
create_bd_cell -type ip -vlnv xilinx.com:ip:system_ila:1.1 system_ila_0
set_property -dict [list \
			CONFIG.C_NUM_MONITOR_SLOTS {1} \
			CONFIG.C_SLOT_0_INTF_TYPE {xilinx.com:interface:ahblite_rtl:2.0} \
		       ] [get_bd_cells system_ila_0]
connect_bd_net [get_bd_pins system_ila_0/clk] [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]
connect_bd_intf_net [get_bd_intf_pins system_ila_0/SLOT_0_AHBLITE] [get_bd_intf_pins axi_ahblite_bridge_0/M_AHB]

# Dummy GPIO device connected to dip switches (workaroud for bug in generating device tree)
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 axi_gpio_0
apply_bd_automation -rule xilinx.com:bd_rule:board -config { Board_Interface {dip_switches_8bits ( DIP switches ) } Manual_Source {Auto}}  [get_bd_intf_pins axi_gpio_0/GPIO]
set_property location {3 681 -15} [get_bd_cells axi_gpio_0]
set_property -dict [list CONFIG.PSU__USE__M_AXI_GP1 {1} CONFIG.PSU__MAXIGP1__DATA_WIDTH {32}] [get_bd_cells zynq_ultra_ps_e_0]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config { Clk_master {Auto} Clk_slave {Auto} Clk_xbar {Auto} Master {/zynq_ultra_ps_e_0/M_AXI_HPM1_FPD} Slave {/axi_gpio_0/S_AXI} ddr_seg {Auto} intc_ip {New AXI Interconnect} master_apm {0}}  [get_bd_intf_pins axi_gpio_0/S_AXI]


# Save
save_bd_design
close_bd_design [get_bd_designs zynqmpsoc]
