# Scope and comparison with markdown-mode

## Why md-mode?

- **Styled while editable.** Heading scale, emphasis, code, links, quotes,
  callouts, and table decoration are visible without leaving the source
  buffer.
- **Tables that remain Markdown.** Edit view displays the original pipe-table
  syntax without rewriting it on open. Tables stay scrollable when wider than
  the window and can be aligned explicitly, created, or deleted as complete
  structures.
- **Structure beside the document.** A live TOC shows ATX headings in a side
  window and jumps through the same marker-backed index used by Imenu.
- **Org-like structural editing.** Fold sections, navigate headings, promote
  or demote subtrees, continue lists, toggle tasks, and edit table rows and
  columns with familiar keys.
- **No required preview toolchain.** The core in-buffer renderer needs no
  Pandoc, browser, or external Markdown processor. Optional local tools add
  previews for LaTeX math, Mermaid, PlantUML, and Graphviz diagrams.
- **Local workspace.** Follow backlinks and embedded blocks, explore nearby
  notes or zoom from topics to blocks, and edit properties as a table. The
  workspace uses the existing Emacs and TextUI installation.
- **Task planner.** Plan a day on a time grid, compare seven days, or
  schedule several Markdown checkboxes together without saving their notes.

## Compared with markdown-mode

[`markdown-mode`](https://github.com/jrblevin/markdown-mode) is the mature,
general-purpose choice. It supports more Markdown variants, a large
customization surface, HTML export and preview workflows, and an established
package ecosystem.

`md-mode` makes a narrower set of choices:

|                  | md-mode                                                                          | markdown-mode                                                                                    |
|------------------|----------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------|
| Primary goal     | A styled, Org-like Markdown workspace                                            | Broad Markdown editing and tooling                                                               |
| Editable display | Live styling is the default experience                                           | Syntax-oriented by default; markup hiding and heading scaling are optional                       |
| Complete preview | Read-only rendering in the same buffer, built in                                 | HTML preview and export through a configured Markdown processor                                  |
| Tables           | Raw while editing; rendered responsively; structurally editable                  | Part of a wider, more configurable editing environment                                           |
| Workflow         | Compact Org-style key set with a built-in per-buffer TOC                         | Extensive command set covering more Markdown conventions                                         |
| Scope            | Common Markdown/GFM authoring, currently focused on .md files and ATX headings   | Multiple filename conventions, markdown-mode, gfm-mode, extensions, export, and integrations     |

Choose `md-mode` when the editing surface itself matters most: you want a
document that looks structured while it remains editable, and you want
same-buffer rendering without an external command.

Choose `markdown-mode` when format coverage, export pipelines, mature
integrations, or long-term compatibility are more important.

## Current scope

`md-mode` is an early-stage, focused package rather than a drop-in replacement
for every `markdown-mode` workflow. It currently targets common Markdown and
GitHub-style authoring and associates itself with `.md` files.

Browser preview, HTML export, and the broader dialect coverage of
`markdown-mode` are outside its present scope.

Fenced code receives a block face in Edit view. Language-specific syntax
highlighting remains a Rendered-view feature.

Rendered view also recognizes local LaTeX math and fenced Mermaid, PlantUML,
and Graphviz diagrams when their optional executables are installed; see
[Rendered view and Obsidian syntax](rendered-view.md#optional-math-and-diagram-previews).

The TOC, Imenu, and structural commands index ATX headings (`#` through
`######`) in the current buffer only. Setext headings and project-wide indexes
are not included.
