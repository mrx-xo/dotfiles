# Project Agent Instructions

This is the canonical project guidance for coding agents working in this
repository. Claude Code imports it through `CLAUDE.md`; Codex reads it
directly.

## Repository Overview

This is a cross-platform dotfiles monorepo. The macOS and Windows trees are
deliberately different configurations, not two views of one merged setup.

- `macos/`: daily-driver Emacs, yabai, skhd, sketchybar, Hammerspoon, shell,
  launchd, and helper scripts.
- `windows/`: lean Emacs, GlazeWM, kanata, AutoHotkey, PowerShell, and Windows
  Terminal.
- `shared/`: cross-platform scripts and configuration.
- `docs/`: subsystem documentation and implementation notes.

See `README.md` for the full repository map and bootstrap instructions.

## No Emojis

Never use emojis in this repository or anything produced for it. This covers
UI text, code, comments, logs, commits, pull requests, documentation, and chat
responses. Emoji means colour pictographs (✅ ❌ ⚠️ 🎉 🚀). Icons are welcome,
especially in UI: icon fonts (Nerd Font, SF Symbols) and monochrome symbols
(● ○ › ✓ ✗). When a design shows an icon, build the icon.

## Preserve Existing Work

The working tree may contain user changes. Preserve unrelated modifications,
avoid destructive Git commands, and stage or commit only files that belong to
the current task.

## Initial Setup

On macOS:

```bash
./macos/bootstrap.sh
```

On Windows, from the `windows/` directory:

```powershell
.\bootstrap.ps1
```

## macOS Emacs Configuration

### Source and Generated Files

- `macos/emacs/.emacs.d/emacs.org` is the primary literate configuration.
- Most blocks tangle to `init.el`.
- Agent-shell blocks tangle separately to `agent-shell-config.el`, which
  `init.el` loads.
- Standalone packages live under `macos/emacs/.emacs.d/lisp/` and are edited
  directly.
- Elpaca is the package manager (v0.12, with a `repos`->`sources` compat
  symlink). Do not wipe its `builds/` directory as a cleanup step, and do not
  "fix" that symlink.

Files loaded from `agent-shell-config.el` must not hard-`require` `agent-shell`.
Elpaca has not activated packages yet when the config is loaded in batch mode,
so a hard require breaks the test suite.

### Tangling emacs.org

Saving `emacs.org` inside Emacs auto-tangles it. After editing it outside
Emacs, run:

```bash
~/.dotfiles/macos/scripts/tangle-emacs-org.sh
```

Do not use `emacs --batch -l org -f org-babel-tangle`, or any other `-Q` /
built-in-Org tangle. Two reasons: `-f` runs before a file is visited, and the
built-in Org (9.7) is not the Org that generates this repo's checked-in files.

**Elpaca's Org is the canon.** Since 2026-06-07 it has been 10.0-pre, which
preserves leading indentation in indented src blocks where 9.7 strips it, plus
differs on blank-line padding — about 140 lines of `init.el`. The daemon's
auto-tangle-on-save hook, `tangle-emacs-org.sh`, and the in-process tangle in
`config-test-tangled-output-in-sync` all use Elpaca's Org, so they agree with
each other and with every `init.el` this repo has committed.

If that test fails after you tangled, the fix is to re-tangle with the script,
never to re-tangle with `-Q` and never to change the test to shell out to a
`--batch -Q` subprocess. That swap was made in `be5bb48` (2026-09-02) and
silently inverted the canon: `5f3ea46` had already restyled `init.el` with
built-in Org, burying ~140 lines of whitespace churn in an unrelated feature
diff. Both were reverted on 2026-09-03.

### Live Evaluation

After changing Emacs Lisp that should take effect immediately, evaluate or
load it in the running daemon with `emacsclient`.

```bash
emacsclient --eval '(elisp-expression-here)'
emacsclient --eval '(load-file "/absolute/path/to/changed-file.el")'
```

Refresh relevant buffers after loading when their rendered contents are
already open. Loading code does not necessarily rerender an existing buffer.

### Never Restart Emacs Without Permission

Never restart, kill, or reload the main Emacs daemon unless the user explicitly
asked for it in the current message. Not to apply a change, not to test a fix,
not as a retry. Restarting kills every agent-shell conversation, including the
current one. Live-evaluate changes instead and ask for a fresh confirmation each
time a restart seems necessary.

