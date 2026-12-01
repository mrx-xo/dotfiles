#!/bin/bash
# Dry run of the sync helper against the real server, changing nothing:
# a throwaway HOME holding copies of the Org files and of the sync state,
# every request that would change the server refused, no daemon reachable.
# Prints the helper's log line and whether the copy of each file changed.
#
#   tests/arca-sync-helper-dry-run.sh            use the helper's own state if it exists,
#                                                else the daemon's
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
emacs="${EMACS:-/opt/homebrew/opt/emacs-plus@31/bin/emacs}"
fake="$(mktemp -d /tmp/arca-sync-dry.XXXXXX)"
trap 'rm -rf "$fake"' EXIT

mkdir -p "$fake/roaming/notes" "$fake/.config/org-caldav" "$fake/.local/state"
cp ~/roaming/notes/arca-tasks.org ~/roaming/notes/arca-calendar.org "$fake/roaming/notes/"
cp ~/.config/org-caldav/url "$fake/.config/org-caldav/url"
echo mrx > "$fake/.config/machine-id"
ln -s "$here" "$fake/.emacs.d"
for f in .authinfo .authinfo.gpg .netrc; do [ -e "$HOME/$f" ] && ln -s "$HOME/$f" "$fake/$f"; done
if [ -d ~/.local/state/arca-sync/state ]; then
  # The helper's state names its work copies by absolute path: rewrite them.
  mkdir -p "$fake/.local/state/arca-sync/state"
  for s in ~/.local/state/arca-sync/state/org-caldav-*.el; do
    [ -e "$s" ] && sed "s|$HOME/|$fake/|g" "$s" > "$fake/.local/state/arca-sync/state/$(basename "$s")"
  done
fi
before="$(md5 -q "$fake/roaming/notes/arca-tasks.org")"

cat > "$fake/refuse-writes.el" <<'ELISP'
(setq arca-sync-helper-emacsclient "/usr/bin/false")
(with-eval-after-load 'org-caldav
  (define-advice org-caldav-url-retrieve-synchronously (:before (_url &optional method &rest _) dry-run)
    (when (member method '("PUT" "DELETE" "POST" "MKCALENDAR" "PROPPATCH" "MOVE"))
      (error "dry run: refused %s" method)))
  (define-advice org-caldav-url-dav-delete-file (:override (&rest _) dry-run) (error "dry run: refused delete"))
  (define-advice org-caldav-save-resource (:override (&rest _) dry-run) (error "dry run: refused save")))
ELISP

HOME="$fake" "$emacs" --batch -Q -l "$here/lisp/arca-sync-helper.el" -l "$fake/refuse-writes.el" \
  -f arca-sync-helper-run >/dev/null 2>&1 && code=0 || code=$?
echo "exit: $code"
tail -1 "$fake/.local/state/arca-sync/sync.log" | cut -c21-
[ "$before" = "$(md5 -q "$fake/roaming/notes/arca-tasks.org")" ] && echo "tasks copy: unchanged" || echo "tasks copy: changed"
