#!/usr/bin/python3
"""UserPromptSubmit hook: stop one prompt into a big session whose cache expired.

Claude Code caches the conversation prefix for an hour. A prompt sent after
that rewrites the whole conversation at cache-write price; returning to idle
sessions was 40 percent of all cache writes when this was measured
(2026-12-09). The guard blocks that prompt once and says what it would cost,
so the choice between a fresh conversation and this one is made on purpose.
Sending the prompt again goes through.

Blocks only when all of these hold:
  - the session is one a person is typing into (agent-shell, or `claude` in a
    terminal), never a headless run, which would just end with no output,
  - the last main-thread turn ended at least COLD_CACHE_GUARD_IDLE_MIN minutes
    ago (default 60, the cache lifetime),
  - that turn's context was at least COLD_CACHE_GUARD_MIN_TOKENS (default
    60000),
  - and this turn has not been warned about already.

COLD_CACHE_GUARD=off disables it. Reads the hook's JSON on stdin. Any error
lets the prompt through: a broken guard must never trap a session.
Tests: macos/scripts/tests/cold-cache-guard-hook.test.py
"""
import json
import os
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

STATE_DIR = Path.home() / ".local/state/cold-cache-guard"
TAIL_BYTES = 8 * 1024 * 1024
STALE_SECONDS = 7 * 24 * 3600


def last_turn(transcript_path):
    """Return (timestamp string, context tokens) of the last main-thread turn."""
    with open(transcript_path, "rb") as fh:
        fh.seek(0, os.SEEK_END)
        fh.seek(max(0, fh.tell() - TAIL_BYTES))
        lines = fh.read().decode("utf-8", "replace").splitlines()
    for line in reversed(lines):
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if not isinstance(row, dict) or row.get("type") != "assistant" or row.get("isSidechain"):
            continue
        usage = (row.get("message") or {}).get("usage")
        if not usage or not row.get("timestamp"):
            continue
        tokens = sum(usage.get(k) or 0 for k in (
            "input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
        return row["timestamp"], tokens
    return None


def attended(env):
    """True for a session a person types into, false for a headless run."""
    return bool(env.get("ACP_MULTIPLEX_NAME")) or env.get("CLAUDE_CODE_ENTRYPOINT") == "cli"


def decide(payload, env, now, state_dir=STATE_DIR):
    """Return the reason to block this prompt, or None to let it through."""
    if env.get("COLD_CACHE_GUARD", "").lower() in ("off", "0", "false") or not attended(env):
        return None
    try:
        idle_limit = float(env.get("COLD_CACHE_GUARD_IDLE_MIN", 60))
        min_tokens = int(env.get("COLD_CACHE_GUARD_MIN_TOKENS", 60000))
        found = last_turn(payload["transcript_path"])
        if not found:
            return None
        stamp, tokens = found
        ended = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
        idle = (now - ended).total_seconds() / 60
        if idle < idle_limit or tokens < min_tokens:
            return None
        marker = Path(state_dir) / str(payload["session_id"]).replace("/", "_")
        if marker.exists() and marker.read_text().strip() == stamp:
            return None
        marker.parent.mkdir(parents=True, exist_ok=True)
        for old in marker.parent.iterdir():
            if time.time() - old.stat().st_mtime > STALE_SECONDS:
                old.unlink()
        marker.write_text(stamp)
    except Exception:
        return None
    next_step = ("In agent-shell, press SPC c > (Continue fresh) to open a new "
                 "same-kind agent with an editable, unsent handoff. "
                 if env.get("ACP_MULTIPLEX_NAME") else "Start a fresh conversation. ")
    return (f"cold-cache guard: this conversation sat idle {idle:.0f} min, so its "
            f"cache has expired and this turn would rewrite about {tokens / 1000:.0f}k "
            f"tokens. {next_step}Send the prompt again to continue here.")


def main():
    try:
        payload = json.load(sys.stdin)
    except Exception:
        return 0
    reason = decide(payload, os.environ, datetime.now(timezone.utc))
    if reason:
        print(reason, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
