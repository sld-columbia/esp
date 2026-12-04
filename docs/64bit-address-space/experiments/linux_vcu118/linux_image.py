"""Build the native VCU118 OpenSBI/Linux physical-address qualification image."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--project", type=Path, required=True, help="project root with pinned Linux and OpenSBI submodules")
parser.add_argument("--config", type=Path, required=True, help="generated VCU118 socgen/esp directory")
parser.add_argument("--output", type=Path, required=True, help="new private build directory")
parser.add_argument("--tools", type=Path, default=Path("/opt/riscv/bin"))
parser.add_argument("--jobs", type=int, default=2)
args = parser.parse_args()
root = args.project.resolve()
cfg = args.config.resolve()
out = args.output.resolve()
tools = args.tools.resolve()
if out.exists() or args.jobs < 1:
    parser.error("supply a new output directory and at least one build job")
out.mkdir(parents=True)
kernel = root / "soft/ariane/linux"
sbi = root / "soft/ariane/opensbi"
brom = root / "soft/ariane/bootrom"
for repo in (kernel,sbi):
    pin = subprocess.check_output(["git","rev-parse","HEAD:" + str(repo.relative_to(root))], cwd=root, text=True).strip()
    actual = subprocess.check_output(["git","rev-parse","HEAD"], cwd=repo, text=True).strip()
    dirty = subprocess.check_output(["git","--no-optional-locks","status","--porcelain","--untracked-files=no"], cwd=repo)
    if actual != pin or dirty:
        raise RuntimeError(f"unverified firmware source {repo}")
environment = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}", ARCH="riscv",
                   CROSS_COMPILE=str(tools / "riscv64-unknown-linux-gnu-"),
                   KBUILD_BUILD_USER="esp", KBUILD_BUILD_HOST="vcu118", KBUILD_BUILD_VERSION="1",
                   KBUILD_BUILD_TIMESTAMP=subprocess.check_output(
                       ["git", "show", "-s", "--format=%cD", "HEAD"], cwd=kernel, text=True).strip())
def run(argv, log, cwd=out):
    with (out / (log + ".log")).open("w") as fp:
        subprocess.run(list(map(str, argv)), cwd=cwd, stdout=fp, stderr=subprocess.STDOUT, env=environment, check=True)

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

fixture = Path(__file__).resolve().with_name("pa48_init.c")
run([tools / "riscv64-unknown-linux-gnu-gcc", "-static", "-std=gnu11", "-Os", "-g0", "-Wall", "-Wextra",
     "-Werror", fixture, "-o", out / "init"], "init")
spec = out / "initramfs.list"
spec.write_text("dir /dev 0755 0 0\nnod /dev/console 0600 0 0 c 5 1\ndir /sys 0755 0 0\ndir /proc 0755 0 0\n"
                f"file /init {out / 'init'} 0755 0 0\n")
dts = (cfg / "riscv.dts").read_text()
if "buffer@800080000000" not in dts or "buffer@a0200000" not in dts:
    raise ValueError("expected the VCU118 two-window PA48 device tree")
# Keep Ethernet hardware available to the external loader. The private Linux
# workload uses only the serial console so it never claims a lab IP or MAC.
(out / "test.dts").write_text(dts + '\n/ { chosen { bootargs = "console=ttyS0,38400 rdinit=/init"; }; };\n'
                              '&eth { status = "disabled"; };\n')
run(["dtc", "-I", "dts", "-O", "dtb", "-o", "riscv.dtb", "test.dts"], "dtc")
cc = tools / "riscv64-unknown-elf-gcc"
flags = ["-Os", "-Wall", "-Werror", "-mcmodel=medany", "-mexplicit-relocs", f"-I{brom}", f"-I{cfg}", "-DSMP=0"]
for name in ("startup.S","uart.c","main.c"):
    run([cc, *flags, "-c", brom / name, "-o", Path(name).stem + ".o"], "rom-" + Path(name).stem)
run([cc,*flags,"-nostdlib","-nodefaultlibs","-nostartfiles","-T",brom/"linker.lds",
     "startup.o","uart.o","main.o","-o","prom.exe"],"rom-link")
run([tools/"riscv64-unknown-elf-objcopy","-O","binary","prom.exe","prom.bin"],"rom-bin")
kout = out / "kernel"
make = ["make", "-C", kernel, f"O={kout}", "KCFLAGS=-fcommon", "HOSTCFLAGS=-fcommon"]
run([*make,"ariane_defconfig"],"kernel-config")
run([kernel/"scripts/config","--file",kout/".config","--set-str","INITRAMFS_SOURCE",spec],"init-config")
run([*make,"olddefconfig"],"kernel-olddef")
run(["nice","-n","10",*make,f"-j{args.jobs}","Image"],"kernel")
image = kout / "arch/riscv/boot/Image"
run(["nice","-n","10","make","-C",sbi,f"-j{args.jobs}","PLATFORM=esp-fpga","BASE_FREQ=78",
     f"FW_PAYLOAD_PATH={image}",f"O={out/'opensbi'}"],"opensbi")
payload = out/"opensbi/platform/esp-fpga/firmware/fw_payload.bin"
shutil.copyfile(payload, out/"linux.bin")
if (out/"linux.bin").read_bytes()[0x200000:0x200000+image.stat().st_size] != image.read_bytes():
    raise RuntimeError("embedded kernel payload differs from the built Image at the platform offset")
files = {"generated-dts":cfg/"riscv.dts","fixture":fixture,"config":kout/".config","kernel":image,
         "init":out/"init","riscv.dtb":out/"riscv.dtb","prom.bin":out/"prom.bin","linux.bin":out/"linux.bin"}
manifest={"sha256":{n:sha(p) for n,p in files.items()},
          "revisions":{str(p.relative_to(root)):subprocess.check_output(["git","rev-parse","HEAD"],cwd=p,text=True).strip()
                       for p in (kernel,sbi)}, "cpu":"ariane","board":"xilinx-vcu118-xcvu9p","pa_bits":48,
          "physical_test_words":["0xa0400000","0x8000a0400000"]}
(out/"firmware.json").write_text(json.dumps(manifest,indent=2)+"\n")
print("VCU118 firmware ready", out/"firmware.json", flush=True)
