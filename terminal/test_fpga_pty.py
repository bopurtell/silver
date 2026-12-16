"""Drive the native FPGA tiles through real Dune jobs and retained evidence."""
from contextlib import closing
import json
import os
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "test"))
from support.terminal import Terminal
from test_checklist_defaults_pty import equipment


CLI = r'''
let write name text =
  let channel = open_out name in
  output_string channel text;
  close_out channel

let flag args name =
  let rec find = function
    | arg :: value :: _ when arg = name -> Some value
    | _ :: rest -> find rest
    | [] -> None
  in
  find args

let run kind id stage args =
  assert (Sys.getenv "FPGA_TEST_ENV" = "selected-project-environment");
  assert (Sys.file_exists "hardcaml-fpga-targets.json");
  let legacy = Sys.file_exists "legacy-provider" in
  let output = Option.get (flag args "--output") in
  let profile = Option.value (flag args "--profile") ~default:"default" in
  let parent = flag args "--resume" in
  Option.iter (fun dir -> assert (Sys.file_exists (Filename.concat dir "post_synth.dcp"))) parent;
  Unix.mkdir output 0o700;
  let write name = write (Filename.concat output name) in
  let steps =
    match stage with
    | "rtl" -> ["rtl"]
    | "synth" -> ["rtl"; "synth"]
    | "implement" -> ["rtl"; "synth"; "opt"; "place"; "route"; "checks"]
    | "bitstream" -> ["rtl"; "synth"; "opt"; "place"; "route"; "checks"; "bitstream"]
    | _ -> failwith "Unexpected endpoint"
  in
  let checkpoint_status step =
    if parent <> None && step = "synth" then "reused" else "complete"
  in
  let progress status =
    if not legacy then (
      let rows = List.map (fun step ->
        Printf.sprintf {|{"id":"%s","status":"%s","duration_ms":1250}|} step (status step))
        steps in
      write "progress.tmp" (Printf.sprintf {|{"schema_version":1,"stages":[%s]}|}
        (String.concat "," rows));
      Sys.rename (Filename.concat output "progress.tmp") (Filename.concat output "progress.json"))
  in
  print_endline ("FPGA_CONSOLE_MARKER " ^ kind ^ " " ^ stage);
  write "design.v" "// FPGA_RTL_MARKER";
  write "timing.rpt" "FPGA_REPORT_MARKER";
  progress (fun step -> if step = "rtl" then (if stage = "rtl" then "running" else "complete")
    else if step = "synth" && parent = None then "running"
    else if step = "synth" then "reused" else "pending");
  Unix.sleepf (if profile = "hold" then 35. else 2.4);
  progress checkpoint_status;
  let checkpoint =
    match stage with
    | "synth" when kind = "image" -> "post_synth.dcp"
    | "implement" -> "post_route.dcp"
    | _ -> "netlist.rpt"
  in
  write checkpoint "FPGA_CHECKPOINT_MARKER";
  write "evidence.json"
    {|{"clocks":[{"name":"board-clock","period_ns":8}],"paths":[{"from":"src/q","to":"dst/d","slack_ns":1.25}],"hierarchy":[{"name":"ethernet_i","lut":23,"ff":40}]}|};
  let metadata =
    if legacy then (assert (flag args "--profile" = None && parent = None); "")
    else Printf.sprintf
      {|,"profile":"%s","tool_version":"fixture-vivado","input_digest":"fixture-digest"|} profile
  in
  Printf.sprintf
    {|{"schema_version":1,"kind":"%s","id":"%s","stage":"%s","part":"xc7a100t","top":"%s","artifacts":["design.v","timing.rpt","%s"],"lut":%d,"ff":40,"wns_ns":1.25,"tns_ns":-0.5,"whs_ns":0.15,"ths_ns":0,"drc_errors":0%s}|}
    kind id stage (if kind = "image" then "design_image" else "design_ooc") checkpoint
    (if parent = None then 23 else 28)
    metadata
  |> write "result.json";
  if profile = "broken" then exit 7

let () =
  match Array.to_list Sys.argv with
  | _ :: "run" :: kind :: id :: stage :: args -> run kind id stage args
  | _ -> failwith "Unexpected FPGA invocation"
'''

