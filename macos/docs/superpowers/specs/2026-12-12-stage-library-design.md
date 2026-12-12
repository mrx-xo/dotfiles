# Stage library and memorable identities

Status: implemented and loaded locally; verified in browser and scoped tests.
Owner: agent-stage. Retained as the original library design rationale; current
behavior and operations, including later mobile and attribution work, live in AGENTS.md.

The top-right show picker is the directory of all work put on this machine's
Stage. It combines copied prototypes, live apps and outside links, with search
by title, project, animal and color. Named views appear below their show; older
revisions remain available. Selection survives reload and new submissions do
not take it away. A new-work indicator offers the latest submission explicitly.

Every show and named view receives a persistent color-and-animal code, such as
Amber Cobra. A swatch accompanies the text in the picker, current-view bar and
agent output. Names are unique in the local registry and are not recycled after
deletion. Colors repeat across different animals and are never the only cue.

Agents keep using agent-show. The same source and entry identify a logical show;
an explicit --key can identify one across source moves. A stage.json manifest
can supply key, title and named views with stable ids and relative paths or a
data-stage-section name. Copied HTML sections are discovered for compatibility.
Manifest paths must remain within the show; live views stay on the target origin.
Registration validates before publishing. Revisions preserve old files and
identities; different logical shows remain separate even with identical titles.

There is no automatic deletion for stopped servers or a count threshold.
Stopped live apps retain their entries; the port pool can still reclaim ports.
Explicit deletion remains available with confirmation. State and registration
are serialized across processes so simultaneous agents cannot reuse identities
or overwrite metadata. Existing shows receive identities without moving files.

The picker supports keyboard search, Escape, clear selection, narrow screens,
and deep links to a show/view inside the Stage shell. Existing view controls
continue to work. Publishing repository changes is separate from loading the local runtime.

Operations belong in AGENTS.md, Showing work: the stage. No federation of
different machines or automatic discovery of arbitrary app routes is implied.
