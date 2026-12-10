# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0
#
# XSDB script: run an ESP bare-metal program on a Zynq UltraScale+ board
# (e.g. ZCU102) over JTAG, without Linux, FSBL or Ethernet.
#
# It is the JTAG equivalent of `make fpga-run` (esplink over EDCL):
#   1. reset the PS, program the PL bitstream (ESP)
#   2. run psu_init: PS clocks (pl_clk0 for ESP) and PS DDR (ESP main memory)
#   3. remove PS-PL isolation and release the PL reset
#   4. pulse ESP soft reset, hold the CPU tile in reset, load prom.bin (boot ROM)
#      and the program through the ARM -> AXI-to-AHB bridge -> ESP path
#      (ESP seen at 0x4_0000_0000)
#   5. release the CPU: ESP boots, output appears on the ESP UART
#
# The CPU is reset through its tile CSR (SRST register), not only through the
# esplink soft reset at 0x6000_0400: on this board esp_init does not forward the
# esplink pulses to the CPU tile, so the CPU would never leave reset.
#
# Usage:
#   xsdb xsdb_esp_baremetal_zynqmp.tcl <host> <port> <bitstream> <psu_init.tcl> \
#        <prom.bin> <program.bin> [be|le] [cpu_tile] [mem_tile] [bss_end]
#   cpu_tile / mem_tile: tile IDs (row * cols + col) of the CPU and memory tile,
#   default 1 and 0 (see socgen/esp/.esp_config)
#   bss_end: value of the program's `_end` symbol (e.g. 0x80006cc0), or "none".
#   A .bin made by objcopy stops where .bss begins, and the riscv-tests crt.S
#   does not clear .bss, so the loader zeroes [end of .bin, _end) itself.
#   Otherwise static variables start with whatever was left in DDR.

if { $argc < 6 } {
    puts stderr "Usage: xsdb [info script] <host> <port> <bit> <psu_init.tcl> <prom.bin> <program.bin> \[be|le\] \[cpu_tile\] \[mem_tile\] \[bss_end\]"
    exit 1
}

set host     [lindex $argv 0]
set port     [lindex $argv 1]
set bit      [lindex $argv 2]
set psuinit  [lindex $argv 3]
set prom     [lindex $argv 4]
set program  [lindex $argv 5]
set order    [expr {$argc > 6 ? [lindex $argv 6] : "be"}]
set cpu_tile [expr {$argc > 7 ? [lindex $argv 7] : 1}]
set mem_tile [expr {$argc > 8 ? [lindex $argv 8] : 0}]
set bss_end  [expr {$argc > 9 ? [lindex $argv 9] : "none"}]

# ESP address map as seen from the ARM cores (M_AXI_HPM0_FPD window, see zynq.tcl)
set ESP_BASE      0x400000000
set BOOTROM_ADDR  [expr {$ESP_BASE + 0x00010000}]
set DRAM_ADDR     [expr {$ESP_BASE + 0x80000000}]
set RESET_ADDR    [expr {$ESP_BASE + 0x60000400}]
# Where ESP's DRAM starts in the CPU's own address map (programs are linked here)
set ESP_DRAM_BASE 0x80000000
# Refuse to zero more than this (guards against a wrong _end value)
set BSS_MAX       0x01000000

# Tile CSR SRST register (rtl/misc/esp_init.vhd, esp_csr_pkg.vhd):
#   0x6009_0000 | tile_id << 9 | "11" << 7 | ESP_CSR_SRST_ADDR (5) << 2
proc tile_srst_addr {base tile} { return [expr {$base + 0x60090000 + ($tile << 9) + 0x180 + 0x14}] }
set CPU_SRST_ADDR [tile_srst_addr $ESP_BASE $cpu_tile]
set MEM_SRST_ADDR [tile_srst_addr $ESP_BASE $mem_tile]

# Words per mwr call
set CHUNK 1024

proc msg {s} { puts stderr "*) $s"; flush stderr }

proc hex {v} { return [format "0x%x" $v] }

# Two 1/0 pulses on ESP's soft-reset register (same sequence as tools/hps loader)
proc esp_reset {addr} {
    for {set i 0} {$i < 2} {incr i} {
        mwr [hex $addr] 0x1
        after 1
        mwr [hex $addr] 0x0
        after 500
    }
}

# CPU tile reset FSM (rtl/tiles/tile_cpu.vhd): the CPU runs after four 1->0
# transitions of the tile's SRST bit, and any 1 puts it back in reset.
proc cpu_hold {addr} {
    mwr [hex $addr] 0x1
}
proc cpu_release {addr} {
    for {set i 0} {$i < 4} {incr i} {
        mwr [hex $addr] 0x1
        after 1
        mwr [hex $addr] 0x0
        after 100
    }
}

