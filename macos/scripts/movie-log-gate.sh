#!/bin/zsh
# movie-log-gate.sh — forced command for Casa's movie-log SSH key.
#
# Casa's "Log a movie" screen (home-lab repo, services/casa/casa/movie_log.py)
# sshes in with a dedicated key whose authorized_keys entry pins command= to
# this gate. The verb is the ssh command; the request is JSON on stdin. The
# gate passes only three verbs, writes stdin to a private temp file and asks
# the running Emacs daemon to answer with `trakt-sync-remote' (lisp/trakt-sync.el),
# which writes its JSON answer to a second file printed here. Nothing from the
# request reaches the shell or the elisp reader: Emacs is given two file paths
# this script made.
#
#   search     {"query": "sinners"}
#   watchlist  {}
#   watched    {}
#   status     {"trakt": id, "tmdb": id, "date": "YYYY-MM-DD"}
#   log        {"movie": {...Trakt candidate...}, "date": "YYYY-MM-DD", "dry": false}
set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

log_dir="$HOME/.local/state/movie-log"
mkdir -p "$log_dir"
verb="${SSH_ORIGINAL_COMMAND:-}"
echo "$(date '+%F %T') gate: '$verb'" >> "$log_dir/gate.log"

case "$verb" in
  search|watchlist|watched|status|log) ;;
  *)
    echo '{"error": "refused"}'
    echo "movie-log-gate: refused: '$verb'" >&2
    exit 1
    ;;
esac

work=$(mktemp -d "${TMPDIR:-/tmp}/movie-log.XXXXXX") || exit 1
chmod 700 "$work"
trap 'rm -rf "$work"' EXIT
# 64 KB is far more than any request; a larger one is cut and fails to parse.
head -c 65536 > "$work/in.json"

# The daemon's socket is in the per-user temp dir, which an ssh session's
# TMPDIR need not point at.
socket="$(getconf DARWIN_USER_TEMP_DIR)emacs$(id -u)/server"
if ! emacsclient --socket-name="$socket" --eval \
    "(progn (require (quote trakt-sync)) (trakt-sync-remote \"$verb\" \"$work/in.json\" \"$work/out.json\"))" >/dev/null 2>"$work/err"; then
  echo "$(date '+%F %T') gate: emacs failed: $(head -c 300 "$work/err")" >> "$log_dir/gate.log"
  echo '{"error": "emacs did not answer"}'
  exit 2
fi
cat "$work/out.json"