This prohibition includes:

- `emacs-restart.sh`, `emacs-restart-restore.sh`, and `emacs-daemon-start.sh`
- `(kill-emacs)`, `(restart-emacs)`, and `(save-buffers-kill-emacs)`
- `launchctl` operations on `com.marcosandrade.emacsdaemon`
- `kill` or `pkill` targeting Emacs

The sandbox daemon using `--socket-name=sandbox` is exempt, including
`emacs-sandbox.sh --fresh` and `--restart`. It exists to be restarted.

### Sandbox Emacs

The sandbox at `~/.emacs-sandbox` is isolated from the main daemon. Launch it
with `Cmd+Shift+S` or:

```bash
~/.dotfiles/macos/scripts/emacs-sandbox.sh
```

Evaluate Lisp in it with:

```bash
emacsclient --socket-name=sandbox --eval '(elisp-expression-here)'
```

Edit the sandbox's `init.el` directly for experiments. Promote successful
changes to the real `emacs.org` or standalone Lisp file afterward.

### Testing

The main ERT smoke suite is
`macos/emacs/.emacs.d/tests/config-tests.el`. After modifying `emacs.org` or
`init.el`, run it and confirm the tangled output remains synchronized.

```bash
/opt/homebrew/opt/emacs-plus@31/bin/emacs --batch \
  -l ~/.emacs.d/init.el \
  -l ~/.emacs.d/tests/config-tests.el \
  -f ert-run-tests-batch-and-exit
```

Standalone packages may have focused ERT files under the same `tests/`
directory; run those in addition to the smoke suite.

The SYZYGY Lisp in `shared/emacs/lisp/syzygy/` has its own batch runners that
load without agent-shell and bind `syzygy-state-directory` to a temp
directory: `shared/emacs/tests/run-syzygy-tests.sh [--emacs PATH]` on macOS
and `shared/emacs/tests/run-syzygy-tests.ps1` on Windows. Both exit with
ERT's status.

### Package Management

Use Elpaca through Emacs:

```text
M-x elpaca-update-all
M-x elpaca-rebuild
M-x elpaca-log
```

### Proposing Keybindings (IMPORTANT)

Never propose a keybinding from memory of vanilla Evil or vanilla Emacs. This
config's normal state is fully saturated: every printable ASCII key and every
`C-<letter>` is already bound, and several stock keys mean something else
(`s`/`f`/`t` and friends are evil-snipe, `C-s` is `consult-line`, `C-u` is
`evil-scroll-up`, `TAB` is not `evil-jump-forward`, `<escape>` and `C-g` are
`mr-x/escape-quit`).

Before suggesting or adding any binding, run the survey and read it. It takes
about six seconds and reports the running daemon's actual state:

```bash
~/.dotfiles/macos/scripts/evil-key-survey.sh
```

That prints the free `SPC` leader keys and a dozen gotchas a single-key lookup
will not warn you about. `--full` adds every prefix tree, the diff against
stock evil, and per-major-mode shadowing.

Nothing is checked in on purpose. A saved keymap snapshot goes stale the moment
a binding changes, and a stale one is worse than none because it gets trusted.
Regenerate, never cite a saved copy or a previous run in this conversation.

Then:

1. Put new feature bindings under the `SPC` leader — a free leader key, or a
   new key inside an existing `SPC` group. `general-override-mode` is on, so
   the leader survives every major mode.
2. Confirm the exact key is free in the live session. Probe in a scratch
   buffer, not the daemon's current buffer, or the answer depends on whatever
   mode happens to be focused (`"nil"` means free):

   ```bash
   emacsclient --eval \
     '(let ((kill-buffer-query-functions nil)) (with-current-buffer (get-buffer-create " *kb*") (fundamental-mode) (evil-local-mode 1) (evil-normal-state) (prog1 (format "%s" (key-binding (kbd "SPC k") t)) (kill-buffer))))'
   ```

3. Give any new prefix a which-key name, since `which-key-mode` is on.

## macOS Window Services

Apply configuration changes with each service's supported command:

```bash
yabai --restart-service
skhd --reload
sketchybar --reload
brew services restart borders
```

