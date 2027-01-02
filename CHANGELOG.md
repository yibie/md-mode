# Changelog

## Unreleased

### Added

- An embedded block shows as it does in its own note, with its children,
  bullets, emphasis, tables, code and local pictures, up to 40 lines.
- On a block link, `embark-act` and `md-act` turn it into an embed and back, and
  copy what is below the linked block to below the link, as separate text
  without block IDs. These have no keys of their own.
- Copy a link to the block at point with `md-block-copy-link`, `l` on a block in
  `embark-act`. The block gets an ID if it has none.
- With `md-block-auto-id`, saving a note gives an ID to every heading,
  paragraph and list item that has none. `md-block-add-missing-ids` does it once.
- Show bullets for unordered list items in Rendered view and start the text
  of bulleted and numbered items at one column. `md-render-list-bullets` chooses the bullets.
- Daily notes: `M-x md-daily-today` opens today's note in `daily/`, starting it from an
  optional template, and `md-daily-previous` and `md-daily-next` move
  between days. `md-daily-view` shows the recent days one below the other, and
  `md-daily-insert-link` inserts a link to the note of a day.
- Play a linked YouTube video, or its card, in mpv, and insert links to the
  moment being shown with `md-video-insert-time`.
- Show an image link to a post on X, a video on YouTube or lines of a file on
  GitHub, such as `![](https://x.com/name/status/123)`, as a card. What it shows
  is fetched once and kept in `assets/` in the workspace. Set `md-card-fetch` to
  `nil` to fetch nothing.
- Run the fenced code block at point with `C-c C-c` and keep its output below it.
  Org Babel runs the code, in the languages enabled there.
- Show what `![[picture.png]]`, `![[note]]`, `![[note#Heading]]` and
  `![[note#^name]]` stand for in Rendered view.
- Render callouts as Obsidian writes them: any type in any case, a title of
  their own, `+` and `-` to fold them, and callouts inside callouts.
- Read more of Obsidian's syntax: `==highlights==`, `%%comments%%`, footnotes
  and custom task states such as `- [/]`.
- Use Org's link types in Markdown links: `C-c C-l` lists them, and either
  view follows them as Org does. Add your own with `org-link-set-parameters`.
- Show notes and blocks as cards on an excali-mode whiteboard, and turn a
  drawn arrow into a Markdown property only after confirmation.
- `md-act` offers the actions of the objects at point; `md-embark-mode` gives
  them to Embark.
- Read `[[wiki links]]` and resolve them like Obsidian. Names may stay
  uncreated: list them by use with `md-wiki-uncreated`, and create one or many
  as headings of a single concept note. Complete, open, render and export them,
  and find them in references, queries and graphs.
- Fill pages by themselves: in an `md-view`, `author = this` lists all notes whose
  property links to the current note or to its entry in the concept note.
- Filter views with `or`, `not`, `has`, `contains`, `is empty`, dates, folders,
  modification times and links. Hint at misspelled property names.
- Use formulas with text, dates and `if` to filter, sort, group and total. Split
  tables, lists and cards into groups, add totals and show cover images.
- Read YAML lists in front matter and keep their form when editing. One
  unreadable field no longer hides the other properties of a note.
- Keep nested hashtags in Markdown and fold their parent paths in workspace
  notes. Complete paths, open matching objects and filter by parent tags
  across task agendas, tables, boards and embedded views.
- Add a TextUI day timeline and seven-day task planner with explicit date
  ranges, time and effort fields, paged results, filtered search, selection
  and checked multi-draft scheduling. Keep deadlines separate from plans.
- Shared note, heading and block properties. Complete keys and previous
  values, edit in a TextUI panel, declare types in Markdown, preview
  conflicts, follow typed relationships and opt in to value inheritance.
- Scoped object tables and embedded queries. Edit the source draft from a
  table, card or embedded result. Browse checkbox tasks as a TODO list,
  agenda or calendar with distinct scheduled dates and deadlines.
- Edit task priority, planned day and deadline directly in a workspace
  note. Both views show clickable labels. Choose the field in
  `md-act`, or type `/` then `TAB` at the end of a task title in source.
  Unfinished tasks highlight overdue deadlines.
- Opt-in local note workspace with persistent block IDs, block moves,
  backlink previews and embedded references. Edit a referenced block in a
  draft with a live preview, explicit apply, conflict checks and undo.
- Command menu, note switching, text search, incoming and outgoing reference
  navigation and a clickable neighborhood graph with a terminal fallback.
- Single-line front matter properties and a filterable, sortable database
  view backed by Markdown notes, including unsaved drafts.
- Named database views per workspace. Save filters, sort direction and an
  ordered column selection separately from the index. Open a saved view
  directly from a note and see current matches, including live drafts.
