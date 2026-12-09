# Shared Markdown preview style

`gruvbox-markdown.css` is the canonical portable Markdown stylesheet. Consumers
should import it directly, or generate a selector-scoped copy without rewriting
its declarations. Do not maintain an independent approximation of its palette.

Its reference is the Emacs preview in
`macos/emacs/.emacs.d/etc/markdown-gruvbox-claude.css`, combined with the
`github_css/dark.css` and `highlight_css/gruvbox-dark-medium.css` assets from
markdown-xwidget. The actual export adds the `markdown-body` class to the body.
Emacs continues to load that existing stack; adopting the shared portable file
in another application does not change the Emacs configuration.

The portable stylesheet provides the Gruvbox palette, heading hierarchy,
inline/fenced code, blockquotes, lists, tables, emphasis, images and Highlight.js
token colors. Token colors and heading spacing were reconciled against the
actual Emacs assets; the earlier portable token approximation was retired.

The portable base is controlled by `--md-font-size` (16px by default), rather
than Emacs's blanket 24px descendant reset. Application-specific size, viewport
padding and scroll behavior belong in a small adapter documented by that app.
Consumers must record other deliberate differences instead of calling a port
identical. Font fallbacks depend on the device.

This portable theme currently specifies monospace throughout. A rendered
comparison exposed that the original Emacs body font inherits as serif. Treat
that as a known difference; do not infer font parity from the word "Gruvbox".
An explicit typography decision is needed before changing either behavior.

Occult records its adoption and allowed adaptations in its root `DESIGN.md`.
Its importer keeps a byte-for-byte snapshot and a generated selector-scoped
stylesheet; its check command detects drift. No Emacs runtime is required by
the application consuming that snapshot.

To change shared styling: edit this stylesheet, compare a real Markdown document
with a fresh Emacs-generated preview, update this contract for intentional
differences, then reimport in consumers. For fonts, compare computed stacks and
visible glyphs; for code, use named-language examples with strings, attributes,
keywords and numbers. Screenshots and computed-style evidence complement each
other.