Prefer a live reload when the service supports one; yabai requires a service
restart to reread its configuration. For yabai troubleshooting, turn on
`yabai -m config debug_output on`.

## Git Branching

`main` is the branch; day-to-day work happens directly on it. Use a feature
branch only for a larger experiment.

## Windows Configuration

Windows Emacs uses `package.el` with MELPA. Edit
`windows/emacs/.emacs.d/init.el` directly; it is not a literate configuration.
Windows bootstrap and subsystem details live in `windows/README.md` and
`windows/bootstrap.ps1`.

## Design Docs and Vocabulary

Rig-level specs live in `macos/docs/superpowers/specs/`, plans and handoffs
in `macos/docs/superpowers/plans/`, subsystem PRDs in `docs/`. An optional
house template for the spec shape is `docs/templates/prd.md` (reference it in
a chat as `@docs/templates/prd.md`). Vocabulary for the whole rig is
`~/atlas/glossary.md`; add a line there when a feature coins a term.

## Explanation Style

When explaining code, include a concrete snippet when it improves clarity and
identify its full file path in a comment. Keep prose direct and avoid markdown
tables in narrow agent-shell windows; prefer short lists.

## Opening URLs (agents)

Open pages with `agent-open <url>` (Brave, pinned to the `agent` yabai space,
launched without activation). Never `open -a`, never `open <url>`, never Chrome:
those steal focus and break the working layout. Verify your own work headless
through the Chrome DevTools MCP. When and how to show work to Marcos is in
`~/docs/agents/core.md`, "Showing work and opening URLs".

### Headless verification and visible handoffs

`macos/scripts/agent-devtools-mcp` connects browser tools to a shared **headless**
Brave on loopback port 9334, using `~/.local/share/agent-headless-browser`.
`agent-headless-browser` starts it on demand under a launch lock and verifies
that the listener belongs to that profile and is running with `--headless`.
It never opens or falls back to a visible window. Browser connection overrides
are refused by the MCP wrapper. `AGENT_HEADLESS_BROWSER_PORT` can select a
different port, but it must differ from the visible browser port.

Visible handoffs still use `agent-show` / `agent-open`, the agent Brave profile
on port 9333. The low-level `agent-browser-newtab` helper recognizes Stage
shell, copied-page and live-preview URLs. If Stage is open it returns without
creating or navigating a tab; if inspection is uncertain it refuses to open.
If Stage is absent it opens one Stage shell, converting a copied-page URL to
its show link. A separate file lock serializes direct helper callers too.
Ordinary non-Stage URLs retain their existing `agent-open` behavior.

After changing the MCP wrapper, **existing MCP processes must reconnect**;
editing the file does not migrate a live browser connection. In installed
Codex ACP, `/mcp reconnect` reloads failed or changed connections, but keeps
healthy unchanged ones. Installed Claude ACP has no browser-only reconnect
command; a resumed agent session loads the new wrapper. Never restart Emacs
to apply this change. Until reconnected, older tool processes can still reach
the visible browser. Disconnecting those tools interrupts their browser work,
so coordinate that cutover with Marcos rather than killing agent sessions.

For headless startup failures, inspect
`~/.local/state/agent-headless-browser/browser.log` and run
`python3 ~/.dotfiles/macos/scripts/agent-headless-browser`. An ownership error
means inspect the process listening on the configured port; do not bypass the
check or point verification back to port 9333. If the headless browser exits,
the next tool call starts it again. To roll back, restore the MCP wrapper and
tab helper together and reconnect affected MCP clients; the old wrapper
restores visible verification, so it also restores the original tab risk.
Neither rollout nor rollback requires closing existing visible tabs.

Regression checks: `tests/agent-headless-browser.test.py`,
`tests/agent-browser-newtab.test.py`, `tests/agent-stage.test.py`, and
`tests/agent-workspace.test.py` under `macos/scripts/`; run each with Python.
Run the MCP routing tests with
`node --test macos/scripts/tests/agent-devtools-mcp.test.cjs`.

## Showing work: the stage

