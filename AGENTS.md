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
`tests/agent-browser-newtab.test.py` and
`tests/agent-workspace.test.py` under `macos/scripts/`; run each with Python.
Run the MCP routing tests with
`node --test macos/scripts/tests/agent-devtools-mcp.test.cjs`.

### Saving browser screenshots

The same MCP wrapper exposes `save_screenshot` alongside `take_screenshot`.
Use `save_screenshot` for evidence, comparisons and attachments. It accepts the
upstream capture options (page, element, full page, format, quality and
background), except `filePath`; PNG is its default. It creates a unique file
under the OS temporary directory and returns text, a file resource link, and
`structuredContent` with `path`, `mimeType` and `sizeBytes`. Open that path with
an image viewer to inspect the capture. Preserve needed evidence with normal,
authorized file operations before temporary-file cleanup. It never embeds
image bytes in tool arguments or re-encodes the screenshot.

`take_screenshot` still supports inline images and explicit destinations within
upstream's allowed roots. Clients without MCP roots are restricted to the OS
temporary directory; a project path can therefore be rejected even when shell
tools can access it. `save_screenshot` uses that supported temporary destination
without changing roots, disabling path validation or retrying denied writes.
Capture errors remain errors; there is no base64 shell fallback.

Existing MCP processes do not gain the tool by rereading the tool list: start a
new or resumed agent session with a fresh browser MCP connection. A healthy
unchanged connection may survive `/mcp reconnect`. Do not kill active browser
tools or restart Emacs to install this addition. Rollback is the wrapper and
its focused tests together, followed by a fresh connection; already saved
files are unaffected.

## Showing work: the stage

Stage lives in a separate private checkout at `~/src/stage`. Read
`~/src/stage/RUNBOOK.md` for publishing, lifecycle, checks and recovery.
See its **Dev-based previews** section before using `agent-show`.

Dotfiles owns the shared browser helpers, `macos/scripts/install-stage`
and `macos/launchd/com.marx.agent-stage.plist`. Clone Stage first.
Bootstrap skips Stage when it is absent. To install just this integration,
run `~/.dotfiles/macos/scripts/install-stage`, then follow the runbook
to load or reload only the Stage job. The old script paths forward to
the private checkout. Run Stage tests from that checkout per its README.
