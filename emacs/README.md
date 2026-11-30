# Silver for Emacs

Keep your source in Emacs and inspect the project's Silver runs, stage evidence,
and test catalog in a side window. This package uses the local Silver daemon;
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
`make -C emacs package`; the resulting `_build/emacs/silver-0.1.0.tar` can be
installed with `M-x package-install-file`. Spacemacs users can use the same
package and commands.

## Browse a connected project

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

The smoke test creates a temporary non-Git project, seeds a simulation
attempt, and checks that browsing its results doesn't change the daemon's jobs.
