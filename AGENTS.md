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

## Showing work: the stage

`agent-show <file|folder|url> [--title T] [--entry FILE] [--no-open]` puts
something on the stage: one fixed page that always shows the newest thing an
agent showed and lists the earlier ones.

- Code: `macos/scripts/agent-stage.py` (server and CLI), `macos/scripts/agent-show`
  (wrapper), tests in `macos/scripts/tests/agent-stage.test.py`.
- Address: `http://127.0.0.1:8795/` on the machine, and
  `https://<machine>.<tailnet>.ts.net:8795/` from the phone. The server listens
  on loopback only; `tailscale serve` publishes it to the tailnet only.
- Service: launchd job `com.marx.agent-stage`, installed by `macos/bootstrap.sh`.
  Logs in `~/Library/Logs/agent-stage/`.
- Storage: `~/.local/state/agent-stage/shows/<id>/`. A file or folder is
  copied (an `.html` file brings its folder; dot-files, `node_modules` and the
  like are left out; 300 MB limit). The newest 50 shows are kept.
- Live shows: a local URL (`http://localhost:...`, a dev server) is not copied.
  It takes a port from the live pool, 8830 to 8839, and the stage forwards that
  port to the server, with the Host and Origin the server expects, so the app
  runs inside the stage frame, sign-in and hot reload included. Ten can be
  live at once; the `Live shows` menu in the bar moves between them and marks
  a stopped server. When the pool is full, a show whose server has stopped
  gives up its port first, then the oldest; going back to a show that lost its
  port takes one again. The server has to stay up: a stopped one shows as a
  notice that reloads itself. `AGENT_STAGE_LIVE_PORTS=first-last` moves the
  pool. An outside URL (`https://...`) stays a link that opens in its own tab.
  The view switchers below reach copied shows only.
- A copied page must use relative paths. One that loads `/assets/...` from the
  site root will not find them on the stage; show its dev-server URL instead.

A show can hand its view switchers (device, screen, variant) to the stage
bar. Put `data-stage-controls` on the element that holds them. Each labelled
group of toggle buttons inside it (`role="group"` or a `fieldset`, buttons
carrying `aria-pressed`), and each labelled `<select>`, becomes a compact menu
in the bar, and that element is hidden while the page is on the stage. Opened
on its own, the page keeps its controls. Only copied shows can do this; a
live link is another origin.

A show with several parts to compare (drafts, directions, screens) marks each
one `data-stage-section="Name"`. The bar gets a menu that displays one part at
a time; a phone starts on the first part, a wide screen on all of them.
`data-stage-sections="Label"` on their parent names the menu. Hiding a part is
`display: none`, so a page that sizes things to their container should
re-measure on `resize`; the stage sends that event after each switch.

Removing shows: in the stage, the history menu has a bin on every row (two
presses: the first arms it, the second removes), and a `N stopped` button
that removes every live show whose server has stopped; the `Live shows` menu
has the same as `Remove N stopped`. A live show whose server has been stopped
for 30 minutes is removed by the stage itself
(`AGENT_STAGE_STOPPED_MINUTES`). From a shell, `agent-stage.py clear` removes
the stopped ones, `clear <id>` one show (ids from `list`), `clear --all`
everything. Removal is for good; a copied show's files go with it.

The stage and its live ports answer only under their own names
(`127.0.0.1`, `localhost`, and the tailnet name `tailscale serve` gives that
port) and refuse a request whose `Host` or `Origin` is anything else. The
live ports rewrite `Host` and `Origin` to what the dev server trusts, so
without that check any web page open in a browser on this machine could
reach the dev server through them. A new name for the stage has to be added
to `known_host` in `agent-stage.py`.

Several agents can show at once. Each show is its own entry, labelled with
the project it came from (the repository of the directory `agent-show` ran
in). The page moves to a newer show only when it has been idle for a minute;
while it is in use the newer show waits behind the `»` button in the bar.
Choosing an older show holds it only until a newer one arrives and the page
is idle. If an agent says something is on the stage and it is not on screen,
look for the `»` button; if the bar has none, the page is not reaching the
server (Tailscale off, or the machine asleep).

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
