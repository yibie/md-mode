# Local Markdown workspace

With `md-embark-mode`, `embark-act` offers the actions on what is at point,
the note and the notes folder; see
[Actions with Embark](embark.md). A plain slash inserts normally.
Immediately after `/` at the end of a checkbox task title, `TAB` offers
[task fields](properties.md#inline-task-controls).
The workspace is opt-in. Set `md-notes-directory` to the directory containing
your local Markdown notes, never to a home directory or a filesystem root.
Only regular `.md` notes underneath that directory participate. Nested
directories are included. As in Obsidian, names that start with a dot, such as
`.trash` and `.obsidian`, are left out, and so are symbolic links. No service, external database or persistent search
index is required.

## Try it without your notes

Start a separate Emacs with the current package and its existing TextUI
dependency on the load path:

```sh
emacs -Q -L /path/to/md-mode -L /path/to/textui -l md-mode
```

Evaluate this example in that instance. It writes two files in a **new**
temporary directory, not in your current notes.

```elisp
(require 'md-block)
(setq md-notes-directory (file-truename (make-temp-file "md-workspace-" t))
      md-render-wrap-lines t)
(let ((id "mb-0123456789abcdef0123456789abcdef")
      (default-directory (file-name-as-directory md-notes-directory)))
  (write-region
   (concat "---\nstatus: draft\npriority: 2\n---\n\n# Harbour\n\n"
           "The first ferry left at dawn. <!-- md-block:" id " -->\n")
   nil "harbour.md")
  (write-region
   (concat "---\nstatus: ready\npriority: 10\n---\n\n# Journal\n\n"
           "We nearly missed it.\n\n[Harbour](md-block:" id ") <!-- md-embed -->\n")
   nil "journal.md")
  (find-file (expand-file-name "journal.md")))
(md-block-backlinks-mode 1)
(md-mode-render)
```

When the reference appears, place point on the excerpt. Press **Edit original** in `embark-act`,
edit the draft, and press `C-c C-c`. The journal updates without acquiring a
second copy of the text. Press **Undo the last edit** in `embark-act` to undo. Click the excerpt to visit
the harbour note. Use **Toggle visual backlinks** in `embark-act` there to see its incoming count. Try **Local graph** in `embark-act`
for the graph and **Database** in `embark-act` for the table. Close this trial instance when done.

## Write and navigate

The single keys in this table follow the prefix you set in
`md-mode-command-prefix`; none is bound otherwise. For the five used many
times a day, `(setopt md-mode-command-prefix "C-c n")` gives `C-c n .` today,
`n` new, `f` switch, `/` search and `l` link to a block. The other rows are
actions to choose in `embark-act`.

| Key or action | Command | What it does |
| --- | --- | --- |
| `.` | `md-daily-today` | Open today's [daily note](daily-notes.md), starting a draft when there is none. |
| **Earlier day** / **Later day** | `md-daily-previous` / `md-daily-next` | Move to the nearest earlier or later daily note. |
| **Recent daily notes** | `md-daily-view` | Browse recent daily notes in a read-only view. |
| `n` | `md-notes-new` | Start an unsaved note with a heading at the root. |
| `f` | `md-notes-switch` | Choose a relative path, including open drafts. |
| `/` | `md-notes-search` | Find literal text, ignoring case, one hit per source line. |
| **References** | `md-notes-references` | Show incoming references and outgoing destinations. |
| `M-x md-wiki-uncreated` | `md-wiki-uncreated` | List `[[names]]` without a note and [create them together](#wiki-links-and-names-not-created-yet). |
| **Local graph** | `md-notes-graph` | Explore the current note's connections, one to three hops. |
| `M-x md-notes-global-graph` | `md-notes-global-graph` | Browse topics, notes and blocks across the workspace. |
| **Properties** | `md-property-panel` | Inspect note or block fields. `C-u M-x md-property-panel` removes a note property. |
| **Set a note property** | `md-notes-set-property` | Add or change a note property directly. |
| **Object properties** | `md-property-database` | Query effective properties of notes, headings, blocks or tasks. |
| **Find tag** | `md-tag-find` | Browse a tag path and its descendants. |
| **Set priority** / **Schedule** / **Set deadline** | `md-task-set-field` | Edit the current task's priority, planned day or deadline. |
| **TODO list** / **Agenda** / **Calendar** | `md-task-list` / `md-task-agenda` / `md-task-calendar` | Open tasks, agenda or month calendar. In the agenda, `1` / `2` open the daily timeline / seven-day planner with TextUI. |
| **Kanban** | `md-notes-kanban` | Open a board grouped by a property. |
| **Database** | `md-notes-database` | Browse note properties. `C-u M-x md-notes-database` chooses a saved view. |
| **Insert saved view** | `md-view-insert` | Insert a saved database view on an empty source line. |
| **Select** / **Copy without IDs** / **Move** | `md-block-mark` / `md-block-copy` / `md-block-move-to` | Select, copy without IDs or move a block. |
| `l` / **Insert embedded block** | `md-block-insert-link` / `md-block-insert-embed` | Insert a link or standalone embed in source. |
| **Toggle block IDs** | `md-block-toggle-ids` | Show or hide IDs, task property lines and source link markup. Folded links expand at point. |
| **Toggle visual backlinks** / **Backlinks: Refresh** | `md-block-backlinks-mode` / `md-block-refresh-backlinks` | Enable visual references in this buffer or refresh. |
| **Expand or collapse** / **Visit a reference** | `md-block-toggle-backlinks` / `md-block-visit-backlink` | Open an inline preview or choose a referring line. |
| **Edit original** / **Undo the last edit** | `md-block-edit-embed` / `md-block-undo-embed-edit` | Edit a referenced block or undo the last applied edit from this host. |

Run `M-x md-notes-block-graph` to browse links between blocks across files,
or `M-x md-graph-focus-block` for the block at point. Neither needs a key binding.

Switch between source and reading views with `C-c C-v`. For narrower reading
windows set `md-render-wrap-lines` to non-nil. The Markdown source is unchanged.
See [block operations](block-links.md) for exact grammar, ID visibility,
cross-note move confirmation, saving, recovery and undo. **Cross-note moves
save both notes**; they do not have the same semantics as editing an embed.

Search and reference lists use `n` / `p` to select the next or previous
button, `RET` or a click to jump, `g` to rebuild, and `q` to quit. Incoming
rows jump to the referring line. Outgoing rows jump to the target block
or to the start of a file. A changed destination invalidates a cached offset;
refresh instead of jumping to stale text.

## Wiki links and names not created yet

`[[name]]` links to a note by its file name. `[[name|label]]`,
`[[name#Heading]]`, `[[folder/name]]` and `[[#Heading]]` work too, in text,
lists, quotes, tables and as a property value such as
`author: "[[Kevin Kelly]]"`, alone or in a list. The usual key for links opens them, and they
count in references, `links-to` queries and graphs.

A name may come first. Until it has a note, it is an **uncreated** name:
nothing is written, but its links are counted. `M-x md-wiki-uncreated` lists
these names, most used first. `RET` shows where a name is mentioned, `m`
marks it and `c` creates the marked names.

Creating a name does not make a file per word. It adds a heading to one note,
`concepts.md` by default (`md-store-concept-file`), with a persistent block
identity. All links to the name then lead to this heading. `M-x md-wiki-create`
and following an uncreated link do the same for one name, after asking.
Only the draft changes, and one undo removes a whole batch. A heading you wrote
there yourself becomes an entry once it has an identity; creating its name adds
one instead of a second heading. If a word outgrows its entry, make a note of
that name: notes come first, so the links move over.

After `[[`, completion (`C-M-i`) offers notes, concepts and uncreated names from
the last index. It never reads your notes, so refresh the index to see newer ones.

Which note a name means follows Obsidian, checked against version 1.16.2:

- Case and Unicode composition do not matter. Aliases do not count.
- A path from the workspace root wins, then the shortest path below the folder
  of the link, then the shortest path anywhere. Equally long paths are taken in
  alphabetical order, where Obsidian depends on its loading order.
- Two uncreated names that differ in case are listed separately.

Differences: a bar in a table cell need not be escaped, links in inline footnotes
count, URLs in brackets are not names, links inside nested YAML do not count, and
a property such as `author: [[Ann]]` is a link even without quotes.
`![[name]]` counts as a link, and Rendered view
[shows what it names](rendered-view.md#syntax-shared-with-obsidian).
Uncreated names do not appear in graphs yet, and the previews of
`md-block-backlinks-mode` and `md-block-show-backlinks` only find block links.
Use **References** in `embark-act` in the concept note for wiki links to its entries.

## Edit an embedded block

Only a Markdown block link followed by ` <!-- md-embed -->` that is a
paragraph of its own or the whole text of a list item expands. Use **Insert embedded block** in `embark-act` on an empty, separate paragraph to insert one.
Enable **Toggle visual backlinks** in `embark-act` and enter the rendered view. The source stays a link;
expanding, editing and undoing do not paste the body into the host.

1. Place point on the excerpt and press **Edit original** in `embark-act`. An editable draft opens
   below the note. Its preview updates in place as you type.
2. `C-c C-k` cancels. `C-c C-c` applies the draft to the **original note's
   buffer**, not its file. Other enabled views refresh. Visit the original
   and save it normally when ready.
3. **Undo the last edit** in `embark-act` from the host reverses its most recent applied edit while the
   source still matches. Ordinary undo in the source buffer also works.
   The dedicated undo record is not persisted across restarts.

The draft contains paragraph text, or just the first line's body for a
heading or list item. Delimiters, task status, the ID and descendants are
preserved. A paragraph can contain soft line breaks, but the operation must
not split, merge or reclassify blocks. For structural edits, visit the
original instead. The excerpt is bounded; the draft uses the full editable
body. Embedded links do not expand recursively.

Apply and undo verify the source file, the unique target and a digest of the
**entire note**. Even a separate change elsewhere in that source may require
reopening the draft. A conflict leaves the draft intact. Copy your proposed
changes before canceling, refresh with **Backlinks: Refresh** in `embark-act` and reconcile in the source.
Draft previews are temporary, not an auto-save or recovery mechanism.

## Properties and database

The standard database (**Database** in `embark-act`) keeps one row per note. For heading
and block fields, type declarations, effective values, inline completion
and tasks, see [Properties and tasks](properties.md). Note properties
live at the very start of the file, for example:

```yaml
---
title: "Harbour notebook"
status: "draft"
priority: 2
---
```

Use simple letter/underscore-led keys (letters, numbers, hyphens and underscores)
and single-line values. New values are quoted strings, not executable expressions.
Existing plain scalars and single/double-quoted strings are readable. Comments
on their own lines and unrelated fields are preserved.

A property can have several values, written in one line or one per line:

```yaml
author:
  - "[[Ann]]"
  - "[[Bob]]"
genres: [novel, history]
```

They appear and are edited as `[[Ann]]; [[Bob]]` (`tags` use commas), and editing
keeps the way the list was written. A value that itself contains a semicolon can
only be edited in the source. A link needs no quotes: `author: [[Ann]]` works.

Nested mappings and lists, multiline values, duplicate keys and inline comments
are not readable. Only that field is left out, but then no property of the note
is rewritten. A `!` in the table marks such a note; open the source to edit it.
Unclosed front matter has no properties.

The Note column uses the `title` field, first heading or filename. Other
fields become columns prefixed with `·`. The Path column disambiguates titles.
The prefix is only a display label; it is not part of a stored key.

- `s` or a column header sorts **all matches**; repeat to reverse the order.
  Fully numeric columns sort numerically. Use `[` / `]` for previous / next
  page (a prefix moves several pages). `md-database-page-size` defaults to 200.
- `f` chooses a column and a case-insensitive literal substring. Empty input
  drops this text filter.
- `F` adds a condition. Choose `=` and an exact field value, a numeric
  comparison (`<`, `<=`, `>`, `>=`), or `Has tag`. Repeat to narrow results.
  All conditions and the text filter must match. For example, choose
  `= / status / draft`, then `>= / priority / 2`. Missing or nonnumeric
  fields fail numeric tests. `u` removes the last added condition; `c`
  clears filters without leaving a group. Filtering, sorting and paging
  do not reread Markdown.
- `e` edits a property of the selected note; `C-u e` removes it. Changes
  remain in that note's buffer. Use `RET` to visit, save or undo there.
- `g` checks for changes, `q` closes the view. A wide table scrolls horizontally.

### Kanban

The local Kanban preview needs the TextUI checkout containing
`textui-tiles.el` on `load-path` before loading TextUI. No package is
installed automatically. Older TextUI checkouts can still use the table.

Try three notes with `status: 01 Draft`, `status: 02 In review` and
`status: 03 Done`. From a note, press **Kanban** in `embark-act` (`md-notes-kanban`) and
choose `status` or another property. From a table, press `K` to reuse its
filters, sort, visible fields and grouping. A grouped table skips the
property prompt. To reopen a saved setup, load its table view and press
`K`. The board is independent: changing it does not change the table.
A drill-down is not a filter; the board shows all matching groups.

- One card represents one note, or one object in a scoped table. Its title and up to two other
  property values are previews, not editable text. The path is a fallback.
  A missing or empty grouping value goes in **No value**. Only groups
  with matches appear. Group order follows the summary; numeric prefixes
  are useful for workflow order under the default alphabetical sort.
- Use arrow keys or `h j k l` to navigate, click anywhere in a card to
  select it, and press `RET` to visit the draft. Narrow windows show fewer
  columns. Moving past the edge reveals adjacent columns.
- Press `e` to edit any field. Press `m` to set the grouping property.
  Choose an allowed value or type a new one for an unconstrained field.
  Relations use `e`. `C-u m` removes the local property. There is no
  drag-and-drop or manual ordering within a column. A moved note can
  leave the current filter or group page.
- A move edits **only the source buffer**. Visit the note and save normally
  to persist it. `U` restores the last board move's exact original metadata
  in that same draft. The original buffer must still be live and
  unchanged since the move. Normal undo is also available in source.
  Complex front matter, stale content, narrowed notes and read-only
  sources are not silently rewritten.
- Use the table's `f`, `F`, `u`, `c` filters and `s` to sort cards across
  every lane. Press `g` for a fresh inventory and `q` to quit. Refresh a
  previously opened table after changing a note on the board.
- Each group has an independent note page (`[` and `]`, default 200
  notes). Use `C-u [` and `C-u ]` to page through sets of ten groups.
  Counts include all matches. SQLite decodes at most one page per group;
  the in-memory backend filters its existing records. Navigation and
  resizing use cached pages, not additional SQL or file scans.

### Groups and statistics

In the table, press `G` and choose `status` to count notes by status.
Press `A` and choose `rating` to see how ratings differ across groups.
The field prompts use property names without the `·` display prefix.
For the two-note example above, try `status` and `priority`.

- `G` (`md-database-group-by`) groups by one property. Values are exact,
  case-sensitive strings; for instance, `01` and `1` are distinct. Each
  note belongs to one group. Missing and empty values share **No value**.
  A literal value of that name is quoted. Tags in a scalar field are not split.
- `A` (`md-database-statistics`) chooses one measurement. Without a grouping
  field, it summarizes **All matches**. `C-u G` removes grouping but keeps
  the measurement; `C-u A` removes the measurement but keeps grouping.
- `Notes` counts every matching note. `Numeric` counts only signed integers
  or decimals used for `Sum`, `Average`, `Min` and `Max`. Missing, empty
  and nonnumeric values are skipped, not treated as zero. A smaller numeric
  count is highlighted. For example, `4`, `0` and `pending` give three notes,
  two numbers, sum 4 and average 2. A dash means no numeric samples.
  Calculations use ordinary floating-point arithmetic, not exact decimal
  accounting.
- `s` or a header sorts the entire summary; `[` / `]` page through groups.
  A group's statistics always cover **all** its matching notes. The table's
  original note order and visible columns are kept separately.
- `RET` or a click on a group opens its notes. Use `e` there to edit a note
  property, not on a summary row. `b` (`md-database-back`) returns to the
  summary. Press `b` again for the ordinary table with the same filters.
  Group changes can move a note out of the current list. Press `g` to
  refresh after changes outside the table.

Both filters (`f` and `F`) apply before aggregation. SQLite computes the
summary over saved notes and current draft replacements without decoding
each note's cells. The memory backend computes the same summary from its
snapshot. Neither grouping nor sorting edits Markdown.

### Named views

For a reading list, start in the table with **Database** in `embark-act`. Press `F` twice:
choose `= / status / reading`, then `>= / rating / 4`. Press `s` and choose
`·rating` twice to put the highest numeric ratings first. Press `C`, enter
`·author,·rating`, then press `V` and name the view `Reading list`. Use
fields and values present in your notes.

- `C` (`md-database-select-columns`) takes comma-separated column labels
  in display order. Note always comes first. Choose just `Note` for titles
  only, or submit empty input to follow all available columns automatically.
  Hidden columns still participate in filtering and sorting.
- `V` (`md-database-save-view`) saves the text filter, all conditions,
  note order, column selection, grouping field, measurement and group
  order. Opening a group does not add its value to the saved rules.
  Old views without summary settings still open as ordinary tables.
  A star beside a saved name
  means these settings have changed. Only an explicit save updates a view;
  replacing a name asks for confirmation. Choose another name to save a copy.
- `v` (`md-database-load-view`) opens a named view or resets the table with
  **All notes**. Switching discards temporary changes to the rules, never
  edits to notes. From a note, use `C-u M-x md-notes-database` to choose before opening.
  Plain **Database** in `embark-act` always opens the default table.
- `D` (`md-database-delete-view`) asks for confirmation, removes only the
  named definition and leaves the current table visible.

Each view starts on the first page of current matches, including unsaved
drafts. Use `g` for external file changes. A chosen column whose property
has disappeared stays blank. A filter on that property stays active rather
than silently showing unrelated notes. Clear filters with `c`.

Both backends use the same definitions. Each canonical note directory has
its own JSON file in `md-database-view-directory`, by default
`md-mode/views/` under `user-emacs-directory`. Keep this directory private
(0700), local, outside your notes and separate from the index. Back it up
if you want to keep views. Clearing or rebuilding the index does not delete
them. The file is **not encrypted**: names, field names and filter values
you explicitly save are readable, even if selected from a draft. Result
rows, note contents and page positions are not saved. Invalid definitions
are rejected rather than evaluated or overwritten.

Emacs caches validated definitions by file and view name. Opening a view
checks the file identity, size and change times first. A replaced, edited
or deleted file invalidates the cached rules. Saving or deleting a view
rereads the file before replacement to check for concurrent edits.

### Embedded database views

An `md-view` block **references a live query**, not a copy of its rows.
A saved view stays in the local catalog. The note stores just its name and
any inline options. Other Markdown readers see a fenced code block.

1. Open the database with **Database** in `embark-act`. Choose filters, order and columns.
   Press `V` to save a view, for example `Reading`.
2. In a workspace note, place point on an **empty source line**. Use
   **Insert saved view** in `embark-act` (`md-view-insert`) or the command list's (`M-x md-notes-command-menu`) **Insert — Saved
   database view**. Choose `Reading`. This is an ordinary undoable edit.
3. Press `C-c C-v` to switch to reading mode. The following fence becomes
   a read-only preview. Toggle back to edit the declaration.

````markdown
```md-view
view: Reading
limit: 5
```
````

Click a row to visit a note, or a summary row to open that group's notes.
With point on the preview, `o` chooses a displayed row by keyboard,
`e` edits a field of that row in its source draft (`C-u e` removes one),
`RET` opens the full database or board, and `r` refreshes all embedded
views in the note. **Open** and **Refresh** are clickable. The full view
uses the resolved filters and formulas, not the preview's row limit. A query
that computes values cannot be saved as a named view: keep it in the note. A jump checks that the target still matches its snapshot.
Refresh before trying again if the note changed.

#### A page that fills itself

Give each book an `author` that links to a person, and put this on the page of
that person:

````markdown
```md-view
tags: book
where: author = this
columns: title, year, rating
sort: rating desc
```
````

`this` is the current note. Every note whose `author` links here is listed, also
if it has several authors, and a new book shows up without touching this page.
The person needs no note: below an entry of the [concept file](#wiki-links-and-names-not-created-yet)
`this` is that entry, so the same four lines work under every heading there.
Write `author = [[Ann]]` to name another page, even one not created yet.

Only links count. If the property holds plain text, the empty result says so;
write it as a link, or compare text with `author = this.title`.

#### A query without a saved view

For example, put this in a project note titled `Atlas`. It finds notes
tagged `book` with `project: Atlas` and at least 100 pages. The last column
is calculated from each matching note's numeric properties. Filter and
sort apply to the whole result before the first five rows are selected.

````markdown
```md-view
tags: book
where: project = this.title
where: pages >= 100
columns: title, status, pages, remaining
formula: remaining = pages - read
sort: pages desc
limit: 5
```
````

Use one `key: value` option per line. Names and keys are case-sensitive.
A `view:` reference inherits the named view's existing filters and order.
Inline conditions **add** restrictions; `columns` and `sort` replace their
saved counterparts. A missing saved view is an error, never a fallback to
all notes. To share a query without the local catalog, omit `view:` and
spell out the rules.

- `tags: book, #research` requires **both** indexed tags. Each `where:`
  line adds another AND condition, see [Conditions](#conditions).
- `this.title` reads the host's front matter title, then its first heading
  or filename stem. `this.rate` and other `this.field` references read
  properties of the current host, including unsaved edits. Below an entry
  of the concept file they read that entry and its `key:: value` lines.
  Missing host values stop that view. No arbitrary property traversal.
- `columns: title, path, status` selects fields in order. `title` and `path`
  stand for the database's Note and Path. `sort: pages desc` orders by a
  stored column; `asc` is the default. Without an explicit projection a
  plain table previews up to five database columns. Narrow windows show
  leading columns; widen to see the rest.
- `limit:` is 1–50, default 8 (`md-view-row-limit`). Counts show displayed
  rows / all matching rows, or groups / all matching groups in a summary.
- Repeat `formula: name = expression` to add columns, see
  [Formulas](#formulas).
- `totals: rating average, pages sum` adds a line below the columns, at most one
  function each: `count` (filled), `empty`, `unique`, `checked`, `sum`,
  `average`, `median`, `min`, `max` or `range`. Totals cover all matching
  rows, not just those shown. `min`, `max` and `range` also work on dates.
- A property that no note has gets a message below the result, with the most
  similar name.

#### Conditions

````markdown
```md-view
where: status = reading or rating >= 4
where: bought >= today - 30 and not (genres has poetry)
where: file.folder has books
```
````

| Condition | Holds if |
| --- | --- |
| `status = done`, `status != done` | the text is, or is not, exactly this |
| `author = this`, `author = [[Ann]]` | one of the values links there |
| `genres has novel` | one of the values is exactly this |
| `title contains tale` | the text occurs anywhere, in any case |
| `title starts with a`, `ends with z` | in any case |
| `rating >= 4`, `read < pages` | both are numbers |
| `due < 2026-03-01`, `due <= today + 7` | both are dates; times are ignored |
| `rating is empty`, `is not empty` | the property is missing or blank |
| `done`, `not done` | a checkbox is `true`, or not |

- Combine them with `and`, `or`, `not` and parentheses; `and` binds more tightly.
- After `=`, `!=`, `has` and the other text comparisons a single word is **text**.
  Quote text with spaces, as in `"In progress"`, and the words `this` and `today`.
  Put parentheses around another property or a calculation: `read = (pages)`.
  After `<` and `>` a word is a property.
- `!=` and `not` include notes without the property. All other comparisons fail
  for missing values, for text where a number is needed, and for dates that do
  not exist, such as `2026-02-30`.
- `file.name`, `file.folder`, `file.path` and `file.modified` describe the file,
  also in `columns`, `sort` and `group-by`. `file.folder has books` includes
  subfolders. `file.links has this` finds all notes that link to this page.
  `tags has work` includes nested tags and tags in the text.
- In conditions, put spaces around a minus sign: `due-date` is a property name.

#### Formulas

````markdown
```md-view
tags: book
columns: title, progress
formula: left = pages - read
formula: progress = round(read / pages * 100) & "%"
formula: month = format(bought, "%Y-%m")
where: left > 0
sort: left desc
```
````

- Calculate with `+ - * /` and parentheses. Subtracting two dates gives days, and
  adding or subtracting a number moves a date. `&` joins text.
- `if(condition, value, otherwise)` takes any condition from above.
- Numbers: `round(x, digits)`, `floor`, `ceil`, `abs`, `min`, `max`.
  Text: `lower`, `upper`, `length`, `replace(text, old, new)`.
  Lists: `count`, `first`. Dates: `year`, `month`, `day`, `weekday` (Monday
  is 1) and `format(date, "%d %b")` with the letters of `format-time-string`.
- A formula can use the ones above it, and `where`, `sort`, `group-by`, `measure`
  and `totals` can use all of them. Use new names.
- Names consist of letters, digits and underscores. Write `prop("due-date")` for a
  property with a hyphen.
- Missing values and calculations without a result show `—`. Computed values are
  never written to a note, so cards cannot be moved between computed groups.

#### Lists, summaries and boards

````markdown
```md-view
type: list
where: status = "In progress"
columns: title, pages
```

```md-view
type: summary
tags: book
group-by: status
measure: pages
```

```md-view
type: kanban
tags: book
group-by: status
columns: title
```
````

- `type: table` is the usual default. `list` shows one compact line per
  note. `cards` shows a grid; with `image: cover` each card starts with the
  picture that this property names, such as `"[[covers/a.png]]"`. Only files in the
  workspace are shown, relative to the note or the root, and only in graphical
  Emacs. Nothing is downloaded.
- `group-by: status` splits a table, list or cards into sections, each with its
  own totals. Write the `type:` too, since `group-by` alone means a summary. Add
  `desc` to reverse the groups. The row limit covers all sections together.
- `group-by` or `measure` implies `summary` unless a type is specified.
  A summary counts all matches before paging. With `measure` it also
  shows the numeric count, sum, average, minimum and maximum. Omit
  `group-by` for a single overall result. Summaries have fixed columns
  and use the saved group order, or group order by default.
- `kanban` requires a grouping property. It shares the card budget across
  the first three groups at most. Each heading shows the full group count.
  Narrow windows stack the groups. Use `e` to edit a card field, or
  `RET` for the full [Kanban view](#kanban) with TextUI tiles.

#### Scope, safety and refresh

Only complete, standalone backtick fences starting at column zero with
the exact `md-view` info string in a local workspace note are active.
Wrap an example in four backticks as above to keep it literal. A query
has at most 8,192 characters, 40 options, 32 selected columns and 64
combined conditions; a formula has at most 48 tokens and a condition 96. Unknown options,
duplicate single-value options and malformed expressions show a local
error. This grammar is not SQL, Lisp, Dataview or an Obsidian `.base`
file, and there are no regular expressions. Note text is never evaluated as code.

Results are display overlays. They are not inserted into Markdown, undo
history, saves or auto-saves. A visible query requests the shared index
after an idle delay. The first cold SQLite directory check normally runs
in a background Emacs; the memory backend builds its first snapshot
synchronously. Opening a large workspace or executing a complex query
can still take time. Scroll hooks schedule a viewport check, not a
directory scan. Identical declarations reuse results within a reading
buffer and index generation. Saving an md-mode note or changing a named
view in this Emacs invalidates previews. Use `r` for changes to other
unsaved drafts, external edits or a closed index. No file watcher runs.

## Shared SQLite index and live notes

Markdown is the source of truth. The table, graph and reference lists
share a disposable metadata cache. Opening a view never assigns IDs.
There is no external service, file watcher or startup scan.

- `md-store-backend` defaults to `auto`: use Emacs's built-in SQLite when
  available, otherwise warn and use the session-only Elisp index. Set it
  to `sqlite` to require SQLite or `memory` to avoid the disk cache. Set it
  before opening a view. Changing backends does not erase old caches.
- `md-store-cache-directory` defaults to `md-mode/index/` under
  `user-emacs-directory`. Use a private, local directory (0700) **outside**
  your notes. Each canonical note root has a separate versioned file.
  A new version of the index rebuilds from Markdown on first use; it does
  not change your notes or delete older caches.
  After loading `md-store`, evaluate `(md-store-cache-file)` to see its path.
- The cache is not encrypted. It holds saved paths, titles, fields, tags,
  block positions, first-line labels (up to 100 display columns), task
  states, schema declarations, existing IDs, link targets, link excerpts and
  change stamps. No whole attachment or full-text index is built. Keep the
  cache out of shared folders. To remove it, close all instances using it
  and remove that cache file, not the notes. A new one is built on demand.
- Only text read from disk populates the persistent tables. At sync time
  Elisp checks open sources, including rendered views. A changed or new
  draft replaces its entire saved projection in a connection-private
  in-memory database. The combined result drives field choices, filtering,
  global ordering, page counts and link resolution. Closing a discarded
  draft uncovers the saved note on the next sync; a new unsaved note
  disappears. If disk and buffer conflict, reconcile them first.
- The first interactive request per workspace and explicit directory checks
  run a separate local batch Emacs by default. The worker reads disk only.
  It exits after the scan. The interactive Emacs checks current drafts and
  queued saves before showing results. Wait for the first snapshot before
  filtering. A failed scan reports the error; use `g` to retry. Set
  `md-store-background` to nil to run synchronously. Batch use, direct
  `md-store-sync` calls and the memory backend are synchronous.

Reopening a warm view checks drafts and queued saves without enumerating
the directory. Press `g` **in the view** to check external edits, additions,
moves and deletions. Reopening after restart also checks the directory;
unchanged notes need not be parsed. An already displayed view is a
snapshot. Refresh it if a different view or Emacs has changed the index.

`M-x md-store-refresh` reconciles the directory. With a prefix it rereads
every file even if its stamp matches. Refresh open views afterwards.
`M-x md-store-clear` cancels a pending scan, closes the active connection
and forgets session data. It neither saves nor discards your note buffers
and **does not delete** the disk cache. Only one root is active at a time.

For programmatic queries, load `md-store` and pass data, not Lisp to evaluate:

```elisp
(require 'md-store)
(md-store-query (md-store-sync)
                '(and (= "category" "travel")
                      (or (>= "score" 4) (tag "island"))
                      (not (= "status" "archived"))))
```

The result contains canonical paths in unspecified order. Exact comparisons
and tags are case-sensitive. Note tags combine simple comma- or space-separated
`tags` values, block `tags::` fields and structurally active inline hashtags.
`(tag "work")` includes `#work/code`, not `#workshop`. See
[nested tags](properties.md#nested-tags) for object-level filtering.
A `(links-to "/absolute/note.md")` condition matches sources pointing to that
file or one of its unambiguous block IDs. The table combines conditions
with AND. Use an [`md-view`](#conditions) for `or` and `not`.

## Relationship graph

The graphical view is a **concept map**. It groups related concepts using
the visible links, not fixed rows or columns. Each object appears once.
Arrows show direction. A branch color is a visual aid, not a type or
tag. The layout settles when the page opens; no simulation runs while idle.

Click to explore, or **drag a concept** to move it and redraw its arrows.
Dropping on another concept restores the old position. Choose **Reset
layout** with `M-x md-act` or `M-x md-graph-reset-layout` to undo all moves
on the current page. Positions belong to the cached page, not the notes
or the SQLite index. Back can restore them while the layout remains
cached. Resizing, refreshing or reopening may discard them.

For example, put `collects:: [Rain](rain.md)` below a heading in a note
called Garden. If the indexed link excerpt begins with `collects::`,
the arrow from Garden to Rain reads **collects**. This shows the explicit
field name, not a guessed or schema-validated relation. Other links use
their kind (file, block reference or embed). Parallel links share an
arrow. Long labels may be shortened; crowded edges may omit the label.

**Local graph** (in `embark-act`, `md-notes-graph`). The current note anchors
the map. The diagram samples a connected subset of the current page
according to window size, including links between visible neighbors.
With a direction filter, arrows follow the selected paths only. Self-links
count in the list without drawing a loop. The list counts link
occurrences per neighbor. Use **Next page** and **Previous page** to see
all direct neighbors (`md-graph-page-size`, default 50).

Choose **Hops** (`md-graph-set-depth`) for two or three hops. The list shows
one shortest path per newly reached note, not every possible route.
Arrows still point in the direction of the link. Counts are relative to
the preceding note on the path. Cycles do not bring back the center.
Exploration stops after `md-graph-expansion-limit` distinct neighbors
(default 300). A **Partial exploration** notice means there are more:
focus a branch, narrow the results, or return to one hop for full paging.
**Filter** (`md-graph-filter`) applies direction, link type (file, block
reference or standalone embed), tag and exact note property together at
each hop. An ancestor tag includes its descendants. **Clear filters**
restores the full neighborhood.

**Global graph** (`M-x md-notes-global-graph`). A separate buffer lets
you explore three levels without losing your local view:

1. **Topics** are indexed tag paths, not inferred clusters. Arrows run
   from a child to its parent. Short labels show the leaf and note count.
   The list retains full paths. A note can count in several topics.
   **Untagged** contains notes with no tags; **All notes** bypasses groups.
2. **Notes** shows the links between notes on the current page. Choose
   **Local graph** on a note to see its neighbors beyond that page.
3. **Blocks** shows the indexed blocks of one note. **Contains** marks
   heading and list hierarchy, distinct from explicit block links.
   Counts include resolved links across notes, not containment. **Follow link**
   visits an outbound destination, asking which one when needed. Opening
   a block checks the note revision before jumping to its source position.

**Block graph** (`M-x md-notes-block-graph`). This is a workspace view,
not an outline. Every edge joins the block containing an active reference
or embed to its unique target, even when both are in the same file.
Ordinary file links and containment do not count. For example, put two
paragraphs in one file:

```markdown
Roof catchment
feeds:: [Tank](md-block:mb-11111111111111111111111111111111)

Garden beds
use:: [Drip line](md-block:mb-22222222222222222222222222222222)
```

In a second file, add the two targets:

```markdown
Tank <!-- md-block:mb-11111111111111111111111111111111 -->

Drip line <!-- md-block:mb-22222222222222222222222222222222 -->
```

The graph has four nodes, not two. Each list row shows one link with
both paths and line numbers. Click either endpoint to open it. Repeated
titles may have temporary letters for clarity. Parallel links share an
arrow; self-references appear in the list. Pages contain whole connections
in source order, not a random sample of disconnected nodes.

Use **Focus block** (`M-x md-graph-focus-block`) from Markdown source,
an outline entry or a graph endpoint. On a diagram, choose the visible
block by label and source location. Focus includes even an isolated block.
Choose **All block links** to return to the workspace or **Back** to
retrace your steps. These actions also work via `md-act` and Embark.

Browsing does not create IDs or save drafts. A source without an ID is
identified only within its checked note revision. After editing it, reopen
the focus from source. A uniquely marked block can move between notes
and still be found on refresh. Missing or duplicate targets do not create
edges. Whiteboard references still require persistent IDs for blocks.

Click a concept or use `n` / `p` and `RET`. In the local view this refocuses
the graph (the center opens its note). In the global view it zooms in or
opens the block. Choose **Zoom out** to return to the parent page. All
views offer `b` for history, `o` to open a note or block, `g` to refresh
and `q` to close. Use `f` for a literal title or path search, including
isolated notes. Refine the search if the first 80 matches omit your note.

Page and view actions are buttons below the list and are available via
`M-x md-act` or `md-embark-mode`. Object actions depend on the topic,
note or block at point. Terminals, narrow windows and builds without SVG
use the same list without the diagram. No graph view assigns new shortcuts.

The note graph and reference view recognize active block links, embeds, wiki
links and relative Markdown file links ending in `.md`, optionally with a
fragment. File fragments are grouped at the note level. Images, code examples,
URLs and unsupported structures are not treated as edges. Missing,
out-of-root or ambiguous targets never produce guessed jumps.

## Board relationships

The [optional excali-mode bridge](whiteboard.md)
lets you turn a drawing into a Markdown property. It does not turn the
graph into a drawing editor. Draw a single-headed arrow between two
different Markdown reference cards, then select the arrow or its label.
Use `M-x md-act` or Embark. No action runs automatically when you open,
save or edit a drawing.

| Action | Command | Effect after confirmation |
| --- | --- | --- |
| Create knowledge relation | `md-board-write-relation` | Add a new field on the card at the tail. |
| Rename relation | `md-board-rename-relation` | Rename the field and the visible arrow label. |
| Reverse relation | `md-board-reverse-relation` | Move the field to the other owner, rebuild the link and swap arrowheads. |
| Remove relation from Markdown | `md-board-remove-relation` | Delete the checked field. Keep the arrow and its label. |
| Detach arrow only | `md-board-detach-relation` | Clear only the drawing's association, even if the field has drifted. |
| Undo last relation edit | `md-board-undo-relation` | Restore both the last drawing step and the affected drafts. |

The prompt offers field names from existing links and the owner's schema.
Review the file, owner line and proposed field edits. Creating, renaming
and reversing require a **vacant** destination field. No existing value is
overwritten, adopted or appended to, even for `nodes`. Fields with a
declared type must be `node` or `nodes` and accept the target. Type
selectors, title, tags and built-in task keys are reserved. Ambiguous IDs,
stale sources, conflicting schemas and unsupported owners stop the edit.
If either side of a reversal fails, both draft changes are rolled back.

A block owner uses `浇灌:: [香草菜园](md-block:mb-…)` under its first line.
A note owner uses simple front matter, for example:

```yaml
---
浇灌: "[香草菜园](garden.md)"
---
```

Note targets use relative, URL-encoded paths; block targets use existing
persistent IDs. The same links work when typed by hand. For front matter,
only a whole, literal link in a supported field counts. A comment, prose
containing a link, complex YAML or a title is not a relationship. Note
fields contribute to the note graph and references, not a fabricated
source block. A block target also receives a backlink. Use the block
graph for block-to-block links, including within one file.

Markdown is authoritative. The effective index sees unsaved fields;
they reach the persistent SQLite cache only from saved Markdown. Refresh
an open graph, database or backlinks view to see the current snapshot.
Save each changed note and the drawing separately. An arrow stores its
visible label and an opaque check value, not a copy of the property value.
If you change a field, label or endpoint independently, the board will
not guess how to reconcile it. Inspect the source or detach the arrow.

Coordinated undo is available for the latest confirmed field change on
this live board, before saving the drafts or changing the scene or either
source. Reopening the board or disabling `md-board-mode` clears it.
Normal undo belongs to its own editor: undoing or deleting a drawing
element never deletes a Markdown field.

## Performance and limits

The visual reference worker runs in a separate local Emacs. It reads effective
note sources, including unsaved drafts, through a pipe and caches only the
requested results. Saves and applied edits trigger coalesced updates.
Use **Backlinks: Refresh** in `embark-act` after external edits, renames or uncommitted changes elsewhere.

Switching notes enumerates filenames. Literal full-text search, editing
guards, block lookup and the visual reference worker keep their own source
checks; they do not rely on potentially stale index data. Ordinary typing,
scrolling and draft preview updates do not walk the directory. No note
content is sent to a remote service.

The SQLite table decodes just the visible page (200 rows by default).
All graphs use the current index revision, not a whole-workspace edge
snapshot. Moving around a graph does not rescan the directory. Each view
keeps up to 16 recent query results and lays out only the current page.
Refresh after changes; a newer index revision invalidates old navigation.
The SQLite cache also indexes the links in note properties.
It is rebuilt on first use, without modifying older caches or Markdown.
Directory scanning and disk parsing can run in the background. Topic
counts, high-degree neighborhoods, multi-hop queries and SVG rendering
still cost foreground time. The memory backend also sorts paths in Lisp.

Simple conditions of an embedded view use the index: `=`, `has` for tags, numeric
comparisons and links, joined by `and`. With 5,000 synthetic notes these queries took
0.2–7 ms. Any other condition, and a formula that filters, sorts, groups or totals,
is computed for each note first. That took about 30–110 ms per query with compiled
code, and two to five times as long from source files. Emacs waits for it, but
identical queries share the result until the index changes.

In an older measurement, one macOS Emacs 32 batch run used 10,000 short synthetic
notes and one host. Initial SQLite indexing took 1.69 s. On that warm index,
an eight-row preview with a numeric filter, descending sort and calculated
column took 10.1 ms. Nine more copies together took 3.2 ms. A summary and a
three-column board took 6.0 and 18.6 ms respectively. The same workload on
the memory backend took 32.9 ms for the first table. Both backends ran
three distinct queries and no directory walks after the initial index,
including 1,000 repeated checks of the same viewport. These are local
measurements, not worst-case latency bounds.

In one byte-compiled macOS Emacs 32 trial with 50,000 synthetic short
notes, 100,000 blocks and a live draft, the table command returned in
9 ms. The first checked page was ready in 8.45 s; closing and reopening
the index with a full directory check took 2.20 s. During the initial
scan, 200 synthetic self-inserts with forced redisplay had median / p95
latency 0.26 / 0.80 ms. These numbers describe one local workload, not a
guarantee for large individual files or real note libraries.

In a separate GUI trial of the same size, 42 alternating switches between
a three-condition view (668 matches) and a draft-only tag view (one match)
took 24.8 ms median and 27.1 ms p95 including redisplay. The warm index
needed no directory scan, note reread or column aggregate refresh.

With 50,000 synthetic notes, one live draft and ten categories, grouping
by category and summarizing ratings took 37.4 ms median including GUI
redisplay in nine runs on Emacs 32. With two filters and 6,668 matching
notes, the median was 20.6 ms. These are warm index measurements, not
initial scan times.

For historical context see the [Elisp baseline](store-benchmark.md) and
[closed-file SQLite prototype](sqlite-benchmark.md). The prototype is not
the production backend and cannot be used to test unsaved drafts.