`agent-show <file|folder|url> [--title T] [--entry FILE] [--key KEY]
[--manifest FILE] [--agent-label LABEL] [--no-open]` registers work in the Stage's persistent library.
The top-right **Shows** picker searches every saved copy, live app and outside
link by title, project, animal or color. Named views appear below their show;
older snapshots are under **Earlier versions**. The selected view stays put
when new work arrives. The **Jump to the newest show** arrow-to-bar icon button
explicitly opens the latest submission; its tooltip names the show and count.
Reload and browser Back/Forward preserve the selection through the URL.

**Clear stage**, beneath the All shows heading, removes every show and saved
version, including retained previews and entries hidden by the current search.
The first press explains the scope; a second press within four seconds confirms.
It stops Stage-owned preview jobs, preserves original source files and shared
dev servers, and reports progress, errors or the cleared empty state. It is an
explicit human override of retention, not a milestone-based retirement command.


Each show and named view row also displays **Agent: <conversation label>**.
`agent-show` captures the publishing agent's major-pane label through a
read-only Emacs lookup using process ancestry, so agents sharing a working
directory are distinguished. The label is saved per publication, inherited
by its named view rows, and searchable. It remains the label at publication;
renaming a conversation later does not rewrite older submissions. Outside
agent-shell, pass `--agent-label "Conversation title"` or set
`AGENT_STAGE_AGENT_LABEL`; the explicit flag takes precedence. An unavailable
Emacs times out after two seconds and does not block publishing. Older entries
without verified attribution display **Agent: Not recorded**; never infer an
author from the project directory alone.

On desktop, Stage shows the **server address, worktree name and branch**
directly beneath the selected view's title in the top header, replacing the
project/date line when checkout or server information is available. Hover
that line for the full path. Long lines truncate to preserve the controls.
Stage also shows the **server address, worktree path and branch** in Shows
and in the selected view's information panel. These fields are searchable. Named views share their
show's server and checkout because their routes stay on that server.
Live mappings come from the current listener's working directory, resolved
through Git, and refresh with library polling. A reused port follows its new
checkout. Stage's proxy port is not the source server port shown here.
An unavailable or ambiguous mapping says **Worktree: Unknown**; stopped
servers say **Worktree: Server stopped**. Stage never substitutes the publishing
agent's directory. Containerized servers or processes launched outside their
source checkout may therefore remain unknown. Saved copies capture **Saved
from** and branch from the original file's checkout at publication; older
copies without this metadata omit it. No editor-opening actions are provided.
If a mapping is missing, check the source port's listener with `lsof` and its
working directory; a missing Git checkout is expected to remain unknown.
Revert the Python and HTML together and restart only Stage to roll back;
added snapshot metadata is optional and can remain in place.

Each show with named views has a chevron to expand or collapse its children.
The picker header's **Expand all** and **Collapse all** icon buttons control
both view lists and **Earlier versions**. These actions only change the picker;
they do not navigate, delete, or modify work. Browsing choices survive polling
and reloads in the browser's `stage-library-expansion` local-storage entry.
Search temporarily reveals matches and supports its own expand/collapse state;
clearing the query restores the saved browsing choices.

Adding work must not create another tab or window when Stage is already open.
Use `agent-show` alone; do not follow it with `agent-open` or a browser tool
to open the printed Stage link. The link is for the handoff message.
The launcher recognizes the Stage shell in any tab of the agent browser,
using loopback aliases or its configured Tailscale Serve address, and leaves
the browser and selected view unchanged. Concurrent submissions serialize
the check and opening so only one caller opens a missing Stage.
If browser inspection fails or returns malformed data, work is still saved
and the launcher reports that it left the browser unchanged. This also
applies when the agent browser is stopped: visit Stage manually when ready;
do not retry through another URL opener. `--no-open` skips inspection entirely.

- Code: `macos/scripts/agent-stage.py`, `agent_stage_registry.py`,
  `agent-stage.html`; CLI wrapper `agent-show`; tests `tests/agent-stage.test.py`.
- Server: launchd `com.marx.agent-stage`, loopback port 8795; live proxy pool
  8830–8839. Logs: `~/Library/Logs/agent-stage/`.
- Storage: `~/.local/state/agent-stage/shows/<id>/`, each copied snapshot in
  `files/` with `meta.json`. `identities.json` keeps assigned names, including
  retired names. `registry.lock` serializes writers across agent processes.
