# CVA6 physical address bit 47 on VCU118

This reset-ROM regression runs the RV64 CVA6 pipeline in the mixed VHDL/SystemVerilog VCU118 board simulation. It uses the cacheless ESP PA48 profile, one hart and one memory home. The ROM swaps two 64-bit patterns at system addresses `0x80004000` and `0x800080004000`. The ROM disables the CVA6 L1 data cache using its machine-mode CSR_DCACHE (0x7c1). The CPU must retire the expected stores and loads. At the RAM, the monitor checks the order and local addresses of all requests, the accepted write data, one OKAY response per write, and the returned read values after each swap. A second ROM deliberately addresses the low word twice and must report the failure signature. The runner also checks that each trace fails the opposite CPU expectation.

Use an isolated checkout with the board's normal recursively pinned dependencies, Vivado simulation libraries, Questa and the RV64 ELF toolchain. Put the Questa executables and RISC-V toolchain on `PATH`, activate the simulator license, and set `XILINX_VIVADO` to the Vivado installation. From the project root, create a fresh board build with the stock PA48 VCU118 defconfig and select CVA6. Generate the sources and compile them using the board's native Questa recipe.

```sh
set -e
esp=$(pwd -P)
run=$(mktemp -d)
board="$run/board"
mkdir "$board"
for file in Makefile systest.c testbench.vhd top.vhd; do
    cp "$esp/socs/xilinx-vcu118-xcvu9p/$file" "$board/"
done
sed 's/^CPU_ARCH = ariane$/CPU_ARCH = cva6/' \
    "$esp/socs/defconfig/esp_xilinx-vcu118-xcvu9p_pa48_defconfig" > "$run/cva6.defconfig"
(
    cd "$board"
    for target in esp-config check_all_srcs questa/vsim.mk; do
        make -j1 ESP_ROOT="$esp" ESP_DEFCONFIG="$run/cva6.defconfig" "$target" || exit 1
    done
)
bash "$esp/rtl/cores/tests/cva6_pa48/run.sh" "$board" "$run/results"
```

The normal CVA6 build exports `TARGET_CFG=cv64a6_imafdc_sv39`. The source list selects the corresponding configuration package. The runner creates its own ROMs and RAM initialization, compiles a passive observer into the board's work library, and writes separate simulator logs and CPU traces under the new results directory. Both cases have a 40 us simulation budget. On the stock clock profile the success signature retired at 33.158 us and the deliberate alias signature at 26.477 us. A missing signature fails the check. Set `CROSS_COMPILE_ELF` to an alternate toolchain prefix if needed. Rerun the CPU and memory checks with `python3 check.py RESULT/distinct/questa` and `python3 check.py --alias RESULT/alias/questa`.
