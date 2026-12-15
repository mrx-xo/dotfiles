# Stage preview lifecycle

Status: implemented and verified; decisions transferred to the Stage runbook.
Owner: Stage, `AGENTS.md` section Showing work: the stage.

Stage is a temporary workbench for sketches and previews. A preview should
survive its publishing conversation, then retire when its purpose is fulfilled.
The user approved independent process ownership plus Stage start/restart controls
and contextual retirement after verified dev integration or production deployment.

## Approach

Use per-preview launchd jobs, registered by the local CLI with argv, working
directory and local URL. Stage controls those jobs by recorded identity; it
never adopts a process found at a port. Existing URLs remain unmanaged.
Extending Claude timeouts would leave lifetime coupled to an agent; detached
shell jobs would give weaker ownership and recovery. No model runs inside Stage.

A manifest lifecycle records purpose, feature/PR reference, retire_after
(`dev`, `production`, `superseded`, `manual`) and `retain`. Agents report a
verified milestone for an exact show group. Stage checks the condition before
retiring all its revisions. Keep a retirement receipt with evidence. Never
infer completion from age, offline status, a merge, or unrelated deployment.

Managed runtimes are shared only by revisions with an identical recipe in the
same group. Removing one revision preserves a referenced runtime; removing its
last reference stops and removes only its launchd job and Stage-owned state.
Never delete arbitrary source trees/worktrees. Agents remove their own disposable
source separately after checking ownership and other active uses.

UI: accessible start/restart icons on managed show rows and a start action on a
stopped selected preview. Show immediate busy feedback, deduplicate presses,
show success/failure. Display lifecycle purpose/condition in show information.
Do not expose arbitrary command execution through HTTP. Protected personal dev
ports and Stage's own ports cannot be managed. Port conflicts fail without kills.

## Verification

Existing registry, proxy, deletion, origin and browser suites stay green. New
coverage proves recipe validation, ownership, revision sharing, retirement
conditions/retention, failure preservation, HTTP controls and UI repeat presses.
A real disposable launchd server must survive its launcher exiting, restart from
Stage, and disappear after retirement while an unrelated listener stays alive.