- Each show and named view has a permanent color-and-animal code, e.g.
  **Amber Cobra**, plus a matching swatch. Do not invent or reassign codes.
  New identities draw from 32 colors and 255 animals (8,160 combinations).
  Vocabulary additions preserve all assigned names and swatches, including
  retired names; revisions keep their existing identifier.
  `agent-show` and `agent-stage.py list` print them. **Every agent must announce
  the printed identifier and exact Stage show/view link after every submission**
  in its next user-facing message, and repeat them in the final handoff.
  Updates, revisions, `--no-open`, an already-open Stage, and an identifier
  mentioned earlier are not exceptions. Name and link each submission when
  publishing several; use the view's own code and link when pointing to a
  named view. A title, timestamp, local path, or bare Stage root URL does not
  replace the identifier and exact link. The global handoff rule lives in
  `~/docs/agents/core.md`, "Showing work and opening URLs".
- Repeating a source and entry creates a revision of the same show. Use a stable
  `--key` to preserve identity across source moves or to distinguish different
  studies sharing one source; keys are scoped by project. Keep named-view ids
  stable. A changed title is not a new identity.
- A file/folder is copied, skipping hidden files and dependency trees, with a
  300 MB limit. Copied pages need relative assets. A shown HTML file brings its
  folder. A live local URL gets a proxy port and runs inside the frame; an
  outside URL stays a link. Live view paths resolve relative to the target URL.
- Offline apps remain listed. Neither an age/count limit nor a stopped server
  deletes work. Explicit removal takes two presses on the row's bin. The main
  show row removes the whole show and all saved versions; bins inside **Earlier
  versions** remove only that individual revision. Confirmation names the scope,
  removal shows progress, and errors stay visible. Repeat presses while removing
  send only one request. Group deletion holds the registry writer lock; deleting
  Stage snapshots never deletes the original source folder. `agent-stage.py clear` explicitly removes stopped apps;
  `clear <id>` removes selected snapshots; `clear --all` removes everything.
  Snapshot storage grows until explicitly cleaned up.

### Add a running app from Shows

In **Shows**, press the plus icon (**Add show**), paste an `http://` or
`https://` app URL, then press the plus in the form or Enter. Shows remains
available with an empty library. The form opens beneath its button without
moving the list; Escape, Cancel or a tap outside dismisses it.

Adding opens the show and saves it in the existing library. Repeated submission
of the same URL opens its existing entry, without creating another revision.
The form reports progress, ignores duplicate presses while saving, and keeps
the URL on errors so it can be retried. For a local HTTP app, start its server
first; the existing live proxy makes it available inside Stage on the phone.
Outside URLs retain Stage's link-card behavior. Use the app's original address,
not a Stage show or proxy address. No startup recipe is inferred from a URL.

`POST /api/shows` accepts only a JSON `url` field, with the existing Host/Origin
checks. Filesystem paths, credential-bearing URLs and process recipes are
refused. Browser submissions are labeled **Added in Stage**, have no assumed
publishing checkout, and use manual retirement. Current local-server checkout
information still comes from the listener. CLI publishing is unchanged.

Verification: `python3 macos/scripts/tests/agent-stage.test.py` and
`node --test macos/scripts/tests/agent-stage-add.test.cjs`, plus the existing
Stage browser suites. Deploy the Python and HTML together; back up state under
the registry lock before restarting only `com.marx.agent-stage`. Rollback uses
the preceding Python and HTML; added links are ordinary existing-format shows.

### Managed preview lifetime

Stage is the temporary workbench; dev and production are the destinations.
Add lifecycle context to every new `stage.json` (also for saved HTML). For a
disposable local server, add a runtime recipe and publish its URL with
`agent-show <url> --manifest <stage.json> --agent-label "<conversation>"`:

```json
{
  "key": "feature-layout-study",
  "lifecycle": {
    "purpose": "Review the layout before implementing it in dev",
    "feature": "feature-layout",
    "retire_after": "dev",
    "retain": false
  },
  "runtime": {
    "argv": ["/absolute/path/to/executable", "argument"],
    "cwd": "/absolute/path/to/preview-source"
  }
}
```

