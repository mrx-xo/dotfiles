#!/bin/bash
# Drive the configured iPad's Sidecar session through the running Hammerspoon
# controller. connect/disconnect wait for the task to settle (the Lua side is
# asynchronous) so callers such as monitor-mode.sh get a real exit status.
#   SIDECAR_WAIT  seconds to wait for a connect/disconnect to settle (default 30)
#   HS_BIN        the hs CLI (tests stub it)
set -euo pipefail
HS="${HS_BIN:-/opt/homebrew/bin/hs}"
WAIT="${SIDECAR_WAIT:-30}"

hs_eval() {
  # stdin closed: hs reads it when it is not a terminal and waits for it to
  # end, so a caller holding a pipe open (ssh without a tty, an agent's
  # shell) hung every verb here, and monitor-mode.sh status with it.
  "$HS" -c "if not sidecar then error('Sidecar is not configured in Hammerspoon') end; $1" </dev/null
}

settle() {  # poll lastResult until the task finishes; exit 1 with its text on failure
  local i r
  for ((i = 0; i < WAIT; i++)); do
    r=$(hs_eval 'print(sidecar.lastResult)')
    case "$r" in
      connecting|disconnecting|"waking iPad") sleep 1 ;;
      connected|disconnected|"already connected"|"not connected") echo "$r"; return 0 ;;
      *) echo "$r"; return 1 ;;
    esac
  done
  echo "Sidecar helper did not settle in ${WAIT}s"
  return 1
}

case "${1:-connect}" in
  connect|disconnect)
    hs_eval "print(sidecar:$1())" >/dev/null
    settle
    ;;
  hold|release)
    hs_eval "sidecar:$1(); print(sidecar:status())"
    ;;
  remote)
    hs_eval 'local ok, message = sidecar:remote(); if not ok then error(message) end; print(message)'
    ;;
  status)
    hs_eval 'print(sidecar:status())'
    ;;
  *) printf 'Usage: sidecar [connect|disconnect|remote|hold|release|status]\n' >&2; exit 2 ;;
esac
