# Caveman Codex Implementation Plan

> Execute in this session with focused tests and a final review.

Status: implemented and verified. Owner: macOS agent-shell integration.
Retained during the trial as its verification recipe and transport-comparison
evidence. Operation and recovery are in README; this is not an open backlog.
Goal: route new Claude and Astra sessions through the existing local proxy.
Architecture: provider environment overlays, a Codex executable wrapper, and an
installation-local persistence marker. Tech: Emacs Lisp and POSIX shell.
Spec: ../specs/2026-12-17-caveman-codex-design.md

## Constraints and review focus

- Preserve login, model, effort, unrelated working-tree edits and live sessions.
- Never restart main Emacs. Keep proxy offline, telemetry and cache warming off.
- Verify startup failures, repeat enable/disable, unrelated environment edits,
  and ACP app-server recovery. Do not copy credentials or change CODEX_HOME.

## Test coverage

No Caveman test exists. `config-test-mr-x-agent-shell-functions` checks config
loading, not routing; extend it to cover the startup entry point. Add focused
ERT coverage for provider overlays plus restoration, a failed startup leaving
state unchanged, and persistent opt-in. These are separate failure contracts.
Add one wrapper test for argv forwarding and real executable selection; no
existing wrapper test covers this boundary. Reuse the whole config smoke suite
and its existing tangle synchronization check. A live sandbox probe proves the
external OAuth/ACP/compression/recovery contract unit tests cannot establish.

## Work

- [x] Reproduce routing/restore/persistence gaps with focused tests.
- [x] Add `lisp/caveman-trial.el` and `macos/scripts/codex-caveman`; pass tests.
- [x] Sandbox: fresh Astra, streaming, synthetic tool output and MCP retrieval.
- [x] Wire opt-in startup in `emacs.org`, tangle, run config smoke suite.
- [x] Review, document operations in README, live-enable both in main.
- [x] Verify main settings and commit only owned changes with local handoff.

## Verification evidence

- Baseline config suite: 223/223. Final suite plus focused ERT: 227/227.
  Run `emacs --batch -l ~/.emacs.d/init.el -l ~/.emacs.d/tests/config-tests.el
  -l ~/.emacs.d/tests/caveman-trial-test.el -f ert-run-tests-batch-and-exit`
  with the repository's Emacs 31 binary. Wrapper test: 1/1 via
  `python3 macos/scripts/tests/codex-caveman.test.py`.
- Native provider WebSocket probes preserved authentication and model but
  returned no compression marker. The final HTTP provider kept
  `gpt-6-astra[xhigh]`, compressed a synthetic 300-line log (7242 to 242
  estimated tokens) and retrieved the exact audit line through MCP.
- Codex attribution matters: an unlabeled HTTP prototype logged canceled
  streams despite completed answers. With `x-cave-agent=codex`, the final
  probe logged 10 successful requests, all HTTP 200 and no proxy errors.
  Summed estimated request size: 268339 to 231578. This is synthetic data
  with repeated context, not an everyday savings forecast.
- Main was live-enabled and checked for both provider overlays, one recovery
  MCP, and the opt-in marker. A fresh Emacs process loaded the marker and
  enabled both without restarting main. No existing session was relaunched.
- Read-only review found no substantiated correctness defect. Test protection
  covers routing/restoration, unrelated edits, failed startup and persistence;
  there is no measured performance claim. Forced ACP process-crash recovery
  was not exercised; the wrapper applies to every app-server launch.
- No Stage preview belongs to this configuration change. Existing unrelated
  previews and concurrent dotfiles edits were preserved.