`argv` is a list, not a shell command. Use an absolute executable and working
directory; the recipe must start a foreground server on the URL's port. No
secrets in arguments/manifests. Jobs have a fixed tool PATH including Homebrew;
use an explicit executable or a dedicated launcher script for other setup.
Registration saves the recipe without starting it. In Shows, the play icon
starts a managed preview; the circular arrow restarts it. A stopped selected
preview also offers play. The nearest status reports progress and failures;
repeat presses during a request do not launch duplicate servers. An unmanaged
URL keeps its existing behavior and gets no process controls.

Agents can start the saved recipe with:

```sh
python3 ~/.dotfiles/macos/scripts/agent-stage.py runtime <show-id> start
```

Use `restart` or `stop` for the same exact show. Stage launches each managed
runtime as `com.marx.agent-stage.preview.<id>` under the user's `launchd` GUI
domain. It survives the publishing command/conversation and a Stage reload.
There is no automatic launch at login or crash restart: use the play control.
Only a job's own listener or descendants count as running. A foreign listener
causes a conflict; Stage never kills or adopts a process by port. Personal dev
ports 5173/8774, Stage ports and privileged ports cannot be managed.

Recipes and logs live in `~/.local/state/agent-stage/runtimes/<runtime-id>/`:
`job.plist` and `server.log`. The local `list --json` includes full metadata for
agents; `/api/shows` exposes status and lifecycle but omits the command recipe.
HTTP controls accept only an existing show ID and start/restart/stop; recipe
registration and retirement events are local CLI operations.

After verifying integration/deployment, inspect the exact feature's groups:

```sh
python3 ~/.dotfiles/macos/scripts/agent-stage.py list --json
```

```sh
python3 ~/.dotfiles/macos/scripts/agent-stage.py retire <group-id> --event dev --evidence "Verified this feature at its dev address"
```

Events are `dev`, `production`, `superseded`. `production` also satisfies a `dev`
condition. Every revision must have a matching condition; any retained or
unclassified/manual revision blocks milestone retirement. `retain: true` is for
a continuing comparison, documented in `purpose`. A PR push/merge, age or a
stopped server is not completion evidence. No background PR watcher/model is
installed: the completing agent evaluates context and invokes retirement.
Report any blocked retirement and its reason instead of bypassing retention.

Retirement removes all revisions in that exact group and writes a receipt with
verification evidence under `~/.local/state/agent-stage/retired/`. It stops jobs
before removing references; stop failures keep the group for retry. A `.pending`
receipt indicates interrupted file removal; inspect remaining group metadata
and retry after resolving the filesystem error. Explicit bin/clear operations
also stop a managed runtime on its last reference. Revisions with an identical
recipe share a runtime; deleting an older revision preserves the shared process.
Stage deletes only its snapshots, jobs and runtime files, never original source
directories or worktrees. The completing agent separately removes its own
disposable source after checking for other uses, and preserves shared dev servers.

Verification: `python3 macos/scripts/tests/agent-stage-lifecycle.test.py`, the
existing Stage Python suite, and `node --test macos/scripts/tests/agent-stage-runtime.test.cjs`.
The rollout also verified real launchd lifetime after the launcher exited,
restart through the installed UI, and retirement preserving an unrelated listener
and the original source. Bootstrap has an eight-second scheduling grace; a still
running process without a listener reports starting and can be restarted.
Deploy Python/helper/HTML together and restart only `com.marx.agent-stage`.
To roll back, stop each managed preview first using its recorded ID, restore the
three code files, and reload Stage. Old Stage cannot manage the new launchd jobs.

### Mobile previews and agent notes

On phones, Stage uses one compact bar with the current identifier and icons
for **All shows**, **Agent notes**, and **Preview settings**. Direction and
screen controls live in Preview settings. For adapted previews, the device
selector stays on desktop because the phone supplies its own viewport.
Unsupported wrappers retain their device selector on mobile. Mobile form text stays at least
16px to avoid Safari focus zoom. Desktop keeps its inline selectors.

For presentation pages that wrap a prototype, mark the explanation with
`data-stage-notes` and the prototype iframe with `data-stage-preview`:

```html
<aside data-stage-notes><h1>What changed</h1><p>The agent's explanation.</p></aside>
<iframe data-stage-preview title="Interactive prototype" src="app.html"></iframe>
```

