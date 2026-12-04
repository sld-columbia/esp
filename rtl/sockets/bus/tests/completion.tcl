set pin /tile_cpu/cpu_drami.aw
proc check_completion {addr valid expected} {
    global pin
    add_force -radix hex ${pin}.addr $addr
    add_force -radix bin ${pin}.valid $valid
    run 1 ns
    set observed [get_value -radix bin /tile_cpu/cpuerr]
    if {$observed ne $expected} {
        error "CPU completion at address $addr, VALID=$valid was $observed; expected $expected"
    }
}
check_completion 80001000 1 1
check_completion 80001000 0 0
check_completion 80001008 1 0
if {$::env(ESP_TEST_WIDTH) > 32} {
    check_completion 000180001000 1 0
    check_completion 800080001000 1 0
}
puts "PASS full-address CPU completion PA$::env(ESP_TEST_WIDTH)"
quit
