# Project dashboard: dev server key

Status: approved 2026-12-04. Scope: `macos/emacs/.emacs.d/lisp/project-dashboard/`.
Owner: project-dashboard.

## Intent

Start a project's dev server (first: Casa) from its project dashboard with one
key, and see at a glance whether it is running.

## Design

- `project-dashboard-dev-servers`: alist PROJECT-NAME -> plist
  `(:port N :variants (("Label" . "command") ...))`. Casa ships with
  Casa, Casa + Bills (`--bills`), Backend only (`--no-vite`), Away (`--away`).
- `x` (chosen by Marcos; `s` is evil-snipe and stays):
  - stopped: `completing-read` picker over variants (skipped when only one),
    then runs the command in a vterm named `*<project>-dev*`.
  - running: switches to that vterm; never starts a second copy.
- Must be a vterm, not `start-process`: `~/casa/services/casa/dev.sh` treats a
  caller without a TTY as an agent and moves it to agent ports / refuses
  `--bills`.
- Running = something listening on `:port` (lsof). The header's branch line
  shows `● 5173` (green) or `○ dev off` (dim) after the branch (Marcos wanted
  it near the title, not in the legend); updates on the existing 5 s
  auto-refresh. The legend shows a plain `[x]Dev`. Both only for configured
  projects.

## Approaches considered

- vterm (picked): real TTY, logs, Ctrl-C to stop.
- background `start-process`: rejected, lands on agent ports.
- compile-mode buffer: no TTY, same problem.

## Non-goals

Stopping from the dashboard, multiple simultaneous copies, agent-port copies.
