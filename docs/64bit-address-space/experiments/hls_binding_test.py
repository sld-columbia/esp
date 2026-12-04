"""Exercise socketgen's installed-cache ABI selection, line-address adapter, and FPGA mismatch errors."""
import os
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[3]
out = Path(sys.argv[1]).resolve()
template = Path(sys.argv[2]).read_text()
out.mkdir(parents=True, exist_ok=False)


def case(name, arch, spandex, strict, capable, lane_bits, expect, id_bits=8, omit_return_id=False):
    d = out / name
    tech = d / "tech"
    sockets = d / "socketgen"
    for path in (tech / "acc", d / "thirdparty", sockets):
        path.mkdir(parents=True)
    cpu = "ariane" if arch == 64 else "ibex"
    prefix = "_spandex" if spandex else ""
    l2 = "l2" + prefix
    llc = "llc" + prefix
    geom = "2x64line" if arch == 64 else "4x32line"
    endian = "_le" if spandex else ("_llsc_le" if cpu == "ariane" else "_nollsc_le")
    l2top = l2 + "_basic_512sets_4ways_" + geom + "_32addr" + endian
    llctop = llc + "_basic_1024sets_8ways_" + geom + "_32addr"
    for kind, top in ((l2,l2top),(llc,llctop)):
        dp = tech / "sccs" / kind / top
        dp.mkdir(parents=True)
        ports = ["output wire dma_fence_capable"] if capable else []
        if kind == l2:
            ports.append("output [" + ("31" if capable else "27") + ":0] l2_inval_data_addr")
        else:
            ports.append("input [" + str(lane_bits-1) + ":0] llc_dma_req_in_data_word_offset")
            ports.append("input [" + str(lane_bits-1) + ":0] llc_dma_req_in_data_valid_words")
            ports.append("output [" + str(lane_bits-1) + ":0] llc_dma_rsp_out_data_word_offset")
            ports.append("input [" + str(id_bits-1) + ":0] llc_dma_req_in_data_req_id")
            if not omit_return_id:
                ports.append("output [" + str(id_bits-1) + ":0] llc_dma_rsp_out_data_req_id")
        (dp / (top+".v")).write_text("module "+top+"("+", ".join(ports)+"); endmodule\n"
                                      "module unrelated(output dma_fence_capable); endmodule\n")
    config = template
    for field, value in {"CFG_CACHE_RTL":0, "USE_SPANDEX":int(spandex), "CFG_NL2":1,
                         "CFG_NLLC":1, "CFG_NCPU_TILE":1, "CFG_LLC_WAYS":8,
                         "CFG_CACHE_DMA_FENCE":int(strict), "GLOB_CPU_LLSC":int(cpu=="ariane")}.items():
        config, count = re.subn(r"(constant\s+"+field+r"\s*:[^;]+?:=\s*)\d+",r"\g<1>"+str(value),config)
        assert count == 1
    pkg = d / "esp_global.vhd"
    pkg.write_text(config)
    env = dict(os.environ, ESP_TECH_TYPE="fpga", ESP_FPGA_CACHE_CONFIG=str(pkg))
    proc = subprocess.run([sys.executable, root/"tools/socketgen/socketgen.py", str(arch), cpu,
                           "128", str(arch), tech, d/"thirdparty", root/"tools/socketgen/templates",
                           sockets, "32"], cwd=d, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (d/"generation.log").write_text(proc.stdout)
    if proc.returncode:
        assert not expect and "Incompatible FPGA cache IP" in proc.stdout, proc.stdout[-500:]
        print("PASS rejected", name)
        return
    assert expect, "accepted incompatible " + name
    # Complete the installed L2 pin fixture from its generated declarations, then
    # elaborate it through the public byte-address wrapper and check actual pins.
    decl = re.search(r"component "+l2top+r"\s+port \(\s*(.*?)\s*\);\s*end component",
                     (sockets/"allcaches.vhd").read_text(), re.S|re.I)[1]
    size = 32 if capable else 28
    value = 0x8123456c if capable else 0x8123456
    assert f"({size-1} downto 0)" in next(l for l in decl.splitlines() if "l2_inval_data_addr" in l)
    fixture = d/"fixture.vhd"
    fixture.write_text("library ieee; use ieee.std_logic_1164.all; entity "+l2top+" is port ("+
                       decl+"); end; architecture stub of "+l2top+" is begin l2_inval_data_addr <= x\""+
                       format(value,'x')+"\"; end;\n")
    def tool(argv):
        with (d/"simulation.log").open("a") as log:
            subprocess.run(argv,cwd=d,stdout=log,stderr=subprocess.STDOUT,timeout=90,check=True)
    tool(["vlib","work"])
    tool(["vcom","-93",pkg,sockets/"sld_devices.vhd",sockets/"allcaches.vhd",fixture,sockets/"caches.vhd"])
    args = ["vsim","-c","-voptargs=+acc","work."+l2,"-guse_rtl=0","-glittle_end=1","-gsets=512","-gways=4"]
    if not spandex:
        args.append("-gllsc="+str(int(cpu=="ariane")))
    expected = value if capable else value<<4
    tool([*args,"-do", "onerror {quit -code 1 -f}; run 1 ns; set a [examine -radix unsigned /"+l2+
          "/l2_inval_data_addr]; if {$a != "+str(expected)+"} {quit -code 1 -f}; puts {PASS BYTE ADDRESS}; quit -f"])
    assert "PASS BYTE ADDRESS" in (d/"simulation.log").read_text()
    print("PASS binding", name)


for family in (False, True):
    name = "spandex" if family else "mesi"
    case(name+"-strict-rv64",64,family,True,True,2,True)
    case(name+"-legacy-rv32",32,family,False,False,2,True)
    case(name+"-mixed-legacy",64,family,True,False,2,False)
    case(name+"-mixed-new",64,family,False,True,2,False)
    case(name+"-short-lanes",64,family,False,False,1,False)
    case(name+"-short-id",64,family,True,True,2,False,id_bits=6)
    case(name+"-unverified-id",64,family,True,True,2,False,omit_return_id=True)
