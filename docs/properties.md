# Properties and tasks

Try this in a [disposable workspace](workspace.md#try-it-without-your-notes).
Enable `md-mode` and set `md-block-directory` explicitly. Markdown is the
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
  reveals `::`. `C-c b v` also reveals the raw delimiters in this buffer.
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

`C-c b p` opens a TextUI side panel. At a block with local fields it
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

`C-c b P` invokes the direct note prompt. `C-u C-c b p` still removes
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
  block that already has a unique persistent ID. To make a block a target,
  explicitly run `C-c b i` there and confirm. Browsing never assigns IDs.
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
