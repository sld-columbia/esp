set_param general.maxThreads 1
set root [lindex $argv 0]
set globals [lindex $argv 1]
read_verilog -sv $globals
read_verilog -sv [file join $root rtl sockets proxy noc2aximst-pkg.sv]
read_verilog -sv [file join $root rtl sockets proxy noc2aximst.sv]
synth_design -top noc2aximst -part xcvu9p-flga2104-2L-e -mode out_of_context -generic {this_coh_flit_size=66 little_end=1 axitran=1 dma_multi_ot=0 cacheline=4}
create_clock -name proxy_clk -period 12.8205 [get_ports ACLK]
report_utilization -file utilization.rpt
report_timing_summary -file timing.rpt
