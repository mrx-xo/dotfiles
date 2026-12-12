# Stage Library Implementation Plan

> Execute inline using the executing-plans workflow; the user approved the
> directory approach and added animal/color identities.

**Goal:** one searchable Stage directory with stable identities and named views.
**Architecture:** preserve immutable show snapshots and add logical grouping,
validated views and a locked identity registry. Replace split navigation with
one picker; encode selection in the URL. Retain the current proxy/security seam.
**Tech stack:** Python standard library, HTML/CSS/JavaScript, unittest.
**Spec:** ../specs/2026-12-12-stage-library-design.md

**Status:** implemented and loaded locally. Retained as the initial library
test and acceptance record; durable operations and subsequent behavior live
in AGENTS.md. Physical-phone acceptance is not verified.

## Constraints and review focus

Preserve existing shows and unrelated edits. No Emacs restart, new dependencies,
secrets or machine facts in this public repository. Validate path traversal,
concurrent registration, old metadata migration, stopped apps, keyboard focus,
and direct links after refresh. Agent updates must not replace selected work.

## Test coverage

- Extend folder-copy and newest-show tests for registry metadata and compatibility.
- Replace old pruning and stopped-removal expectations with retained-show behavior;
  keep explicit removal, proxy and security tests intact.
- New manifest/revision test: nearest folder-copy case checks assets, not stable
  logical views or revisions; separate case isolates that contract.
- New malformed-manifest case: nearest traversal test protects HTTP file reads;
  validation before publication is a separate write-side failure.
- New concurrent identity case: nearest newest-show case is sequential; race safety
  needs simultaneous callers and reload validation.
- Browser acceptance: all stored entries searchable by alias/project/title; choose
  a child view, refresh, navigate Back, register new work, retain the selection;
  verify desktop/mobile and safe rendering. No existing browser harness for Stage.

## Tasks

- [x] Extend retention tests and add registry/manifest tests; observe failures.
- [x] Implement locked metadata registration, identities, grouping, validated views
  and CLI output/deep links. Reuse proxy/security coverage.
- [x] Replace split menus with searchable project/show/view/revision navigation;
  preserve lifted controls, URL selection and user-selected work.
- [x] Run full scoped suite and browser acceptance on isolated state before loading
  the real Stage. Update agent instructions, preserve rollback source/state, reload
  only the Stage service, smoke-test real history, and report remaining limits.

## Initial library verification and review record

The complete scoped Python suite passes (20 tests), including retained history,
manifest validation, stable view identity, concurrent threads/processes and the
existing HTTP/proxy/security cases. Python compilation, JavaScript syntax and
scoped whitespace checks pass. Browser checks cover child selection and reload,
return to all sections, named local and external paths, search, focus, desktop
and 393-pixel mobile layout, and new arrivals preserving selected work.

The real Stage retained all 13 snapshots, grouped into 9 shows. Its state and
previous source were backed up before restarting only the Stage service.
Canonical agent instructions now require the actual assigned code and deep link.

A time-limited read-only review did not finish. Its reproduced issues with
external view links and parent selection were fixed and checked in the browser;
this is not a completed independent review verdict. Live routes and dynamic
screens still require a manifest; arbitrary application routes are not inferred.

## Subsequent Stage changes

The delivered Stage also includes single-tab reuse, isolated headless verification,
expanded animal/color identities, library disclosure controls, mobile previews
with separate agent notes, whole-show deletion and publisher attribution. Fresh
verification before commit passed 54 cases across the Stage, workspace, tab
launcher, headless launcher, MCP routing and browser suites. Browser tests cover
phone-size rendering; physical-iPhone touch behavior remains unverified.
