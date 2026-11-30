#!/usr/bin/env python3
"""Run the Emacs companion against a private, real Silver daemon.

From the checkout root:
    python3 -B emacs/test/run-live-smoke.py --daemon "$(command -v silver-daemon)"

No build, Git repository, project toolchain or ASIC provider is needed.
"""

import argparse
import importlib.util
import os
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


def emacs_tests(emacs, root, env, selector):
    subprocess.run([
        emacs, "-Q", "--batch", "-L", str(REPO / "emacs"),
        "--eval", "(setq load-prefer-newer t)",
        "-l", str(REPO / "emacs/test/silver-live-test.el"),
        "--eval", f"(ert-run-tests-batch-and-exit '{selector})",
    ], env=env, cwd=root, timeout=120, check=True)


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
        # Seed the daemon via the existing native fixture harness.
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
        emacs_tests(emacs, root, env,
                    "(not (or silver-live-dashboard-launch silver-live-dashboard-asic))")
        native.require(calls.read_bytes() == before_calls, "Emacs invoked simulation provider")
        native.require(jobs() == before_jobs,
                        "Emacs changed daemon jobs")
        # Explicit launch is tested separately, after the read-only assertions.
        emacs_tests(emacs, root, env, "silver-live-dashboard-launch")
        snapshot = session.until("Get", lambda snap: any(
            native.field(item, "id") != attempt
            for item in native.field(snap, "attempts")
        ))
        launches = [native.field(item, "id") for item in native.field(snapshot, "attempts")
                    if native.field(item, "id") != attempt]
        native.require(len(launches) == 1, "dashboard did not submit exactly one attempt")
        finished = session.done(launches[0])
        native.require(native.field(finished, "outcome") == "Passed",
                       "dashboard launch did not pass")
        selection = native.field(native.field(finished, "captured"), "selection")
        native.require(native.field(selection, "suite") == "fixture"
                       and sorted(native.field(selection, "cases")) == ["first", "second"]
                       and native.field(selection, "seed") == "42"
                       and not native.field(selection, "parameters")
                       and not native.field(selection, "asic_inputs"),
                       "dashboard launch did not capture the suite with its catalog defaults")
        native.require(source.read_text() == fixture.SOURCE,
                       "Emacs modified the declaration source")
        native.require(not (root / ".git").exists(), "smoke project became a Git repository")
    finally:
        session.stop()


def run_asic(daemon, emacs, work):
    """Reuse the private fresh-prefix fixture with a synthetic build executable."""
    sys.path.insert(0, str(REPO / "scripts"))
    spec = importlib.util.spec_from_file_location(
        "fresh_prefix", REPO / "scripts/test-unified-fresh-prefix.py"
    )
    fresh = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(fresh)
    asic = fresh.Fixture(SimpleNamespace(daemon=daemon, evidence=work), "asic", native.require)
    asic.build_lock = str(asic.base / "build.lock")
    # The fixture's publisher is already a standalone Python executable. A
    # private Dune stand-in copies it to the expected build output, so this
    # smoke test continues to need no installed project toolchain.
    wrapper = asic.base / "bin/dune"
    wrapper.write_text(
        "#!" + sys.executable + "\n"
        "from pathlib import Path\n"
        "import shutil, sys\n"
        f"root = Path({str(asic.root)!r})\n"
        "if sys.argv[1:] == ['--version']:\n"
        "    print('3.22.0')\n"
        "    raise SystemExit(0)\n"
        "if sys.argv[1:3] == ['describe', 'workspace']:\n"
        "    print('((build_context _build/default))')\n"
        "    raise SystemExit(0)\n"
        "if sys.argv[1] != 'build' or 'publisher.exe' not in sys.argv[2:]:\n"
        "    raise SystemExit('unexpected fixture dune invocation: ' + repr(sys.argv))\n"
        "output = root / '_build/default/publisher.exe'\n"
        "output.parent.mkdir(parents=True, exist_ok=True)\n"
        "shutil.copy2(root / 'publisher-source', output)\n"
    )
    # The stock fixture deliberately makes its pinned preview differ from
    # its fresh source plan. For reviewed launches, make that preview describe
    # the same immutable synthetic source that the emitter will publish.
    (asic.root / "pinned").write_text(
        "#!" + sys.executable + "\n"
        "from pathlib import Path\n"
        "import os, sys\n"
        "from fixture import compact, prepared_input\n"
        f"root = Path({str(asic.root)!r})\n"
        "if sys.argv[1:3] == ['flow', 'plan']:\n"
        "    print(compact(prepared_input(root, sys.argv[1:])))\n"
        "else:\n"
        "    os.execv(sys.executable, [sys.executable, str(root / 'fixture.py'), "
        "'pinned', str(root), *sys.argv[1:]])\n"
    )
    try:
        asic.start()
        env = dict(os.environ,
                   HOME=str(asic.base / "home"),
                   XDG_CONFIG_HOME=str(asic.base / "config"),
                   XDG_STATE_HOME=str(asic.base / "client-state"),
                   SILVER_SMOKE_ENDPOINT=asic.url, SILVER_SMOKE_ROOT=str(asic.root),
                   PYTHONDONTWRITEBYTECODE="1")
        keys = set()
        for mode, endpoint in (("browse", None), ("stage", "cts"), ("flow", "synthesis")):
            emacs_tests(emacs, asic.root, dict(env, SILVER_SMOKE_ASIC=mode),
                        "silver-live-dashboard-asic")
            workflows = native.field(asic.snapshot(), "workflows")
            new_keys = {native.field(item, "key") for item in workflows} - keys
            if endpoint is None:
                native.require(not new_keys and not asic.events("physical-admitted")
                               and not asic.events("emit-start"),
                               "ASIC browsing launched preparation or physical work")
            else:
                native.require(len(new_keys) == 1,
                               "ASIC dashboard did not reserve exactly one new workflow")
                workflow = asic.done(next(iter(new_keys)))
                asic.exact(workflow, endpoint)
                keys.update(new_keys)
    finally:
        asic.stop()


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
            run_asic(str(Path(daemon).resolve()), str(Path(emacs).resolve()), work)
        except Exception:
            for log in sorted(work.glob("discovery-*.log")) + sorted(work.glob("asic/daemon.log")):
                print(f"--- {log.name} ---\n{log.read_text(errors='replace')}", file=sys.stderr)
            raise


if __name__ == "__main__":
    main()
