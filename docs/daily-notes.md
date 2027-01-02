# Daily notes

`M-x md-daily-today` opens today's note and starts it when there is none. A
new note is an unsaved draft; nothing is written until you save it. **Earlier
day** in `embark-act` (`md-daily-previous`) and **Later day** in `embark-act`
(`md-daily-next`) move to the nearest earlier and later day that has a note,
and `M-x md-daily-goto` picks any day from a calendar, which starts at the
day of the note you are in.

With `(setopt md-mode-command-prefix "C-c n")`, `C-c n .` runs
`md-daily-today`.

Each day is a file such as `daily/2027-01-01.md` in the workspace, the layout
the Daily notes plugin of Obsidian reads when its folder is set to `daily`.

**Recent daily notes** in `embark-act` (`md-daily-view`) shows the recent
days one below the other, the newest first. The view is read-only: `RET`
opens the day at point, `n` and `p` move between days, `m` or the button at
the end adds earlier days, `t` opens today and `g` reads the notes again.
Unsaved text of an open note shows too. Saved `md-view` blocks in a daily
note are shown as written there.

`M-x md-daily-insert-link` picks a day and inserts `[[2027-01-05]]`. No note
is made then; following the link to a day without a note starts its draft in
`daily/`.

| Option | Default | Purpose |
|--------|---------|---------|
| `md-daily-directory` | `"daily"` | Folder of the daily notes, relative to the workspace |
| `md-daily-date-format` | `"%Y-%m-%d"` | Name of a day, with `%Y`, `%m` and `%d` each once |
| `md-daily-template` | `nil` | Note whose text starts a new day, relative to the workspace |
| `md-daily-view-days` | `7` | Days the view shows at first, and adds when asked |

In a template, `{{date}}`, `{{time}}` and `{{title}}` are replaced as in
Obsidian, and so are `{{date:YYYY-MM-DD}}` and `{{time:HH:mm}}` with the
common tokens. A placeholder with other tokens stays as written.
