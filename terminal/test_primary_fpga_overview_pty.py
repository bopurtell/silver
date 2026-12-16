"""Exercise the stock FPGA Overview migration without starting a provider job."""

from pathlib import Path
import sys
from tempfile import TemporaryDirectory

from test_fpga_pty import equipment, quit_cleanly, send, setup


RESTORE_OVERVIEW = "Restore default layout: Overview (hide extras)"
FOOTER_HINT = "Space c c commands"


def seed(base, silver, *, personalized=False, mixed=False):
    root, start = setup(base, silver)
    catalog = root / "hardcaml-fpga-targets.json"
    data = catalog.read_text()
    catalog.unlink()
    if mixed:
        tools = base / "unused-bin"
        tools.mkdir()
        equipment(root, tools, [("design", "chip")])
    with start() as term:
        term.capture("old-asic", ["[1 Overview]", "5 Resources"])
        for tab in ("Timing", "Resources"):
            term.palette(f"Switch to {tab}")
            term.palette("Close current workspace")
        term.palette("Switch to Overview")
        term.palette("Restore default layout: FPGA Overview (Image) (hide extras)")
        term.palette("Create built-in workspace: FPGA Overview (Image)")
        term.palette("Switch to FPGA Overview")
        term.palette(RESTORE_OVERVIEW)
        term.capture("stock-swapped", ["1 Overview", "2 Testing", "3 Waveforms", "4 Editor",
                                       "[5 FPGA Overview]", "planned-run"])
        if personalized:
            term.palette("Rename current workspace")
            send(term, b"\x15My FPGA Lab\r")
            term.capture("personalized", ["[5 My FPGA Lab]"])
        quit_cleanly(term)
    catalog.write_text(data)
    return root, start


def exercise(base, silver):
    root, start = seed(base / "swapped", silver)
    with start() as term:
        term.capture("upgraded", ["[1 Overview]", "2 Testing", "3 Waveforms", "4 Editor",
                                  "FPGA target"], absent=["5 FPGA Overview", FOOTER_HINT])
        send(term, b" ch")
        screen = term.capture("fpga-footer-enabled", [FOOTER_HINT],
                              absent=["Main window control hints shown"])
        assert FOOTER_HINT in screen.splitlines()[-1]
        send(term, b" ch")
        term.capture("fpga-footer-disabled", ["[1 Overview]"],
                     absent=[FOOTER_HINT, "Main window control hints hidden"])
        term.palette("Reopen workspace: FPGA Overview")
        term.capture("reopened-old-copy", ["[5 FPGA Overview]", "planned-run"])
        term.palette("ov")
        term.capture("shortcut", ["[1 Overview]", "FPGA target", "5 FPGA Overview"])
        term.palette("Switch to Testing")
        term.palette(RESTORE_OVERVIEW)
        term.capture("restore", ["[1 Overview]", "FPGA target", "5 FPGA Overview"])
        term.palette("Switch to Testing")
        term.palette("Open FPGA Overview")
        term.capture("open", ["[1 Overview]", "FPGA target", "5 FPGA Overview"])
        term.palette("Close current workspace")
        term.capture("closed-primary", ["1 Testing", "4 FPGA Overview"], absent=["1 Overview"])
        term.palette("Open FPGA Overview")
        term.capture("reopened-primary", ["[1 Overview]", "FPGA target", "5 FPGA Overview"])
        quit_cleanly(term)
    with start() as term:
        term.capture("manual-reopen-survives", ["[1 Overview]", "5 FPGA Overview"])
    assert not (root / "_build/silver-fpga").exists()

    root, start = seed(base / "personal", silver, personalized=True)
    with start() as term:
        term.capture("personal-layout-survives", ["5 My FPGA Lab"])
        term.palette("Open FPGA Overview")
        term.capture("open-keeps-personal", ["[1 Overview]", "FPGA target", "5 My FPGA Lab"])
    assert not (root / "_build/silver-fpga").exists()

    root, start = seed(base / "mixed", silver, mixed=True)
    with start() as term:
        term.capture("mixed-layout-survives", ["5 FPGA Overview"])
        term.palette("Switch to FPGA Overview")
        term.capture("mixed-asic-layout-survives", ["[5 FPGA Overview]", "planned-run"])
        send(term, b" ch")
        term.capture("asic-footer-toggle-notice", ["Main window control hints hidden; Space c h restores"])
    assert not (root / "_build/silver-fpga").exists()


if __name__ == "__main__":
    with TemporaryDirectory(prefix="silver-primary-fpga-pty-") as directory:
        exercise(Path(directory), Path(sys.argv[1]).resolve())
    print("PASS: primary FPGA Overview navigation, swapped stock migration and layout protection")
