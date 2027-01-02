# Actions with Embark

Enable `md-embark-mode` and press your key for `embark-act`. The object at
point, the note and the notes folder are targets; cycle between them with
`embark-cycle`. Each has single-key actions, shown by Embark, and `RET` lists
all its actions by name. In a block, for example, `l` copies a link to it,
`w` copies it without IDs and `x` moves it; in the notes folder `.` opens
today's daily note and `/` searches. The keys are those of
`md-embark-block-map`, `md-embark-note-map`, `md-embark-workspace-map` and
the other `md-embark-…-map` keymaps, which you can change.

| On | Keys |
|---|---|
| A block | `l` copy a link to it, `m` select, `w` copy without IDs, `x` move, `b` list backlinks |
| A line that is a block link | `t` turn into an embed and back, `c` copy what is below the block |
| An embedded block in Rendered view | `o` visit the original, `e` edit it, `u` undo the last edit |
| A line that shows backlinks | `o` visit a reference, `e` expand or collapse, `g` refresh |
| A task | `t` toggle, `p` priority, `s` schedule, `d` deadline |
| A heading | `<` promote, `>` demote |
| A table | `a` align, `r` insert a row, `c` insert a column |
| A link | `o` open, `w` copy the address |
| A tag | `f` find it and the tags below it |
| A daily note | `p` earlier day, `n` later day |
| The note | `v` Rendered view, `B` visual backlinks, `g` graph, `G` global graph, `p` properties, `r` references, `f` focus the block in the graph, `I` show IDs |
| The notes folder | `.` today, `y` recent days, `n` new note, `f` switch, `/` search, `j` jump to a block, `#` find a tag, `l` link to a block, `E` embed a block, `V` saved view, `P` set a property, `T` TODO list, `A` agenda, `C` calendar, `K` Kanban, `d` database, `D` object properties, `u` undo a move, `R` recover a block |

`M-x md-act` lists the same actions by name without Embark's keys, and
`M-x md-notes-command-menu` lists every command without looking at point.
The choices come from the objects at point. For example:

- On a hierarchical tag in a checkbox, find the full tag path and its
  descendants, toggle the task, or act on the note.
- On a formula, preview it with Typst. On a Typst fence, preview just that
  fence. On the note, choose **Export Typst source** or **Export PDF via
  Typst**.
- On a fenced code block, [run the code](code-blocks.md).
- On an occupied timeline cell, visit or edit the **task**, copy the **time
  slot**, or open the **day**. Select **Toggle mark** on another task first
  to schedule that marked task in the slot or on the day. This changes its
  draft, not the task under the cursor. An empty slot has no task actions.
- Links, headings, tables, embedded blocks, saved views, database results
  and Kanban cards have their own choices.

`embark-dwim` goes straight to the first object's list. Per-type defaults
and keymaps that exist already win. No keys are bound outside Embark.
The approach follows [org-other-agenda](https://github.com/yibie/org-other-agenda):
a single cell can expose `md-task`, `md-slot` and `md-day` independently.
Extend either menu with `md-action-extra-commands`, for example:

```elisp
(with-eval-after-load 'md-mode
  (setq md-action-extra-commands '((md-note count-words)))
  (md-embark-mode 1))
```
