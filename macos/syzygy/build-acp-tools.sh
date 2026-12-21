#!/bin/bash
# Build acp-multiplex + acp-mobile at the reviewed/pinned commits (R2.4/R2.5,
# ~/docs/prd-remote-agent-access.md). Installs into ~/.local/bin.
#
# Reviewed public commits come from the mrx-xo forks and may not exist on
# ElleNajt's upstream. acp-mobile uses `dev` (push to `fork dev`);
# acp-multiplex still uses `syzygy` (push to `fork syzygy`). Pin exact public
# commits here. The complete private acp-mobile release lives on `prod`,
# pushed only to `forge prod`; select it with the machine-local override below.
# After this script, restore the acp-mobile main checkout to `dev`.
#
# Usage: ./build-acp-tools.sh
set -euo pipefail

SRC_DIR="$HOME/src"
BIN_DIR="$HOME/.local/bin"

# Pinned commits reviewed in PRD Phase 0
# acp-multiplex: 3874a5b (thought identity across replay)
# + local 050a7b4 (every matched prompt response closes its turn: errors, agent exit, failed forward; sessionId from the request; queued prompts share one open/close)
# + local 0173b23 (explicit secondary replay start/complete markers before queued live delivery)
# + local 39e79c8 (shut the agent down when the primary frontend disconnects; fixes orphaned codex-acp after an Emacs crash)
# + local fdfb2cf (synthesize `[steer]` user chunk for `_session/steering`)
# + local 9577ffd (fake-phone scripts and README)
# + local 88eacdd (portable process liveness probe; builds for Windows/NEMESIS)
# + local 2383beb (turn_complete with stopReason "history" after a successful session/load or session/resume, so a fresh fork or resumed chat no longer replays as generating)
ACP_MULTIPLEX_COMMIT="2383bebbe5787441ddacb58ea612b3077e11f804"
# a2b52e4 (upstream) + local 71d9f81 (self-authenticating web clips)
# + local 8787b16 (gruvbox theme, real session names via replay preview
# + labels.json sidecar, iOS standalone polish)
# + local 714ab25 (rig-match: Iosevka Term Slab webfont, org-level
# grayscale headers, purple links)
# + local 7ba93e5 (headers match agent-shell's gruvbox org-level remap)
# + local 240e0a7 (pinned messages: long-press pin, header pin icon list)
# + local 405325a (global pinned view from Sessions screen)
# + local d3dd311 (iOS: no page-wide selection highlight on long-press)
# + local 720daad (global pinned view: chat cards, tap into convo pins)
# + local cb2dbb6 (chat header: three-dot menu w/ Pinned + Kill)
# + local 1c84a11 (nav header: title toggles Sessions/Projects, no ↻)
# + local 1b954f9 (nav caret: SVG chevron, vertically centered)
# + local 433ae84 (copy: HTTP-safe clipboard fallback, selectable bubbles)
# + local e8120da (peek: markdown + chat-style bubbles in preview sheet)
# + local 1c1dbb7 (tool cards: ACP-neutral kind rendering, Claude + Codex)
# + local d944f17 (history API: /api/transcripts + /api/transcript)
# + local 3602b0b (history UI: browse agent-recall transcripts, agent badges)
# + local 69546b7 (spawn presets: Codex chips — Sol / Sol Max full-access)
# + local a844c5e (provider icons on live chat + history cards)
# + local ffe4bde (mobile context refs, live status sync, integrated code-copy header)
# + local ea08d3e (probe: session id from notifications, fixes labels/status on resumed convos)
# + local 8309031 (agent-recall search, labeled History, persistent mobile dock)
# + local dc290bd (iOS: keep search dock at safe-area bottom on launch)
# + local 999f3b3 (iOS: keep body viewport stable on launch)
# + local fc3c55d (Markdown-aware live/replayed thought progress)
# + local 5497ac1 (thought progress: tool-style activity cards)
# + local b66dff2 (sent images: live/replay rendering and memory bounds)
# + local d5ec75d (answer-only ADHD cue-prefix highlighting)
# + local 0ea33a6 (ordered lists; pins re-render on the current renderer)
# + local dff199a (lists: agent-shell panel + yellow bold markers)
# + local 34baede (lists: no panel, 12px gap between items)
# + local 8ce1b8c (iOS: send on the first tap while the keyboard is up)
# + local 7e990b2 (iOS standalone: restore the layout viewport after the keyboard)
# + local 58cff90 (send motion visible; bubble stays above the thinking bar)
# + local 3403106 (jump-to-bottom snaps to the real bottom, then auto-follows)
# + local bc0b684 (answered permissions in replay no longer look busy)
# + local eb3d212 (phone push bell in chat header; /api/push + push.json sidecar)
# + local e2a6555 (filled bell on session cards when push is armed)
# + local 994b258 (Web Push: /api/notify fan-out, sw.js, manifest, https link)
# + local 75fb757 (cue-prefix styling table mirrors agent-shell; Separately: blue aside)
# + local cd7efe9 (push tap lands on the chat after iOS reload / cold launch)
# + local f7f6fcf (home screen named Orrery: header + ids + comments)
# + local a004620 (Clone in the chat menu: /api/spawn cloneOf -> fresh convo, same model/mode/cwd)
# + local 909a7be (resume exact agent-recall conversations from History)
# + local 6fd71e2 (resumable/resumeReason survive the transcriptInfo decode)
# + local 198ad20 (push tap works with the app already open: startMessages + BroadcastChannel)
# + local 9487f6a (turn nav arrows jump between prompts and responses)
# + local d5752f8 (turn nav starts hidden; Show/Hide turn nav in the chat menu)
# + local 0aa2c47 (in-app banner for pushes while the app is already open)
# + local 576c1f8 (Settings page: gear in Orrery header; turn nav corner top/bottom + left/right)
# + local e88bee3 (turn nav auto-shows in History transcripts; markup moved to body root)
# + local 69a2cfa (one elisp call helper for the daemon bridges; label/push/kill migrated)
# + local 02f0c4b (standalone viewport nudge on launch/resume; History turn nav on one-prompt transcripts; hold chat bottom while replay settles)
# + local 37fec37 (standalone launch: passes from 0ms, bottom chrome veiled until the first recompute clears)
# + local adf76d0 (spawn presets: Astra chip -> GPT-6-Astra, full access)
# + local 297f14f (iOS: repair viewport during keyboard dismissal, removing the delayed bottom jump)
# + local 8fb76c8 (Soft motion: slower sends, stable streaming word reveals, and smoother swipes)
# + local 7e34d1b (reconnect UX: yellow grace state, 400ms first retry, no-blank replay, 25s keepalive + 60s silence timer, foreground redial)
# + local 60850a9 (busy state follows prompt turns, so background-task continuations no longer leave a chat stuck on thinking; composer drafts are per chat)
# + local e985348 (Fork entry in the chat menu: /api/fork through syzygy-fork-json, greyed out for agents without session/fork)
# + local 3b2c3f0 (rig-fed pickers: spawn presets from mr-x/agent-shell-presets, Model entry in the chat menu over agent-shell models, project picker with filter over project-dashboard-projects merged with live cwds)
# + local eb2f552 (spawn sheet: path box is a project combobox with a vertical filtered list, rows pick on touch pointerup so the keyboard can stay up, sheet 94 percent tall)
# + local 1da9116 (spawn sheet: project list is a dropdown, opens on focus, collapses on pick)
# + local 434b4a6 (catalogue and pin from the phone: /api/catalogue + /api/pin over the syzygy-recall bridges, Pin chat and Catalogue in the chat menu, pinned chats first in the Orrery, History Catalogued chip, #tag search, catalogue/uncatalogue in the transcript view)
# + local 3d1dd9a (scroll button and bottom turn nav clear the thinking bar as it appears and disappears)
# + local b131b40 (in-app push delivery, presence, escalation: /api/presence, statuses carries pushes, acp-mobile/push socket frames, parked pushes escalate to Web Push when the page leaves unread within 20s; /api/push-inbox removed)
# + local 4686dea (jump-to-bottom waits for explicit replay completion and rendered assets; delayed Loading chat indicator; requires new multiplex sessions)
# + local 04425d5 (mermaid fences render as diagrams: engine embedded under assets/ and lazily injected, config exported from the rig via /api/mermaid-config, full-screen inspector with pinch/pan/double-tap-fit, fence source carried base64 in data-code which also fixes multi-line copy)
# + local 733378a (New Chat: independent agent/model/permissions/effort, searchable pickers, editable presets, saved drafts and exact launch recovery; requires syzygy-launch.el)
# + local 306c5dd (preset chips accept horizontal touch swipes; verified with a browser touch gesture)
# + local 68fe3bd (in-chat model search appears on overflow, stays above results, and clears on reopen)
# + local 84a8ad4 (UI tests: ACP_MOBILE_CHROME picks the browser; Chrome on the Mac is x64 under Rosetta and misses the DevTools wait)
# + local 8af88bd (history loading is a 2px progress line under the header instead of the Loading chat pill)
# + local f344b48 (one busy line: generating and session fetches use the header progress line; thinking bar and Orrery glyph removed; leaving a chat clears generating)
# + local 72d6e3c (a run of quoted lines renders as one blockquote with inner markdown; fence bodies untouched, fences inside quotes render)
# + local cb8eaaa (model pickers fold by provider: New Chat and in-chat lists group ids by everything before the last slash, selected group opens first, search keeps headers; single-group lists stay flat)
# + local ae10547 (diff review parser: git diff output into files, hunks and independently numbered lines; 2 MiB bounded reads cut on a line boundary)
# + local a494545 (GET /api/diff-review: repository scope diffs index vs HEAD, tree vs index, untracked vs /dev/null; turn scope is an immutable snapshot the bridge captures around each phone prompt through a temporary index and object directory)
# + local 3a9c82e (phone diff review view: This turn and Before commit tabs, wrapping reader with one number column and persistent Hide numbers, change navigation, THIS TURN card and Before commit row)
# + local 0d798a2 (browser tests for the diff review at 393 and 320 wide; review overlay at body root above the history dock)
# + local 5b56838 (GET /api/git-status: branch plus staged, unstaged and untracked counts for a live session)
# + local 5290b6c (chat header: project title with buffer ordinal, provider icon, model, mode word, branch with dirty dot; status via dimmed icon and a second load line)
# + local a68ceac (pull-down chat toolbar: git, model, pinned, fork, clone, catalogue; Before commit bar removed; kebab trimmed)
# + local 312049d (canonical model and permission labels in the chat header and toolbar)
# + local 7da5dd6 (mode words and alert set loaded from the rig via /api/mode-words; mode colour keyed on the word)
# + local b43ee79 (scrollable chat toolbar with pin, turn-nav and kill actions; header overflow menu removed)
# + local 00a6da1 (New chat stepper: Home combos with provider icons, Project, Agent, Prompt steps)
# + local d34f21b (New chat stepper review fixes: load order, pin focus, resume edges)
# + local dec7228 (selectable History text; New chat photos with recoverable delivery and one-tap Start; Stop stays busy during command-list updates)
# + local 7f25643 (preset/clone launches return exact recovery buffers; clone retries reopen instead of duplicating; Sonnet 5.5 label)
# + local 6a895db (disabled New chat Start explains missing or unsupported selections)
# + local d5303cc (portable process liveness probe + PATH separator; builds for Windows/NEMESIS)
# + local d3b23c4 (fleet registry ~/fleet/syzygy.json and own machine id; registry present = hub, absent = node)
# + local dbb096f (peer auth: tailnet callers sharing our Tailscale login via whois, behind the X-Acp-Peer header; 403 foreign logins)
# + local 30ed8fa (hub merges every awake peer's session list with machine badges and machines[]; refreshes a stale peer IP from tailscale status)
# + local 887035e (ws proxy: phone sockets relayed as whole frames to the machine that owns the session; bounded peer dial)
# + local 4294c22 (phone UI: machine badge on cards, remote sessions connect through the hub)
# + local 59499a0 (peer auth admits only hubs listed in config.json hubs; lazy self login; short error cache)
# + local 98add8e (refreshPeerIP matches the registry DNS name, prefers online peers)
# + local 0629659 (remote sessions cannot drive the hub's Emacs: no delete/peek on remote cards, in-chat Lisp actions disabled, hub answers 501 for a foreign machine)
# + local 79d9fa7 (tailscale CLI runs one at a time; one whois per peer burst)
# + local b3c0c00 (startup waits up to two minutes for Tailscale before binding; each failed attempt logged; no wait when the CLI is missing)
# + local 6e24e68 (hub forwards a remote chat's /api/kill to the owning machine and relays its answer; phone keeps delete on remote cards; project falls back to the buffer name where no cwd is readable)
# + local 4267ff1 (hub merges every node's statuses into /api/statuses, so remote cards keep busy/permission state; a peer's status poll is no presence heartbeat)
# + local 3c7b824 (hub forwards a remote chat's /api/fork, probe included, to the owning machine; Fork enabled on remote chats; forwardToMachine keeps the caller's query)
# + local 99adf70 (fleet step 3: every machine-scoped route forwards to the owning machine through fleetRoute; projects, history and search merge across machines with fleet=1; Emacs replies travel through a temp file; the phone names the machine on every action, New chat follows the project's machine, History opens and resumes on the entry's machine)
# + local 5f22baf (a Windows transcript path under the home folder is allowed whatever its drive-letter case: History lists on a Windows node)
# + local 6d35c17 (Orrery title cycles Projects, Sessions, Machines; selection persists on reload)
# + local 0d2156e (cached conversation previews, recent-first replay pages, preserved reading anchors and responsive live controls)
# + local bbc7874 (Claude/Codex terminal output, reliable disclosure, MCP details and replay/live tool identity)
# + local 56bd194 (complete readable tool inputs and outputs, safe multiline JSON, syntax colors and source copy)
# + local e630eff (bounded syntax highlighting for identifiable completed tool output)
# + local f4b1cc7 (Emacs code palette, lexical token roles and darker code backgrounds)
# + local db84cdb (allow colon-delimited chat titles in model and kill actions)
# + local 4109ac8 (opaque titled session identities, bounded validation and project-name fallback)
# + local 4719c69 (Stage show/view links hand off to the installed preview app)
# + local b1cdbf8 (New chat attaches photos with the composer plus button); e78f465 documents the control
# + local 3b32a25 (photo plus inside the shared prompt bubble at top left)
# + local 41f295e (open a new conversation immediately with startup progress, retry and draft recovery)
# + local 398ca81 (document stable dev and private prod branches)
ACP_MOBILE_COMMIT="398ca81bf72559842f4431633372442437d60bfd"

