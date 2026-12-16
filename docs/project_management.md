# Manage a project

Choose **Project → Manage This Project…** or search for it in the command
palette (**Space c c**). The browser opens over the workspace you're inspecting.
At 80 columns, Objects appears above Actions; on wider terminals the lists sit
side by side. The centered window is at most 152 columns by 44 rows.

## Find an object

Start with **Project** for project-wide actions such as creating an IP library
or opening sharing. The other entries organize the project by what you work on:

| Category | What you can browse |
| --- | --- |
| **IP Libraries** | Declared reusable IP. When no declaration is supplied, Silver uses libraries directly under `ip/<owner>` as a convention. |
| **FPGA Targets** | Configured images grouped by board. Out-of-context synthesis targets have their own group because they don't require a board. |
| **ASIC Targets** | Chips, their flows, and each flow's profiles. |
| **Tests** and **Support** | Discovered test libraries and support libraries such as tools or shared build code. Tests are recognized by directory names such as `test` and `tests`. |
| **Build System** | Raw build-library names and directories, including libraries also represented in the categories above. |

Categories appear when they have entries. **Build System** stays available
when the build system reports no libraries.

- **Enter** or click a group to open it. Use **↑/↓** or counted **j/k** to
  select rows. For an object, **Enter** moves to Actions; **Tab/Shift-Tab**
  also switches panes. Press **Enter** or click an action to use it.
  **Ctrl-y/Ctrl-e** scroll the focused list without moving the selection.
- **/** or **Filter** narrows the current list. **?** or **Search project**
  searches across categories and shows where each match lives. Both match
  names and destinations without regard to case. Search covers loaded
  objects; first read an inactive ASIC chip's flows to search its profiles.
- **Esc** finishes editing a query, then goes back one level. Outside query
  editing, **Backspace** also goes back. Click an ancestor in the breadcrumb
  to jump to it, or click **Back to inspection** on the first screen to close.
  Returning from search or from an action form restores the previous location.
- The palette commands **Show project browser control hints** and **Hide
  project browser control hints** change a persistent preference.

## Browse an owner's files

Open **IP Libraries**, select an owner, and choose **Browse files**. Silver
switches to the embedded editor and opens the owner's directory in Oil,
Cobalt's file browser. Press **Enter** on a file to edit it, or on a directory
to explore it. In `hardcaml_networking`, browsing the MII library takes you to
`ip/mii/`, with the MAC source and its `test/` directory side by side.

Browsing keeps your existing editor buffers. The project root, project-wide
search, and selected build or test target stay the same. **Browse files**
is available only when the editor has local access to the owner's source
directory; a daemon-only project path is not treated as a local path.

## Manage targets and libraries

For a Classic Bluespec starter, see [Add reusable IP inside the
project](bluespec_classic.md#add-reusable-ip-inside-the-project). You do not
need to create a second Silver project to author another block.

For an FPGA project, open the board or out-of-context group under **FPGA
Targets** and select the image or synthesis target. The Actions pane shows
the operations available for that target. Launching an operation requires
choosing it explicitly. See [FPGA projects](fpga_projects.md) for configuration
and run results.

To copy a profile, open **ASIC Targets**, drill into its chip and flow, and
choose **Duplicate Profile…**. For a chip other than your current launch
target, **Browse flows and profiles…** reads that chip's catalog. Browsing
and authoring neither select the chip for launch nor replace a staged plan.

See also [Project workflows](project_workflows.md) and
[Choose the ASIC launch target](launch-target.md).
