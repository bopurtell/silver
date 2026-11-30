# Manage a project

Choose **Project → Manage This Project…** or search for it in the command
palette (**Space c c**). The browser opens over the workspace you're inspecting.
At 80 columns, Objects appears above Actions; on wider terminals the lists sit
side by side.

### Browse an IP's files

Select the IP library under **Objects**, press **Enter** to move to its
actions, then choose **Browse files**. Silver switches to the embedded editor
and opens the owner's directory in Oil, Cobalt's file browser. Press **Enter**
on a file to edit it, or on a directory to explore it. For example, in
`hardcaml_networking`, browsing the MII library takes you to `ip/mii/`, with
the MAC source and its `test/` directory side by side.

Browsing keeps your existing editor buffers. The project root, project-wide
search, and selected build or test target stay the same. **Browse files**
is available only when the editor has local access to the owner's source
directory; a daemon-only project path is not treated as a local path.

### Manage targets and libraries

For a Classic Bluespec starter, see [Add reusable IP inside the
project](bluespec_classic.md#add-reusable-ip-inside-the-project). You do not
need to create a second Silver project to author another block.

To copy a profile, select it under its chip and flow, then choose **Duplicate
Profile…**. For a chip other than your current launch target, **Browse flows
and profiles…** reads that chip's catalog. Browsing and authoring neither
select the chip for launch nor replace a staged plan.

- Click objects and actions or use **Tab/Shift-Tab** between the lists and
  **↑/↓** or counted **j/k** within a list.
- Click **Filter** or press **/** to filter. The palette commands **Show project
  browser control hints** and **Hide project browser control hints** change a
  persistent preference.
- **Enter** on an object moves to its actions. Completing or cancelling a
  wizard opened here returns to the same object. Dismiss the browser to
  resume your original inspection.

See also [Project workflows](project_workflows.md) and
[Choose the ASIC launch target](launch-target.md).
