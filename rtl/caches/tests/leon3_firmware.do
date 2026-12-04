onerror {quit -code 1 -f}
run 30 us
set s [examine -radix unsigned /leon3_retirement_tb/stage]
set enabled [examine -radix unsigned /leon3_retirement_tb/retirement]
if {$s != ($enabled ? 3 : 4)} {
  puts "FAIL SPARC self-check stage=$s reads=[examine /leon3_retirement_tb/target_reads] address=[examine /leon3_retirement_tb/old_address]"
  quit -code 1 -f
}
puts "PASS LEON3 firmware stage $s"
quit -f