STAGES = {
    "rtl": ("RTL", "rtl"),
    "synth": ("Synthesis", "synth"),
    "opt": ("Optimize", "implement"),
    "place": ("Place", "implement"),
    "route": ("Route", "implement"),
    "checks": ("Checks", "implement"),
    "bitstream": ("Bitstream", "bitstream"),
}


def stages(ids):
    return [{"id": id_, "label": STAGES[id_][0], "through": STAGES[id_][1]} for id_ in ids]


def layout(path, *workspaces):
    path.parent.mkdir(parents=True, exist_ok=True)
    instances = " ".join(
        f'((key {key})(name "{name}")(definition (Builtin {preset})))'
        for key, name, preset in workspaces)
    path.write_text(
        f"((version 1)(id fixture)(definitions ())"
        f"(windows (((key main)(name Main)(workspaces ({instances}))))))")


def setup(base, silver):
    root = base / "networking"
    files = {
        "dune-project": "(lang dune 3.22)\n(name networking)\n",
        "ip/mii/dune": "(library (name mii))\n",
        "ip/mii/bits.ml": "let n = 4\n",
        "fpga/dune": "(executable (name fpga) (libraries unix))\n",
        "fpga/fpga.ml": CLI,
        "fpga/board.xdc": "# board constraints\n",
        "hardcaml-fpga-targets.json": json.dumps({
            "schema_version": 1, "executable": "fpga/fpga.exe",
            "ip": [{"id": "mac", "library": "mii", "directory": "ip/mii"}],
            "boards": [{"id": "arty-a7", "part": "xc7a100t", "directory": "fpga"}],
            "images": [{"id": "design", "board": "arty-a7", "top": "design_image",
                        "directory": "fpga", "constraints": ["fpga/board.xdc"], "uses": ["mac"]}],
            "synthesis": [{"id": "design", "part": "xc7a100t", "top": "design_ooc",
                           "directory": "ip/mii", "uses": ["mac"]}],
            "profiles": [{"id": id_, "label": label} for id_, label in
                         [("default", "Default"), ("fast", "Fast"), ("broken", "Broken"), ("hold", "Hold")]],
            "flows": [{"kind": "image", "stages": stages(STAGES)},
                      {"kind": "synthesis", "stages": stages(["rtl", "synth"])}],
        }),
    }
    for name, text in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    env = dict(os.environ, FPGA_TEST_ENV="selected-project-environment")
    for key in ("HOME", "XDG_CONFIG_HOME", "XDG_STATE_HOME", "XDG_DATA_HOME",
                "XDG_CACHE_HOME", "XDG_RUNTIME_DIR"):
        path = base / key.lower()
        path.mkdir(mode=0o700)
        env[key] = str(path)
    launcher = base / "ag"
    launcher.symlink_to(silver)
    session = SimpleNamespace(env=env, evidence=base)

    def start(*args):
        return closing(Terminal(session, argv=[launcher, *args], cwd=root, width=166, height=45))

    return root, start


def send(term, data):
    os.write(term.master, data)
    term.drain(.18)


def click(term, screen, label):
    row, line = next((row, line) for row, line in enumerate(screen.splitlines()) if label in line)
    position = f"\x1b[<0;{line.index(label) + 1};{row + 1}"
    send(term, (position + "M" + position + "m").encode())


def focus(term, label):
    screen = term.capture("focus-" + label.replace(" ", "-"), [label])
    click(term, screen, label)


def pick(term, command, label):
    send(term, command)
    screen = term.capture("pick-" + label.replace(" ", "-").replace("/", "-"),
                          ["COMMAND PALETTE", label])
    click(term, screen, label)


def select_target(term, kind):
    focus(term, "FPGA target")
    pick(term, b"t", f"Select {kind} · design")
    term.capture("target-" + kind.replace(" / ", "-"), ["FPGA target", f"{kind} · design"])


def launch(term, stage):
    focus(term, "FPGA target")
    pick(term, b"r", f"Confirm FPGA launch · {stage}")


def quit_cleanly(term):
    send(term, b"q")
    term.capture("quit", ["Quit Silver?"])
    os.write(term.master, b"\r")
    assert term.process.wait(timeout=12) == 0


def run_row(endpoint, profile, status):
    return re.compile(rf"\b{endpoint} +{profile} +{status}\b")


def stage_row(stage, status):
    return re.compile(rf"\b{stage} +{status}\b")


def resource_total(lut):
    return re.compile(rf"\bTotal +{lut} +40 +— +—")


