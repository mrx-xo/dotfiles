#!/usr/bin/env bash
# Run the SYZYGY ERT suite headless, without Elpaca or agent-shell.
#   shared/emacs/tests/run-syzygy-tests.sh [--emacs PATH]
# Exits with ERT's status. Works from any cwd (repo root is resolved from $0).
set -euo pipefail
cd "$(dirname "$0")/../../.."
root="$PWD"

emacs=/opt/homebrew/opt/emacs-plus@31/bin/emacs
if [[ "${1:-}" == "--emacs" ]]; then
  emacs="${2:?--emacs needs a path}"
  shift 2
fi

paths=("$root/shared/emacs/lisp/syzygy" "$root/macos/emacs/.emacs.d/lisp" "$root/macos/emacs/.emacs.d/tests")
# The review viewer is its own repository; its park tests skip without it.
diff_haven="${DIFF_HAVEN_DIR:-$HOME/src/diff-haven}"
[[ -d "$diff_haven" ]] && paths+=("$diff_haven" "$diff_haven/test")
[[ -d "$HOME/roaming/projects/agent-recall" ]] && paths+=("$HOME/roaming/projects/agent-recall")

args=()
for d in "${paths[@]}"; do args+=(-L "$d"); done
# Bootstrap (state dir bound to a temp dir) lives in a file: see its Commentary.
args+=(-l "$root/shared/emacs/tests/run-syzygy-tests.el")
while IFS= read -r f; do args+=(-l "$f"); done < <(printf '%s\n' "$root"/shared/emacs/lisp/syzygy/*-test.el | sort)
args+=(-l "$root/macos/emacs/.emacs.d/tests/syzygy-recall-tests.el")

exec timeout 600 "$emacs" --batch -Q "${args[@]}" -f ert-run-tests-batch-and-exit