# Load a .bin into ESP memory as 32-bit words.
# ESP's AHB bus is big-endian, so by default each 4-byte group of the file is
# packed big-endian before the (little-endian) ARM write, like ESP's HPS loader.
proc load_bin {file addr order chunk {verify 1}} {
    set fp [open $file rb]
    set data [read $fp]
    close $fp
    set pad [expr {(4 - [string length $data] % 4) % 4}]
    append data [string repeat "\x00" $pad]
    if { $order eq "le" } {
        binary scan $data iu* words
    } else {
        binary scan $data Iu* words
    }
    set n [llength $words]
    msg "Loading $file ([expr {$n * 4}] bytes) at [hex $addr]"
    for {set i 0} {$i < $n} {incr i $chunk} {
        set blk [lrange $words $i [expr {$i + $chunk - 1}]]
        set vals {}
        foreach w $blk { lappend vals [hex $w] }
        mwr [hex [expr {$addr + 4 * $i}]] $vals [llength $vals]
    }
    if { !$verify } {
        msg "  readback check skipped"
        return [expr {$n * 4}]
    }
    # Read back the first words as a sanity check. One word per mrd: ESP's
    # host-side multi-word read bursts to DRAM are not reliable on this board.
    set cnt [expr {$n < 8 ? $n : 8}]
    for {set i 0} {$i < $cnt} {incr i} {
        set a [expr {$addr + 4 * $i}]
        set rb [mrd -value [hex $a]]
        if { $rb != [lindex $words $i] } {
            puts stderr "ERROR: readback mismatch at [hex $a]: wrote [hex [lindex $words $i]], read [hex $rb]"
            exit 1
        }
    }
    msg "  readback of first $cnt words OK"
    return [expr {$n * 4}]
}

# Write zeros to [addr, addr + nbytes), nbytes rounded up to whole words
proc zero_fill {addr nbytes chunk} {
    set n [expr {($nbytes + 3) / 4}]
    for {set i 0} {$i < $n} {incr i $chunk} {
        set cnt [expr {min($chunk, $n - $i)}]
        mwr [hex [expr {$addr + 4 * $i}]] [lrepeat $cnt 0] $cnt
    }
}

foreach f [list $bit $psuinit $prom $program] {
    if { ![file readable $f] } {
        puts stderr "ERROR: file not found: $f"
        exit 1
    }
}

# --- Connect --------------------------------------------------------------
if { [catch {connect -host $host -port $port} err] } {
    puts stderr "ERROR: could not connect to hw_server at ${host}:${port}: $err"
    exit 1
}
msg "Connected to hw_server ${host}:${port}"

# --- Reset PS, program PL -------------------------------------------------
targets -set -nocase -filter {name =~ "APU*"}
rst -system
after 3000

# Open security gates for DAP, PL TAP and PMU (as in xsct_jtagboot_zynqmp.tcl)
targets -set -nocase -filter {name =~ "*PSU*"}
catch {mask_write 0xFFCA0038 0x1C0 0x1C0}

msg "Programming bitstream $bit"
fpga -file $bit

# --- PS init: clocks, DDR, PS-PL interface --------------------------------
targets -set -nocase -filter {name =~ "APU*"}
configparams force-mem-access 1
msg "Running psu_init ($psuinit)"
source $psuinit
psu_init
after 1000
psu_ps_pl_isolation_removal
after 1000
psu_ps_pl_reset_config
catch {psu_protection}

# --- Load ESP --------------------------------------------------------------
msg "Pulsing ESP soft reset ([hex $RESET_ADDR])"
esp_reset $RESET_ADDR

msg "Holding CPU tile $cpu_tile in reset ([hex $CPU_SRST_ADDR])"
cpu_hold $CPU_SRST_ADDR

load_bin $prom    $BOOTROM_ADDR $order $CHUNK
# No readback for DRAM: with a 64-bit ESP, host (EDCL-path) reads of DRAM return
# the word at offset +4 of each 8-byte pair (ahbslv2noc takes bits 31:0 of the NoC reply),
# so the check would fail even when the data is correct. The CPU is not affected.
set prog_bytes [load_bin $program $DRAM_ADDR $order $CHUNK 0]

# Clear .bss: from the end of the .bin (= start of .bss) up to _end
if { $bss_end eq "none" || $bss_end eq "" } {
    msg "WARNING: _end of the program unknown, .bss NOT cleared (static variables start with DDR garbage)"
} else {
    set bss_start [expr {$ESP_DRAM_BASE + $prog_bytes}]
    set bss_bytes [expr {$bss_end - $bss_start}]
    if { $bss_bytes <= 0 } {
        msg "No .bss to clear (_end [hex $bss_end] <= end of image [hex $bss_start])"
    } elseif { $bss_bytes > $BSS_MAX } {
        puts stderr "ERROR: .bss would be $bss_bytes bytes ([hex $bss_start]..[hex $bss_end]); wrong _end?"
        exit 1
    } else {
        msg "Clearing .bss [hex $bss_start]..[hex $bss_end] ($bss_bytes bytes)"
        zero_fill [expr {$ESP_BASE + $bss_start}] $bss_bytes $CHUNK
    }
}

msg "Making sure memory tile $mem_tile is out of reset ([hex $MEM_SRST_ADDR])"
mwr [hex $MEM_SRST_ADDR] 0x0

msg "Releasing CPU tile $cpu_tile: ESP is booting, watch the UART (38400 8N1)"
cpu_release $CPU_SRST_ADDR

configparams force-mem-access 0
disconnect
exit
