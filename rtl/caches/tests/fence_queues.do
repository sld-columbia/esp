onerror {quit -code 1 -f}
set root /$env(QUEUE_ENTITY)
proc drive {path value} {global root; force -freeze $root/$path $value}
proc readval {path} {global root; return [examine -radix unsigned $root/$path]}
proc check {path value} {
    run 1 ns
    set actual [readval $path]
    if {![string is entier -strict $actual] || $actual != $value} {
        puts "FAIL $path expected=$value got=$actual"; quit -code 1 -f
    }
}
proc word {preamble opcode payload} {
    global env
    return [expr {($preamble << $env(QUEUE_DATA_BITS)) | ($opcode << ($env(QUEUE_DATA_BITS)-4*$env(QUEUE_YX_BITS)-5)) | $payload}]
}
proc putval {path value} {
    set digits {}
    for {set n $value} {$n > 0} {set n [expr {$n >> 4}]} {
        set digits [format %x%s [expr {$n & 15}] $digits]
    }
    if {$digits eq {}} {set digits 0}
    drive $path 16#$digits
}
# Explicit clocking makes the pre-edge ready/valid sample independent of delta cycles.
proc tick {} {drive clk 0; run 3 ns; drive clk 1; run 3 ns; drive clk 0; run 1 ns}
set secondary [expr {$env(QUEUE_ENTITY) eq "slm_tile_q" ? "cpu_dma_snd" : "coherent_dma_snd"}]
foreach n {1 2 3 4 5 6} {drive noc${n}_out_void 1; drive noc${n}_in_stop 1}
foreach p [find signals "$root/*_wrreq" -ports] {force -freeze $p 0}
foreach p [find signals "$root/*_rdreq" -ports] {force -freeze $p 0}
drive rst 0; tick; drive rst 1; tick
# Fill the genuine request FIFO with terminal markers, then hold a further marker across full.
drive noc6_out_void 0
for {set i 0} {$i < 18} {incr i} {
    putval noc6_out_data [word 3 4 $i]; check noc6_out_stop 0; tick
}
putval noc6_out_data [word 3 4 18]; check noc6_out_stop 1; tick
drive dma_rcv_rdreq 1; check dma_rcv_data_out [word 3 4 0]; tick
check noc6_out_stop 0; check dma_rcv_data_out [word 3 4 1]; tick
drive noc6_out_void 1
for {set i 2} {$i <= 18} {incr i} {
    check dma_rcv_empty 0; check dma_rcv_data_out [word 3 4 $i]; tick
}
check dma_rcv_empty 1; drive dma_rcv_rdreq 0
# One-flit ACK wins the initial arbitration. A second producer must be chosen on the
# very next cycle even when no subsequent traffic ever enters the primary queue.
drive dma_snd_wrreq 1; putval dma_snd_data_in [word 3 5 51]
drive ${secondary}_wrreq 1; putval ${secondary}_data_in [word 2 6 65]; tick
drive dma_snd_wrreq 0; putval ${secondary}_data_in [word 1 0 66]; tick
drive ${secondary}_wrreq 0; tick
drive noc4_in_stop 0
foreach expected [list [word 3 5 51] [word 2 6 65] [word 1 0 66]] {
   check noc4_in_void 0; check noc4_in_data $expected; tick
}
check noc4_in_void 1
puts "PASS $env(QUEUE_ENTITY) ingress backpressure, ordered FIFO, one-flit response arbitration"
quit -f
