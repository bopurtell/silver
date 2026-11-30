#!/usr/bin/env python3
"""Exercise Emacs discovery against actual Silver frontend publications.

From the checkout root:
    python3 -B emacs/test/run-live-share.py --silver _build/default/terminal/main.exe \
        --daemon _build/default/daemon/main.exe
"""
import argparse
from contextlib import ExitStack
import importlib.util
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
from tempfile import TemporaryDirectory


REPO = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(REPO / "scripts"))
spec = importlib.util.spec_from_file_location(
    "sharing", REPO / "scripts/test-editor-project-sharing.py")
sharing = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sharing)


def exercise(args, base, mode):
    base.mkdir(mode=0o700)
    root = base / "shared project"
    root.mkdir()
    (root / "dune-project").write_text("(lang dune 3.17)\n(name shared)\n")
    dirs = {key: base / name for key, name in [
        ("HOME", "home"), ("XDG_CONFIG_HOME", "config"), ("XDG_STATE_HOME", "state"),
        ("XDG_DATA_HOME", "data"), ("XDG_CACHE_HOME", "cache"),
        ("XDG_RUNTIME_DIR", "run"), ("TMPDIR", "tmp")]}
    for path in dirs.values():
        path.mkdir(mode=0o700)
    env = dict(os.environ, **{key: str(path) for key, path in dirs.items()},
               TERM="xterm-256color", COLORTERM="truecolor", LC_ALL="C.UTF-8",
               PYTHONNOUSERSITE="1", HARDCAML_WORKBENCH_DAEMON=args.daemon)
    for key in ("COBALT_SILVER_SHARE_FIXTURE", "HARDCAML_WORKBENCH_DIAGNOSTICS"):
        env.pop(key, None)
    runtime = dirs["XDG_RUNTIME_DIR"] / "silver"
    ag = base / "ag"
    ag.symlink_to(args.silver)
    with ExitStack() as stack:
        if mode == "attached":
            runtime.mkdir(mode=0o700)
            log = stack.enter_context((base / "daemon.log").open("wb"))
            daemon = subprocess.Popen(
                [args.daemon, "--port", "0", "--discovery-dir", runtime,
                 "--state-dir", base / "daemon-state"],
                env=env, cwd=base, stdout=log, stderr=subprocess.STDOUT,
                start_new_session=True)
            stack.callback(sharing.stop, daemon)
            metadata = runtime / "daemon.sexp"
            sharing.wait(lambda: metadata.exists(), "daemon discovery missing")
            endpoint = sharing.field(sharing.parse(metadata.read_text()), "endpoint")

        def publish(name):
            flags = (["--connect", endpoint] if mode == "attached" else
                     ["--standalone", "--standalone-state-dir", base / (name + "-state")])
            term = stack.enter_context(sharing.terminal(
                [ag, *flags, "--project-root", root], env, root))
            term.see("Connection: connected")
            before = set(sharing.live_offers(runtime))
            term.palette("Share with Cobalt")
            term.see("Share for this session")
            term.keys(b"\r")
            added = sharing.wait(lambda: set(sharing.live_offers(runtime)) - before,
                                 "Silver did not publish")
            oid, = added
            offer = sharing.live_offers(runtime)[oid]
            assert offer["project_root"] == str(root) and offer["mode"] == mode
            term.see("Sharing: on", "Back")
            term.keys(b"\x1b")
            return term, offer

        survivor, first = publish("survivor")
        revoked, second = publish("revoked")
        crashed, third = publish("crashed")
        offers = (first, second, third)
        assert len({offer["offer_id"] for offer in offers}) == 3
        if mode == "embedded":
            assert len({offer["instance_id"] for offer in offers}) == 3
        else:
            assert len({offer["instance_id"] for offer in offers}) == 1

        # Independent HTTP oracle: discovery/attachment must not create jobs or
        # register another project. These services are already open in Silver.
        backends = [sharing.Backend(offer) for offer in offers]
        snapshots = [(sharing.field(backend.snapshot(), "projects"), backend.jobs())
                     for backend in backends]
        for prefix, offer in zip(("LIVE", "REVOKED", "STALE"), offers):
            for field, value in offer.items():
                env[f"SILVER_SHARE_{prefix}_{field.upper()}"] = value
        env["SILVER_SHARE_CONTROL"] = str(base)
        log = stack.enter_context((base / "emacs.log").open("wb"))
        emacs = subprocess.Popen(
            [args.emacs, "-Q", "--batch", "-L", str(REPO / "emacs"),
             "--eval", "(setq load-prefer-newer t)",
             "-l", str(REPO / "emacs/test/silver-share-live-test.el"),
             "-f", "ert-run-tests-batch-and-exit"],
            env=env, cwd=base, stdout=log, stderr=subprocess.STDOUT,
            start_new_session=True)
        stack.callback(sharing.stop, emacs)
        ready = base / "selected"
        sharing.wait(lambda: ready.exists() or emacs.poll() is not None,
                     "Emacs did not verify the live offers", seconds=90)
        assert ready.exists(), "Emacs failed before selecting the offers"

        revoked.palette("Share with Cobalt")
        revoked.see("Stop sharing")
        revoked.keys(b"s")
        revoked.see("Sharing: off", "Back")
        revoked.keys(b"\x1b")
        os.killpg(crashed.process.pid, signal.SIGKILL)
        crashed.process.wait(timeout=10)
        registry = runtime / "editor-shares/v1"
        assert not (registry / (second["offer_id"] + ".sexp")).exists()
        assert (registry / (third["offer_id"] + ".sexp")).exists()
        assert sharing.live_offers(runtime) == {first["offer_id"]: first}
        (base / "withdrawn").touch()
        assert emacs.wait(timeout=90) == 0
        assert survivor.process.poll() is None and revoked.process.poll() is None
        assert sharing.live_offers(runtime) == {first["offer_id"]: first}
        for backend, before in zip(backends[:2], snapshots[:2]):
            assert (sharing.field(backend.snapshot(), "projects"), backend.jobs()) == before
        assert not list((dirs["XDG_CONFIG_HOME"] / "silver/editor-share-remembered-v1")
                        .glob("*.sexp"))
    print(f"Emacs real Silver share ({mode}): PASS")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--silver", default="ag")
    parser.add_argument("--daemon", default="silver-daemon")
    parser.add_argument("--emacs", default="emacs")
    parser.add_argument("--mode", choices=("embedded", "attached"))
    args = parser.parse_args()
    for name in ("silver", "daemon", "emacs"):
        executable = shutil.which(getattr(args, name))
        if executable is None:
            parser.error(f"--{name} must name an executable")
        setattr(args, name, str(Path(executable).resolve()))
    # The registry requires safe ancestors; /var/tmp is sticky, unlike Dune's
    # or some workspace-local temporary directories.
    with TemporaryDirectory(prefix="silver-emacs-share-", dir="/var/tmp") as directory:
        temp = Path(directory).resolve()
        for mode in ([args.mode] if args.mode else ["embedded", "attached"]):
            try:
                exercise(args, temp / mode, mode)
            except Exception:
                for log in sorted((temp / mode).glob("*.log")):
                    print(f"--- {log.name} ---\n{log.read_text(errors='replace')}", file=sys.stderr)
                raise


if __name__ == "__main__":
    main()
