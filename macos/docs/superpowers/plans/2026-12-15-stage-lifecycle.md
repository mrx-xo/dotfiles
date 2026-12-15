# Stage lifecycle implementation plan

Status: completed and deployed; retiring into Git history. Owner: Stage.
Goal: independently owned previews with explicit contextual retirement.
Spec: ../specs/2026-12-15-stage-lifecycle-design.md
Architecture: Python launchd helper; CLI-only recipe registration; existing
Stage HTTP API/UI for controls; agent instructions for verified milestones.

## Constraints and review focus

Preserve pre-existing edits. Never touch Emacs or personal dev ports 5173/8774.
No arbitrary commands over HTTP; reject cross-origin actions. Do not infer
ownership from a listener. Fail closed on cleanup failure. Retention wins over
milestones. Source code is never recursively deleted by Stage. An old revision
must not retire a newer retained revision. Concurrent controls must serialize.

## Test coverage

Reuse `test_requests_under_an_unknown_host_or_origin_are_refused`, registry and
proxy tests. Extend manifest validation for malformed lifecycle/recipes. Closest
deletion case is `test_remove_whole_show_includes_all_revisions_and_preserves_other_groups`:
new lifecycle tests separately cover conditions, retained groups and launchd
ownership because these are new, independently diagnosable contracts. No existing
test covers launchd; add a focused suite with mocked launchctl plus a disposable
real smoke check. Existing library DOM test covers disclosures/navigation; add
a separate browser case for asynchronous process control, double press and errors.

## Tasks

- [x] Backend: add `agent_stage_runtime.py`, lifecycle/recipe manifest validation,
  JSON listing, serialized start/restart/stop operations, group retirement CLI
  with event and evidence, receipts, last-reference cleanup and API controls.
  Reproduce gaps then run Python suites.
- [x] UI: consume `runtime_status` and lifecycle metadata, add accessible controls
  with deduplicated requests and immediate feedback, reload preview on success.
  Reproduce gap then run browser suites including mobile view.
- [x] Instructions/runbook: require purpose and retirement condition at handoff;
  check exact groups after verified integration/deployment; preserve shared dev.
- [x] Review targeted diff, run disposable launchd end-to-end check, apply Stage
  service reload only, verify installed API and UI, retire this task's fixture.

## Execution notes

Ruling: use the shared main checkout as its AGENTS.md explicitly directs, with
baseline copies and narrowly scoped edits; no branch switching or mixed commits.
The conversational design was approved; developer instructions require proceeding
without another approval gate. No new platform or product choices are pending.

Verification: 27 existing Python tests, 7 lifecycle tests and 4 browser tests passed.
Real launchd smoke passed launcher-exit survival, restart and isolated retirement.
Installed UI play/restart passed; Crimson Pufferfish was retired with production
evidence, its owned process/state and source were removed, 14 prior shows preserved.
Independent review found a launchd scheduling race; regression reproduced it and
bounded startup grace fixed it. No other important findings or deferred minors.
Canonical behavior, recovery and rollback are in AGENTS.md; agent completion
instructions are in ~/docs/agents/core.md and orchestrator.md.