def workspace_defaults(base, silver, stock_config):
    root, start = setup(base, silver)
    old_layout = base / "three-tabs.sexp"
    # Silver appends the reserved Editor tab to this older configuration.
    layout(old_layout, ("testing", "Testing", "testing"), ("waveforms", "Waveforms", "waveforms"))
    with start("--workspace-config", old_layout) as term:
        term.capture("explicit-legacy", ["[1 Testing]", "2 Waveforms", "3 Editor"],
                     absent=["FPGA target"])
    with start() as term:
        term.capture("preserved-legacy", ["[1 Testing]", "2 Waveforms", "3 Editor"],
                     absent=["FPGA target"])
        term.palette("Open FPGA Overview")
        term.capture("added-fpga", ["[1 Overview]", "2 Testing", "3 Waveforms", "4 Editor",
                                    "FPGA target"], absent=["5 FPGA Overview"])
        quit_cleanly(term)
    with start() as term:
        term.capture("saved-fpga", ["[1 Overview]", "FPGA target"])

    root, start = setup(base / "stock", silver)
    catalog = root / "hardcaml-fpga-targets.json"
    data = catalog.read_text()
    catalog.unlink()
    with start() as term:
        term.capture("prior-stock", ["[1 Overview]", "5 Resources"])
    catalog.write_text(data)
    with start("--workspace-config", stock_config) as term:
        term.capture("explicit-stock", ["[1 Overview]", "5 Resources"])
    with start() as term:
        term.capture("returning-stock", ["[1 Overview]", "5 Resources"])
        term.palette("Apply FPGA workspace defaults")
        term.capture("applied-defaults", ["[1 Overview]", "2 Testing", "3 Waveforms", "4 Editor",
                                           "FPGA target"],
                     absent=["5 FPGA Overview", "5 Resources", "4 Timing"])
        term.palette("Restore default layout: Overview (hide extras)")
        term.capture("restored-overview", ["[1 Overview]", "FPGA target"],
                     absent=["5 FPGA Overview", "planned-run"])


def repository_layout(base, silver):
    root, start = setup(base, silver)
    layout(root / ".silver/layouts/ip.sexp", ("repo-ip", "Repository IP", "fpga-ip-overview"))
    layout(root / ".silver/layouts/image.sexp",
           ("repo-image", "Repository Image", "fpga-overview"))
    manifest = root / ".silver/project.sexp"
    manifest.write_text('((version 1)(default_target ((kind Synthesis)(id design)))'
                        '(ip_layout layouts/ip.sexp)(image_layout layouts/image.sexp))')
    with start() as term:
        term.capture("repo-ip", ["Repository IP", "IP / OOC · design"], absent=["Repository Image"])
        select_target(term, "Image")
        term.capture("no-replay", ["Repository IP", "Image · design"], absent=["Repository Image"])
        quit_cleanly(term)
    with start() as term:
        term.capture("saved-beats-repo", ["Repository IP", "Image · design"], absent=["Repository Image"])
    assert not (root / "_build/silver-fpga").exists()

    root, start = setup(base / "cli", silver)
    layout(root / ".silver/repo.sexp", ("repo-ip", "Repository IP", "fpga-ip-overview"))
    (root / ".silver/project.sexp").write_text(
        '((version 1)(default_target ((kind Synthesis)(id design)))(ip_layout repo.sexp))')
    cli = base / "cli.sexp"
    layout(cli, ("custom", "Explicit CLI", "testing"))
    with start("--workspace-config", cli) as term:
        term.capture("cli-beats-repo", ["Explicit CLI"], absent=["Repository IP"])

    root, start = setup(base / "invalid", silver)
    manifest = root / ".silver/project.sexp"
    manifest.parent.mkdir()
    manifest.write_text('((version 1)(default_target ((kind Synthesis)(id missing))))')
    with start() as term:
        term.capture("invalid-default", ["[1 Overview]", "Image · design",
                                         "Repository default FPGA target is not declared"])