Put notes outside the prototype iframe. Stage presents their text in Agent
notes and hides them from the preview; it does not copy executable HTML into
its own UI. On phones the selected preview fills the remaining viewport and
its wrapper does not scroll. The iframe stays loaded when notes or settings
open, preserving interactive state and existing control handlers. On desktop,
framed comparisons keep their authored sizes. Escape or the panel's close
button returns to the preview; focus returns to the opener.

Existing snapshots also work when every `data-stage-section` contains one
direct iframe and only heading/paragraph siblings. Stage recognizes the
wrapper's direct header/footer and each section's prose as notes. Other page
structures keep their original layout unless explicitly marked; arbitrary app
headers are not stripped. Cross-origin live apps retain their existing direct
frame behavior. Adapting a snapshot does not rewrite its saved files or IDs.

Browser regressions: `node --test macos/scripts/tests/agent-stage-preview.test.cjs`
and `node --test macos/scripts/tests/agent-stage-library.test.cjs`. The preview
fixture covers mobile scrolling, notes, control forwarding, focus, resize,
explicit markers and direct-app fallback. Before publishing HTML, back up Stage
state under its registry lock and restart only `com.marx.agent-stage`. HTML is
loaded at server startup; existing pages adopt it through the idle build check.
Reverting just this presentation trial requires restoring the previous HTML
and restarting Stage; the trial makes no registry schema or snapshot changes.

### Register multiple views

Prefer a `stage.json` beside the entry page (or pass `--manifest` for a live
app). It is validated before the show is published:

```json
{
  "key": "movie-study",
  "title": "Movie recommendations",
  "views": [
    {"id": "connections", "title": "Connections", "section": "Connections"},
    {"id": "taste", "title": "Taste setup", "path": "app.html?screen=taste"}
  ]
}
```

Each view needs a unique stable `id`, readable `title`, and exactly one of:
- `path`: a relative file/route, optionally with query and fragment. A copied
  file must exist inside the shown folder. Absolute/external/traversal paths
  are refused; live paths remain on the application's origin.
- `section`: the exact name on a copied entry's `data-stage-section` element.

Existing copied pages with `data-stage-section` are discovered automatically
and receive codes without a manifest. Each distinct section becomes a view.
Dynamic sections and live app routes need a manifest to be globally listed.

`data-stage-controls` still lifts labeled selects or groups of toggle buttons
into the Stage bar. `data-stage-sections="Label"` names the section selector.
These controls apply to the current show; **Shows** always reaches all work.
Only copied pages support lifted DOM controls. For several directions or
screens, mark each with `data-stage-section="Name"`; a phone initially shows
one, while a wide screen can show all. A resize event follows section changes.

Existing snapshots are migrated in place when the library is read, without
moving or replacing their files. Back up the state directory before a service
upgrade. A rollback uses the previous script, HTML and registry module and the
matching state backup; do not resume an old auto-pruning server against work
that is expected to remain retained.

The stage and its live ports answer only under their own names
(`127.0.0.1`, `localhost`, and the tailnet name `tailscale serve` gives that
port) and refuse a request whose `Host` or `Origin` is anything else. The
live ports rewrite `Host` and `Origin` to what the dev server trusts, so
without that check any web page open in a browser on this machine could
reach the dev server through them. A new name for the stage has to be added
to `known_host` in `agent-stage.py`.

Several agents can show at once. The picker groups their work by project.
New arrivals never replace a chosen view. Use **Jump to the newest show** or **Shows** to
switch. Each machine still has its own Stage, not a shared cross-machine index.

An open stage page reloads itself when the server has a newer build of the
page (the `X-Stage-Version` header on every answer), once it is idle. A
phone keeps a home-screen app alive for days, so without this it ran old
code until someone closed it.

Each machine has its own stage. An agent on another machine shows on that
machine's stage.

If the stage does not answer:

```bash
launchctl kickstart -k gui/$(id -u)/com.marx.agent-stage
```

If the phone cannot reach it, check that port 8795 is listed, and 8830 to
8839 for live shows (`agent-show` prints the missing command for a live port):

```bash
tailscale serve status
```

and publish it again if not:

```bash
tailscale serve --bg --https=8795 http://127.0.0.1:8795
```

```bash
for p in $(seq 8830 8839); do tailscale serve --bg --https=$p http://127.0.0.1:$p; done
```
