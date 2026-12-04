onerror {quit -code 1 -f}
set root /l2_retirement_tb
proc drive {path value} {global root; force -freeze $root/$path $value}
proc tick {} {run 10 ns}
proc check {path value} {
    global root
    run 0 ns; run 0 ns; run 0 ns; run 0 ns
    set actual [examine -radix unsigned $root/$path]
    if {![string is entier -strict $actual] || $actual != $value} {
        puts "FAIL $path expected=$value got=$actual"; quit -code 1 -f
    }
}
run 11 ns
drive rst 1
drive dut/cpu_req_ready 1
drive dut/rd_rsp_valid 0
drive dut/inval_valid 0
drive si.hready 1
drive si.hsize 2#010
drive si.hprot 2#1101
drive si.hmaster 10#1
drive si.htrans 2#10
drive si.hsel(4) 1
drive si.haddr 16#80000100
check dut/cpu_req_valid 1
tick
drive dut/rd_rsp_valid 1
drive dut/rd_rsp_data_line 16#11111111111111111111111111111111
drive si.haddr 16#80000104
drive si.htrans 2#11
check so.hready 1
tick
drive dut/rd_rsp_valid 0
drive si.haddr 16#80000108
check so.hready 1
check so.hrdata 0x11111111
drive dut/inval_valid 1
drive dut/inval_data_addr 16#80000100
drive rsp.ac.ready 1
check dut/inval_ready 1
check so.hready 0
tick
drive dut/inval_valid 0
check dut/cpu_req_valid 1
check dut/cpu_req_data_addr 0x80000104
tick
drive si.hsel 0
drive dut/rd_rsp_valid 1
drive dut/rd_rsp_data_line 16#22222222222222222222222222222222
check so.hready 1
check so.hrdata 0x22222222
puts "PASS LEON3 pending AHB SEQ snapshot refetched after snoop"
quit -f
