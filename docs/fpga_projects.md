# Working with FPGA projects

Open a local Dune project with `ag` in its usual build environment. In an
FPGA-only project, **1 Overview** is the FPGA workbench. The first row is the
Project menu and workspace tabs: Overview, Testing, Waveforms, and Editor.
In a mixed project, use **Space c c → Choose hardware target…**
to switch between FPGA images, FPGA IP characterization targets, and ASIC chip
variants. The Project Browser also lists **FPGA Targets**, **Platforms**,
and declared **IP Libraries** separately from discovered Dune libraries.

An **Image** targets a board and can continue through implementation and
bitstream generation. An **IP / OOC** target characterizes an IP block against
a part through out-of-context synthesis. Using IP in an image does not change
the ownership of its library or turn the IP target into an image. ASIC chips
continue to use the ASIC Overview and its existing controls.

## Choose what to run

Click a tile to focus it, or use **Tab** and **Shift+Tab**. In **FPGA target**:

| Key | Action |
| --- | --- |
| **t** or **Enter** | Choose a hardware target |
| **p** | Set the launch profile |
| **s** | Set the launch endpoint |
| **d** | Inspect the target declaration |
| **r** | Review the captured launch; confirm with **Enter**, or dismiss with **Esc** |

The profile and endpoint are remembered separately for each target. They
control the next launch, independently of which run or stage you are viewing.
The launch review shows the target, endpoint, and profile being submitted.
Opening a project, switching targets, and browsing evidence do not start
tools. FPGA jobs use the project's selected environment. Silver does not
program boards.

## Inspect and compare runs

- **FPGA runs:** Each row shows the run, endpoint, profile, and status.
  Follow latest tracks the newest allocation for the selected
  target. **j/k** selects and pins a run; **p** pins the current one and **f**
  resumes following. **Enter** opens its summary, console, and artifacts, and
  offers cancellation for a live job.
- **FPGA stages:** See live progress and recorded stage durations. **j/k**
  selects a stage and **Enter** shows its status, duration, and run provenance.
  A stage outside the attempted endpoint is marked **Not requested**.
- **FPGA timing:** See design-wide setup and hold, DRC counts, and sampled
  paths. Positive slack has a `+` and the theme's success color; negative slack
  has a `-` and the error color. Zero is neutral. A dash (`—`) means unavailable.
