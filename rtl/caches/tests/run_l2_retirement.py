"""Exercise the real FPGA L2 AHB/AXI wrapper's private CPU/cache handshake."""
import argparse
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("socgen", type=Path, help="native board output containing esp and grlib")
parser.add_argument("socketgen", type=Path)
parser.add_argument("output", type=Path, help="new private verification directory")
parser.add_argument("--leon3", action="store_true", help="exercise the actual LEON3 tile CPU and private FPGA tag ports")
parser.add_argument("--sparc-prefix", default="sparc-linux-", help="GNU SPARC binutils executable prefix for --leon3")
args = parser.parse_args()
here = Path(__file__).resolve().parent
root = here.parents[2]
gen = args.socgen.resolve()
sockets = args.socketgen.resolve()
work = args.output.resolve()
work.mkdir(parents=True, exist_ok=False)


def run(tool, arguments, phase):
    log = work / (phase + ".log")
    with log.open("w") as stream:
        result = subprocess.run([tool, *map(str, arguments)], cwd=work,
                                stdout=stream, stderr=subprocess.STDOUT, timeout=180)
    text = log.read_text()
    if result.returncode or re.search(r"^(?:# )?(?:\*\* )?(?:Error|Fatal|Failure|ERROR|FATAL):|^FAIL ", text, re.M):
        raise SystemExit(f"{tool} failed. See {log}")
    return text


sources = [gen / "esp/esp_global.vhd"]
sources += [sockets / filename for filename in ("sld_devices.vhd", "genacc.vhd", "allcaches.vhd")]
for path in (root / "utils/flist/vhdl_pkgs.flist").read_text().splitlines():
    if path == "techmap/maps/allclkgen.vhd":
        sources.append(gen / "grlib/grlib_config.vhd")
    if path.strip():
        sources.append(root / "rtl" / path)
sources.append(gen / "esp/socmap.vhd")
if args.leon3:
    run(args.sparc_prefix + "as", ["-32", "-o", "rom.o", here / "leon3_retirement.S"], "assemble")
    run(args.sparc_prefix + "objcopy", ["-O", "binary", "-j", ".text", "rom.o", "rom.bin"], "objcopy")
    data = (work / "rom.bin").read_bytes()
    if not data or len(data) % 4:
        raise ValueError("unexpected non-word SPARC ROM image")
    literals = (f'x"{data[i:i+4].hex()}"' for i in range(0, len(data), 4))
    rom = work / "leon3_test_rom.vhd"
    rom.write_text("library ieee; use ieee.std_logic_1164.all; package leon3_test_rom is\n"
                   "type words is array(natural range <>) of std_logic_vector(31 downto 0);\n"
                   "constant rom : words := (" + ", ".join(literals) + ");\nend;\n")
    sources.append(rom)
    sources += [root / "rtl/sim/utils/util.vhd", root / "rtl/techmap/inferred/memory_inferred.vhd"]
    sources += [root / "rtl/techmap/maps" / (name + ".vhd")
                for name in ("memrwcol", "syncram", "syncram_2p", "syncram_dp", "regfile_3p")]
    sources += [root / "rtl" / path for path in (root / "utils/flist/cores_vhdl.flist").read_text().splitlines()
                if path.startswith("cores/leon3/")]
    sources += [sockets / "sldacc.vhd", root / "rtl/caches/fifo_custom.vhd", root / "rtl/caches/l2_wrapper.vhd",
                root / "rtl/tiles/tile_cpu.vhd", here / "l2_retirement_tb.vhd"]
    bench = "leon3_retirement"
else:
    # Drive the native L2 port and observe the genuine CPU-facing bus and snoop
    # ports. Native L2 + LLC ordering has a separate regression.
    sources += [root / "rtl/caches/fifo_custom.vhd", root / "rtl/caches/l2_wrapper.vhd"]
    bench = "l2_retirement"
sources.append(here / (bench + "_tb.vhd"))
run("vlib", ["work"], "library")
run("vcom", ["-93", *sources], "compile")
text = run("vsim", ["-c", "-voptargs=+acc", "-t", "1ps", "work." + bench + "_tb",
                    "-do", here / (bench + ".do")], "simulation")
marker = "LEON3 PA32" if args.leon3 else "(?:CPU L2 wrapper PA(?:32|48)|legacy FIFO compatibility PA32)"
match = re.search(r"^PASS " + marker + r".*$", text, re.M)
if not match:
    raise SystemExit(f"missing completion marker in {work / 'simulation.log'}")
print(match[0])
if args.leon3:
    text = run("vsim", ["-c", "-t", "1ps", "-gfirmware=1", "work.leon3_retirement_tb",
                        "-do", here / "leon3_firmware.do"], "firmware")
    if "PASS LEON3 SPARC firmware cached loads and instruction fetch both observe peer update" not in text:
        raise SystemExit(f"SPARC program did not pass in {work / 'firmware.log'}")
    print("PASS LEON3 SPARC firmware observed peer-updated data and instructions")

    text = run("vsim", ["-c", "-t", "1ps", "-gfirmware=1", "-gretirement=0", "work.leon3_retirement_tb",
                        "-do", here / "leon3_firmware.do"], "firmware-negative")
    if "PASS LEON3 opt-out negative control detected stale cached instruction" not in text:
        raise SystemExit(f"missing SPARC negative control in {work / 'firmware-negative.log'}")
    print("PASS LEON3 opt-out negative control reported the stale cached word")
    text = run("vsim", ["-c", "-t", "1ps", "-voptargs=+acc", "work.l2_retirement_tb",
                        "-do", here / "leon3_snapshot.do"], "ahb-snapshot")
    if "PASS LEON3 pending AHB SEQ snapshot refetched after snoop" not in text:
        raise SystemExit(f"missing AHB snapshot check in {work / 'ahb-snapshot.log'}")
    print("PASS LEON3 AHB snapshot refreshed on a snoop")
