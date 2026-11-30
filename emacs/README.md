# Silver for Emacs

Keep your source in Emacs with Silver's Overview, Stage Checklist, and Flow
Runner in a band below it. The separate run explorer remains available for
inspecting retained evidence. This package uses the local Silver daemon;
it doesn't require Cobalt, a Spacemacs layer, or a Git repository.
You'll need Emacs 28.2 or newer and `curl` 7.76 or newer on Emacs's executable path.

## Try it with no configuration

1. Start a [Silver daemon](../docs/project_workflows.md#attach-to-a-persistent-daemon)
   in the project's normal build environment:

   ```sh
   silver-daemon --port 8080
   ```

   If you already use a persistent daemon, reuse its endpoint. To see runs
   from the Silver terminal alongside Emacs, attach both to the same daemon.
   For example, from the design directory:

   ```sh
   ag --connect http://127.0.0.1:8080 --project-root "$PWD"
   ```

2. From this repository, open Emacs with the package on its load path:

   ```sh
   emacs -Q -L "$PWD/emacs" -l silver path/to/your/source.ml
   ```

3. Use `M-x silver-connect`, enter `http://127.0.0.1:8080`, and choose the
   hardware project directory (the directory you'd open in Silver). Switching
   source buffers doesn't change this binding. A new project may have no runs;
   open a project with retained evidence to explore a populated checklist.
   If the daemon published its standard discovery record, leave the endpoint
   blank to find it. This uses the daemon record, not Cobalt's editor-share menu.

## Install

With Emacs 28.2 or newer, run `make -C emacs install` from the Silver checkout,
then start Emacs and use `M-x silver-connect`. To distribute the package, run
`make -C emacs package`; the resulting `_build/emacs/silver-0.2.0.tar` can be
installed with `M-x package-install-file`. Spacemacs users can use the same
package and commands.

## Dashboard

After connecting, or with `M-x silver-dashboard` in an already connected
editor, the three tiles share the verified project:

| Tile | What to select |
| --- | --- |
| **Overview** | A test suite or one of its variants. |
| **Stage Checklist** | A stage in the active flow. Reported progress and available launch destinations are distinct: an available endpoint does not imply a completed stage. |
| **Flow Runner** | The flow to use for the checklist and for a flow launch. Changing flow selection alone starts no run. |

Click a tile or use `M-x silver-dashboard-focus` to enter the band. Wide
frames show all three buffers; a narrow frame shows one tile at a time.

| Key in a tile | Action |
| --- | --- |
| `Tab` or `1` / `2` / `3` | Cycle or focus Overview / Stage Checklist / Flow Runner. |
| `j` / `k`, arrows | Move the selection. Moving in Flow Runner updates the checklist. |
| `r` | Refresh this tile. Visible stage evidence also refreshes periodically (`silver-dashboard-stage-refresh-interval`). |
| `R` | Confirm a suite/variant launch, launch through an advertised stage, or review and confirm a flow plan. Silver runs saved project inputs. |
| `RET` | Select a flow, visit the declaration when available, or inspect row details. |
| `Esc` / `e` | Return to source / open the retained-run explorer. |
| `q` / `Q` / `T` | Hide this tile / hide the band / toggle an individual tile. |

Status text and icons accompany the theme colors. A check on a **Completed**
stage is evidence from the displayed run; **Launchable** in Flow Runner means
an action is available. The flow preview shows the endpoint that will run;
to target a different endpoint, select it in Stage Checklist. If an
acknowledgement is unconfirmed, check Silver history before trying again.

## Run explorer

`M-x silver-show` focuses the pane. With focus there:

| Key | Action |
| --- | --- |
| `r` | Show ASIC runs and simulation attempts. |
| `s` | Choose a retained ASIC run, then press `RET` for its stage checklist. You can also open the run directly from Runs. |
| `t` | Browse the test catalog; open a suite to see its cases. |
| `RET` / `b` | Open the selected row / go back. |
| `d` / `o` | Show row details / visit a reported local source location. |
| `g` | Refresh from the daemon. |
| `q` | Hide the pane; `M-x silver-show` brings it back. |

These views inspect saved evidence. Use Silver to launch runs. An empty
stage list means there is no reported stage evidence for the selection;
it doesn't mean a stage failed. If your test provider is configured but its
catalog hasn't been discovered, discover it in Silver's Testing workspace
and press `g` in Emacs.

## Test

Run `make -C emacs test` for the Emacs regression suite. To exercise the
protocol against an installed daemon, run this from the repository root:

```sh
make -C emacs test-live
```

The smoke tests use temporary simulation and ASIC projects to check browsing,
source jumps, and explicit launches without touching your design or run state.
