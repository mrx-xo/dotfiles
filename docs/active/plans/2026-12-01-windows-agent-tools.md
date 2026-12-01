# Windows agent tools installation

Status: active. Owner: Windows agent tooling. Scope: restore the personal
skills and review/secret guard dependencies already required by shared rules.

The user approved bringing Windows up to date with the inspected source setup.
Use the existing private skills repository, the unchanged agent-pr source,
and the existing Bash guard policies. Add only Windows launch/normalization
and configuration wiring. Preserve unrelated work, credentials, plugins,
running Emacs, and generated AGENTS.md. Work inline on dotfiles main, as its
repository instructions require.

## Implementation

1. Clone the committed private skills source through the reachable source
   machine. Keep the canonical forge remote and a source-machine fetch remote.
   Link each personal skill into Claude and Codex using Windows junctions.
2. Reuse installed uv-managed Python, Git Bash, and Scoop jq. Add an
   agent-pr launcher and a Windows guard adapter in windows/scripts.
   The adapter runs existing policies, normalizes PowerShell reads and
   executable names, and emits explicit JSON denials instead of relying on
   Windows shell exit-code propagation. Never print the inspected command.
3. Add a repeatable standalone installer, leaving the already-dirty bootstrap
   untouched. Back up changed configuration, merge guard entries, preserve
   existing plugins/hooks, install command launchers, and add their user PATH.
   Obtain hook IDs/hashes from the installed Codex app-server before trusting.
4. Verify discovery, idempotence, skill hashes, helper commands, guard behavior,
   and a live harmless denial. Update the owning windows/README.md runbook.

## Test coverage

- Reuse macos/scripts/tests/pr-guard-hook.test.sh (32 cases) and
  secret-guard-hook.test.sh (56 cases) for existing policy behavior.
- Reuse macos/scripts/tests/agent-pr.test.py for handoff/body/route behavior;
  make only its path expectation platform-neutral if needed.
- New Windows adapter tests belong beside Windows scripts: the closest cases
  are the Bash guard tables, but tool aliases, native PowerShell reads,
  Windows paths, and JSON output are distinct transport behavior that those
  shell suites cannot exercise. Cover allow/deny without real secrets or PRs.
- Installation needs actual before/after configuration and second-run checks,
  not duplicate tests that mirror its implementation.

## Review focus

Do not silently fail open when Bash/jq is unavailable. Do not replace user
configuration, copy Mac credentials, or install Mac-only service integrations.
Hooks are safeguards against common mistakes, not a complete shell sandbox.
Verify the exact CLI's trust/discovery; distinguish that from this existing
conversation's ability to reload hooks.
