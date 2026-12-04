onerror {quit -code 1 -f}
set root /l2_retirement_tb
proc drive {path value} {global root; force -freeze $root/$path $value}
proc tick {} {run 10 ns}
proc settle {} {run 0 ns; run 0 ns; run 0 ns; run 0 ns}
proc check {path value} {
    global root
    settle
    set actual [examine -radix unsigned $root/$path]
    if {![string is entier -strict $actual] || $actual != $value} {
        puts "FAIL $path expected=$value actual=$actual"
        quit -code 1 -f
    }
}
run 11 ns
drive rst 1
set width [examine -radix unsigned /l2_retirement_tb/width]
set strict [examine -radix unsigned /l2_retirement_tb/strict]
set address [expr {($width==48 ? (1<<47) : 0) + 0x80000100}]
drive dut/inval_valid 0
drive dut/inval_data_addr [format "16#%llX" $address]
drive dut/inval_data_hprot 10#1
drive dut/cpu_req_ready 1
drive dut/rd_rsp_valid 0
drive dut/rd_rsp_data_line 16#22222222222222221111111111111111
drive rsp.ac.ready 0
tick
drive dut/inval_valid 1
settle
if {!$strict} {
    check dut/inval_ready 1
    tick
    drive dut/inval_valid 0
    check req.ac.valid 1
    check dut/inval_data_addr $address
    check req.ac.prot 1
    drive rsp.ac.ready 1
    tick
    check req.ac.valid 0
    puts "PASS legacy FIFO compatibility PA$width"
    quit -f
}
check req.ac.valid 1
check dut/inval_data_addr $address
check req.ac.addr $address
check req.ac.prot 1
check dut/inval_ready 0
tick
check req.ac.prot 1
drive rsp.ac.ready 1
check dut/inval_ready 0
tick
drive rsp.ac.ready 0
check req.ac.prot 5
check req.ac.addr $address
check dut/inval_ready 0
tick
check req.ac.prot 5
drive rsp.ac.ready 1
check dut/inval_ready 1
tick
drive dut/inval_data_addr [format "16#%llX" [expr {$address+16}]]
check req.ac.prot 1
check req.ac.addr [expr {$address+16}]
check dut/inval_ready 0
tick
check req.ac.prot 5
check dut/inval_ready 1
tick
drive dut/inval_valid 0
check req.ac.valid 0
check dut/inval_ready 0

# A producer normally holds VALID until retirement. Re-arm both phases
# if reset or a fault withdraws an incomplete snoop before the second half.
drive dut/inval_valid 1
tick
check req.ac.prot 5
drive dut/inval_valid 0
tick
drive dut/inval_valid 1
check req.ac.prot 1
check dut/inval_ready 0
tick
check dut/inval_ready 1
tick
drive dut/inval_valid 0

# Four 64-bit beats span two cache lines. Hold the next independent AR
# (same final cache line, different backing data) across the last old R.
drive mosi.ar.addr [format "16#%llX" $address]
drive mosi.ar.valid 1
drive mosi.ar.len 10#3
drive mosi.ar.size 10#3
drive mosi.r.ready 1
check somi.ar.ready 1
check dut/cpu_req_valid 1
check dut/cpu_req_data_addr $address
tick
drive mosi.ar.valid 0
drive dut/rd_rsp_valid 1
check somi.r.valid 1
check somi.r.data 0x1111111111111111
check somi.r.last 0
tick
drive dut/rd_rsp_valid 0
check somi.r.valid 1
check somi.r.data 0x2222222222222222
tick
check dut/cpu_req_valid 1
check dut/cpu_req_data_addr [expr {$address+16}]
tick
drive dut/rd_rsp_data_line 16#44444444444444443333333333333333
drive dut/rd_rsp_valid 1
check somi.r.data 0x3333333333333333
tick
drive mosi.ar.addr [format "16#%llX" [expr {$address+16}]]
drive mosi.ar.len 0
drive mosi.ar.valid 1
drive mosi.r.ready 0
drive dut/rd_rsp_valid 0
check somi.r.last 1
check somi.r.data 0x4444444444444444
check somi.ar.ready 0
tick
drive mosi.r.ready 1
tick
check somi.ar.ready 1
check dut/cpu_req_valid 1
check dut/cpu_req_data_addr [expr {$address+16}]
tick
drive mosi.ar.valid 0
drive dut/rd_rsp_data_line 16#66666666666666665555555555555555
drive dut/rd_rsp_valid 1
check somi.r.data 0x5555555555555555
check somi.r.last 1
puts "PASS CPU L2 wrapper PA$width D/I retirement backpressure, two sublines, fresh AR, two-line burst"
quit -f
