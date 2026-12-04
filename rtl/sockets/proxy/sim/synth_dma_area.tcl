# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0

# From a VC707 build with generated SoCGen/SocketGen packages:
# vivado -mode batch -source <path>/synth_dma_area.tcl -tclargs . results
if {$argc < 2 || $argc > 3 || ($argc == 3 && [lindex $argv 2] ni {"split-issue" "queued-reads" "queued-writes-r1" "queued-writes-r2" "peer-writes"})} {
    error "Expected board directory, output directory and optional split-issue, queued-reads, queued-writes-r1/r2, or peer-writes"
}
set board [file normalize [lindex $argv 0]]
set results [file normalize [lindex $argv 1]]
set sim [file dirname [file normalize [info script]]]
set rtl [file normalize [file join $sim ../../..]]
file mkdir $results
set xdc [file join $results clock.xdc]
set fp [open $xdc w]
puts $fp {create_clock -name clk -period 10.0 [get_ports clk]}
close $fp

set_param general.maxThreads 2
foreach mode {false true} {
    create_project -in_memory -part xc7vx485tffg1761-2
    read_vhdl $board/socgen/esp/esp_global.vhd
    foreach file {misc/stdlib/version misc/stdlib/stdlib misc/stdlib/config_types
                  misc/stdlib/config techmap/maps/gencomp} {
        read_vhdl $rtl/$file.vhd
    }
    foreach package {sld_devices genacc allcaches} {
        read_vhdl $board/socketgen/$package.vhd
    }
    foreach file {sockets/bus/amba sockets/bus/devices cores/leon3/coretypes
                  sockets/proxy/esp_acc_regmap sockets/monitor/monitor_pkg
                  noc/nocpackage misc/misc caches/cachepackage sockets/csr/esp_noc_csr_pkg
                  sockets/proxy/tile techmap/maps/allmem techmap/inferred/memory_inferred
                  techmap/virtex7/memory_unisim techmap/maps/syncram
                  sockets/proxy/esp_acc_tlb sockets/proxy/esp_acc_dma} {
        read_vhdl $rtl/$file.vhd
    }
    read_vhdl $sim/dma_area_top.vhd
    read_xdc $xdc
    set generics [list disjoint_dma=$mode]
    if {$argc == 3} {
        if {[lindex $argv 2] eq "queued-reads"} {
            set depth [expr {$mode ? 2 : 1}]
            set generics [list disjoint_dma=true split_dma_issue=true disjoint_read_depth=$depth]
        } elseif {[lindex $argv 2] eq "peer-writes"} {
            set generics [list disjoint_dma=true split_dma_issue=true disjoint_read_depth=2 disjoint_write_depth=2 independent_p2p_write=$mode]
        } elseif {[regexp {^queued-writes-r([12])$} [lindex $argv 2] -> reads]} {
            set depth [expr {$mode ? 2 : 1}]
            set generics [list disjoint_dma=true split_dma_issue=true disjoint_read_depth=$reads disjoint_write_depth=$depth]
        } else {
            set generics [list disjoint_dma=true split_dma_issue=$mode]
        }
    }
    synth_design -top dma_area_top -part xc7vx485tffg1761-2 -mode out_of_context \
        -generic $generics
    report_utilization -file $results/utilization_$mode.rpt
    report_timing_summary -file $results/timing_$mode.rpt
    close_project
}
