"""Prepare the isolated coherent PA48 firmware fixture alongside the base image."""

import gzip
import shutil
import subprocess


def table_overlay(placement):
    """Reserve two bit-47 twins for the device table and its independently backed guard."""
    high = placement == "high"
    if placement not in ("low", "high"):
        raise ValueError(f"unknown page-table placement {placement}")
    bank = 0x8000 if high else 0
    table = (bank << 32) | 0xBFFF0000
    return (
        table,
        f"""
&{{/reserved-memory/buffer@a0200000}} {{
    reg = <0 0xa0200000 0 0x1fdf0000>;
}};
&{{/reserved-memory/buffer@800080000000}} {{
    reg = <0x8000 0x80000000 0 0x3fff0000>;
}};
&{{/reserved-memory}} {{
    sg-table-guard@{table ^ (1 << 47):x} {{
        no-map;
        reg = <0x{bank ^ 0x8000:x} 0xbfff0000 0 0x10000>;
    }};
    sg_table: sg-table@{table:x} {{
        compatible = "shared-dma-pool";
        no-map;
        reg = <0x{bank:x} 0xbfff0000 0 0x10000>;
    }};
}};
&{{/soc/vecadd_rtl@60010000}} {{
    memory-region-names = "sg-table";
    memory-region = <&sg_table>;
}};
""",
    )


def check_reservations(dtb, table=None):
    """Check the actual DTB's reserved extents and the accelerator's pool binding."""

    def get(node, prop, fmt=None):
        options = ["-t", fmt] if fmt else []
        return subprocess.check_output(
            ["fdtget", *options, dtb, node, prop], text=True
        ).strip()

    low, high = 0xA0200000, 0x800080000000
    regions = {
        "buffer@a0000000": (0xA0000000, 0x200000),
        "buffer@a0200000": (low, 0x1FE00000),
        "buffer@800080000000": (high, 0x40000000),
    }
    if table is not None:
        if table not in (0xBFFF0000, 0x8000BFFF0000):
            raise ValueError("unexpected table address")
        for base in (low, high):
            name = f"buffer@{base:x}"
            start, size = regions[name]
            regions[name] = (start, size - 0x10000)
        guard = table ^ (1 << 47)
        regions[f"sg-table-guard@{guard:x}"] = (guard, 0x10000)
        regions[f"sg-table@{table:x}"] = (table, 0x10000)

    reserved = "/reserved-memory"
    children = subprocess.check_output(
        ["fdtget", "-l", dtb, reserved], text=True
    ).splitlines()
    if set(children) != regions.keys():
        raise ValueError(
            "unexpected reserved-memory layout for the coherent VCU118 test"
        )
    for name, (start, size) in regions.items():
        node = f"{reserved}/{name}"
        cells = [int(v, 16) for v in get(node, "reg", "x").split()]
        if cells != [start >> 32, start & 0xFFFFFFFF, 0, size] or get(node, "no-map"):
            raise ValueError(f"unexpected VCU118 reservation {name}")
    acc = "/soc/vecadd_rtl@60010000"
    if (
        get(acc, "sld,dma-address-bits", "u") != "48"
        or get(acc, "sld,sg-entry-bytes", "u") != "8"
    ):
        raise ValueError("expected PA48 vector accelerator with RV64 entries")
    if table is not None:
        node = f"{reserved}/sg-table@{table:x}"
        if (
            get(acc, "memory-region-names", "s") != "sg-table"
            or get(node, "compatible", "s") != "shared-dma-pool"
            or get(acc, "memory-region", "x") != get(node, "phandle", "x")
        ):
            raise ValueError("incorrect DMA page-table binding")


def build_modules(root, cfg, out, kernel, kout, jobs, tools, run):
    # External Kbuild writes into M even when the kernel uses O. Give each
    # module a private source copy, including only tracked build inputs.
    work = out / "module-src"
    parts = [
        "soft/common/drivers/common/include",
        "soft/common/drivers/linux/include",
        "soft/common/drivers/linux/contig_alloc",
        "soft/common/drivers/linux/esp_cache",
        "soft/common/drivers/linux/esp",
        "accelerators/rtl/vecadd_rtl/sw/linux",
    ]
    names = subprocess.check_output(["git", "ls-files", "-z", "--", *parts], cwd=root)
    for name in names.decode().split("\0"):
        if name:
            target = work / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(root / name, target)
    design = work / "design"
    (design / "socgen").mkdir(parents=True)
    (design / "socgen/esp").symlink_to(cfg, target_is_directory=True)
    drivers = work / "soft/common/drivers/linux"
    acc = work / "accelerators/rtl/vecadd_rtl/sw"
    build_dirs = (
        drivers / "contig_alloc",
        drivers / "esp_cache",
        drivers / "esp",
        acc / "linux/driver",
    )
    symbols = []
    release = (kout / "include/config/kernel.release").read_text().strip()
    files = {}
    for directory in build_dirs:
        name = directory.name if directory != build_dirs[-1] else "vecadd_rtl"
        log = "module-" + name
        run(
            [
                "make",
                f"-j{jobs}",
                "-C",
                kernel,
                f"O={kout}",
                f"M={directory}",
                f"DRIVERS={drivers}",
                f"DESIGN_PATH={design}",
                f"ACC_SW={acc}",
                "KCFLAGS=-fno-common",
                "HOSTCFLAGS=-fcommon",
                "KBUILD_EXTRA_SYMBOLS=" + " ".join(map(str, symbols)),
                "modules",
            ],
            log,
        )
        output = (out / (log + ".log")).read_text().lower()
        if "undefined!" in output or "undefined symbol" in output:
            raise RuntimeError(f"unresolved symbols in {log}.log")
        symbols.append(directory / "Module.symvers")
        for path in directory.glob("*.ko"):
            elf = subprocess.check_output(
                [tools / "riscv64-unknown-linux-gnu-readelf", "-hWs", path], text=True
            )
            if (
                "ELF64" not in elf
                or "RISC-V" not in elf
                or " COM " in elf
                or ("vermagic=" + release + " ").encode() not in path.read_bytes()
            ):
                raise RuntimeError(
                    f"module incompatible with the target kernel: {path}"
                )
            files[path.name] = path
    if files.keys() != {
        "contig_alloc.ko",
        "esp.ko",
        "esp_cache.ko",
        "esp_private_cache.ko",
        "vecadd_rtl.ko",
    }:
        raise RuntimeError(f"incomplete module build: {sorted(files)}")
    return files


def verify_embedded(kout, files):
    raw = kout / "usr/initramfs_data.cpio"
    compressed = raw.with_suffix(".cpio.gz")
    data = (
        gzip.decompress(compressed.read_bytes())
        if compressed.is_file()
        else raw.read_bytes()
    )
    for name, path in files.items():
        if path.read_bytes() not in data:
            raise RuntimeError(f"fresh initramfs missing {name}")
