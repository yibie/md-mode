# Rendered view and Obsidian syntax

Press `C-c C-v` to switch between Edit view and Rendered view. Rendered view
hides the visible Markdown markup and presents a read-only, in-buffer
rendering. Press `C-c C-v` again to return to the exact editable source.

For the reading-oriented keys active in Rendered view, see
[Key bindings and links](keys.md#rendered-view).

## Lists in Rendered view

Rendered view shows a bullet for `-`, `*` and `+`, one for each nesting depth,
and starts the text of bulleted and numbered items at one column, so `9.` and
`10.` line up in a proportional font too. Set `md-render-list-bullets` to
other bullets, or to `nil` to see the markers as written.
`md-render-list-marker-width` sets the distance from a marker to its text; a
list that counts past 9 gets more. The `md-render-list-marker` face colors
bullets and numbers. List items inside block quotes and callouts are shown
as written.

![Nested bullets, aligned numbered items, wrapped continuations, tasks, quotes and code in Rendered view](images/rendered-lists.png)

*Rendered view in a proportional font: nested bullets, aligned numbers, wrapped continuation lines, quotes and code.*

## Tables and line wrapping

[Watch rendered tables with mixed CJK, emoji and code cells reflow while the
window is resized](https://github.com/yibie/md-mode/releases/download/v0.4.1/md-mode-0.4.1-table-resize.mp4)
(0.4.1 release).

Rows wider than the window overflow the window edge (`truncate-lines` is
enabled) and the view follows the cursor as it moves right — the source row
stays on one line, as Markdown requires. Prefer the old fringe-dots clipping?
Set `md-mode-clip-wide-tables` to `t`. In the rendered view (`C-c C-v`), wide
tables wrap to the window width instead, with long cells spread over several
lines. Set `md-render-table-wrap-columns` to `nil` to render them at natural
width and scroll with the cursor, as in the edit view.

Graphical table layouts keep words intact when space allows. If the combined
word widths cannot fit, long words wrap inside their cells rather than
forcing the table wider than the window. Complete graphemes (such as combined
emoji), cell padding and borders are never dropped; extremely narrow windows
that cannot fit these minimums can still overflow.

Rendered tables are laid out when rendered, when the window width changes,
and after text scaling; ordinary scrolling does not relayout them. Layout
cost grows roughly linearly with table size. In a four-column mixed CJK/ASCII
benchmark, a 100-row table took about 43 ms to render and 46 ms to relayout;
300 rows took about 90–95 ms, and 1,000 rows about 290 ms. Large tables
remain cheap to restore to source (about 2 ms at 1,000 rows). Window resizes
are debounced: layout runs once the resize has been idle for
`md-mode-table-relayout-delay` seconds (0.15 by default) instead of on every
drag step, and cell measurements are cached per buffer, so repeated relayouts
of the same table only measure text that wraps at new positions. Column
widths start from each column's longest unbreakable token (capped at half the
available width), so short columns keep their natural width instead of being
squeezed to one character by a very long neighbour. When the same buffer is
visible in windows of different widths, automatic relayout is skipped because
one text buffer cannot hold two different physical layouts simultaneously.

Other long rendered lines remain horizontally scrollable by default. Set
`md-render-wrap-lines` to `t` to wrap them at the window edge; list-item
continuations align with their content and heading continuations retain their
heading styling.

## Optional math and diagram previews

Optional Rendered-view integrations:

- LaTeX math (`\(…\)`, `\[…\]`, `$$…$$`, and fenced `math`/`latex`):
  `latex` plus `dvisvgm`.
- Fenced `mermaid` diagrams: Mermaid CLI (`mmdc`) and a local Chrome or
  Chromium installation.
- Fenced `plantuml`/`puml` diagrams: the local PlantUML CLI.
- Fenced `dot`/`graphviz` diagrams: the local Graphviz `dot` executable.
- Fenced `typst`/`typ` snippets: the local `typst` executable and a graphical
  Emacs with SVG support. Automatic compilation is off by default; see
  [Typst snippets and export](typst.md).

All integrations render asynchronously and cache generated images under
`md-render-cache-directory`. Missing tools leave math literal or diagrams as
normal source blocks. Typst can download imported packages; preview only
trusted snippets. PlantUML runs with its `SANDBOX` security profile, and
Graphviz runs in its restricted server mode to limit external resource
loading.

Customize `md-render-math-enabled`, `md-render-mermaid-enabled`,
`md-render-mermaid-browser`, `md-render-plantuml-enabled`,
`md-render-plantuml-command`, `md-render-graphviz-enabled`,
`md-render-graphviz-command`, and `md-render-cache-directory` to control
these integrations. See [Customization](customization.md) for the full list
of options.

## Syntax shared with Obsidian

| Syntax | In Rendered view |
|---|---|
| `==text==` | Highlighted. Customize the face `md-render-highlight`. |
| `%%text%%` | Hidden. A comment that starts a line can span several paragraphs. |
| `text[^1]` and `[^1]: note` | Links to each other. `C-c C-o` or a click goes to the note and back, in both views. |
| `text^[note]` | The note in small type, where it stands |
| `- [/] text` | A task, shown as written |
| `![[picture.png]]`, `![[picture.png\|200]]` | The image, 200 pixels wide in the second case. It is looked for beside the note, then at that path in the workspace, then by its name anywhere in the workspace |
| `![[note]]`, `![[note#Heading]]`, `![[note#^name]]` | On a line of its own: an excerpt of the note, the section or the named block, as plain text. `RET` or a click opens it. `md-wiki-embed-lines` (20) limits its length |
| `> [!faq]- Title` | A callout of any Obsidian type, with its own title. With `-` it starts folded and with `+` open; `RET` or a click on the sign before the title folds it |

A checkbox can hold any character except a digit. `x` and `-` (canceled)
count as finished and all others as open, so `- [A] option` is an open task.
`C-c C-c` finishes an open task, whatever its state.

Embedded notes need the [workspace](workspace.md), are read when the note is
rendered, and do not show embeds of their own. Press `g` to read them again.
An embedded note inside other text, a table or a list shows as a link. A
callout inside a callout shows as a quote with a title, and rendering again
folds and unfolds callouts as they are written.

An `==` right after an ASCII letter or digit is taken for an operator, and
`%%` right after a digit for a percentage. Typst and PDF exports leave
comments out.
