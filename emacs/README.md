# Silver for Emacs

Keep your source in Emacs with Silver's Overview, Stage Checklist, and Flow
Runner in a band below it. The separate run explorer remains available for
inspecting retained evidence. This package uses the local Silver daemon;
it doesn't require Cobalt, a Spacemacs layer, or a Git repository.
You'll need Emacs 28.2 or newer and `curl` 7.76 or newer on Emacs's executable path.
Local share discovery also uses Python 3.

## Try it with no configuration

1. Open the project in `ag`. In its command palette choose **Share with
   Cobalt…** and confirm. This publishes a local editor share; Cobalt does
   not need to be running.

2. From this repository, open Emacs with the package on its load path:

   ```sh
   emacs -Q -L "$PWD/emacs" -l silver path/to/your/source.ml
   ```

3. In the Emacs instance you want to connect, run `M-x silver-connect`.
   Select the shared session in the completion list and press `RET`. Offers
   matching the current buffer's project appear first and the first offer is
   the default for `RET`, including with standard Emacs completion and Vertico
   in Doom. Each entry shows its project name, canonical directory, mode, and
   a unique short ID (the full ID if prefixes collide). The share supplies both
   the endpoint and the project; no path entry is needed. Pick another share
   with the same command whenever you want to switch projects.
   Stopping sharing in `ag` removes the offer for new connections; it doesn't
   disconnect a client already attached.

To connect to an unshared [persistent daemon](../docs/project_workflows.md#attach-to-a-persistent-daemon),
choose **Manual connection…** at the end of the list, or use
`C-u M-x silver-connect` for manual entry. Enter its loopback HTTP URL
(or leave it blank to use its daemon discovery record), then choose the
project directory.

## Install

With Emacs 28.2 or newer, run `make -C emacs install` from the Silver checkout,
then start Emacs and use `M-x silver-connect`. To distribute the package, run
`make -C emacs package`; the resulting `_build/emacs/silver-0.3.0.tar` can be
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
| `Tab` or `M-1` / `M-2` / `M-3` | Cycle or focus Overview / Stage Checklist / Flow Runner. |
| `j` / `k`, arrows | Move down / up. Type `10j` or `10k` to move ten rows, stopping at the last or first row. In Flow Runner, the checklist follows the flow you land on. |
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
source jumps, and explicit launches. The sharing test also uses the installed
`ag` to publish and withdraw offers in isolated embedded and attached sessions.
