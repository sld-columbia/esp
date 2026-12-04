# Drive the real tile_mem AXI source record at its proxy boundary. The tile
# clock, PA validation, translation, crossbar, and return channel are active.
proc put {signal value} { add_force -quiet -radix hex /tile_mem/$signal $value }
proc got {signal} { return [get_value -radix hex /tile_mem/$signal] }
proc number {signal} {
    set hex [got $signal]
    if {![string is xdigit -strict $hex]} {error "undefined $signal = $hex"}
    return [expr "0x$hex"]
}
proc edge {} {
    put ext_clk 1; run 4 ns
    put ext_clk 0; run 4 ns
}
proc demand {test message} {
    if {![uplevel 1 [list expr $test]]} {error $message}
}
proc transaction {master write address expected len} {
    set out mst${master}_out
    set inp mst${master}_in
    set channel [expr {$write ? "aw" : "ar"}]
    put $out.$channel.addr $address
    put $out.$channel.len $len
    put $out.$channel.valid 1
    if {$write} {put $out.w.valid 1}
    set forwarded 0
    set got_aw 0; set got_w 0
    set issued_r 0; set issued_b 0
    for {set cycle 0} {$cycle < 100} {incr cycle} {
        run 1 ns
        set took_addr [expr {[got $out.$channel.valid] eq "1" && [got $inp.$channel.ready] eq "1"}]
        set took_w [expr {[got $out.w.valid] eq "1" && [got $inp.w.ready] eq "1"}]
        set read_ddr [expr {[got ddr_axi_si.ar.valid] eq "1"}]
        set write_ddr [expr {[got ddr_axi_si.aw.valid] eq "1"}]
        set data_ddr [expr {[got ddr_axi_si.w.valid] eq "1"}]
        set end_r [expr {$issued_r && [got ddr_axi_si.r.ready] eq "1"}]
        set end_b [expr {$issued_b && [got ddr_axi_si.b.ready] eq "1"}]
        set complete 0
        if {$read_ddr || $write_ddr} {
            demand {$expected ne "error" && $write == $write_ddr} "Invalid request enabled DDR"
            set addr [number ddr_axi_si.$channel.addr]
            demand {$addr == $expected} "Incorrect backing address $addr for $address"
            incr forwarded
            set ddr_id [got ddr_axi_si.$channel.id]
        }
        if {[got rom_out.ar.valid] eq "1" || [got rom_out.aw.valid] eq "1"} {
            error "Unbacked memory-tile ROM selected"
        }
        set reply [expr {$write ? "b" : "r"}]
        if {[got $inp.$reply.valid] eq "1"} {
            set code [number $inp.$reply.resp]
            demand {$code == ($expected eq "error" ? 3 : 0)} "Incorrect AXI response $code at $address"
            demand {[string range [get_value -radix bin /tile_mem/$inp.$reply.id] end-1 end] eq "01"} "Lost AXI response ID"
            if {!$write && $expected ne "error"} {
                demand {[number $inp.r.data] == 0x5a} "Lost returned data"
            }
            set complete [expr {$write || [got $inp.r.last] eq "1"}]
        }
        edge
        if {$took_addr} {put $out.$channel.valid 0}
        if {$took_w} {put $out.w.valid 0}
        if {$end_r} {put ddr_axi_so.r.valid 0; set issued_r 0}
        if {$end_b} {put ddr_axi_so.b.valid 0; set issued_b 0}
        if {$read_ddr} {put ddr_axi_so.r.valid 1; put ddr_axi_so.r.id $ddr_id; set issued_r 1}
        if {$write_ddr} {set got_aw 1; put ddr_axi_so.b.id $ddr_id}
        if {$data_ddr} {set got_w 1}
        if {$got_aw && $got_w} {put ddr_axi_so.b.valid 1; set issued_b 1; set got_aw 0; set got_w 0}
        if {$complete} {
            demand {$forwarded == ($expected eq "error" ? 0 : 1)} "Wrong DDR transfer count at $address"
            return
        }
    }
    error "AXI timeout at $address on input $master write=$write"
}
set home $::env(ESP_TEST_HOME)
set width $::env(ESP_TEST_WIDTH)
put tile_config 0
put tile_rst 0; put raw_rstn 0; put ext_clk 0
add_force -quiet -radix unsigned /tile_mem/this_mem_id $home
foreach i {0 1 2} {
    foreach ch {aw ar} {
        foreach key {id addr len lock cache prot valid} { put mst${i}_out.$ch.$key 0 }
        put mst${i}_out.$ch.id 1
        put mst${i}_out.$ch.size 3
        put mst${i}_out.$ch.burst 1
    }
    foreach key {atop region user qos} { put mst${i}_out.aw.$key 0 }
    foreach key {region user qos} { put mst${i}_out.ar.$key 0 }
    put mst${i}_out.w.valid 0; put mst${i}_out.w.data 5a
    put mst${i}_out.w.strb ff; put mst${i}_out.w.last 1
    put mst${i}_out.b.ready 1; put mst${i}_out.r.ready 1
}
foreach ch {aw ar w} {put ddr_axi_so.$ch.ready 1}
foreach ch {b r} {
    foreach key {valid id resp user} {put ddr_axi_so.$ch.$key 0}
}
put ddr_axi_so.r.last 1; put ddr_axi_so.r.data 5a
put tile_rst 1; put raw_rstn 1; run 1 ns
put tile_rst 0; put raw_rstn 0; run 1 ns
for {set i 0} {$i < 4} {incr i} { run 1 ns; edge }
put tile_rst 1; put raw_rstn 1
for {set i 0} {$i < 3} {incr i} { run 1 ns; edge }
set active_masters $::env(ESP_TEST_MASTERS)
foreach master $active_masters {
    foreach write {0 1} {
        if {$width == 32} {
            transaction $master $write 80000000 0x80000000 0
            transaction $master $write bffffff8 0xbffffff8 0
            transaction $master $write c0000000 error 0
            transaction $master $write 00001000 error 0
        } else {
            set high_home $::env(ESP_TEST_HIGH_HOME)
            set low_target [expr {$home == 0 ? "0x80000000" : "error"}]
            set high_target [expr {$home == $high_home ? "0xc0000000" : "error"}]
            set end_target [expr {$home == $high_home ? "0xfffffff8" : "error"}]
            transaction $master $write 000080000000 $low_target 0
            transaction $master $write 800080000000 $high_target 0
            transaction $master $write 8000bffffff8 $end_target 0
            transaction $master $write 000000000ff8 error 0
            transaction $master $write 0000c0000000 error 0
        }
    }
}
puts "PASS production tile_mem PA$width home $home, AXI masters $active_masters, reads/writes and DECERR"
exit