- Group filtered notes by a property, summarize numeric values and visit
  the notes behind each result. Save group and statistic settings with a
  view. Reuse parsed view rules until the local definitions change.
- Optional Kanban projection of the same filtered database. Browse cards
  with the keyboard, move by editing a draft property and undo the last
  move without saving. Requires TextUI's new tile browser.
- Embed a saved view with `md-view-insert` or a declarative `md-view` fence.
  Preview tables, lists, summaries and boards with bounded arithmetic
  and current-note fields. Visit rows or open the full view without
  writing results into Markdown.
- Shared SQLite metadata cache for the table, graph and reference lists.
  Interactive directory scans run in a separate Emacs. Overlay live notes
  in memory before resolving links, filtering, sorting and paging. Use the
  session-only Elisp backend when SQLite is unavailable or unwanted.
- Preview Typst fences and Markdown formulas with Typst, and export notes as
  Typst source or PDF. Compiling fences automatically is off by default.
- Hard-wrapped export in a separate buffer without rewriting the original.

### Fixed

- A link to a block written in a numbered list, a table, a quotation or a
  list item with a code block or a second paragraph no longer stops the
  block from being found. A list item keeps its ID whatever is written below
  its first line.
- A link in a numbered list, a table, a quotation or a callout is now a
  backlink and a connection in the graph.
- Keep graphical tables within the available window width when column
  wrapping is enabled, even when their combined word-preserving column
  widths would exceed it. Long words now wrap inside their cells as needed,
  while short columns remain compact.
- Preserve complete graphemes and cell contents while shrinking columns.
  Windows too narrow to fit the graphemes, cell padding and borders can
  still overflow rather than truncate content.
- Limit Mermaid, PlantUML and Graphviz previews by
  `md-render-image-max-width` instead of a fixed 90% of the window width
  (#15).
- Preserve the leading whitespace of indented ATX headings when showing the
  source or saving from the rendered view.
- Keep emphasized text that touches inline code, and fenced blocks that hold
  a single blank line.
- Save, auto-save and restore the original Markdown from an unedited rendered
  view instead of rebuilding it from the rendered text.
- Draw the horizontal lines of tables without gaps before the joints.
- Draw no link underline across displayed images.
- Open links with parentheses in the URL, a title, an encoded file name, a
  heading anchor or a line number.
- Restore the exact source of a heading that contains a wiki link.
- Show the headings in the table of contents at the normal text size and without
  their markup.
- Show bold text in a heading at the size of the heading, not larger.
- Keep a stray `[` from swallowing the text up to the next link.
- On Emacs 29, keep the workspace index as it was when a refresh fails halfway.
- Keep the columns of the property database in place for text wider than its
  character count, and after changing the font or the text scale.

### Changed

- Embark is now required. With `md-embark-mode`, `embark-act` offers
  single-key actions on what is at point, on the note and on the notes
  folder, including blocks, backlinks and daily notes; `RET` lists them all.
- The note commands have no keys any more: `C-c b` and `C-c /` are unbound.
  Set `md-mode-command-prefix` for keys to today, new, switch, search and
  link to a block, and see the example configuration in the README.
  `M-x md-act` and `M-x md-notes-command-menu` still list the commands.
  Messages name the keys in use.
- `md-block-directory` is now `md-notes-directory`. The old name still works.
- Linking to a block that has no ID gives it one without asking first.
- A link property with no type of target offers notes and headings; a
  prefix argument offers every block that has an ID.

- Notes in files or directories whose names start with a dot, such as `.trash`
  and `.obsidian`, are no longer part of the workspace, as in Obsidian.
- A symbolic link to a note is left out of the workspace. It used to stop the
  whole index with an error.
- Headings are smaller by default: level 1 is 1.5 times the text size instead of
  2, level 2 is 1.3 and level 3 is 1.2. Set `md-mode-heading-scaling-values` to
  `(2.0 1.7 1.4 1.1 1.0 1.0)` for the old sizes.
- A list item that starts with any single character in brackets, except a digit,
  is now a task, such as `- [/] text` or `- [A] text`. `[-]` counts as finished,
  and `C-c C-c` finishes a task in any other state.
- Links with a scheme that md-mode does not know, such as `tel:`, are no longer
  passed to `browse-url`. Register the scheme with `org-link-set-parameters`.
- In an `md-view`, a bare `this` or `today` after `=` is now the current note or
  date. Quote them to compare with the text.
- Rendered tables use the font around them instead of `fixed-pitch`, and line up
  in proportional fonts. Customize the new face `md-render-table` to go back.
  Likewise, only the colors of `markdown-table-face` are reused.

### Tests

- Add regression coverage for eight-column tables with long identifiers
  and CJK text, including width limits, border alignment and content
  preservation, plus combined emoji at physically impossible widths.
- Check that diagram previews respect `md-render-image-max-width`.
