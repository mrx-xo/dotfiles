#!/usr/bin/env bash
# Wire every installed CLI agent to the shared global instructions in ~/docs/agents/.
#
# The canon is two files, agent-agnostic and versioned in the private docs repo:
#   core.md          every agent, every role
#   orchestrator.md  session drivers and delegators only
#
# Claude and OpenCode resolve a real file pointer, so they reference the canon
# directly. Codex and Gemini resolve no import syntax in any form (verified
# 2026-09-07 with a control-and-canary test), so they get a copy of stub.md,
# which inlines the four hard rules and tells the agent to read the canon.
#
# Codex is the declared backup orchestrator (2026-09-08), so it also gets the
# harness pieces Claude has and the canon assumes: the secret-guard PreToolUse
# hook (Codex speaks the same wire format, from ~/.codex/hooks.json) and the
# org-mcp server. Codex silently skips a user hook until its hash is recorded
# under [hooks.state] in config.toml; the hash is not a file digest, so this
# script asks `codex app-server` (hooks/list) for it. chrome-devtools,
# task-master and ask-user need no wiring here: agent-shell injects them into
# every ACP session, Codex included.
#
# Idempotent: safe to re-run. Run it on every machine after cloning the docs
# repo; the agent config files are per-machine and are not synced.

set -euo pipefail

AGENTS_DIR="$HOME/docs/agents"

if [ ! -f "$AGENTS_DIR/core.md" ]; then
    echo "wire-agent-instructions: $AGENTS_DIR/core.md not found - clone mr-x/docs first" >&2
    exit 1
fi

# Claude Code: real file with @ imports (tilde form verified working).
mkdir -p "$HOME/.claude"
if [ -L "$HOME/.claude/CLAUDE.md" ]; then
    rm "$HOME/.claude/CLAUDE.md"   # drop the pre-2026-09-07 symlink
fi
cat > "$HOME/.claude/CLAUDE.md" <<'EOF'
# Global agent instructions

The rules live in `~/docs/agents/`, shared by every agent on this machine and
versioned in the private `mr-x/docs` repo. This file only points at them.

Edit the canon, never this file. If a rule ends up written here, it has been
duplicated and will drift.

@~/docs/agents/core.md
@~/docs/agents/orchestrator.md
EOF

# Claude Code guard hooks (PreToolUse): secrets, and PRs only through agent-pr.
python3 - "$HOME/.claude/settings.json" "$HOME/.dotfiles/macos/scripts" claude <<'EOF'
import json, sys, os

path, scripts, kind = sys.argv[1], sys.argv[2], sys.argv[3]
# (guard script, matcher): secrets for Bash and Read; PRs through agent-pr.
guards = [("secret-guard-hook.sh", "Bash|Read"), ("pr-guard-hook.sh", "Bash")]
label = path.replace(os.path.expanduser("~"), "~")
config = {}
if os.path.exists(path):
    with open(path) as fh:
        config = json.load(fh)
groups = config.setdefault("hooks", {}).setdefault("PreToolUse", [])
changed = False
for name, matcher in guards:
    guard = os.path.join(scripts, name)
    if any(h.get("command") == guard for g in groups for h in g.get("hooks", [])):
        print(f"already wired: {label} ({name})")
        continue
    hook = {"type": "command", "command": guard}
    if kind == "codex":
        hook["timeout"] = 10
    groups.append({"matcher": matcher, "hooks": [hook]})
    changed = True
    print(f"wired: {label} ({name})")
if changed:
    with open(path, "w") as fh:
        json.dump(config, fh, indent=2)
        fh.write("\n")
EOF

# Claude Code Stop hook: a handoff that says "open this page" without having
# shown it is sent back to run agent-show (see show-guard-hook.py).
python3 - "$HOME/.claude/settings.json" "$HOME/.dotfiles/macos/scripts/show-guard-hook.py" <<'EOF'
import json, sys, os

path, guard = sys.argv[1], sys.argv[2]
config = {}
if os.path.exists(path):
    with open(path) as fh:
        config = json.load(fh)
groups = config.setdefault("hooks", {}).setdefault("Stop", [])
if any(h.get("command") == guard for g in groups for h in g.get("hooks", [])):
    print("already wired: ~/.claude/settings.json (show-guard-hook.py)")
else:
    groups.append({"hooks": [{"type": "command", "command": guard, "timeout": 10}]})
    with open(path, "w") as fh:
        json.dump(config, fh, indent=2)
        fh.write("\n")
    print("wired: ~/.claude/settings.json (show-guard-hook.py)")
