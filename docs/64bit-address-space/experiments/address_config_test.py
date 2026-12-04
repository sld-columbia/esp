"""Generate legacy and PA48 VCU118 systems and check the actual generated interfaces."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("output", type=Path, help="fresh private build directory")
args = parser.parse_args()
root = Path.cwd().resolve()
out = args.output.resolve()
if not out.is_relative_to(Path("/tmp")) and not out.is_relative_to(root / "tmp"):
    parser.error("choose a fresh scratch directory")
out.mkdir(parents=True, exist_ok=False)
board = root / "socs/xilinx-vcu118-xcvu9p"
cfg_dir = root / "socs/defconfig"
legacy = (cfg_dir / "esp_xilinx-vcu118-xcvu9p_defconfig").read_text()
wide = (cfg_dir / "esp_xilinx-vcu118-xcvu9p_pa48_defconfig").read_text()
two = wide.replace("TILE_1_0 = 2 empty empty", "TILE_1_0 = 2 mem mem")
ibex = legacy.replace("CPU_ARCH = ariane", "CPU_ARCH = ibex").replace("NOC_WIDTH = 64", "NOC_WIDTH = 32")
native = wide.replace("2 empty empty", "2 acc VECADD_RTL basic_dma64 0 0 sld")
third = wide.replace("2 empty empty", "2 acc NV_NVDLA  0 0 nvidia")
mixed = native.replace("ROWS = 2", "ROWS = 3").replace(
    "TILE_1_1 = 3 misc IO", "TILE_1_1 = 3 misc IO\nTILE_2_0 = 4 acc NV_NVDLA  0 0 nvidia\nTILE_2_1 = 5 empty empty")
cases = [
    ("pa32", legacy, None), ("ibex", ibex, None),
    ("ibex-slm", ibex.replace("2 empty empty", "2 slm slm 0"), None),
    ("pa32-legacy-fence", legacy + "CONFIG_DMA_FENCE = n\n", None),
    ("pa32-caches", legacy.replace("#CONFIG_CACHE_EN is not set", "CONFIG_CACHE_EN = y"), None),
    ("invalid-wide-fence", wide + "CONFIG_DMA_FENCE = n\n", "requires the FPGA DMA completion fence"),
    ("invalid-fence", legacy + "CONFIG_DMA_FENCE = unknown\n", "specified once as y or n"),
    ("legacy-zero", legacy.replace("0 mem mem", "0 slm slm 0"), None),
    ("pa48", wide, None), ("pa48-third", third, None), ("pa48-2mem", two, None),
    ("pa48-slm", wide.replace("2 empty empty", "2 slm slm 0"), None),
    ("pa48-caches", wide.replace("#CONFIG_CACHE_EN is not set", "CONFIG_CACHE_EN = y"), None),
    ("pa48-cva6", wide.replace("CPU_ARCH = ariane", "CPU_ARCH = cva6"), None),
    ("invalid-duplicate", wide + "CONFIG_PHYS_ADDR_BITS = 48\n", "specified once as 32 or 48"),
    ("invalid-size", wide.replace("SIZE_MB = 2048", "SIZE_MB = 1024"), "SIZE_MB = 2048"),
    ("invalid-zero", wide.replace("0 mem mem", "0 slm slm 0"), "one or two memory tiles"),
    ("invalid-three", two.replace("1 cpu cpu", "1 mem mem"), "at most 2 memory tiles"),
    ("invalid-other-board", wide, "VCU118 FPGA profile"),
    ("invalid-width", wide.replace("ADDR_BITS = 48", "ADDR_BITS = 49"), "specified once as 32 or 48"),
    ("invalid-dma", wide.replace("DMA_NOC_WIDTH = 64", "DMA_NOC_WIDTH = 32"), "DMA NoC payloads"),
    ("invalid-ibex", wide.replace("CPU_ARCH = ariane", "CPU_ARCH = ibex"), "RV64 processor"),
    ("invalid-direct", wide.replace("CONFIG_HAS_SG = y", "#CONFIG_HAS_SG is not set"), "scatter/gather"),
    ("invalid-hls", wide.replace("#CONFIG_CACHE_EN is not set", "CONFIG_CACHE_EN = y")
                       .replace("CONFIG_CACHE_RTL = y", "#CONFIG_CACHE_RTL is not set"), "width-matched RTL"),
    ("invalid-legacy-capacity", legacy.replace("SIZE_MB = 1024", "SIZE_MB = 2049"), "2048 MB"),
]
# Native accelerators are discovered from the board's installed design points.
if (root / "tech/virtexup/acc/vecadd_rtl/vecadd_rtl_basic_dma64").is_dir():
    cases.extend([("pa48-native", native, None), ("pa48-mixed", mixed, None)])
else:
    print("SKIP native and mixed profiles: install the checked-in vecadd_rtl via vecadd_rtl-hls")
for name, config, failure in cases:
    if name not in ("pa32", "pa48", "invalid-other-board"):
        assert config != legacy and config != wide, name
    work = out / name
    work.mkdir()
    for f in ("Makefile", "top.vhd", "testbench.vhd", "systest.c"):
        template_board = root / "socs/xilinx-vcu128-xcvu37p" if name == "invalid-other-board" else board
        shutil.copyfile(template_board / f, work / f)
    fixture = work / "fixture.defconfig"
    fixture.write_text(config)
    command = ["make", "-j1", f"ESP_ROOT={root}", f"DESIGN_PATH={work}", f"ESP_DEFCONFIG={fixture}",
               "LINUX_MAC=020000000001", "esp-config"]
    env = dict(os.environ, PWD=str(work), PYTHONDONTWRITEBYTECODE="1")
    env.setdefault("XILINX_VIVADO", "/opt/xilinx/Vivado/2023.2")
    with (work / "make.log").open("w") as log:
        run = subprocess.run(command, cwd=work, env=env, stdout=log, stderr=subprocess.STDOUT)
    transcript = (work / "make.log").read_text()
    if failure:
        assert run.returncode and failure in transcript, (name, transcript[-2000:])
    else:
        assert run.returncode == 0, (name, transcript[-2000:])
        pkg = work / "socgen/esp"
        width = 48 if "CONFIG_PHYS_ADDR_BITS = 48" in config else 32
        assert f"GLOB_PHYS_ADDR_BITS : integer := {width};" in (pkg / "esp_global.vhd").read_text()
        assert f"= {width};" in next(l for l in (pkg / "esp_global_sv.sv").read_text().splitlines()
                                      if "GLOB_PHYS_ADDR_BITS" in l)
        assert f"\x60define ADDR_BITS    {width}" in (pkg / "cache_cfg.svh").read_text()
        fence = int(name != "pa32-legacy-fence")
        assert f"CFG_CACHE_DMA_FENCE : integer := {fence};" in (pkg / "esp_global.vhd").read_text()
        assert f"CFG_CACHE_DMA_FENCE = {fence};" in (pkg / "esp_global_sv.sv").read_text()
        assert f"`define CACHE_DMA_FENCE {fence}" in (pkg / "cache_cfg.svh").read_text()
        xvhdl = Path(env["XILINX_VIVADO"]) / "bin/xvhdl"
        if xvhdl.is_file():
            with (work / "package-compile.log").open("w") as log:
                subprocess.run([xvhdl, "--2008", pkg / "esp_global.vhd"], cwd=work,
                               stdout=log, stderr=subprocess.STDOUT, check=True, timeout=90)
        else:
            print(f"SKIP {name} VHDL compilation: {xvhdl} unavailable")
        if name == "ibex":
            assert "ARCH_BITS : integer := 32;" in (pkg / "esp_global.vhd").read_text()
        if name in ("ibex-slm", "legacy-zero", "pa48-slm"):
            # For 256 KiB, word count depends on the CPU data width.
            geometry = "16abits_32dbits 65536 32" if name == "ibex-slm" else "15abits_64dbits 32768 64"
            assert (pkg / "slm_memgen.txt").read_text().strip() == (
                f"slm_sram_be_{geometry} 1w:0r 0w:1r")
        if name == "legacy-zero":
            assert "DRAM_REGIONS : dram_region_array(1 to 0)" in (pkg / "esp_global.vhd").read_text()
        if width == 48:
            target = 1 if name == "pa48-2mem" else 0
            vhdl = (pkg / "esp_global.vhd").read_text()
            assert f'(x"800080000000", x"8000bfffffff", x"0000c0000000", {target})' in vhdl
            assert '(x"000080000000", x"0000bfffffff", x"000080000000", 0)' in vhdl
            dts = pkg / "riscv.dts"
            dtb = work / "system.dtb"
            subprocess.run(["dtc", "-q", "-I", "dts", "-O", "dtb", "-o", dtb, dts], check=True)
            def cells(node):
                result = subprocess.check_output(["fdtget", "-t", "x", dtb, node, "reg"], text=True)
                return [int(cell, 16) for cell in result.split()]
            low_pool_bytes = 0x0fe00000 if name == "pa48-mixed" else 0x1fe00000
            assert cells("/reserved-memory/buffer@a0200000") == [0, 0xa0200000, 0, low_pool_bytes]
            if name == "pa48-mixed":
                assert cells("/reserved-memory/buffer@b0000000") == [0, 0xb0000000, 0, 0x10000000]
            has_native = name in ("pa48-native", "pa48-mixed")
            assert dts.read_text().count("sld,dma-address-bits = <48>;") == int(has_native)
            assert dts.read_text().count("sld,sg-entry-bytes = <8>;") == int(has_native)
            count = 1 if name == "pa48-third" else 2
            assert f"#define SOC_NDDR_CONTIG {count}" in (pkg / "soc_defs.h").read_text()
            assert cells("/reserved-memory/buffer@a0000000") == [0, 0xa0000000, 0, 0x200000]
            assert cells("/memory@80000000") == [0, 0x80000000, 0, 1 << 30]
            assert cells("/reserved-memory/buffer@800080000000") == [0x8000, 0x80000000, 0, 1 << 30]
            pools = ("start=0x800080000000 size=0x40000000" if name == "pa48-third" else
                     f"start=0xa0200000,0x800080000000 size={low_pool_bytes:#x},0x40000000")
            assert pools in (pkg / "S64esp").read_text()
    print(f"PASS {name}", flush=True)
