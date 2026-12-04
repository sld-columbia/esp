onerror {quit -code 1 -f}
set tb /leon3_retirement_tb
set top $tb/cpu/leon3x0
set ci $top/crami.icramin
set cd $top/crami.dcramin
set ic $top/vhdl/p0/c0mmu/icache0
set dc $top/vhdl/p0/c0mmu/dcache0
proc f {name value} {force -freeze $name $value}
proc tick {} {run 10 ns}
proc check {name value} {
    set got [examine -radix unsigned $name]
    if {![string is entier -strict $got] || $got != $value} {
        puts "FAIL $name expected=$value got=$got"; quit -code 1 -f
    }
}
proc select_addr {byte_addr} {
    global ci cd
    f $ci.address [format "16#%X" [expr {$byte_addr >> 2}]]
    f $cd.address [format "16#%X" [expr {$byte_addr >> 2}]]
    f $cd.faddress [format "16#%X" [expr {($byte_addr >> 4) & 255}]]
    f $cd.saddress [format "16#%X" [expr {($byte_addr >> 4) & 255}]]
}
proc writing {i d} {
    global ci cd
    f $ci.twrite 2#$i
    f $cd.twrite 2#$d
    f $cd.swrite 2#$d
    f $cd.tpwrite 2#$d
}
proc visible {iw dw} {
    global ic dc
    for {set w 0} {$w<2} {incr w} {check $ic/icramo.tag($w)(3:0) [lindex $iw $w]}
    for {set w 0} {$w<4} {incr w} {check $dc/dcramo.tag($w)(3:0) [lindex $dw $w]}
}
run 11 ns
f $tb/rstn 1
f $ic/r.istate idle
f $dc/r.dstate idle
f $ci.tenable 1
f $ci.flush 0
f $cd.tenable 2#1111
f $cd.senable 2#1111
f $cd.flush 0000
for {set w 0} {$w<4} {incr w} {
    f $ci.tag($w) 16#8000000f
    f $cd.tag($w) 16#8000000f
}
writing 1111 1111
foreach address {0x2100 0x3100 0x2110} {select_addr $address; tick}
writing 0000 0000
foreach address {0x2100 0x3100 0x2110} {
    select_addr $address
    tick
    visible {15 15} {15 15 15 15}
}
# Exercise both *actual* controller busy indications, including fills that
# still write valid tag bits while a coherent DMA transaction is retiring.
f $ic/r.istate streaming
f $dc/r.dstate wread
select_addr 0x2100
tick
check $ci.fill_idle 0
check $cd.fill_idle 0
f $tb/req.ac.addr 16#80000100
f $tb/req.ac.valid 1
run 1 ns
check $tb/rsp.ac.ready 1
tick
f $tb/req.ac.valid 0
foreach address {0x2100 0x3100} {
    select_addr $address
    writing 1111 1111
    tick
    writing 0000 0000
    tick
    visible {0 0} {0 0 0 0}
    # Backing RAM still holds the older filled tags. Only the real controller
    # ports may treat the transaction as retired.
    check $top/physical_cramo.icramo.tag(0)(3:0) 15
    check $top/physical_cramo.dcramo.tag(0)(3:0) 15
}
select_addr 0x2110
tick
visible {15 15} {15 15 15 15}
# D becomes idle first. Its next genuine tag write requalifies its way only.
f $dc/r.dstate idle
tick
select_addr 0x2100
writing 1000 1000
tick
# A read-first or no-change FPGA macro can retain the previous tag at a
# write edge. The newly qualified way must wait for a genuine tag lookup.
visible {0 0} {0 0 0 0}
writing 0000 0000
tick
visible {0 0} {15 0 0 0}
f $ic/r.istate idle
tick
writing 0100 0000
tick
writing 0000 0000
tick
visible {0 15} {15 0 0 0}
select_addr 0x3100
tick
visible {0 0} {15 0 0 0}
puts "PASS LEON3 PA32 actual I/D controllers, two virtual colors and all ways, blocked old fills, per-way reallocation"
quit -f
