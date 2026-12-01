#!/bin/bash
# Sync the Org task files with the CalDAV server, outside the main Emacs.
# Run by launchd (com.marx.arca-sync): every few minutes, when a synced Org
# file changes, and when the trigger file is touched (`mr-x/arca-sync-kick').
# It starts a throwaway batch Emacs that runs lisp/arca-sync-helper.el once
# and exits; the helper logs one line per run to sync.log in the directory
# below. Does nothing on a machine that is not the syncing one.
set -u
dir="$HOME/.local/state/arca-sync"
helper="$HOME/.emacs.d/lisp/arca-sync-helper.el"
[ "$(cat "$HOME/.config/machine-id" 2>/dev/null)" = "mrx" ] || exit 0
[ -r "$helper" ] || exit 0
mkdir -p "$dir"

# launchd gives no PATH: name the binaries.
emacs=""
for candidate in /opt/homebrew/opt/emacs-plus@31/bin/emacs /opt/homebrew/bin/emacs; do
  [ -x "$candidate" ] && { emacs="$candidate"; break; }
done
[ -n "$emacs" ] || { echo "$(date '+%F %T') FAILED: no emacs binary" >> "$dir/sync.log"; exit 1; }
limit=()
[ -x /opt/homebrew/bin/timeout ] && limit=(/opt/homebrew/bin/timeout 120)

# What a run is for: the trigger file and the task files, by modification time.
stamp() {
  /usr/bin/stat -f %m "$dir/kick" "$HOME/roaming/notes/arca-tasks.org" \
    "$HOME/roaming/notes/arca-calendar.org" 2>/dev/null | /usr/bin/tr '\n' ' '
}

# A trigger or a save that arrives while a run is under way gets a run of its
# own (launchd does not queue one). A pull the helper applied counts as a
# save, so it is followed by one run that finds nothing to do.
code=0
for _ in 1 2 3; do
  seen="$(stamp)"
  "${limit[@]}" "$emacs" --batch -Q -l "$helper" -f arca-sync-helper-run >/dev/null 2>&1 || code=$?
  [ "$code" = 124 ] && echo "$(date '+%F %T') FAILED: no answer in 120 s" >> "$dir/sync.log"
  [ "$(stamp)" = "$seen" ] && break
done

# Keep the log to its last 2000 lines.
if [ "$(/usr/bin/wc -l < "$dir/sync.log" 2>/dev/null || echo 0)" -gt 4000 ]; then
  /usr/bin/tail -2000 "$dir/sync.log" > "$dir/sync.log.tmp" && /bin/mv "$dir/sync.log.tmp" "$dir/sync.log"
fi
exit "$code"
