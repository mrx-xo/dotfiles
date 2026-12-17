# Caveman for Claude and Codex

Status: implemented and verified. Owner: macOS agent-shell integration.
Retained as the current trial's routing and rollback design; operation is in
the repository README, "Caveman compression in agent-shell".

Extend the existing local Caveman trial to new Claude and Codex/Astra
agent-shell sessions. Keep existing authentication, model selection and effort;
do not modify terminal Codex configuration or restart the main Emacs daemon.
The existing pinned local proxy and retrieval MCP serve both providers.

Claude keeps its current Anthropic route. Codex uses a process-local Caveman
provider with ChatGPT authentication and HTTP Responses streaming. Native
WebSocket probes connected but did not compress tool output. A small executable
selected through `CODEX_PATH` adds provider overrides before forwarding all
original arguments to the existing Codex binary. It labels requests as Codex
for stream handling and statistics; it does not override model or effort.
This also applies when ACP restarts its app-server process.

Keep the existing `caveman-trial-*` commands. Enabling registers recovery once
and saves only the environment keys it owns. Disabling restores those keys
without erasing unrelated edits. An installation-local marker remembers the
choice across daemon restarts; startup does nothing on machines without it.
Missing dependencies or a failed proxy startup must leave routing unchanged.

Acceptance: focused toggle/rollback tests pass; a fresh sandbox Astra session
authenticates, streams, runs a synthetic read-only tool, and retrieves original
compressed output; proxy statistics establish actual compression. Then enable
main by live evaluation and verify both provider environments. Existing running
sessions remain on their original route. Durable operations belong in README.
