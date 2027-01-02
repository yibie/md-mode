# Properties and tasks

Try this in a [disposable workspace](workspace.md#try-it-without-your-notes).
Enable `md-mode` and set `md-notes-directory` explicitly. Markdown is the
source of truth. Indexes, suggestions, default values, reverse relations
and rendered rows do not write to notes.

## One note, several objects

```markdown
---
type: Book
title: "City lights"
project: Winter
---

## Chapter one
status:: Reading

The first tram passed the empty bridge.
page:: 42

- [ ] Collect quotations
  scheduled:: 2026-12-30
  deadline:: 2027-01-03
  priority:: A
```

- The note uses [simple front matter](workspace.md#properties-and-database).
  A heading, ordinary paragraph, unordered item or checkbox task can have
  consecutive `key:: value` lines **immediately below its first line**.
  Indent list properties to the item's content column (two spaces here).
  Leave a blank line between heading fields and the next paragraph.
  A detached line or an arbitrary occurrence of `::` in prose is not a field.
- Use simple names, e.g. `状态`, `page` or `reading_status`. Values are
  single lines. The block editor rejects surrounding whitespace, control
  characters, pipes and HTML comments. Code, comments, opaque structures
  and ambiguous or duplicate fields are not targets for automatic rewriting.
  The conservative parser is not a full Markdown or YAML parser.
- In source, the separator appears as a muted dot. Point on the field
  reveals `::`. **Toggle block IDs** in `embark-act` also reveals the raw delimiters in this buffer.
  The actual text, clipboard semantics and saved bytes do not change.
  Display refresh after structural edits is deferred until idle.
- Use `M-x md-property-refresh-completions` or open the property panel
  once to prepare the workspace vocabulary. On a continuation line type
  `::`, optionally part of a name, then `M-TAB` (`completion-at-point`).
  Choosing `status` leaves `status:: `. Complete again for values previously
  used for **this field** across notes and blocks. A CAPF frontend can
  show this automatically. You can always type a new field or value directly.
  The completion path reads a snapshot, not the filesystem or SQLite.
  Refresh it after other edits. Only a fresh snapshot sees new drafts.

## Property panel

**Properties** in `embark-act` opens a TextUI side panel. At a block with local fields it
starts on that block; otherwise it starts on the note. Use `b` to create
a block's first field. The panel follows explicit targets, not every
cursor movement in another window.

| Key | Action |
| --- | --- |
| `N` / `b` | Inspect note front matter / the block at source point. |
| `TAB` / `S-TAB` | Next / previous field. |
| `RET` / `SPC` / click | Edit a field or toggle a checkbox. `C-g` cancels a prompt. |
| `a` / `d` | Add a field / remove its local value. |
| `t` / `r` | Choose a type / inspect typed incoming and outgoing links. |
| `g` / `q` | Refresh from source point / close. |

**Set a note property** in `embark-act` invokes the direct note prompt. `C-u M-x md-property-panel` still removes
a note field. Edits apply to the live source, including unsaved drafts.
The source buffer owns undo; save there normally. Reopen or refresh
a stale snapshot. Do not work around a conflict by blindly reapplying
an old position. Narrowed buffers are not writable through these commands.

## Define a type in Markdown

Put these **top-level, closed, three-backtick** declarations in any
workspace note. A four-backtick wrapper keeps examples literal.

````markdown
```md-schema
tag: Work
status: choice Planned,Reading,Finished = Planned
favorite: checkbox = false
```

```md-schema
tag: Book
extends: Work
author: node Person
editors: nodes Person
subjects: multi
published: date
pages: number
homepage: url
```

```md-schema
tag: Person
region: text
```
````

Assign a type with `type: Book` in front matter, `type:: Book` on a block,
or the selector `类型`. A leading `#` is optional on the **value**; quote
it in YAML. A mention such as `#Book` in prose never opts an object in.
Names are case sensitive. Undeclared fields remain editable as text.

Use `extends: Work, AnotherParent` for multiple parents. Duplicate fields
in different parents must agree. Cycles, missing parents, conflicting
definitions, duplicate tags and malformed declarations are reported,
not guessed. Fix the declaration in source. There is no evaluation of
Lisp, SQL or template expressions from these declarations.

- `choice` lists comma-separated alternatives. `number` accepts signed
  decimals. `date` uses ISO `YYYY-MM-DD` and the bundled Org date reader.
  `checkbox` toggles `true` / `false`. `url` accepts HTTP(S).
- `multi` and `nodes` use semicolon-separated values, in order, with no
  empty or duplicate entries. `node` holds one Markdown link. A target
  constraint includes descendants of the named type. Use a real note or a
  block that already has a unique persistent ID. With no target constraint
  the choices are notes and headings; a prefix argument offers every block
  that has an ID. Browsing never assigns IDs.
  Links use relative Markdown paths or `md-block:` URLs. The `r` view
  derives reverse links from declared relations, not a second editable
  field. Moving a file can break relative links. External renames are
  not repaired automatically.
- A default follows ` = ` and is virtual until explicitly set. Node fields
  do not accept defaults. Changing a type can prompt about incompatible
  values, but does not convert them. Manual source edits remain free text.
  Run `M-x md-property-check-types` on a schema draft to preview incompatible
  local values, missing targets and duplicate target IDs. Visit a result
  to fix its source. This command performs no migration.
- Schema inheritance and **value** inheritance are separate. The latter
  defaults to off. For example, evaluate
  `(setq md-property-inherit '("project" "项目"))`. The nearest enclosing
  heading with an explicit value wins, then the note, then the schema
  default. Local values, even empty ones, take precedence. The panel
  shows the inherited source. Edit to override; remove to inherit again.
  Type selectors never inherit.

## Nested tags

Write the full path in Markdown. No separate parent records are needed.

```markdown
## 设计 #工作/设计

- [ ] 整理快捷键 #工作/开发/工具/编辑器
  tags:: 本周, #工作/开发/工具/编辑器
- [ ] 购买胶卷 #生活/摄影
```

In notes under `md-notes-directory`, both source and reading views show
`#编辑器`. In source, moving into the tag reveals only that path. Moving to
the next punctuation mark, space or line end folds it again. Hover to
see the hierarchy. **Toggle block IDs** in `embark-act` switches all paths along with block markup in
this buffer. Copy and save keep the full paths. Set `md-tag-compact` to
`nil` before opening a note to always show full paths. Scoped table,
agenda and board titles use cached short labels, not new tag identities.

- Type `#` to see up to three suggestions. Use `TAB` while hints are
  visible or `M-TAB` for standard completion. The slash in `#工作/`
  continues a path rather than invoking the task field prompt. Local
  suggestions use the last display pass; use `M-x md-property-refresh-completions`
  to prepare workspace choices. Typing does not scan notes or query SQLite.
- Click a tag or press `C-c C-o` on it for matching objects. Use **Find tag** in `embark-act`
  (`md-tag-find`) to pick another path, including a parent. In the example,
  `#工作` finds the heading and the first task. `#工作/开发` selects only
  the first task. Neither matches `#工作室` or `#私人/开发`. A search for
  `#编辑器` means a top-level tag, not every path with that leaf.
- Use letters (including Chinese), digits, `_` or `-` in each nonempty
  segment. Start a tag on its own line or after whitespace or a supported
  punctuation mark. `# Heading` is still a heading. Code, escapes, comments,
  ordinary Markdown links, URL fragments and type selectors are not tags.
  Only supported Markdown blocks participate; opaque containers are skipped.
- Tag filters combine the object's effective `tags` field with its own
  inline paths, removing duplicates. Inferred parents are lookup keys only:
  neither the field nor the note is rewritten. Note-level queries aggregate
  all the note's tags. An inline heading tag does not implicitly tag children.
  The usual opt-in inheritance rules still apply to the `tags` **field**.

## Query and edit

**Database** in `embark-act` still queries saved and draft note fields only. **Object properties** in `embark-act`
projects effective fields for `notes`, `headings`, `blocks` (paragraphs,
unordered items and checkbox tasks), `tasks` or `objects` (all scopes).
Filter with `F`, group with `G`, summarize with `A` and open a board with
`K`. Use `Has tag` to include descendants, or a field comparison to test
the actual stored `tags` value. In an embedded view, combine `scope: tasks`
and `tags: #工作/开发` on separate lines.
The scoped table uses source labels as titles. Dates, inherited fields
and defaults are ordinary query values. Each target is checked by file,
source digest and position, not by row number or displayed label.

````markdown
```md-view
scope: tasks
where: project = Winter
columns: title, priority, scheduled, deadline
sort: deadline asc
limit: 8
```
````

The example needs `project` inheritance enabled, or a local task value.
Omit `scope` for the original notes query. In a scoped table, use an
`md-view` declaration to persist the scope; `V` only saves note views.
A scoped query reuses the workspace index and materializes the requested
projection in memory. Large all-object queries can take longer than the
paged notes table. The saved SQLite cache now includes block labels,
schema declarations and block fields. Use the memory backend for a
session-only index. See [cache privacy](workspace.md#shared-sqlite-index-and-live-notes).

Use `e` on a table row, board card or embedded result. In a preview,
choose the row first. `C-u e` removes a local field. A group summary,
formula and preview text are not writable cells. Visit a group to edit
individual sources. An edit changes the selected draft, not the host
query, except that selecting the host itself edits its own source field.
Use `r` in a preview or `g` in a full view to refresh.

## Inline task controls

In a workspace note, the checkbox in the example above has three clickable
labels beside its title: `A`, `Plan` and `Due`. They appear in both source and
rendered views. The two dates are independent. Open tasks show a past
deadline in red, not a past planned day. Checking the box mutes all three.
Dates outside the current year include the year. Hover for the full value.

| At a task | Action |
| --- | --- |
| **Set priority** in `embark-act` | Choose a priority, normally A, B or C. |
| **Schedule** in `embark-act` | Pick the planned work day. |
| **Set deadline** in `embark-act` | Pick the deadline. |
| `C-u` before one of these keys | Remove just that local field. |
| **Toggle block IDs** in `embark-act` | Toggle the underlying field lines and other markup in this buffer. |

Click a label to edit it or use `M-x md-task-set-field`. The Org calendar
starts on the existing date, if valid. Choose a day or type an ISO date.
`+2d` means two days from today; `++2d` means two days from the selected
field's previous value. Explicit task types can override the field readers.
The rendered view stays read-only for ordinary typing. A field command
updates the checked Markdown draft and redisplays it. Switch to source
with `C-c C-v` to undo, and save normally. Refresh other views to pick up
the draft. No property panel or new ID is required.

In **source**, type `/` at the end of a task title and immediately press
`TAB` to choose a field. Keep typing instead for a literal path or URL.
Only a successful edit consumes the slash and an optional separating space.
`C-g` at a prompt leaves the typed slash alone. Move into the property
lines (e.g. `C-e C-f` on the title) to edit them directly. Move back to the
title to compact them again. `RET` at the compact title's end, `M-RET` and
`M-S-RET` start after its fields. A plain `C-d` or `C-k` there, or `DEL` at
the start of the next line, first reveals the affected folded fields.
Explicit regions and raw lines still operate on the actual Markdown.

Only local, unambiguous fields are compacted: valid task dates, clock
ranges, effort estimates and short priorities (up to 12 letters, digits
or hyphens). Other fields and malformed values stay on their own lines.
Inherited and default values are still
available in the panel and queries. Painting and motion do not read the
index. Editing a typed task can load the workspace schema.

To change the labels, set `(setq md-task-inline-date-labels '("计划" . "截止"))`.
Set `md-task-inline` to `nil` to keep field lines visible without changing
block ID visibility. Reopen the note after changing display options.

## TODO, agenda and calendar

Use unordered Markdown checkboxes. Completion is the source `[ ]` / `[x]`
itself, not a duplicate status field. A canceled task, `[-]`, also counts as
complete; other states such as `[/]` are open. `scheduled` is the intended work day;
`deadline` is the due day. They create **separate occurrences**, even on
the same day. `priority` defaults to a choice of A, B or C when edited.
Task-specific schema declarations can supply their own definitions.

- **TODO list** in `embark-act` lists open tasks by priority; **Agenda** in `embark-act` shows dated occurrences,
  invalid dates and unscheduled tasks. **Calendar** in `embark-act` opens the month calendar.
- In a list or agenda use `RET` to visit, `x` to toggle, `s` to schedule,
  `d` to set a deadline, `P` for priority and `e` for another property.
  Prefix a property command with `C-u` to remove its local value.
- In the calendar, `n` / `p` change months and `t` returns to today.
  Counts are occurrences, not unique tasks. Use `RET` or click a day for
  that day's agenda. Invalid dates do not spill into the next month.
- `a` / `c` / `l` switch views, `D` includes or hides completed tasks,
  `g` refreshes and `q` quits. This is a local snapshot, not a notification
  scheduler, recurrence engine or external calendar sync.

## Task planner

The richer layout needs TextUI's `textui-planner.el` on the load path.
Without it, the original agenda, task list and month calendar still work.
Use `M-x md-task-today` or `M-x md-task-week` to open a planner directly.
The planner reads the same effective task fields as the property table,
including unsaved drafts. It never imports Org files or needs another
calendar database.

```markdown
- [ ] Design the next agenda
  priority:: A
  scheduled:: 2026-12-31
  time:: 09:00-11:30
  deadline:: 2027-01-03
  effort:: 150m
  project:: md-mode

- [ ] Interview readers
  scheduled:: 2027-01-01
  end:: 2027-01-03
```

The first task occupies **one** time block on December 31 and has a
separate due reminder on January 3. The second spans three days, including
the end date. Only `scheduled` plus a valid later `end` makes a range.
The agenda lists the start once; an individual day also shows ongoing
ranges. Calendar counts are scheduled and due occurrences, not occupied
days. A time or estimate alone does not assign a day.

- `time` is a local, same-day `HH:MM-HH:MM` range. Only the end may be
  `24:00`. The grid rounds outward to half hours for **display only**.
  Invalid times remain in the untimed list. Use `M-x md-property-check-types`
  to review invalid field values.
- `effort` is an estimate such as `45m` or `2h`, not elapsed time. It does
  not change a block with an explicit start and finish.
- Use `e` on a row, a field label in the note, or `M-x md-task-set-field`
  for individual properties. Editing `scheduled` directly changes that field
  alone. Use a shift or a marked move to preserve an explicit day range.

### Views and navigation

| Key | Result |
| --- | --- |
| `1` | Today or the selected day. Click a calendar day to change it. Narrow windows omit the sidebar. `TAB` folds the overdue panel; the red header opens all overdue tasks. |
| `2` | Monday through Sunday. Explicit ranges span columns; a narrow window stacks days. Open a day with `RET` to see overflow. |
| `3` | All agenda occurrences. `TAB` folds a date. Invalid dates have their own section. |
| `4` | Someday: tasks with neither scheduled day nor deadline. |
| `5` | Open the existing **task** Kanban; choose `status`, `project` or another property. Requires `textui-tiles.el`. The checkbox remains the completion state. |
| `6` or `/` | Search full task text and combine terms with `#tag` (including descendant paths) and exact `key=value` filters. For example, `design #work project=md-mode`. Text search reads matching sources on demand. |
| `7` | Pick a saved **note database** view, not a reinterpretation of that view as a task query. |
| Arrows | Move between available cells without rescanning notes. |
| `.` / `j` | Today / jump to a date. |
| `[` / `]` | Previous / next day, week, month or list page. |
| `{` / `}` | Page long result lists, including the list under a timeline or a single date. |

The grid normally shows 08:00–17:00 and extends for earlier or later
blocks. Simultaneous events share up to three lanes, depending on width.
Open the overflow link to see every occurrence. Hover over a clipped task
for its title and source. Press `g` after editing a note elsewhere.

### Scheduling safely

1. Press `m` on a task or day to toggle marks. A day marks its tasks
   once, even if both dates match. Press `M-m` at two corners to add a
   rectangle of visible cells. Marks survive page and planner tab changes.
2. Move to a day or an empty slot (arrows or click) and press `s`, or press `B` to pick a
   day. A day preserves clock times. A slot preserves the current duration,
   otherwise uses `effort`, otherwise 30 minutes. All selected tasks use
   the same start; md-mode does not schedule them back to back. A move
   crossing midnight is refused. Multiple tasks require confirmation.
3. `U` clears marks. Refreshing, editing or toggling completed tasks
   invalidates them. With no marks, `s` edits just the current scheduled day.

`S-left` / `S-right` shift only the selected occurrence by a day. Moving
a plan also moves its explicit `end`, never its deadline. `S-up` / `S-down`
raise or lower priority within A, B, C. Use `P` for custom choices.

Edits check the source revision, file state, field types and task positions.
A failed batch rolls back all participating drafts. No note is saved and no
block ID is added. Undo a successful batch **once per affected source
buffer**; there is no global cross-file undo. In a rendered note switch to
source first. Saving remains an explicit action.
