"""Installed Silver: browse a Dune library's source directory in embedded Cobalt.

Run with Dune on PATH and an installed Silver:
    python3 -B terminal/test_browse_files_pty.py --silver ~/.local/bin/ag
"""
import argparse
from contextlib import closing
import os
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "test"))
from support.terminal import Terminal


def send(term, keys):
    os.write(term.master, keys)
    term.drain(.12)


def click(term, screen, label):
    row, line = next((row, line) for row, line in enumerate(screen.splitlines()) if label in line)
    position = f"\x1b[<0;{line.index(label) + 1};{row + 1}"
    send(term, (position + "M" + position + "m").encode())


def configure(base):
    root = base / "networking"
    files = {
        "dune-project": "(lang dune 3.17)\n(name networking)\n",
        "root_marker.txt": "PROJECT_ROOT_MARKER\n",
        "ip/uart/dune": "(library (name networking_uart))\n",
        "ip/uart/uart_rx.ml": 'let marker = "UART_RX_SOURCE_MARKER"\n',
        "ip/uart/uart_tx.ml": 'let marker = "UART_TX_SOURCE_MARKER"\n',
        "ip/uart/test/test_marker.txt": "UART_TEST_MARKER\n",
        "ip/common/dune": "(library (name networking_common))\n",
        "ip/common/common_only.ml": 'let marker = "COMMON_SOURCE_MARKER"\n',
    }
    for name, text in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    env = dict(os.environ)
    for key in ("HOME", "XDG_CONFIG_HOME", "XDG_STATE_HOME", "XDG_DATA_HOME",
                "XDG_CACHE_HOME", "XDG_RUNTIME_DIR"):
        path = base / key.lower()
        path.mkdir(mode=0o700)
        env[key] = str(path)
    return root, files, env


def exercise(silver, base):
    root, files, env = configure(base)
    owner = root / "ip/uart"
    # Dune supplies main.exe; use the same argv[0] as the installed launcher.
    launcher = base / "ag"
    launcher.symlink_to(silver)
    session = SimpleNamespace(env=env, evidence=base)
    with closing(Terminal(session, argv=[launcher],
                          cwd=root, width=150, height=42)) as term:
        overview = re.compile(r"\[\d+ Overview\]")
        editor = re.compile(r"\[\d+ Editor\]")
        term.capture("initial", [overview, "Project: networking", "Connection: connected",
                                 "Run: none selected"])
        term.palette("Manage This Project")
        screen = term.capture("manage", ["Manage This Project", "Objects", "Actions",
                                         "IP Libraries", "Build System"])
        click(term, screen, "IP Libraries")
        screen = term.capture("libraries", ["Project › IP Libraries",
                                            "networking_uart", "networking_common"])
        click(term, screen, "networking_uart")
        screen = term.capture("library-selected", ["For: ip/uart", "Browse files"])
        click(term, screen, "Browse files")
        screen = term.capture("owner-directory", [editor, "Cobalt focus", "DIRECTORY",
                                                   str(owner), "uart_rx.ml", "uart_tx.ml",
                                                   "test/"],
                              absent=["Manage This Project", "root_marker.txt", "common_only.ml",
                                      "/_build/default/"])
        # Oil lists the entries in name order, starting with dune (cursor 1:1).
        entries = [line for line in screen.splitlines()
                   if re.search(r"\b[fd] (dune|test/|uart_rx\.ml|uart_tx\.ml)", line)]
        assert len(entries) == 4 and "uart_tx.ml" in entries[-1], screen
        send(term, b"jjj")
        send(term, b"\r")
        term.capture("owner-file", [editor, "Cobalt focus", "UART_TX_SOURCE_MARKER"],
                     absent=["DIRECTORY", "UART_RX_SOURCE_MARKER"])
        send(term, b"\x1b[1;3D")  # Alt+Left, Silver Back
        term.capture("back", [overview, "Project: networking", "Run: none selected"],
                     absent=["Cobalt focus"])
        # The owner directory is an editor destination, not a replacement
        # for Silver's project root or the base for project-relative opens.
        term.palette("Open project file")
        term.capture("root-file-prompt", ["path[:line[:column]]"])
        send(term, b"root_marker.txt\r")
        term.capture("root-file", [editor, "Cobalt focus", "PROJECT_ROOT_MARKER"])
        for name, text in files.items():
            assert (root / name).read_text() == text, name


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--silver", type=Path, default=Path.home() / ".local/bin/ag")
    parser.add_argument("--evidence", type=Path, help="Retain PTY captures in a new directory")
    args = parser.parse_args()
    silver = args.silver.absolute()
    if args.evidence:
        args.evidence.mkdir()
        exercise(silver, args.evidence.resolve())
    else:
        with TemporaryDirectory(prefix="silver-browse-files-") as directory:
            exercise(silver, Path(directory))
    print("PASS: Browse files opens the source owner and preserves the project root")


if __name__ == "__main__":
    main()