# Optional machine-local pin for a reviewed private build. Its commit must
# already be available in the local checkout (or its configured remote).
# Keep private source pins and machine-specific paths out of this public repo.
pins_file="${ACP_PINS_FILE:-$HOME/.config/syzygy/build-pins.json}"
if [[ -f "$pins_file" ]]; then
  ACP_MOBILE_COMMIT="$(python3 - "$pins_file" "$ACP_MOBILE_COMMIT" <<'PY'
import json, re, sys
with open(sys.argv[1]) as source:
    pins = json.load(source)
commit = pins.get("acpMobileCommit", sys.argv[2])
if not isinstance(commit, str) or not re.fullmatch(r"[0-9a-f]{40}", commit):
    raise SystemExit("acpMobileCommit must be a full lowercase Git commit ID")
print(commit)
PY
)"
fi

mkdir -p "$SRC_DIR" "$BIN_DIR"

build() {
  local owner="$1" repo="$2" commit="$3"
  local dir="$SRC_DIR/$repo"
  if [[ ! -d "$dir" ]]; then
    git clone "https://github.com/$owner/$repo.git" "$dir"
  fi
  git -C "$dir" fetch --quiet
  git -C "$dir" checkout --quiet "$commit"
  (cd "$dir" && go build -o "$BIN_DIR/$repo" .)
  echo "built $repo @ $commit -> $BIN_DIR/$repo"
}

build mrx-xo acp-multiplex "$ACP_MULTIPLEX_COMMIT"
build mrx-xo acp-mobile "$ACP_MOBILE_COMMIT"

# The phone's 8090 instance is a launchd job that keeps the old binary in
# memory until relaunched.  Kickstart it when it is loaded (MrX); on boxes
# without the agent this is a no-op.  acp-multiplex needs nothing: each
# agent-shell session spawns its own, so new sessions pick up the build.
if launchctl print "gui/$(id -u)/com.marcosandrade.acp-mobile" >/dev/null 2>&1; then
  launchctl kickstart -k "gui/$(id -u)/com.marcosandrade.acp-mobile"
  echo "restarted com.marcosandrade.acp-mobile"
fi