def mixed_project(base, silver):
    root, start = setup(base, silver)
    tools = base / "unused-bin"
    tools.mkdir()
    # Use the existing real discovery fixture. No ASIC flow is launched in this test.
    equipment(root, tools, [("design", "chip"), ("bravo", "compact")])
    with start() as term:
        term.capture("mixed-asic", ["[1 Overview]", "available to launch"], absent=["FPGA target"])
        term.palette("Choose hardware target")
        picker = term.capture("mixed-targets",
                              ["Select Image · design", "Select IP / OOC · design", "Select ASIC chip"])
        click(term, picker, "Select Image · design")
        term.capture("mixed-image", ["FPGA target", "Image · design"])
        pick(term, b"p", "Profile: Fast")
        select_target(term, "IP / OOC")
        term.capture("mixed-ip", ["IP / OOC · design", "Profile: default"], absent=["Profile: fast"])
        pick(term, b"t", "Select ASIC chip")
        picker = term.capture("mixed-asic-picker", ["Select launch target: bravo / compact"])
        click(term, picker, "Select launch target: bravo / compact")
        term.capture("mixed-other-chip", ["[1 Overview]", "Launch target: bravo/compact"],
                     absent=["FPGA target"])
        term.palette("Open FPGA Overview")
        term.capture("mixed-ip-restored", ["IP / OOC · design", "Profile: default"])
        select_target(term, "Image")
        term.capture("mixed-image-restored", ["Image · design", "Profile: fast"])
        pick(term, b"t", "Select ASIC chip")
        term.capture("mixed-asic-restored", ["Select launch target: bravo / compact (selected)"])
    assert not (root / "_build/silver-fpga").exists()
    assert not (root / "events.jsonl").exists()


def legacy_provider(base, silver):
    root, start = setup(base, silver)
    path = root / "hardcaml-fpga-targets.json"
    catalog = json.loads(path.read_text())
    catalog.pop("profiles")
    catalog.pop("flows")
    path.write_text(json.dumps(catalog))
    (root / "legacy-provider").touch()
    with start() as term:
        term.capture("legacy-ready", ["[1 Overview]", "FPGA target",
                                      "Profile: default · Through: RTL"])
        term.palette("Manage This Project")
        for row in ("FPGA Targets", "FPGA Images · arty-a7", "design"):
            click(term, term.capture(f"legacy-browser-{row}", ["Manage This Project", row]), row)
        browser = term.capture("legacy-image", ["Generate RTL", "Inspect FPGA runs"])
        click(term, browser, "Generate RTL")
        term.capture("legacy-submitted", ["Submitted FPGA image design rtl"])
        for _ in range(5):
            if "Manage This Project" not in term.drain(.1):
                break
            send(term, b"\x1b")
        term.capture("legacy-retained", [run_row("RTL", "default", "Complete"),
                                         stage_row("Generate RTL", "Complete"), resource_total(23)],
                     absent=["Manage This Project"])
    result_path, = (root / "_build/silver-fpga").glob("run*/output/result.json")
    assert "profile" not in json.loads(result_path.read_text())
    assert not result_path.with_name("progress.json").exists()