EOF

# Claude Code UserPromptSubmit hook: a prompt into a big session whose cache
# has expired is stopped once, with its cost (see cold-cache-guard-hook.py).
python3 - "$HOME/.claude/settings.json" "$HOME/.dotfiles/macos/scripts/cold-cache-guard-hook.py" <<'EOF'
import json, sys, os

path, guard = sys.argv[1], sys.argv[2]
config = {}
if os.path.exists(path):
    with open(path) as fh:
        config = json.load(fh)
groups = config.setdefault("hooks", {}).setdefault("UserPromptSubmit", [])
if any(h.get("command") == guard for g in groups for h in g.get("hooks", [])):
    print("already wired: ~/.claude/settings.json (cold-cache-guard-hook.py)")
else:
    groups.append({"hooks": [{"type": "command", "command": guard, "timeout": 10}]})
    with open(path, "w") as fh:
        json.dump(config, fh, indent=2)
        fh.write("\n")
    print("wired: ~/.claude/settings.json (cold-cache-guard-hook.py)")
EOF
echo "wired: ~/.claude/CLAUDE.md (pointer)"

# Codex and Gemini: no import support, so copy the stub into place.
for slot in "$HOME/.codex/AGENTS.md" "$HOME/.gemini/GEMINI.md"; do
    if [ -d "$(dirname "$slot")" ]; then
        cp "$AGENTS_DIR/stub.md" "$slot"
        echo "wired: $slot (copy of stub.md)"
    else
        echo "skipped: $slot (agent not installed)"
    fi
done

# OpenCode: instructions array, core only. Workers do not need orchestrator.md,
# and the smaller local models degrade when the context is padded with rules
# that do not apply to a one-shot mechanical task.
OPENCODE_CONFIG="$HOME/.config/opencode/opencode.json"
if [ -f "$OPENCODE_CONFIG" ]; then
    python3 - "$OPENCODE_CONFIG" <<'EOF'
import json, sys

path = sys.argv[1]
with open(path) as fh:
    config = json.load(fh)

wanted = ["~/docs/agents/core.md"]
if config.get("instructions") != wanted:
    config["instructions"] = wanted
    with open(path, "w") as fh:
        json.dump(config, fh, indent=2)
    print("wired: ~/.config/opencode/opencode.json (instructions)")
else:
    print("already wired: ~/.config/opencode/opencode.json")
EOF
else
    echo "skipped: $OPENCODE_CONFIG (agent not installed)"
fi

# Codex harness: guard hook (trusted) + org-mcp.
CODEX_HOME="$HOME/.codex"
if [ -d "$CODEX_HOME" ] && command -v codex >/dev/null 2>&1; then
    HOOKS_JSON="$CODEX_HOME/hooks.json"
    # A fresh Codex login has no config.toml; both TOML edits below need one.
    touch "$CODEX_HOME/config.toml"
    python3 - "$HOOKS_JSON" "$HOME/.dotfiles/macos/scripts" codex <<'EOF'
import json, sys, os

path, scripts, kind = sys.argv[1], sys.argv[2], sys.argv[3]
# (guard script, matcher): secrets for Bash and Read; PRs through agent-pr.
guards = [("secret-guard-hook.sh", "Bash|Read"), ("pr-guard-hook.sh", "Bash")]
label = path.replace(os.path.expanduser("~"), "~")
config = {}
if os.path.exists(path):
    with open(path) as fh:
        config = json.load(fh)
groups = config.setdefault("hooks", {}).setdefault("PreToolUse", [])
changed = False
for name, matcher in guards:
    guard = os.path.join(scripts, name)
    if any(h.get("command") == guard for g in groups for h in g.get("hooks", [])):
        print(f"already wired: {label} ({name})")
        continue
    hook = {"type": "command", "command": guard}
    if kind == "codex":
        hook["timeout"] = 10
    groups.append({"matcher": matcher, "hooks": [hook]})
    changed = True
    print(f"wired: {label} ({name})")
# Stop: a handoff that says "open this page" without having shown it.
show_guard = os.path.join(scripts, "show-guard-hook.py")
stops = config["hooks"].setdefault("Stop", [])
if any(h.get("command") == show_guard for g in stops for h in g.get("hooks", [])):
    print(f"already wired: {label} (show-guard-hook.py)")
