"""Exercise invalid and valid VCU118 profiles through the real Tk Generate button callback."""
import argparse
import os
from pathlib import Path
import runpy
import shutil
import sys
from tkinter import messagebox
from unittest.mock import patch


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("fixture", type=Path, help="PA48 batch fixture produced by address_config_test.py")
parser.add_argument("output", type=Path, help="new private GUI fixture directory")
args = parser.parse_args()
root = Path(__file__).resolve().parents[3]
source = args.fixture.resolve()
output = args.output.resolve()
output.mkdir(parents=True, exist_ok=False)
for filename in ("Makefile", "top.vhd"):
    shutil.copyfile(source / filename, output / filename)
work = output / "socgen/esp"
work.mkdir(parents=True)
shutil.copytree(source / "socgen/grlib", output / "socgen/grlib")
shutil.copyfile(source / "fixture.defconfig", work / ".esp_config")

# CustomTkinter installs fonts at import time. Keep the test independent of the desktop.
font_dir = output / "fonts"
font_dir.mkdir()
expanduser = os.path.expanduser


def private_fonts(path):
    return str(font_dir) if path == "~/.fonts/" else expanduser(path)


with patch("os.path.expanduser", private_fonts):
    import customtkinter


def exercise_generator(widget):
    # The entry script has built its widget tree and is about to enter mainloop.
    app = sys._getframe(1).f_globals["app"]
    saved = Path(".esp_config").read_bytes()
    with patch.object(messagebox, "showerror") as dialog:
        app.soc.dram_size_mb.set(1024)
        app.generate_files()
    dialog.assert_called_once()
    assert "CONFIG_DRAM_SIZE_MB = 2048" in dialog.call_args.args[1]
    assert Path(".esp_config").read_bytes() == saved
    assert set(os.listdir()) == {".esp_config"}

    with patch.object(messagebox, "showerror") as dialog:
        app.soc.dram_size_mb.set(2048)
        app.generate_files()
    dialog.assert_not_called()
    assert "CONFIG_PHYS_ADDR_BITS = 48" in Path(".esp_config").read_text()
    for filename in ("riscv.dts", "S64esp", "esp_global.vhd", "soc_defs.h"):
        assert Path(filename).read_bytes() == (source / "socgen/esp" / filename).read_bytes(), filename
    widget.destroy()
    print("PASS ESP GUI rejected the invalid profile and generated the same PA48 map as the batch flow")


os.chdir(work)
sys.path.insert(0, str(root / "tools/socgen"))
sys.argv = ["esp_creator.py", "64", "fpga", "virtexup", "020000000001", "0",
            "xilinx-vcu118-xcvu9p", "none", "0"]
with patch.object(customtkinter.CTk, "mainloop", exercise_generator):
    runpy.run_path(str(root / "tools/socgen/esp_creator.py"), run_name="__main__")
