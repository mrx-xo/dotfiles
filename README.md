# dotfiles

Personal rig config — macOS and Windows. The repo is the source of truth: live
configs are symlinks back into here, so editing either side is the same file
and git tracks everything.

## Machines

- **MrX** — primary MacBook Pro (this setup's home)
- **MrX2** — second MacBook Pro, near-identical setup; org/notes sync via Syncthing (`~/roaming`)
- **VENGEANCE** — Windows desktop, configured from `windows/`

## Layout

```
.dotfiles/
├── AGENTS.md     # canonical project instructions for coding agents
├── CLAUDE.md     # imports AGENTS.md for Claude Code
├── macos/        # everything Mac: emacs, yabai, skhd, sketchybar, scripts, launchd, …
├── windows/      # everything Windows: glazewm, kanata, autohotkey, terminal, …
├── shared/       # cross-platform scripts and configuration
├── docs/         # just the public PRD template (private docs live in ~/docs)
└── ebak/         # old pre-Elpaca Emacs config (archive)
```

## macOS

The heart of it. `macos/bootstrap.sh` takes a fresh machine to fully set up:
Homebrew + Brewfile, Node via nvm, Claude Code, all symlinks, fonts, launchd
agents, and services.

```bash
git clone <this-repo> ~/.dotfiles
~/.dotfiles/macos/bootstrap.sh
```

Re-running is safe. It prints the manual follow-ups at the end (Accessibility
grants for yabai/skhd, SIP for yabai's scripting addition, first Emacs launch
for Elpaca to bootstrap packages, cron install).

### What's in there

- **Emacs** (`macos/emacs/`) — the main event. Literate config in `emacs.org`
  (auto-tangles to `init.el` on save), Elpaca package manager, evil-mode,
  agent-shell for AI agents living inside the editor. Runs as a daemon via
  launchd. ERT smoke tests in `tests/config-tests.el`.
- **Window management** — [yabai](https://github.com/koekeishiya/yabai) (BSP
  tiling) + [skhd](https://github.com/koekeishiya/skhd) (hotkeys) +
  [sketchybar](https://github.com/FelixKratz/SketchyBar) (status bar) +
  [borders](https://github.com/FelixKratz/JankyBorders) (window highlights).
- **Hammerspoon** (`macos/hammerspoon/`) — misc macOS automation glue.
- **Karabiner** (`macos/karabiner/`) — caps lock to control (Karabiner
  overrides System Settings modifier keys once installed), plus DualShock 4
  buttons wired to Music Assistant and push-to-talk.
- **Terminals** — Ghostty config, plus a Dracula Terminal.app profile.
  `macos/.zshrc.lite` is the look of the shell alone (prompt, Dracula
  highlighting, ls colours, git aliases) for Macs that never get this repo;
  it is copied to those boxes as `~/.zshrc`, not symlinked.
- **Neovim** (`macos/nvim/`) — secondary editor config.
- **Scripts** (`macos/scripts/`) — Emacs daemon/sandbox/restart helpers,
  monitor-mode switching, VENGEANCE wake-on-LAN, finance sync, and the
  agent-inbox daemon.
- **launchd** (`macos/launchd/` + `macos/emacs/*.plist`) — templates rendered
  by bootstrap (launchd can't expand `~`, so `__HOME__` gets baked in at
  install time).

### Agent skills (`~/skills`, private repo)

Personal agent skills live OUTSIDE this repo, in a private `skills` repo on
the home forge ([agentskills.io](https://agentskills.io) `SKILL.md` format —
one canonical copy, readable by any harness). Bootstrap clones it and
symlinks each skill into `~/.claude/skills/` and `~/.codex/skills/`; this
repo only does the wiring.

### Agent instructions

Project guidance has one canonical copy in `AGENTS.md`. Claude Code imports it
through the root `CLAUDE.md`; Codex reads `AGENTS.md` directly. Update
`AGENTS.md` rather than duplicating rules between harness-specific files.

Rules that apply to every project, not just this repo, are not here either —
they live in the private docs repo as `~/docs/agents/core.md` (every agent) and
`~/docs/agents/orchestrator.md` (session drivers and delegators). Every
installed CLI agent is pointed at them by
`macos/scripts/wire-agent-instructions.sh`, which `bootstrap.sh` runs.

### When to switch conversations (prompt-cache limits)

Stay in the same conversation while actively working on the same task. Start
a blank conversation for an unrelated task. When returning to a large, cold
conversation, use **Continue fresh** to carry the task into a new conversation;
staying is still reasonable when finishing depends on detailed discussion.

In macOS Emacs, press **`SPC c >` in normal state inside the old agent-shell**
(`M-x agent-shell-continue-fresh` also works). This is an explicit action, not
an automatic reaction to the warning:

1. The echo area says the handoff is being prepared. Another press reports
   progress without creating a second session.
2. A fresh session opens with the same provider/account, model, permission
   mode, effort and exact working directory, after those settings are confirmed.
3. Its editable input contains a compact handoff and the pending instruction,
   with the cursor at the end. Nothing is submitted. Review, edit and send normally.

Editable input takes precedence. Otherwise, immediately after a cold-cache
block, the command recovers the blocked prompt from the latest input history.
With neither, the draft ends at `My next instruction:` for you to fill in.
The old buffer and its input remain intact. Repeating the command returns to
the prepared target while the source remains unchanged. A busy source must
finish first; source changes during preparation stop the handoff.

The helper uses the existing OpenCode login and the pinned OpenRouter cheap
model `qwen/qwen3.7-flash` in an isolated temporary directory, with tools and
external plugins disabled. It does not send a turn to the old agent. Public
user/agent messages are selected; thought sections and tool logs are excluded.
The source budget is 36,000 characters; oversized input retains the opening
and newest material and the draft explicitly notes the omitted middle. The
summary is limited to 1,000 words/7,000 characters, plus current Git status
and your instruction. Git status does not establish ownership of dirty files.

Checkpoints live in `~/.local/state/agent-continue-fresh/`, outside the repo.
They are generated **on demand**, not on every turn or by a background timer.
Identical public conversation reuses the checkpoint at no model cost; appended
messages are summarized with the previous checkpoint. Changed earlier text
invalidates it. The echo area reports the model cost when the draft is ready.

On a worker error or timeout, nothing is sent and the command can be retried.
Check `opencode run --help`, `timeout` and OpenCode authentication if preparation
fails. If the new agent fails to start or confirm settings, its buffer is kept
for inspection and another press retries that target while the source is unchanged.
If you have typed in the new target, that input is never overwritten. To disable
the feature, remove its `c >` binding and `agent-shell-continue-fresh` require
from `emacs.org`, then tangle; disabling it does not affect existing conversations.

Implementation: `macos/emacs/.emacs.d/lisp/agent-shell-continue-fresh.el` and
`macos/scripts/agent-continue-fresh.py`. Focused tests:
`macos/emacs/.emacs.d/tests/agent-shell-continue-fresh-test.el` and
`python3 macos/scripts/tests/agent-continue-fresh.test.py`.

Two signals say a Claude conversation should be replaced by a fresh one. Both
exist because resuming a large session after the prompt cache has expired
rewrites the whole context at cache-write price.

- **Size limit.** Past `agent-shell-context-limit-tokens` (default 120000) the
  agent-shell context indicator turns red and gains a trailing `↻`. Code:
  `macos/emacs/.emacs.d/lisp/agent-shell-context-limit.el`, loaded from the
  agent-shell block in `emacs.org`. Set the variable to nil to turn it off.
  Tests: `tests/agent-shell-context-limit-test.el`.
- **Cold-cache guard.** `macos/scripts/cold-cache-guard-hook.py` is a Claude
  Code `UserPromptSubmit` hook, wired into `~/.claude/settings.json` by
  `wire-agent-instructions.sh`. A prompt sent into a session idle for 60
  minutes or more and holding 60000 tokens or more is blocked once, with the
  idle time and the size it would rewrite; agent-shell shows the notice with
  the original prompt quoted. Sending again goes through. It only acts in
  agent-shell and terminal sessions, never headless `claude -p` runs.
  Tune with `COLD_CACHE_GUARD_IDLE_MIN` and `COLD_CACHE_GUARD_MIN_TOKENS`;
  `COLD_CACHE_GUARD=off` disables it. Tests:
  `python3 macos/scripts/tests/cold-cache-guard-hook.test.py`.

### Caveman compression in agent-shell

`lisp/agent-shell-caveman.el` in the macOS Emacs tree routes new Claude and Codex
sessions through an existing local Caveman installation. It is opt-in per
machine: `~/.local/share/caveman/enabled` remembers the choice across
Emacs starts. Batch checks do not start the proxy. Other machines without
the marker remain unchanged.

Prerequisites in `~/.local/share/caveman/`: executable
`bin/caveman-proxy`, `bin/caveman-mcp` and `start.sh`. The installed version is
Caveman v5.1.0, bound to loopback port 8787, with `CAVEMAN_MODE=compress`,
`CAVEMAN_RECOVERY=mcp`, `CAVEMAN_OFFLINE=1`, `CAVEMAN_CACHE_WARM=off`,
`CAVEMAN_TELEMETRY=0`, `DO_NOT_TRACK=1` and `CAVE_NO_KEYCHAIN=1`.
These local binaries, launcher and recovery database are not distributed by
dotfiles; enabling reports missing prerequisites before changing routing.

- `M-x agent-shell-caveman-enable` enables both providers and persists the choice.
- `M-x agent-shell-caveman-disable` restores owned settings and removes the marker.
- `M-x agent-shell-caveman-stats` shows aggregate local proxy statistics.

Only newly started sessions take the changed route. Existing sessions keep
their launch settings. Disabling does not stop the shared proxy or delete
recovery data, because running sessions may still need them.

Claude uses the Anthropic route. Codex selects `macos/scripts/codex-caveman`
through `CODEX_PATH`; the wrapper adds a process-local provider using the
existing ChatGPT login and HTTP Responses streaming. Model and effort remain
selected by Codex/agent-shell. Terminal Codex configuration is unchanged.
The native WebSocket route passed synthetic tool output through unchanged in
testing; HTTP streaming compressed it and `caveman_retrieve` recovered the
original line. The wrapper labels requests as Codex for stream completion
handling and per-agent statistics. Both providers receive the recovery MCP.

If startup warns or new sessions cannot connect, inspect
`~/.local/share/caveman/proxy.log` and run the installation's `start.sh`,
then enable again or disable and start a fresh direct session. Do not restart
Emacs or stop a proxy used by existing conversations. A successful enable
checks executable availability and a listening port; it is not an upstream
authentication check. Focused tests are `tests/agent-shell-caveman-test.el` under
the Emacs tree and `python3 macos/scripts/tests/codex-caveman.test.py`.

The former `~/.local/share/caveman-trial` path is a compatibility symlink
to the permanent installation. Keep it while existing proxy or MCP
processes still use that path. The binaries and recovery databases are
the same files, with no proxy or Emacs restart needed for migration.

Validation on 2026-12-17: Codex CLI 0.178.0 with Caveman v5.1.0 kept
`gpt-6-astra[xhigh]`, compressed a synthetic log from 7242 to 242
estimated tokens, and recovered its exact audit line through MCP. The
final labeled probe logged 10 HTTP 200 requests without proxy errors.
The 227 Emacs checks and wrapper test passed. Synthetic savings are
not a forecast of everyday savings. Historical design and trial
execution details are preserved in Git commit `6f4bc1e`.

### Images in agent-shell

Inline images default to 75% of the chat window width and at most 320 pixels
tall. Explicit Markdown image dimensions are preserved. Click a preview to
open the full-frame lightbox; `q` or Escape restores the chat layout.
The width is set in `macos/emacs/.emacs.d/emacs.org`; the height and render
hooks live in `macos/emacs/.emacs.d/lisp/mr-x-image-lightbox.el`.
After changing the width, use `agent-shell-markdown-rerender-images` with
`:force t` in an existing chat. The height cap also applies after rendering
and resizing. Focused tests: `tests/mr-x-image-lightbox-test.el`.

### agent-inbox (phone screenshots → Emacs)

Telegram bot → local daemon → `~/agent-inbox/` → armed agent-shell buffer.
Take a screenshot on the phone, send it to the bot, it lands as an image
attachment in the Emacs agent conversation you armed with `SPC c I`.
Design doc: `~/docs/phone-screenshot-ez-send.md`. Needs one-time secrets on a
new machine (bot token in Keychain, chat ID in `~/.config/agent-inbox/env`) —
see the comments in `bootstrap.sh`.

### Emacs daemon launch

Every start of the main daemon goes through `macos/scripts/emacs-daemon-start.sh`
(the diagnostic launcher: a run directory, stderr capture and crash bundling at
the next start). `Cmd+Shift+E` runs `macos/scripts/emacs-frame.sh`, which opens
a frame when the daemon answers and otherwise starts it through that launcher;
the zsh alias `ecd` does the same. Never start a bare `emacs --daemon` or use
`emacsclient -a ""`: such a daemon has no run directory, so a crash of it is
neither captured nor bundled. Nothing relaunches the daemon after a crash on
purpose; a crash loop would otherwise never stop. `Cmd+Shift+R` restarts it
through the launcher. Guarded by `macos/scripts/tests/emacs-frame.test.sh`.

### Emacs sandbox

A full isolated copy of the config at `~/.emacs-sandbox` for testing changes
without touching the running daemon. `Cmd+Shift+S` shows the sandbox without
restarting it. Resync with `macos/scripts/emacs-sandbox.sh --fresh`. Its frames carry a red `SANDBOX`
badge on every mode line and `SANDBOX` in the title
(`lisp/mr-x-sandbox-badge.el`, loaded only when `(daemonp)` is `"sandbox"`).

The launcher defaults to daemon-only operation (`--no-frame` remains accepted).
Agents should evaluate tests through `emacsclient --socket-name=sandbox --eval`.
For visual tests, `macos/scripts/emacs-sandbox.sh --background` creates or reuses
a frame on the `agent` desktop without requesting focus. `--show` deliberately
visits it. `--test` sets up the visual test environment in the background;
`Cmd+Shift+Ctrl+S` uses `--test --show` to visit it. `--restart` and `--fresh`
do not open a window unless combined with `--background` or `--show`.

### Agent workspace

`Hyper+B` (Cmd+Ctrl+Option+Shift+B) visits the `agent` desktop; press it again to
return to your previous window. The same toggle is available as `agent-workspace`.
The return snapshot records visible desktops on every monitor and uses stable
space IDs, so renumbering spaces does not change the destination.

Personal Brave windows have no desktop assignment. `agent-open <url>` uses a
separate browser profile and background DevTools commands. Only known agent
browser processes are routed to `agent`; it never sends a URL to personal Brave
as a fallback. An ordinary macOS activation of an already-running app may still
visit its existing window; removing the routing rule does not change that
native behavior.

Browser verification through `agent-devtools-mcp` uses a separate shared
headless Brave profile on port 9334. Visible Stage stays on port 9333;
direct Stage links reuse its existing tab. Existing MCP clients need to
reconnect to pick up a wrapper change. Setup, recovery and cutover limits:
`AGENTS.md`, "Headless verification and visible handoffs".

In Emacs, `SPC f` on a Stage link visits that show and named view in an
existing Brave Stage tab and brings its window forward. It checks all running
headed Brave instances, including personal windows, preferring an exact
destination when several Stage tabs exist. With no Stage tab, it adds one to
an existing Brave window; with no window, it creates one. Only when Brave is
stopped does it launch the agent browser. Unknown browser state stops the
visit instead of opening a duplicate. `SPC F` remains an explicit destination
override. Background `agent-open` and `agent-show` still preserve selection
and focus.

Rendered chat links with special `SPC f` destinations use blue: Stage,
supported Diff Haven PRs, and local HTML previews. Ordinary links retain the
theme's pink/purple. Styling lives in `lisp/agent-shell-link-hint.el`;
`M-x mr-x/agent-shell-refresh-link-colors` updates already-rendered links
after loading a change. Classification failures leave links in the ordinary
color without interrupting chat rendering. The focused regression suite is
`tests/agent-shell-link-hint-test.el`. To roll back, remove the
`mr-x/agent-shell-link-color` renderer advice and rerender affected chats.

The explicit action is `agent-stage-visit <Stage URL>`. Its `--inspect` flag
reports counts and reuse eligibility without changing tabs or focus. macOS
must allow the invoking application to automate Brave; an automation failure
is reported in Emacs. Routing is in `lisp/stage-links.el`; the helper and its
`agent-stage-brave.js` native transport live in `macos/scripts/`. Verify with
`tests/agent-stage-visit.test.py`, `tests/agent-stage-brave.test.cjs`, and the
Emacs `tests/stage-links-test.el` suite. Reverting the Stage branch in
`mr-x/link-hint--open-page` restores ordinary link handling.

If routing stops working after a display change, run `agent-space-ensure`.
If `agent-open` reports a DevTools failure, resolve that error and retry; do not
fall back to a foreground browser launch. The routing/focus regression suite is
`python3 macos/scripts/tests/agent-workspace.test.py`. The implementation is in
`macos/scripts/agent-workspace.py`, with rules installed by `agent-space-ensure`.

### Read-only review sessions

Review window diagnostics append UTC timestamps, daemon PID/run ID, frame
creation/resize/deletion events, and review-issued yabai command start/exit
records to `~/.emacs.d/var/review-diagnostics.log`. Queries retain only geometry
and identifiers (window queries only retain this Emacs process); source text,
conversation text and window titles from yabai are excluded. The log rotates
at 1 MiB, retaining one `.1` file, and each event is written before returning
so evidence survives a process crash. Logging errors do not interrupt reviews;
`diff-haven-frame-log-last-error` holds the latest write error.

After another review-related crash, preserve both log files alongside the
matching `~/Library/Logs/DiagnosticReports/Emacs-*.ips` report. These logs are
separate from the automatic crash bundles. A start without a matching end can
locate the interrupted operation, but does not prove that operation caused
the crash. External yabai hooks are not traced directly; their resulting
review-frame size changes are recorded when Emacs processes them. Set
`diff-haven-frame-log-file` to nil to disable this diagnostic capture.

`SPC g R G` opens a picker for uncommitted changes (the default), staged
changes, the latest commit, the last three commits, or branch changes since
`main`. Each preset shows its Git expression. You can also type any revision
or `A..B` / `A...B` range; `M-RET` submits the exact typed input instead of
the highlighted completion. Empty input still compares the working tree
with HEAD. From an open Forgejo PR **diff**,
`SPC g R s` starts the same files-panel and old/new-pane workflow.
GitHub PR sessions and a separate panel frame are not supported yet.

In the panes and panel, `C-j` / `C-k` navigate files, `M-j` / `M-k` navigate
hunks, `v` toggles viewed, `u` parks a question, and `q` restores the previous
layout. Forward file navigation marks the file you leave; mark the last
file with `v`. In the panel only, `TAB` folds a file or collapses the header
to a strip, and `RET` opens a file/hunk. Use `V` for Evil line selection
because plain `v` is viewed.

`SPC q` with a pane selection captures original source lines and their
origin. The answer uses a graphical child frame when available, with a
bottom-window fallback. Response exits: `q` dismiss, `c` continue in chat,
`u` park the question, `y` copy the answer. Comment/approve/merge actions
remain in the original PR buffers; a review session never writes source.
The card shows formatted answer text in the normal reading color. Thoughts,
tool output, and notices remain in the full conversation opened with `c`;
`y` copies only the answer, preserving its Markdown.
Quick Ask captures the original streamed text before rendering and requests
short paragraphs with Markdown headings for answers covering multiple topics.

Commit ranges and staged blobs are pinned when the session opens;
working-tree text is cached when each file loads. Quit and reopen to refresh.
For a failed Forgejo file, use `RET` on its panel row to retry; if the patch
and fetched blob disagree, reopen the PR diff first. Binary/metadata-only
entries have no text comparison. Session progress is not persisted.
Known minor limitation: a deletion-only hunk's heading label can name the
first definition; its source ranges and parked old-side origin remain correct.

### Config tests

After touching `emacs.org`/`init.el`:

```bash
/opt/homebrew/opt/emacs-plus@31/bin/emacs --batch \
  -l ~/.emacs.d/init.el \
  -l ~/.emacs.d/tests/config-tests.el \
  -f ert-run-tests-batch-and-exit
```

## Windows

See [`windows/README.md`](windows/README.md) — symlink-based like the Mac
side, with its own `bootstrap.ps1`. GlazeWM + kanata + AutoHotkey +
Windows Terminal + PowerShell/Starship, plus a Windows Emacs config.

## Docs

The longer-form stuff — PRDs for features in flight, research notes, and setup
guides (SSH between machines, remote agent access, task system) — lives in a
separate PRIVATE repo, `~/docs`, cloned by `bootstrap.sh` from the home forge.
It is private because most of those documents name machines, paths and LAN
details that must never appear in this repo, which is public. Worth skimming
before rebuilding or extending any of the bigger subsystems; the index to all of
it is `~/ATLAS.md`.

What stays here is `docs/templates/prd.md`, the design-spec template, since
`AGENTS.md` references it by repo-relative path.
