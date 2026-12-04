// SPDX-License-Identifier: Apache-2.0
#include "Vcpu_decode_test.h"
#include <cstdio>

// Verilator 4 uses this clock for SystemVerilog assertion diagnostics.
static double sim_time;
double sc_time_stamp() { return sim_time; }

int main()
{
    Vcpu_decode_test dut;
    dut.clk  = 0;
    dut.rstn = 0;
    dut.eval();
    for (unsigned cycle = 0; cycle < 4096 && !dut.done; ++cycle) {
        dut.rstn = cycle >= 5;
        ++sim_time;
        dut.clk = 1;
        dut.eval();
        ++sim_time;
        dut.clk = 0;
        dut.eval();
    }
    dut.final();
    if (dut.done) return 0;
    std::fprintf(stderr, "CPU decode test timed out\n");
    return 1;
}