- **FPGA clocks:** Compare the period, frequency, and worst same-clock setup
  and hold checks for each reported clock. See [Reading slack](#reading-slack).
- **FPGA resources:** Read utilization by instance. Branches connect children
  to their parent. A parent includes its descendants, so adding the rows
  double-counts resources. A parenthesized Vivado row represents logic local
  to that instance. Use **j/k** or **[ / ]** to scroll these evidence tiles.
- **FPGA artifacts:** **j/k** selects an artifact and **Enter** opens its
  preview. Incomplete runs can expose partial RTL and reports. **FPGA console**
  follows the selected attempt; use **[ / ]** to scroll and **f** to return to
  the end. Text previews are capped at 64 KiB; larger and binary files are
  available at their retained path.
- **Comparison:** In **FPGA runs**, mark a validated completed run with **b**,
  select a different run with **j/k**, and press **c**. Silver compares matching
  target, part, and top, with deltas shown as candidate minus baseline. Missing
  measurements remain unavailable. Press **b** on the baseline again to clear it.

Use **Inspect all FPGA runs…** in the command palette to find prior attempts
across targets, including targets removed from the catalog. Each attempt
keeps `console.log`, a Silver receipt, and the provider's `output/` in its
own `_build/silver-fpga/` directory. Keep that directory to inspect a run
after restarting Silver. Deleting the project build directory removes these
retained runs. Pin/follow, the comparison baseline, and the launch and stage
selections are saved per project environment.

The FPGA Overview hides the Stages and Artifacts shortcut rows by default.
Focus either tile and choose **Space c c → Toggle focused tile hints** to
show its shortcuts. **Space c h** toggles the bottom control hints.

### Reading slack

Slack belongs to a **timing check on a path**. The launch and capture clocks
can be the same clock or two related clocks. The timing tool accounts for
edge relationships, clock distribution, uncertainty, device delays, and
applicable I/O constraints.

| Check | Margin | Worst in FPGA timing |
| --- | --- | --- |
| Setup (max) | Required time − latest data arrival | WNS |
| Hold (min) | Earliest data arrival − required time | WHS |

For example, a setup check with a required time of 14.637 ns and an arrival
time of 8.578 ns has **+6.059 ns** of margin. The worst hold check might be
on another clock. TNS and THS sum the negative endpoint margins for setup
and hold. A completed run can still have violations.

**FPGA clocks** uses Vivado's *Intra Clock Table*. It excludes inter-clock
and other path groups, so the worst visible row need not match the design
summary. A clock's MHz value is derived from its constrained period, not
measured on the board. When the provider supplies the information:

- A **primary** clock establishes a timing reference, often at an input port.
- A **generated** clock has a defined relationship to a master clock, such
  as an MMCM output or a constrained divide-by-four. A clock enable by itself
  does not create a new clock.
- A **virtual** clock is a timing reference without a physical clock source,
  often used for I/O constraints.

The path list is a sample, not the source of the per-clock numbers. Newer
runs can identify a path's launch and capture clocks. For older runs, Silver
can recover same-clock margins from a retained timing summary. To see the
underlying timing checks, open the timing report in **FPGA artifacts**.
The **Shift+D** path diagram currently accepts ASIC timing reports only.

### Continue from a checkpoint

In **FPGA runs**, select a completed image run and press **x** to see
available continuations. Synthesis can continue through implementation or
bitstream; implementation can continue through bitstream. Select an endpoint,
then confirm the review. The continuation uses the parent run's profile and
writes to a new directory; the parent and reused stages are shown in evidence.
Silver and the provider check the checkpoint and compatibility with the
current inputs, device, profile, and tool. An incompatible checkpoint fails
the request instead of starting a fresh flow.

## Layouts and upgrades

In an FPGA-only project, **Space c c → Open FPGA Overview** and the **ov**
shortcut take you to the first tab. **Restore default layout: Overview (hide
extras)** restores that tab using the selected target's Image or IP preset.
Switching targets alone keeps your tile arrangement. To choose a different
arrangement, use the named **FPGA Overview (Image)** or **FPGA Overview (IP)**
restore command on the tab you want to change.

An older stock FPGA Overview gains the Clocks tile on reopening. If you have
a personal arrangement, **Add fpga-clocks tile** adds it without resetting
the desk. To use the project's own Image or IP arrangement, use the named
restore command. A repository can [supply its own defaults](workspace_configuration.md#give-a-project-its-own-default-overview)
for both.

When Silver recognizes the old stock pair of **1 Overview** and **5 FPGA
Overview** in an FPGA-only project, it keeps the first tab and closes the
duplicate. **Reopen workspace: FPGA Overview** brings it back. If you have
customized the tabs, Silver leaves them alone. To remove an extra tab yourself,
select it and choose **Close current workspace**.

If the project has only Testing, Waveforms, and Editor, **Open FPGA Overview**
adds Overview at the front. On the original six-tab stock desk, **Apply FPGA
workspace defaults** also closes the ASIC Timing and Resources tabs. For
mixed projects, **Open FPGA Overview** keeps the ASIC Overview separate.
See [workspace configuration](workspace_configuration.md) for repository
defaults and personal layouts.

## Project declarations

The project supplies a static root `hardcaml-fpga-targets.json`. Schema 1
declares a Dune `.exe` target, IP, boards, images, and out-of-context synthesis
targets. Profiles and flow-stage declarations are optional; older catalogs
and retained runs remain readable. Directories and constraint files are
project-relative. Images reference their board and used IP by ID; synthesis
targets specify a part directly. Silver validates the declaration and checks
the catalog identity at launch. The Project Browser reports an invalid
catalog separately from Build System navigation.
