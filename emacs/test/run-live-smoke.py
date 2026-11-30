#!/usr/bin/env python3
"""Run the Emacs companion against a private, real Silver daemon.

From the checkout root:
    python3 -B emacs/test/run-live-smoke.py --daemon "$(command -v silver-daemon)"

No build, Git repository, project toolchain or ASIC provider is needed.
"""

import argparse
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace


REPO = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location(
    "native_simulation", REPO / "scripts/test-native-simulation.py"
)
native = importlib.util.module_from_spec(spec)
spec.loader.exec_module(native)
fixture_spec = importlib.util.spec_from_file_location(
    "live_provider", Path(__file__).with_name("live-simulation-provider.py")
)
fixture = importlib.util.module_from_spec(fixture_spec)
fixture_spec.loader.exec_module(fixture)


def run(daemon, emacs, work):
    root = work / "project"
    root.mkdir()
    for name in ("state", "home", "config", "tmp", "client-state", "runtime"):
        (work / name).mkdir()
    control = work / "control.json"
    calls = work / "calls.jsonl"
    control.write_text('{"mode": "pass"}\n')
    (root / "dune-project").write_text("(lang dune 3.22)\n(name silver_emacs_smoke)\n")
    source = root / fixture.DECLARATION_FILE
    source.parent.mkdir()
    source.write_text(fixture.SOURCE)
    (root / "silver-simulation.sexp").write_text(native.sexp([
        ("schema_version", 1),
        ("provider_executable", sys.executable),
        ("provider_args", [
            str(Path(fixture.__file__).resolve()),
            "--control", str(control), "--calls", str(calls),
        ]),
        ("discovery_timeout_seconds", 10),
        ("run_timeout_seconds", 30),
    ]))
    session = native.Session(SimpleNamespace(daemon=daemon), work, root)
    session.env.update(HOME=str(work / "home"), XDG_CONFIG_HOME=str(work / "config"),
                       XDG_RUNTIME_DIR=str(work / "runtime"),
                       TMPDIR=str(work / "tmp"), PYTHONDONTWRITEBYTECODE="1")
    try:
        session.start()
        discovery = work / "runtime/silver"
        discovery.mkdir()
        metadata, = work.glob("discovery-*/daemon.sexp")
        shutil.copyfile(metadata, discovery / "daemon.sexp")
        # Seed the daemon via the existing native fixture harness. Only the
        # setup code launches anything; the Emacs client must leave it alone.
        catalog = session.discover()
        digest = native.field(catalog, "discovery_digest")[0]
        operation = ["Launch", ["submission_key", "emacs-smoke"],
                     ["discovery_digest", digest], ["selection", [
                         ("suite", "fixture"), ("cases", ["first", "second"]),
                         ("seed", "42"), ("parameters", []), ("asic_inputs", []),
                     ]]]
        detail = native.field(session.api(operation=operation), "detail")[0]
        attempt = native.field(detail, "id")
        finished = session.done(attempt)
        native.require(native.field(finished, "outcome") == "Passed",
                       "fixture attempt did not pass")
        before_calls = calls.read_bytes()
        def jobs():
            response = session.raw("/api/v1/snapshot", [
                ("instance_id", session.metadata["instance_id"])
            ])
            native.require(response[0] == "Ok", str(response))
            return native.field(response[1], "jobs")

        before_jobs = jobs()
        env = dict(session.env, SILVER_SMOKE_ENDPOINT=session.url,
                   SILVER_SMOKE_ROOT=str(root), SILVER_SMOKE_ATTEMPT=attempt,
                   SILVER_SMOKE_PROJECT=session.project,
                   SILVER_SMOKE_INSTANCE=session.metadata["instance_id"],
                   SILVER_SMOKE_SOURCE=str(source),
                   SILVER_SMOKE_LINE=str(fixture.DECLARATION_LINE),
                   SILVER_SMOKE_COLUMN=str(fixture.DECLARATION_COLUMN))
        subprocess.run([
            emacs, "-Q", "--batch", "-L", str(REPO / "emacs"),
            "--eval", "(setq load-prefer-newer t)",
            "-l", str(REPO / "emacs/test/silver-live-test.el"),
            "-f", "ert-run-tests-batch-and-exit",
        ], env=env, cwd=root, timeout=120, check=True)
        native.require(calls.read_bytes() == before_calls, "Emacs invoked simulation provider")
        native.require(jobs() == before_jobs,
                       "Emacs changed daemon jobs")
        native.require(source.read_text() == fixture.SOURCE,
                       "Emacs modified the declaration source")
        native.require(not (root / ".git").exists(), "smoke project became a Git repository")
    finally:
        session.stop()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--daemon", default="silver-daemon")
    parser.add_argument("--emacs", default="emacs")
    args = parser.parse_args()
    daemon = shutil.which(args.daemon)
    emacs = shutil.which(args.emacs)
    if not daemon or not emacs:
        parser.error("both a prebuilt silver-daemon and Emacs must be executable")
    base = "/tmp/opencode" if Path("/tmp/opencode").is_dir() else None
    with tempfile.TemporaryDirectory(prefix="silver-emacs-", dir=base) as directory:
        work = Path(directory)
        try:
            run(str(Path(daemon).resolve()), str(Path(emacs).resolve()), work)
        except Exception:
            for log in sorted(work.glob("discovery-*.log")):
                print(f"--- {log.name} ---\n{log.read_text(errors='replace')}", file=sys.stderr)
            raise


if __name__ == "__main__":
    main()