else:
    stops.append({"hooks": [{"type": "command", "command": show_guard, "timeout": 10}]})
    changed = True
    print(f"wired: {label} (show-guard-hook.py)")
if changed:
    with open(path, "w") as fh:
        json.dump(config, fh, indent=2)
        fh.write("\n")
EOF

    # Trust it: ask the app-server for the hook's key + current hash, then
    # record them under [hooks.state]. Untrusted hooks are skipped silently.
    HOOK_INFO=$( (printf '%s\n' \
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"wire-agent-instructions","version":"0"}}}' \
        '{"jsonrpc":"2.0","method":"initialized"}' \
        '{"jsonrpc":"2.0","id":2,"method":"hooks/list","params":{}}'; sleep 6) \
        | timeout 30 codex app-server 2>/dev/null \
        | python3 -c '
import sys, json
for line in sys.stdin:
    line = line.strip()
    if not line.startswith("{"):
        continue
    d = json.loads(line)
    if d.get("id") != 2:
        continue
    for cwd in d["result"]["data"]:
        for h in cwd["hooks"]:
            if h["source"] == "user" and h["command"].endswith(("guard-hook.sh", "guard-hook.py")):
                print(h["key"], h["currentHash"], h["trustStatus"])
    sys.exit(0)
' )
    if [ -z "$HOOK_INFO" ]; then
        echo "warning: codex app-server did not list the guard hooks; trust not recorded" >&2
    fi
    printf '%s\n' "$HOOK_INFO" | while read -r HOOK_KEY HOOK_HASH HOOK_STATUS; do
        [ -n "$HOOK_KEY" ] || continue
        python3 - "$CODEX_HOME/config.toml" "$HOOK_KEY" "$HOOK_HASH" "$HOOK_STATUS" <<'EOF'
import sys, re

path, key, digest, status = sys.argv[1:5]
with open(path) as fh:
    s = fh.read()
block = f'[hooks.state."{key}"]\ntrusted_hash = "{digest}"\nenabled = true\n'
pat = re.compile(r'\[hooks\.state\."' + re.escape(key) + r'"\]\n(?:[^\[\n][^\n]*\n|\n)*')
m = pat.search(s)
if m and m.group(0).strip() == block.strip():
    print(f"already trusted: ~/.codex/hooks.json {key}")
    sys.exit(0)
if m:
    s = s[:m.start()] + block + "\n" + s[m.end():]
elif "[hooks.state]\n" in s:
    i = s.index("[hooks.state]\n") + len("[hooks.state]\n")
    s = s[:i] + "\n" + block + s[i:]
else:
    s = s.rstrip("\n") + "\n\n[hooks.state]\n\n" + block
with open(path, "w") as fh:
    fh.write(s)
print(f"trusted: ~/.codex/hooks.json {key} (was {status})")
EOF
    done

    # org-mcp: milestones, todos, notes. Lives in ~/roaming (Syncthing), so the
    # path is the same on every Mac that has a roaming clone.
    ORG_MCP="$HOME/roaming/projects/MCP servers/org-mcp/dist/index.js"
    if [ -f "$ORG_MCP" ]; then
        if codex mcp get org-mcp >/dev/null 2>&1; then
            echo "already wired: codex mcp org-mcp"
        else
            codex mcp add org-mcp -- node "$ORG_MCP" >/dev/null
            echo "wired: codex mcp org-mcp"
        fi
        # "approve" = no per-call prompt, matching how Claude calls it in
        # agent-shell. Also what lets a headless `codex exec` reach it at all.
        python3 - "$CODEX_HOME/config.toml" <<'EOF'
import sys, re
path = sys.argv[1]
with open(path) as fh:
    s = fh.read()
m = re.search(r'\[mcp_servers\.org-mcp\]\n', s)
if not m:
    sys.exit(0)
end = s.find("\n[", m.end())
blk = s[m.end():end] if end > 0 else s[m.end():]
if "default_tools_approval_mode" in blk:
    sys.exit(0)
new = blk.rstrip("\n") + '\ndefault_tools_approval_mode = "approve"\n'
s = s[:m.end()] + new + (s[end:] if end > 0 else "")
with open(path, "w") as fh:
    fh.write(s)
print("wired: codex org-mcp default_tools_approval_mode=approve")
EOF
    else
        echo "skipped: codex org-mcp ($ORG_MCP not found)"
    fi
else
    echo "skipped: codex harness (codex not installed)"
fi
