#!/usr/bin/python3
"""Stop hook: a handoff that tells Marcos to open a page himself is blocked.

The rule is in ~/docs/agents/core.md, "Showing work and opening URLs": work
to look at goes on the stage with `agent-show`. This is the backstop for the
case that started it, a final message ending "open the board" beside a path.

Blocks only when all three hold, so ordinary code talk passes:
  - the final message asks the reader to open or look at something,
  - on a line that names a local .html file or a file:// URL,
  - and the turn ran neither `agent-show` nor `agent-open`.

Reads the hook's JSON on stdin. Any error allows the stop: a broken guard
must never trap a session.
"""
import json
import re
import sys

ASK = re.compile(r"\b(open|view|look at|check out|take a look|see it|visit)\b", re.I)
LOCAL_PAGE = re.compile(r"file://|(?:~|/)[\w./@+-]*\.html?\b|\b[\w.@+-]+\.html?\b", re.I)
SHOWN = re.compile(r"\bagent-(show|open)\b")

REASON = (
    "Your final message asks Marcos to open a local page himself, and this "
    "turn never showed it. Prepare the required preview evidence per "
    "~/src/stage/RUNBOOK.md, Dev-based previews. Run `agent-show <file|folder|url> --manifest <stage.json> --title \"...\"` "
    "(it puts the page on the stage and brings the stage up without taking "
    "focus), then give the stage URL it prints and one to three screenshots "
    "inline. Rule: ~/docs/agents/core.md, \"Showing work and opening URLs\". "
    "If you were only naming a file you edited, reword so it does not read "
    "as an instruction to open it."
)


def blocks(row):
    content = row.get("message", {}).get("content")
    if isinstance(content, str):
        return [{"type": "text", "text": content}]
    return content if isinstance(content, list) else []


def events(row):
    """Reduce one transcript row to (kind, text) pairs.

    Kinds are "user" (a message the person typed), "said" (assistant text)
    and "call" (a tool call's input).  Two transcript shapes are read:
    Claude Code's (`type` user/assistant, `message.content` blocks) and
    Codex's (`type` response_item, with the item in `payload`).
    """
    if row.get("type") == "response_item":
        item = row.get("payload", {})
        kind = item.get("type", "")
        if kind == "message":
            text = "\n".join(part.get("text", "") for part in item.get("content") or []
                             if isinstance(part, dict))
            role = {"user": "user", "assistant": "said"}.get(item.get("role"))
            return [(role, text)] if role else []
        if kind.endswith("_call"):
            return [("call", json.dumps([item.get("input"), item.get("arguments")]))]
        return []
    if row.get("type") == "user":
        kinds = {b.get("type") for b in blocks(row)}
        if row.get("isMeta") or "text" not in kinds or "tool_result" in kinds:
            return []
        return [("user", "")]
    if row.get("type") == "assistant":
        found = []
        for block in blocks(row):
            if block.get("type") == "text":
                found.append(("said", block.get("text", "")))
            elif block.get("type") == "tool_use":
                found.append(("call", json.dumps(block.get("input", {}))))
        return found
    return []


def asks_to_open(message):
    return any(ASK.search(line) and LOCAL_PAGE.search(line) for line in message.splitlines())


def decide(payload, rows):
    """Return a reason to block, or None to allow."""
    if payload.get("stop_hook_active"):
        return None
    turn = []
    for row in rows:
        for event in events(row):
            if event[0] == "user":
                turn = []
            else:
                turn.append(event)
    message = payload.get("last_assistant_message") or ""
    if not message:
        said = [text for kind, text in turn if kind == "said" and text]
        message = said[-1] if said else ""
    if not asks_to_open(message):
        return None
    if any(kind == "call" and SHOWN.search(text) for kind, text in turn):
        return None
    return REASON


def main():
    try:
        payload = json.load(sys.stdin)
        rows = []
        with open(payload["transcript_path"], encoding="utf-8") as handle:
            for line in handle:
                try:
                    rows.append(json.loads(line))
                except ValueError:
                    continue
        reason = decide(payload, rows)
    except Exception:
        return 0
    if reason:
        print(json.dumps({"decision": "block", "reason": reason}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
