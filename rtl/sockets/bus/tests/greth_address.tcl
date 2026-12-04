proc check_master {pin value expected_width} {
    set measured [string length [get_value -radix bin $pin]]
    if {$measured != $expected_width} {
        error "$pin width was $measured, expected $expected_width"
    }
    set raw [get_value -radix hex $pin]
    if {![regexp -nocase {^[0-9a-f]+$} $raw] || [expr 0x$raw] != [expr 0x$value]} {
        error "$pin was $raw, expected zero-extended $value"
    }
}
foreach {mac edcl} {80000008 fffffffc ffffffff 00800000 00000000 00000004} {
    add_force -radix hex /greth/ethc0/tmsto.addr $mac
    add_force -radix hex /greth/ethc0/rmsto.addr $mac
    add_force -radix hex /greth/ethc0/tmsto2.addr $edcl
    run 1 ns
    check_master /greth/ethc0/ahbmo.haddr $mac 32
    check_master /greth/ethc0/ahbmo2.haddr $edcl 32
    check_master /greth/ahbmo.haddr $mac $::env(ESP_TEST_WIDTH)
    check_master /greth/eahbmo.haddr $edcl $::env(ESP_TEST_WIDTH)
}
set internal [string length [get_value -radix bin /greth/ethc0/ahbmo.haddr]]
set measured [string length [get_value -radix bin /greth/ahbmo.haddr]]
puts "PASS MAC and EDCL addresses at board-facing AHB, internal $internal/32 bits, external $measured/$::env(ESP_TEST_WIDTH) bits"
quit
