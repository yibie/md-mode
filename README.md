# md-mode

[简体中文](README.zh-CN.md)

`md-mode` is an Emacs major mode for writing and reading Markdown notes with
live styling, Org-inspired structural editing, an in-buffer Rendered view, and
an optional local notes workspace. Your notes remain plain `.md` files on disk.

![Moving and promoting Markdown headings in md-mode](docs/demo.gif)

[Watch the complete 87-second demo](docs/demo.mp4).

## Requirements and installation

Requirements:

- Emacs 29.1 or newer
- [TextUI](https://github.com/yibie/textui) 0.7.0 or newer
- [Embark](https://github.com/oantolin/embark) 1.1 or newer (from GNU ELPA)

Optional local tools add LaTeX math, Mermaid, PlantUML, Graphviz, and Typst
previews; see [Rendered view and Obsidian syntax](docs/rendered-view.md#optional-math-and-diagram-previews).

Install TextUI first, then `md-mode`, with `package-vc-install`:

```text
M-x package-vc-install RET https://github.com/yibie/textui RET
M-x package-vc-install RET https://github.com/yibie/md-mode RET
```

Or clone both repositories and add them to `load-path`:

```sh
git clone https://github.com/yibie/textui.git
git clone https://github.com/yibie/md-mode.git
```

```elisp
(add-to-list 'load-path "/path/to/textui")
(add-to-list 'load-path "/path/to/md-mode")
(require 'md-mode)
```

For `straight.el` users:

```elisp
(use-package textui
  :straight (:type git :host github :repo "yibie/textui"))

(use-package md-mode
  :straight (:type git :host github :repo "yibie/md-mode")
  :mode ("\\.md\\'" . md-mode))
```

`md-mode` binds no keys for its note commands. An example to start from:

```elisp
(use-package md-mode
  :mode ("\\.md\\'" . md-mode)
  :custom
  (md-notes-directory "~/notes/")
  ;; Optional: saving a note gives every block an ID, so any block
  ;; can be linked to without changing its note.
  (md-block-auto-id t)
  ;; Optional keys for today, new, switch, search and link to a block.
  (md-mode-command-prefix "C-c n")
  :config
  (md-embark-mode 1))

(use-package embark
  :bind ("C-." . embark-act))
```

## How to use it

### 1. Open a note and switch views

Open any `.md` file. `md-mode` starts in **Edit view**, where the buffer holds
ordinary Markdown text styled live as you type. Press `C-c C-v` to switch to
the read-only **Rendered view** with markup hidden, aligned lists, and wrapped
tables; press `C-c C-v` again to return to the exact editable source.

![Edit view showing live-styled Markdown source](docs/images/edit-view.png)

*Edit view: plain Markdown source with live styling.*

![Rendered view of the same Markdown note](docs/images/rendered-view.png)

*Rendered view (`C-c C-v`): hidden markup, bullets, aligned lists, and styled blocks.*

### 2. Edit headings, lists, tasks, tables, and links

Common keys in Edit view:

| Key | Action |
|---|---|
| `TAB` / `S-TAB` | Fold or reveal a heading, front matter, or fenced code block / cycle the whole buffer |
| `C-RET` | Insert a same-level heading |
| `M-Left` / `M-Right` | Promote or demote a heading subtree, outdent or indent a list item, or move a table column |
| `M-Up` / `M-Down` | Move the current heading, list item, or table row |
| `M-RET` / `M-S-RET` | Continue a list / insert an unchecked task (`- [ ]`) |
| `C-c C-c` | Toggle a task, align a table, or run a fenced code block |
| `C-c \|` | Create a table, or align the table at point |
| `C-c C-t` | Toggle the live heading TOC beside the buffer |
| `C-c C-l` / `C-c C-o` | Insert or edit a link / open the link at point |
| `C-c C-v` | Toggle between Edit view and Rendered view |

In Rendered view, `SPC` and `DEL` scroll by page, `n` and `p` move between
headings, and `g` re-renders from the source. See [Key bindings and links](docs/keys.md)
for the complete list.

### 3. Turn on the notes folder and open today's daily note

Set `md-notes-directory` to a local directory of `.md` files (as in the
`use-package` example above). Workspace views build a local, disposable index
on demand, not at Emacs startup.

With `(setopt md-mode-command-prefix "C-c n")`, five frequent note commands
get short keys:

| Key | Command | What it does |
|---|---|---|
| `C-c n .` | `md-daily-today` | Open today's daily note (starts an unsaved draft if it does not exist) |
| `C-c n n` | `md-notes-new` | Start a new unsaved note |
| `C-c n f` | `md-notes-switch` | Switch to a note in the workspace |
| `C-c n /` | `md-notes-search` | Search literal text across notes |
| `C-c n l` | `md-block-insert-link` | Insert a link to a block in any workspace note |

Daily notes live under `daily/` by default (for example `daily/2027-01-01.md`).
See [Daily notes](docs/daily-notes.md) for calendar navigation, templates, and
the read-only recent daily notes view.

### 4. Link to and embed blocks

Press `C-c n l` (`M-x md-block-insert-link`) to link to any heading, paragraph,
or list item in the workspace. When `md-block-auto-id` is `t`, saving a note
assigns hidden `<!-- md-block:... -->` IDs so linking to a block does not
modify its source note; otherwise an ID is added when you first link to it.

To show a live read-only excerpt of a block inside another note, put point on an
empty paragraph, choose **Insert embedded block** in `embark-act`, enable
**Toggle visual backlinks** in `embark-act`, and press `C-c C-v`.

![Embedded blocks shown with children, a table, and code in Rendered view](docs/images/embedded-block.png)

*Embedded blocks in Rendered view: a nested list and a heading section with a table and code block.*

### 5. Act on the thing at point with Embark

Most note and workspace commands have no global key bindings. Instead, with
`md-embark-mode` enabled, press your `embark-act` key (`C-.` in the example
config) on anything in a note or view:

- Embark targets the object at point (a task, tag, link, heading, table,
  code block, formula, embedded block, or block), the current note, and the
  notes folder. Press `embark-cycle` to move between them.
- Each target offers single-key actions (for example, `l` copies a link to a
  block, `x` moves it, `.` opens today's daily note), and `RET` lists all
  actions for that target by name.
- `M-x md-act` lists the same context-aware actions without Embark keys, and
  `M-x md-notes-command-menu` lists all workspace commands.

## More features

- [Key bindings and links](docs/keys.md) — full editing and reading key tables, heading and line-number links, and Org custom link types.
- [Rendered view and Obsidian syntax](docs/rendered-view.md) — list bullets, responsive tables, line wrapping, optional math/diagram previews, highlights, comments, footnotes, callouts, and `![[...]]` embeds.
- [Customization](docs/customization.md) — option tables, heading scaling, CJK fallback fonts, proportional fonts, and an alternative `C-c m` key config.
- [Actions with Embark](docs/embark.md) — target types, `md-embark-…-map` keymaps, `md-act`, and extending actions with `md-action-extra-commands`.
- [Local note workspace](docs/workspace.md) — wiki links and uncreated concepts, property database, Kanban boards, grouped statistics, named and embedded `md-view` queries, SQLite index, and concept/block graphs.
- [Daily notes](docs/daily-notes.md) — daily files, calendar jumping, recent daily notes stream, date links, and template placeholders.
- [Properties and tasks](docs/properties.md) — note and block fields, `md-schema` types, nested `#a/b/c` tags, inline task controls, agenda, calendar, and TextUI task planner.
- [Block links and moves](docs/block-links.md) — persistent block IDs, visual backlinks, embedded blocks, safe cross-note moves, recovery, and hard-wrapped export.
- [Cards and video playback](docs/cards-and-media.md) — inline cards for X, YouTube, and GitHub links, plus YouTube playback and timestamp links with `mpv`.
- [Run code blocks](docs/code-blocks.md) — execute fenced code blocks with Org Babel and keep output in a `result` block.
- [Typst snippets and export](docs/typst.md) — preview Typst fences and Markdown formulas, and export notes to `.typ` or `.pdf`.
- [Whiteboard references](docs/whiteboard.md) — optional `excali-mode` bridge to place note/block cards and write knowledge relations back to Markdown.
- [Scope and comparison with markdown-mode](docs/scope-and-comparison.md) — why `md-mode` exists, how it compares with `markdown-mode`, and what is outside its scope.

## Development and license

See [Development](docs/development.md) for running the ERT test suite and the
module layout of the TextUI-based renderer.

`md-mode` and its renderer are licensed under GPLv3 or later; see
[LICENSE](LICENSE).
