#!/usr/bin/env python3
"""Extend the existing deterministic simulation fixture with a declaration."""

import os
from pathlib import Path
import subprocess
import sys


FIXTURES = Path(__file__).resolve().parents[2] / "scripts/fixtures"
sys.path.insert(0, str(FIXTURES))
from simulation_fixture_wire import parse, sexp


DECLARATION_FILE = "test/fixture-cases.ml"
DECLARATION_LINE = 3
DECLARATION_COLUMN = 5
SOURCE = "(* Fixture test declarations. *)\nlet tests =\n  [ \"first\"; \"second\" ]\n"


def main():
    command = [sys.executable, str(FIXTURES / "simulation_fault_provider.py"), *sys.argv[1:]]
    if "discover" not in sys.argv[1:]:
        os.execv(sys.executable, command)
    discovery = parse(subprocess.check_output(command, text=True))
    discovery.append(("declarations", [[
        ("suite_id", "fixture"),
        ("case_id", "first"),
        ("relative_path", DECLARATION_FILE),
        ("line", DECLARATION_LINE),
        ("column", DECLARATION_COLUMN),
    ]]))
    print(sexp(discovery))


if __name__ == "__main__":
    main()