def exercise(base, silver):
    root, start = setup(base, silver)
    output = root / "_build/silver-fpga"
    with start() as term:
        term.capture("fresh", ["[1 Overview]", "Image · design", "FPGA stages", "FPGA console"])
        assert not output.exists(), "opening the workbench started a run"
        focus(term, "FPGA target")
        pick(term, b"p", "Profile: Fast")
        pick(term, b"s", "Through: Synthesis")
        term.capture("image-draft", ["Profile: fast · Through: Synthesis"])
        send(term, b"r")
        term.capture("staged-not-started", ["Confirm FPGA launch · Image · design · Synthesis · fast"])
        assert not output.exists(), "launch review started a run"
        send(term, b"\x1b")
        send(term, b"r")
        term.capture("stale-review", ["Confirm FPGA launch · Image · design · Synthesis · fast"])
        catalog = root / "hardcaml-fpga-targets.json"
        catalog.write_text(catalog.read_text() + "\n")
        send(term, b"\r")
        term.capture("stale-rejected", ["FPGA submission failed", "catalog changed"])
        assert not output.exists(), "stale catalog launched a run"
        select_target(term, "IP / OOC")
        term.capture("ip-draft", ["Profile: default · Through: RTL"])
        send(term, b"s")
        term.capture("ip-endpoints", ["Through: RTL", "Through: Synthesis"],
                     absent=["Through: Implementation", "Through: Bitstream"])
        send(term, b"\x1b")
        launch(term, "IP / OOC · design · RTL")
        term.capture("ip-done", [run_row("RTL", "default", "Complete"),
                                 "FPGA_CONSOLE_MARKER synthesis rtl"])
        select_target(term, "Image")
        term.capture("image-restored", ["Profile: fast · Through: Synthesis"],
                     absent=["FPGA_CONSOLE_MARKER synthesis"])
        launch(term, "Image · design · Synthesis")
        term.capture("running", [stage_row("Synthesis", "Running"), "FPGA_CONSOLE_MARKER image synth"])
        term.capture("synth-evidence", [run_row("Synthesis", "fast", "Complete"), "1.250s",
                                        re.compile(r"\bWNS +\+1\.25 ns +TNS +-0\.5 ns"),
                                        re.compile(r"\bTHS +0 ns"), "ethernet_i",
                                        resource_total(23)])
        focus(term, "FPGA stages")
        send(term, b"\r")
        term.capture("selected-stage", ["FPGA EVIDENCE", "Stage duration: 1.250s", "Tool: fixture-vivado"])
        send(term, b"\x1b")
        focus(term, "FPGA artifacts")
        send(term, b"j\r")
        term.capture("artifact", ["FPGA EVIDENCE", "FPGA_REPORT_MARKER"])
        send(term, b"\x1b")
        focus(term, "FPGA runs")
        send(term, b"b")
        term.capture("selected-baseline", [re.compile(r"› B run")])
        pick(term, b"x", "Continue checkpoint through Implementation")
        term.capture("resume-review", ["Confirm FPGA launch · Image · design · Implementation · fast"])
        assert len(list(output.glob("run*/output/result.json"))) == 2
        send(term, b"\r")
        resumed = term.capture("resumed", [run_row("Implementation", "fast", "Complete"),
                                           stage_row("Synthesis", "Reused"), resource_total(28),
                                           re.compile(r"  B run")])
        for column in ("Complete", "fast"):
            pattern = rf"run\S+ +(?:Implementation|Synthesis) +fast +Complete"
            matches = [re.search(pattern, line) for line in resumed.splitlines()]
            positions = [match.start() + match.group().index(column) for match in matches if match]
            assert len(positions) == 2 and positions[0] == positions[1], resumed
        focus(term, "FPGA runs")
        send(term, b"c")
        term.capture("compare", ["Same-target run comparison", "LUT: 23 → 28 (+5)"])
        send(term, b"\x1b")
        send(term, b"j")
        term.capture("pinned", ["PINNED", resource_total(23), re.compile(r"› B run")])
        quit_cleanly(term)

    with start() as term:
        term.capture("retained-pin", ["PINNED", "Profile: fast · Through: Synthesis", resource_total(23)])
        focus(term, "FPGA runs")
        send(term, b"f")
        term.capture("follow-latest", ["FOLLOW LATEST", resource_total(28)])
        focus(term, "FPGA target")
        pick(term, b"p", "Profile: Broken")
        launch(term, "Image · design · Synthesis · broken")
        term.capture("failure", [run_row("Synthesis", "broken", "Failed"), "timing.rpt", "Timing: unknown"])
        focus(term, "FPGA target")
        pick(term, b"p", "Profile: Hold")
        launch(term, "Image · design · Synthesis · hold")
        term.capture("hold", [run_row("Synthesis", "hold", "Active"), stage_row("Synthesis", "Running")])
        focus(term, "FPGA runs")
        send(term, b"\r")
        screen = term.capture("cancel-menu", ["Cancel FPGA run"])
        click(term, screen, "Cancel FPGA run")
        term.capture("cancelled", [run_row("Synthesis", "hold", "Cancelled")])
    results = [json.loads(path.read_text()) for path in output.glob("run*/output/result.json")]
    assert sorted((r["kind"], r["stage"], r["profile"]) for r in results) == [
        ("image", "implement", "fast"), ("image", "synth", "broken"),
        ("image", "synth", "fast"), ("synthesis", "rtl", "default")]


if __name__ == "__main__":
    with TemporaryDirectory(prefix="silver-fpga-pty-") as directory:
        base = Path(directory)
        silver = Path(sys.argv[1]).resolve()
        workspace_defaults(base / "workspaces", silver, Path(sys.argv[2]).resolve())
        repository_layout(base / "repository", silver)
        mixed_project(base / "mixed", silver)
        exercise(base / "execution", silver)
        legacy_provider(base / "legacy", silver)
    print("PASS: native FPGA tiles, context, launch, checkpoint, comparison, retention and layouts")
