# Recorded link behavior

How Obsidian 1.16.2 resolved wiki links in small synthetic notes, recorded
through its documented command line. `md-wiki-tests.el` uses these results to
check the rules md-mode adopted for `[[links]]`.

| File | Contents |
|------|----------|
| `resolve.json` | Which note a name means, by the note containing the link. `unstable` rows changed when the vault was reloaded, so they are ties without a rule. |
| `links.json` | All link forms in one note, and the links found. |
| `contexts.json` | Where links count: lists, quotes, code, math, HTML. |
