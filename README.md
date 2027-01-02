# md-mode

Markdown in Emacs with live styling, source-preserving tables, a live
document outline, and an Org-inspired editing workflow.

`md-mode` is an opinionated major mode for people who enjoy the direct,
structural editing of Org mode but need their files to remain ordinary
Markdown.

For a directory of connected notes, see the [local workspace guide](docs/workspace.md).
Press `C-c /` for the command menu. Notes stay in Markdown files. Workspace
views build a local, disposable index on demand, not at Emacs startup.

It provides two views of the same buffer:

- **Edit view** keeps the original Markdown as buffer text while font-lock
  styles headings, emphasis, links, blockquotes, callouts, fenced code, and
  tables.
- **Rendered view** removes the visible markup and presents a read-only,
  in-buffer rendering. `C-c C-v` returns to the exact editable source.

## Demo

![Moving and promoting Markdown headings in md-mode](docs/demo.gif)

[Watch the complete 87-second demo](docs/demo.mp4).

[Watch rendered tables with mixed CJK, emoji and code cells reflow while the
window is resized](https://github.com/yibie/md-mode/releases/download/v0.4.1/md-mode-0.4.1-table-resize.mp4)
(0.4.1 release).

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
| Workflow         | Compact Org-style key set with a built-in per-buffer TOC                          | Extensive command set covering more Markdown conventions                                         |
| Scope            | Common Markdown/GFM authoring, currently focused on .md files and ATX headings | Multiple filename conventions, markdown-mode, gfm-mode, extensions, export, and integrations |

Choose `md-mode` when the editing surface itself matters most: you want a
document that looks structured while it remains editable, and you want
same-buffer rendering without an external command.

Choose `markdown-mode` when format coverage, export pipelines, mature
integrations, or long-term compatibility are more important.

## Requirements

- Emacs 29.1 or newer
- [TextUI](https://github.com/yibie/textui) 0.7.0 or newer. The renderer
  lays out rendered tables through TextUI's block-widget protocol and shares
  column widths out with its layout geometry.

Optional Rendered-view integrations:

- LaTeX math (`\(…\)`, `\[…\]`, `$$…$$`, and fenced `math`/`latex`):
  `latex` plus `dvisvgm`.
- Fenced `mermaid` diagrams: Mermaid CLI (`mmdc`) and a local Chrome or
  Chromium installation.
- Fenced `plantuml`/`puml` diagrams: the local PlantUML CLI.
- Fenced `dot`/`graphviz` diagrams: the local Graphviz `dot` executable.
- Fenced `typst`/`typ` snippets: the local `typst` executable and a graphical
  Emacs with SVG support. Automatic compilation is off by default.

All integrations render asynchronously and cache generated images under
`md-render-cache-directory`. Missing tools leave math literal or diagrams as
normal source blocks. Typst can download imported packages; preview only
trusted snippets.
PlantUML runs with its `SANDBOX` security profile, and Graphviz runs in its
restricted server mode to limit external resource loading.

## Installation

Install TextUI first, then `md-mode`, directly from the repositories:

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

Files ending in `.md` will then open in `md-mode`.

## Quick start

Open a Markdown file and edit normally. The source stays writable and is
styled as you type.

- Press `TAB` on a heading, front matter opener, or fenced code opener to fold
  or reveal it.
- Press `C-c C-c` on `- [ ]` to toggle it to `- [x]`. Tasks may have
  [other states](#syntax-shared-with-obsidian), such as `- [/]`.
- Press `M-S-RET` to create another task.
- Press `C-c |` outside a table to create one, or inside a table to align it.
- Press `C-c C-t` to open a live heading TOC beside the document.
- Press `C-c C-v` to enter the complete rendered view; press it again to
  restore the source.

## Key bindings

### Headings and structure

| Key               | Action                                            |
|-------------------|---------------------------------------------------|
| C-c C-n / C-c C-p | Next / previous heading                           |
| TAB / S-TAB       | Cycle a section or block / cycle the whole document |
| C-RET             | Insert a same-level heading                       |
| M-Left / M-Right  | Promote / demote a heading subtree                |
| M-Up / M-Down     | Move the current heading, list item, or table row |
| C-c C-u           | Move to the parent heading                        |
| C-c C-f / C-c C-b | Next / previous same-level heading                |
| C-c C-j           | Jump to a selected heading                        |
| C-c C-t           | Toggle the live heading TOC (`md-mode-toggle-toc`) |
| C-c @             | Mark the current subtree                          |
| M-h               | Mark the current structural element               |

### Rendered view

After `C-c C-v`, the buffer is read-only and these reading-oriented
bindings take precedence over the editing bindings.  They disappear when
the source view is restored.

| Key        | Action                                      |
|------------|---------------------------------------------|
| SPC        | Scroll down one page                         |
| DEL / S-SPC | Scroll up one page                           |
| n / p      | Move to the next / previous heading          |
| TAB        | Move to the next heading, wrapping to first  |
| g          | Re-render from the current Markdown source  |
| C-c C-v    | Return to the editable source view           |

### Lists and tasks

| Key              | Action                                   |
|------------------|------------------------------------------|
| M-RET            | Continue an ordered or unordered list    |
| M-S-RET          | Insert an unchecked task                 |
| C-c C-c          | Toggle the task at point                 |
| C-c -            | Cycle unordered and ordered list markers |
| M-Left / M-Right | Outdent / indent a list item             |
| M-Up / M-Down    | Move a list item                         |

Rendered view shows a bullet for `-`, `*` and `+`, one for each nesting depth,
and starts the text of bulleted and numbered items at one column, so `9.` and
`10.` line up in a proportional font too. Set `md-render-list-bullets` to other bullets, or
to `nil` to see the markers as written. `md-render-list-marker-width`
sets the distance from a marker to its text; a list that counts past 9 gets
more. The `md-render-list-marker` face
colors bullets and numbers. List items inside block quotes and callouts are
shown as written.

### Code blocks

| Key     | Action                                          |
|---------|-------------------------------------------------|
| C-c C-c | [Run the code](#run-code-blocks) in either view |

### Tables

| Key                        | Action                                      |
|----------------------------|---------------------------------------------|
| C-c \|                     | Create or align (`md-mode-table`)            |
| M-x md-mode-insert-table   | Create a sized table (default: 3 × 2)        |
| TAB                        | Align the table and move to the next cell   |
| C-c C-c                    | Align the table                             |
| M-Left / M-Right           | Move the current column                     |
| M-Up / M-Down              | Move the current row                        |
| M-S-Left / M-S-Right       | Delete / insert a column                    |
| M-S-Up / M-S-Down          | Delete / insert a row                       |
| M-x md-mode-delete-table   | Delete the complete table at point          |

Rows wider than the window overflow the window edge (`truncate-lines`
is enabled) and the view follows the cursor as it moves right — the
source row stays on one line, as Markdown requires.  Prefer the
old fringe-dots clipping?  Set `md-mode-clip-wide-tables` to `t`.
In the rendered view (`C-c C-v`), wide tables wrap to the window
width instead, with long cells spread over several lines.  Set
`md-render-table-wrap-columns` to `nil` to render them at natural
width and scroll with the cursor, as in the edit view.

Graphical table layouts keep words intact when space allows.  If the
combined word widths cannot fit, long words wrap inside their cells rather
than forcing the table wider than the window.  Complete graphemes (such as
combined emoji), cell padding and borders are never dropped; extremely
narrow windows that cannot fit these minimums can still overflow.

Rendered tables are laid out when rendered, when the window width changes,
and after text scaling; ordinary scrolling does not relayout them.  Layout
cost grows roughly linearly with table size.  In a four-column mixed CJK/ASCII
benchmark, a 100-row table took about 43 ms to render and 46 ms to relayout;
300 rows took about 90–95 ms, and 1,000 rows about 290 ms.  Large tables remain
cheap to restore to source (about 2 ms at 1,000 rows).  Window resizes are
debounced: layout runs once the resize has been idle for
`md-mode-table-relayout-delay` seconds (0.15 by default) instead of on every
drag step, and cell measurements are cached per buffer, so repeated relayouts
of the same table only measure text that wraps at new positions.  Column
widths start from each column's longest unbreakable token (capped at half the
available width), so short columns keep their natural width instead of being
squeezed to one character by a very long neighbour.  When the same buffer is visible in windows of different widths,
automatic relayout is skipped because one text buffer cannot hold two
different physical layouts simultaneously.

Other long rendered lines remain horizontally scrollable by default.
Set `md-render-wrap-lines` to `t` to wrap them at the window edge;
list-item continuations align with their content and heading
continuations retain their heading styling.

### Links and blocks

| Key       | Action                                    |
|-----------|-------------------------------------------|
| C-c C-l   | Insert or edit a web, file, email, image, or custom link |
| C-c C-i   | Insert or edit an image                   |
| C-c C-o   | Open the link at point                    |
| C-c C-s q | Insert a blockquote                       |
| C-c C-s c | Insert inline code or a fenced code block |
| C-c C-s a | Insert a callout that GitHub also shows   |
| C-c C-v   | Toggle editable source and rendered view  |

Both views follow relative paths, percent-encoded file names, ATX heading
anchors (`note.md#heading` and `#heading`), and source lines (`file.txt#L12`
or `file.txt:12`). A numbered line in a rendered Markdown note opens its
source so the line number matches the file.

### Custom link types

Link types come from Org. `C-c C-l` lists every type that Org knows, after
`web`, `file`, `email` and `image`, and following a link calls the function
that Org has for its type. Register your own type as you would for Org:

```elisp
(require 'ol)

(defun my-open-ticket (id _arg)
  "Open ticket ID in the browser."
  (browse-url (concat "https://tickets.example.com/" id)))

(org-link-set-parameters "ticket" :follow #'my-open-ticket)
```

A type with a `:complete` function uses it to choose the target. Loading Org
waits until you insert a link or follow one of these types.

Links are saved as `[label](type:target)`. md-mode opens `http`, `https`,
`ftp`, `mailto`, `file` and `md-block` links itself, whatever Org has for
them. It does not follow Org's `elisp:` and `shell:` links, and a link with a
type that Org does not know is not opened.

## Customization

Use `M-x customize-group RET md RET` for editing behavior and
`M-x customize-group RET md-render RET` for renderer faces and options.
`setopt` is recommended in Emacs configuration because it runs each option's
Custom setter.

### Option reference

Editing and structure:

| Option | Default | Purpose |
|--------|---------|---------|
| `md-mode-auto-align-tables` | `nil` | Align Markdown tables when entering `md-mode` when explicitly enabled |
| `md-mode-clip-wide-tables` | `nil` | Leave wide table rows overflowing the window edge and scrollable; `t` clips them at the edge with fringe dots |
| `md-mode-fold-front-matter-on-open` | `nil` | Start with front matter folded |
| `md-mode-use-markdown-mode-faces` | `t` | Reuse compatible faces when `markdown-mode` faces are already loaded |
| `md-mode-toc-side` | `left` | Open the TOC on the left or right |
| `md-mode-toc-width` | `30` | Set the TOC width in columns |
| `md-mode-heading-scaling-values` | `(1.5 1.3 1.2 1.1 1.0 1.0)` | Set relative sizes for heading levels one through six |
| `md-mode-table-relayout-delay` | `0.15` | Idle seconds to wait after a window resize before relaying out rendered tables; `0` relayouts immediately |

Rendered images and tables:

| Option | Default | Purpose |
|--------|---------|---------|
| `md-render-image-max-width` | `0.4` | Limit inline images and diagram previews by a window-width ratio or pixel count |
| `md-render-prettify-tables` | `t` | Render tables with aligned columns |
| `md-render-table-use-unicode-borders` | `t` | Use Unicode rather than ASCII table borders |
| `md-render-table-wrap-columns` | `t` | Wrap table cells to fit the window; `nil` renders wide tables at natural width (scrollable) |
| `md-render-table-max-width-fraction` | `0.9` | Limit wrapped tables to a fraction of the window width |
| `md-render-table-zebra-stripe` | `t` | Alternate table row backgrounds |
| `md-render-wrap-lines` | `nil` | Wrap long rendered lines; continuation lines preserve list and heading structure |

Local media rendering:

| Option | Default | Purpose |
|--------|---------|---------|
| `md-render-math-enabled` | `t` | Render supported LaTeX math when local tools are available |
| `md-render-math-scale` | `1.0` | Scale generated math previews |
| `md-render-mermaid-enabled` | `t` | Render Mermaid fenced blocks |
| `md-render-mermaid-command` | `"mmdc"` | Select the Mermaid CLI executable |
| `md-render-mermaid-browser` | `nil` | Select a browser executable, or auto-detect one |
| `md-render-plantuml-enabled` | `t` | Render PlantUML fenced blocks |
| `md-render-plantuml-command` | `"plantuml"` | Select the PlantUML executable |
| `md-render-graphviz-enabled` | `t` | Render Graphviz fenced blocks |
| `md-render-graphviz-command` | `"dot"` | Select the Graphviz executable |
| `md-render-typst-enabled` | `nil` | Automatically preview trusted Typst fences in Rendered view |
| `md-render-typst-command` | `"typst"` | Select the Typst executable |
| `md-render-cache-directory` | `(locate-user-emacs-file "md-render/")` | Store generated preview files |

Advanced renderer integration:

| Option | Default | Purpose |
|--------|---------|---------|
| `md-render-source-block-copy-symbol` | `"⎘"` | Symbol after a source block's language label; RET or a click on the label copies the block |
| `md-render-callout-tint` | `0.15` | How strongly a callout's accent color tints its panel background |
| `md-render-language-mapping` | Common language aliases | Map fenced-block language names to Emacs major modes |
| `md-render-render-functions` | `(md-render--render-media)` | Register renderers that claim and freeze regions before styling |

Tables retain their original spacing when `md-mode` starts. Enable automatic
source alignment explicitly if desired:

```elisp
(setq md-mode-auto-align-tables t)
```

The TOC opens on the left at 30 columns. Change either default without
affecting Imenu or heading navigation:

```elisp
(setq md-mode-toc-side 'right
      md-mode-toc-width 36)
```

The TOC works in Edit view and Rendered view. Press `RET` or click an entry to
jump, `g` to refresh manually, and `q` to close its window.

Front matter and fenced code blocks fold with `TAB` on their opening
delimiter. To start with front matter folded:

```elisp
(setq md-mode-fold-front-matter-on-open t)
```

When `markdown-mode` faces are already defined, `md-mode` reuses compatible
emphasis, link, quote, table, and code faces buffer-locally. It does not load
or depend on `markdown-mode`. Disable compatibility with:

```elisp
(setq md-mode-use-markdown-mode-faces nil)
```

### Heading sizes

Customize `md-mode-heading-scaling-values` to set the relative size of heading
levels one through six:

```elisp
(setopt md-mode-heading-scaling-values
        '(1.8 1.6 1.4 1.2 1.0 1.0))
```

Like Org, each level also has its own face. Use `M-x customize-face` with
`md-render-header-1` through `md-render-header-6` to override an individual
level. A saved face customization takes precedence over the scaling values,
which remain independent of `markdown-mode` face compatibility.

Graphical frames keep these faces color-neutral and distinguish levels with
the configured relative heights. Terminal frames cannot vary font size, so
they use separate high-contrast palettes for dark and light backgrounds while
inheriting other attributes from `org-level-1` through `org-level-6`. Users can
override any level with `M-x customize-face`, and themes may customize the
`md-render-header-*` faces directly.

### CJK font sizing

Heading faces use relative heights. If a CJK fallback font is configured with
an absolute `:size`, Emacs keeps that size instead of scaling it with the
heading, so Latin and CJK text can appear at different sizes. Configure the
fallback family without `:size`:

```elisp
(dolist (script '(kana han cjk-misc bopomofo))
  (set-fontset-font
   t script (font-spec :family "Noto Sans CJK SC")))
```

The fallback font will still inherit the default body size, while headings
scale normally. The same rule applies to Org and `markdown-mode` heading
faces.

### Proportional fonts

Rendered tables, `md-view` blocks and the property database line up in any
font, so a whole note can use a proportional one:

```elisp
(add-hook 'md-mode-hook #'variable-pitch-mode)
(add-hook 'md-database-mode-hook #'variable-pitch-mode)
```

In graphical frames, each cell is measured as it is drawn and the next one
starts at a fixed position. Table borders and the Markdown source of a table
stay in `fixed-pitch`. Inline code looks the same inside and outside tables:
its font is that of `md-render-inline-code`. To keep all text of rendered
tables in a fixed-pitch font:

```elisp
(set-face-attribute 'md-render-table nil :inherit 'fixed-pitch)
```

Text terminals have a single cell size and keep counting characters.

Here is a ready-to-copy configuration with the main commands grouped under
`C-c m`; replace the keys to match your setup:

```elisp
(use-package md-mode
  :straight (:type git :host github :repo "yibie/md-mode")
  :mode ("\\.md\\'" . md-mode)
  :bind (:map md-mode-map
              ("C-c m v" . md-mode-toggle-markup)
              ("C-c m t" . md-mode-toggle-toc)
              ("C-c m j" . md-mode-goto-heading)
              ("C-c m b" . md-mode-cycle-block)
              ("C-c m |" . md-mode-table))
  :custom
  (md-mode-fold-front-matter-on-open t)
  (md-mode-toc-side 'left)
  (md-mode-toc-width 30))
```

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

A checkbox can hold any character except a digit. `x` and `-` (canceled) count
as finished and all others as open, so `- [A] option` is an open task.
`C-c C-c` finishes an open task, whatever its state.

Embedded notes need the [workspace](#local-note-workspace), are read when the
note is rendered, and do not show embeds of their own. Press `g` to read them
again. An embedded note inside other text, a table or a list shows as a link.
A callout inside a callout shows as a quote with a title, and rendering again
folds and unfolds callouts as they are written.

An `==` right after an ASCII letter or digit is taken for an operator, and `%%`
right after a digit for a percentage. Typst and PDF exports leave comments out.

## Cards for posts, videos and code

An image link to one of these, alone on its line, shows as a card in Rendered
view. `RET` or a click on the card opens the address in the browser.

| Link | Card |
|---|---|
| `![](https://x.com/name/status/123)` | The post on X: author, text, pictures and date |
| `![](https://www.youtube.com/watch?v=ID)`, `![](https://youtu.be/ID)` | The video on YouTube: title, channel and a small still picture |
| `![](https://github.com/owner/repo/blob/main/file.el#L10-L20)` | Those lines of the file on GitHub, highlighted. Without lines, the first 40 |

Obsidian shows the first two as the post and the video, and the third as a
broken image.

What a card shows is fetched once, in the background, and kept as files. Until
it arrives, and if it cannot be fetched, the line shows as a link. A card that
could not be fetched is asked for again when the note is rendered a minute
later or more.

| Where the note is | Where the files are kept |
|---|---|
| In the [workspace](#local-note-workspace) | `assets/` at the top of the workspace |
| Anywhere else | `cards/` below `md-render-cache-directory` |

The files are named after the site and the item, whichever note refers to it:

| File | Holds |
|---|---|
| `x-123.json` | Author, date and text of the post numbered 123 |
| `x-123-1.png`, `x-123-2.jpg` | Its pictures, four at most. A video in a post is kept as its still picture |
| `youtube-ID.json`, `youtube-ID-1.jpg` | Channel and title of the video, and its still picture |
| `github-repo-1a2b3c4d.json` | The lines of the file. The last part stands for the address |

A file that exists is never written over, and the note itself is not changed.
To fetch a card again, delete its files. Lines of a branch, such as `main`, are
kept as they were when fetched; link to a commit to say which lines you mean.

| Option | Default | Purpose |
|--------|---------|---------|
| `md-card-directory` | `"assets"` | The directory in the workspace. Its name must not start with a dot |
| `md-card-fetch` | `t` | Fetch cards that are not saved yet. With `nil`, only saved cards show |

Fetching sends the address of a post to `api.fxtwitter.com`, a service that is
not run by X, and its pictures are then fetched from X. If that service fails,
the text alone is asked of `publish.x.com`; such a card is shown but not saved.
A video is asked of `www.youtube.com` and a file of `raw.githubusercontent.com`.
Files in private repositories cannot be fetched.

## Play videos and note their times

With [mpv](https://mpv.io) and yt-dlp installed, `RET` or a click on a link to
a YouTube video, or on its card, plays the video in mpv instead of opening the
browser. The first video takes a few seconds to appear. Without mpv, or with
`md-video-command` set to `nil`, the link opens in the browser.

| Command | Does |
|---|---|
| `M-x md-video-insert-time` | Insert a link to the moment being shown, such as `[12:34](https://youtu.be/ID?t=754)` |
| `M-x md-video-pause` | Pause the video, or let it go on |

Following such a link plays the video from that moment; if the video is
already playing, the player only moves there. The links are ordinary YouTube
addresses, so they work in a browser and in Obsidian as well. Neither command
has a key; bind the ones you use. Moving the player and asking it for the time
need Unix sockets, so on Windows a link only starts the video.

## Run code blocks

Put point in a fenced code block and press `C-c C-c`, in either view. md-mode
asks first, runs the code and keeps what it printed in a `result` block below:

````markdown
```python
print(6 * 7)
```

```result
42
```
````

Running the block again replaces that `result` block. Undo in Edit view brings
the old one back.

Org Babel runs the code, so enable your languages there. Only Emacs Lisp is
enabled by default:

```elisp
(with-eval-after-load 'org
  (org-babel-do-load-languages
   'org-babel-load-languages
   '((emacs-lisp . t) (python . t) (shell . t))))
```

- Emacs Lisp blocks show the value of the last expression. Other languages show
  what the code prints.
- Errors appear in the `*Org-Babel Error Output*` buffer, not in the note. Code
  that fails without printing anything leaves the old result in place.
- Emacs waits until the code has finished. Press `C-g` to stop it.
- Each block runs on its own, without variables or sessions shared with other
  blocks. Opening, rendering and exporting a note never run code.
- Code runs in the directory of the note with your permissions. Read code from
  other people before you run it.

| Option | Default | Purpose |
|---|---|---|
| `md-code-confirm` | `t` | Ask before running. Set it to `nil`, or to a function of the language and the code |
| `md-code-languages` | `py`, `js`, `elisp` and others | Map fence languages to Org Babel languages |

## Object actions without new shortcuts

Run `M-x md-act` or choose **Object / Actions at point** in
`md-notes-command-menu`. The choices come from the objects at point, not
the last key pressed. For example:

- On a hierarchical tag in a checkbox, find the full tag path and its
  descendants, toggle the task, or act on the note.
- On a formula, preview it with Typst. On a Typst fence, preview just
  that fence. On the note, choose **Export Typst source** or **Export PDF
  via Typst**.
- On a fenced code block, [run the code](#run-code-blocks).
- On an occupied timeline cell, visit or edit the **task**, copy the **time
  slot**, or open the **day**. Select **Toggle mark** on another task first
  to schedule that marked task in the slot or on the day. This changes its
  draft, not the task under the cursor. An empty slot has no task actions.
- Links, headings, tables, embedded blocks, saved views, database results
  and Kanban cards have their own choices.

For [Embark](https://github.com/oantolin/embark), enable `M-x md-embark-mode`.
Use `embark-act` to cycle targets and the selected target's default action
to choose its commands. `embark-dwim` goes straight to the first object's
menu. Existing per-type defaults win. No keys are installed or remapped.
The approach follows [org-other-agenda](https://github.com/yibie/org-other-agenda):
a single cell can expose `md-task`, `md-slot` and `md-day` independently.
Extend either menu with `md-action-extra-commands`, for example:

```elisp
(with-eval-after-load 'md-mode
  (setq md-action-extra-commands '((md-note count-words)))
  (md-embark-mode 1))  ; Optional; requires Embark on the load path.
```

## Typst snippets and export

```typst
#align(center)[A familiar identity]
$ a^2 + b^2 = c^2 $
```

Place point in a complete backtick fence labeled `typst` or `typ` and
choose **Preview this fence** via `md-act` or use `M-x md-typst-preview`.
In either view this compiles only that snippet into an asynchronous SVG
preview in a separate buffer. The compiler uses a fresh temporary project
root, not the note directory. Use self-contained, single-page snippets.
For trusted notes only, set `md-render-typst-enabled` to `t` to preview
all matching fences in Rendered view.

On a Markdown formula such as `$x^2$` or `$$\frac{1}{x}$$`, choose
**Preview with Typst**. This translates the selected formula through
Pandoc, then previews the result with Typst. It does not change the default
LaTeX renderer. Use a `typst` fence for native Typst syntax.

`M-x md-export-typst` uses Pandoc's Typst writer (`--sandbox`) on the entire
current Markdown source, including unsaved edits, in either view. The result
is an editable buffer you can save as `.typ`. Block ID comments are omitted;
fenced examples remain code, not executable Typst.

`M-x md-export-typst-pdf` compiles that conversion with the local Typst
CLI. Pick a new local `.pdf` name. Existing files are not overwritten.
The compiler runs in an empty project, so images and other assets next to
the note are not available. For notes with external assets, save the
`.typ` source and compile it in the intended project. Neither command
modifies the Markdown note.

## Current scope

`md-mode` is an early-stage, focused package rather than a drop-in replacement
for every `markdown-mode` workflow. It currently targets common Markdown and
GitHub-style authoring and associates itself with `.md` files.

Browser preview, HTML export, and the broader dialect coverage of
`markdown-mode` are outside its present scope.

Fenced code receives a block face in Edit view. Language-specific syntax
highlighting remains a Rendered-view feature.

Rendered view also recognizes local LaTeX math and fenced Mermaid, PlantUML,
and Graphviz diagrams when their optional executables are installed. Customize
`md-render-math-enabled`, `md-render-mermaid-enabled`,
`md-render-mermaid-browser`, `md-render-plantuml-enabled`,
`md-render-plantuml-command`, `md-render-graphviz-enabled`,
`md-render-graphviz-command`, and `md-render-cache-directory` to control these
integrations.

The TOC, Imenu, and structural commands index ATX headings (`#` through
`######`) in the current buffer only. Setext headings and project-wide indexes
are not included.

## Local note workspace

Set `md-block-directory` to a local collection of `.md` files. Start with the
[disposable example](docs/workspace.md#try-it-without-your-notes).

| Key | Action |
|---|---|
| `C-c /` | Find a block, editing or navigation command |
| `C-c b n` / `C-c b f` | New draft / switch note |
| `C-c b .` / `C-c b <` / `C-c b >` | Today's [daily note](#daily-notes) / the earlier one / the later one |
| `C-c b y` | Browse the recent daily notes |
| `C-c b /` / `C-c b a` | Search text / incoming and outgoing references |
| `M-x md-wiki-uncreated` | List `[[names]]` without a note and [create them together](docs/workspace.md#wiki-links-and-names-not-created-yet) |
| `C-c b G` | Explore the current note's graph, one to three hops |
| `M-x md-notes-global-graph` | Browse topics, notes and blocks across the workspace |
| `M-x md-notes-block-graph` | Map block references and embeds within and across files |
| `M-x md-graph-focus-block` | Explore one source block's incoming and outgoing links |
| `C-c b p` / `C-c b P` | Inspect note or block properties / set one note field |
| `C-c b d` / `C-c b D` | Browse notes / query effective properties by object scope |
| `C-c b #` | Browse a tag path and its descendants |
| `C-c b t p` / `C-c b t s` / `C-c b t d` | Set priority / planned day / deadline on the task at point |
| `C-c b T` / `C-c b A` / `C-c b C` | TODO list / agenda / month calendar |
| `C-c b A 1` / `C-c b A 2` | Daily timeline / seven-day planner with TextUI |
| `C-c b K` | Open a Kanban board grouped by a note property |
| `C-c b V` | Insert a saved database view on an empty source line |
| `C-c b s` / `C-c b S` | Edit an embedded block / undo its last applied edit |

Try [typed properties and tasks](docs/properties.md) in a disposable note:

```markdown
## Daily notes

`C-c b .` opens today's note and starts it when there is none. A new note is
an unsaved draft; nothing is written until you save it. `C-c b <` and
`C-c b >` move to the nearest earlier and later day that has a note, and
`M-x md-daily-goto` picks any day from a calendar, which starts at the day of
the note you are in.

Each day is a file such as `daily/2027-01-01.md` in the workspace, the layout
the Daily notes plugin of Obsidian reads when its folder is set to `daily`.

`C-c b y` shows the recent days one below the other, the newest first. The
view is read-only: `RET` opens the day at point, `n` and `p` move between
days, `m` or the button at the end adds earlier days, `t` opens today and `g`
reads the notes again. Unsaved text of an open note shows too. Saved
`md-view` blocks in a daily note are shown as written there.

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
Obsidian, and so are `{{date:YYYY-MM-DD}}` and `{{time:HH:mm}}` with the common
tokens. A placeholder with other tokens stays as written.

## Reading
project:: Winter

- [ ] Review the introduction #writing/book/review
  scheduled:: 2026-12-30
  time:: 09:00-11:30
  effort:: 150m
  deadline:: 2027-01-03
  priority:: A
```

Both views show the task's priority and dates beside its title. Click a
label to edit it. In source, type `/` at the end of a task title and press
`TAB` to add a field. `C-c b v` reveals the underlying lines. Past deadlines
turn red on unfinished tasks. See [inline task controls](docs/properties.md#inline-task-controls).

In a workspace, `#writing/book/review` appears as `#review`. The full path
stays in Markdown and in copies. Move into a tag in source to expand it,
or press `C-c b v` to see all paths. Click a tag or press `C-c C-o` on it
to browse matches. Type `#` and press `TAB` when paths are offered.
Filtering by `#writing` includes the review task but not its untagged
neighbors. See [nested tags](docs/properties.md#nested-tags).

With `textui-planner.el` on the load path, open `M-x md-task-today` or
`M-x md-task-week`. In the agenda use `4` for unscheduled tasks. Mark one
with `m`, press `1`, move to an empty slot and press `s`. The change stays
in the source draft. A deadline never stretches the task across several
days: use an explicit `end::` for that. See the
[planner keys and date rules](docs/properties.md#task-planner).

For the full panel, press `C-c b p` on the task. Use `TAB` to select a field, `RET` to edit,
`b` for the block at point and `N` for note front matter. In source, use
`::` and `M-TAB` on a continuation line after preparing completions.
Type declarations, defaults, relationships and opt-in inheritance do not
require putting an ID on every block. Edits stay in the draft until saved.

The table, graph and reference lists share an index. With Emacs SQLite
support, saved metadata is cached locally; unsaved edits stay in memory.
The first interactive scan runs in a separate batch Emacs. To keep even
saved metadata in memory, set `md-store-backend` to `memory` before use.
In the table, press `F` repeatedly to combine exact, numeric and tag
conditions. Use `u` to remove the last condition, `c` to clear all, and
`[` / `]` to page through globally sorted results. Use `g` after external
changes. The first build runs on demand, not on startup or while typing.
No external database service or additional package is needed.

The [graph views](docs/workspace.md#relationship-graph) use a concept map
in graphical Emacs. Click a concept to explore it, or drag it to rearrange
the page without editing a note. A link such as `uses:: [Rain](rain.md)`
can label the arrow **uses**. Choose **Reset layout** via `M-x md-act`
or the optional Embark integration to restore the automatic placement.
The local graph starts one hop away. Choose **Hops** or **Filter** to
explore further or narrow the links. The global graph starts with tag
groups, including **Untagged**. Choose **All notes** to browse without
tags. The views page through the index instead of drawing the whole
workspace. After an update, the first use may rebuild the saved metadata.

Choose **Block graph** in `M-x md-act` to see individual blocks rather
than files. Two paragraphs in the same note can link to different blocks
in another note. Click a node to open its source. Choose **Focus block**
on a source paragraph or graph entry to follow just its connections.
Browsing never writes IDs. Only an explicit block link or embed creates
an edge here; ordinary file links stay in the note graph.

For a [grouped summary](docs/workspace.md#groups-and-statistics), press
`G` to group by a property such as `status`, then `A` to summarize a
numeric property such as `rating`. Counts, sum, average, minimum and maximum
cover **all filtered notes**, including drafts, before paging. Press
`RET` on a group to inspect its notes and `b` to return.

Press `K` in the table to open the [Kanban view](docs/workspace.md#kanban)
with its current rules. Select with arrows, `RET` to visit, `m` to move
a note and `U` to undo the latest move. Moves edit unsaved Markdown drafts.
This optional view needs a TextUI checkout with `textui-tiles.el`.

Press `C` to choose columns in order, `V` to save the current rules as a
[named view](docs/workspace.md#named-views), and `v` to switch views.
From a note, `C-u C-c b d` opens a saved view directly. Views store rules
and literal filter values, not result rows, in private local JSON files
separate from the rebuildable index.

To [embed a live table in a note](docs/workspace.md#embedded-database-views),
save a view as `Reading`, then use `C-c b V` or write:

````markdown
```md-view
view: Reading
limit: 5
```
````

Press `C-c C-v` to read the results. Click a row or use `o` to visit it,
`e` to edit a source field, `RET` to open the full view, and `r` to refresh.
Only the fence is saved in the host; edits target the chosen draft.
You can also declare filters, columns, sorting, a list, grouped statistics
cards or a board directly in the note. A page can fill itself: with
`where: author = this`, the page of an author lists every book that links to it.
See [conditions](docs/workspace.md#conditions) and
[formulas](docs/workspace.md#formulas) for dates, text, `if`, groups and totals.

The [workspace guide](docs/workspace.md) covers shortcuts, supported front
matter, conflict checks, unsaved edits and navigation in narrow windows.
See the [index measurements](docs/workspace.md#performance-and-limits) for workloads and limits.

## Whiteboard references (optional)

The graph explores links in Markdown. An excali board is a separate drawing.
Drawing, labeling, moving or deleting an arrow never edits a note. Deleting
a card does not delete its source. Only an explicit, confirmed **knowledge
relation** action writes a Markdown property.

For the optional bridge, use graphical Emacs 31 or later on macOS, or
Emacs 32 with Canvas elsewhere, a built excali-mode providing `excali-board-set-provider`, both packages on
`load-path`, and a local `md-block-directory`. The graph and editor work
without excali-mode. No new key bindings are installed.

1. On a note or a block with a persistent ID in the graph, use `M-x md-act`
   and choose **Send to board**. You can also use `md-embark-mode` with
   your own Embark binding, or `M-x md-graph-send-to-board` directly.
   On the diagram, choose one visible node. Pick **[Scratch board]** for
   an unsaved board, a live board, or **[Open board...]**. Each invocation
   places one card without moving existing cards.
2. From a note, `md-board-add-note` needs no ID. From source,
   `md-board-add-block` asks before adding a missing ID to the draft.
   Save that note separately. The graph never assigns IDs.
3. Double-click a card to visit its current source. Use `md-act` to add
   another note, fit the board, or connect two selected cards manually.
   Save the drawing with `excali-board-save`. Reopen with `md-board-open`,
   or enable `md-board-mode` on an existing excali board.

Cards store a workspace fingerprint and relative note path or block ID.
The drawing can reveal filenames and manually drawn connections. Previews
include live drafts but are not stored in the drawing or its undo history.
A screenshot or image export can still show visible text. Existing Org
cards retain their own cache behavior.

Moving a uniquely marked block in the workspace preserves its reference.
Missing files, duplicate IDs, a renamed note or a different workspace can
leave cards unavailable. There is no title-based fallback. Use
`md-board-refresh` after external changes. Disabling `md-board-mode`
detaches previews without deleting references. Redraw uses cached data;
draft edits schedule a batched idle refresh.

### Write a relationship from the board

1. Connect two different Markdown reference cards using **Draw board
   connection** or a single-headed arrow bound at both ends. The arrowhead
   points at the target. The two-card command uses stacking order, not click
   order. Select the arrow and use **Reverse plain arrow** to flip it first
   if necessary.
2. On the arrow or its label, choose **Create knowledge relation** via
   `M-x md-act` or Embark. Enter a property name, e.g. `浇灌`. A suitable
   label is the default. Review the direction, files and exact field changes
   before confirming. This needs excali-mode with `excali-board-connection`.
3. The source **draft** now has a property. Double-click its card to visit
   it. Save Markdown and the drawing separately. Refresh any open graph
   or database view to see the new link. No extra key bindings are required.

For a block named 滴灌系统 pointing to a marked block named 香草菜园 the
source looks like this:

```markdown
滴灌系统 <!-- md-block:mb-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa -->
浇灌:: [香草菜园](md-block:mb-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb)
```

A note source uses one double-quoted field in simple front matter instead.
A note target uses a relative Markdown path. Only block-to-block links
appear in the block graph. The [workspace guide](docs/workspace.md#board-relationships)
explains indexing, conflicts and undo.

On a linked arrow, **Rename relation** changes the field name, **Reverse
relation** moves the field to the other owner and **Remove relation from
Markdown** removes the field but keeps a plain arrow. **Detach arrow only**
forgets the association without editing Markdown. Use **Undo last relation
edit** before saving or making other edits. Ordinary board undo affects
the drawing only.

## Experimental source block links

Directory-scoped block identities, exact backlinks and keyboard same-note or
cross-note moves are available behind the `C-c b` prefix. They are disabled
until `md-block-directory` is explicitly configured. Cross-note moves preview
and pre-save whole drafts, then use target-first writes with private recovery
records and dedicated two-note undo. They do not provide a two-file atomic
filesystem commit.

In either view, press `C-c b B` to turn on [visual backlinks](docs/block-links.md#visual-backlinks)
for this note. A count such as `↩ 3` appears on the first line of each
referenced block. Click the count to see the referring lines, then click one
to visit it. From the keyboard, use `C-c b e` to expand or collapse, `C-c b o`
to jump, and `C-c b g` to refresh. The counts are display-only. A local
background Emacs checks notes on demand and after saves, not as you type
or scroll. The existing `C-c b b` lookup still works without this mode.

To [embed a block](docs/block-links.md#embedded-blocks), put point on an
empty paragraph and use `C-c b E`. Enable `C-c b B` and switch to rendered
view with `C-c C-v`. Click the excerpt or press RET to visit its source.
Only a link and an embed marker are stored, never a copy of the block.

Block identity comments are hidden in both views. In source, simple block
links show just their clickable labels. Move point inside a link to reveal
its Markdown and outside to fold it again. Press `C-c b v`
(`md-block-toggle-ids`) to toggle comments and source link addresses together,
or set `md-block-hide-ids` to nil to show them by default. Copying a complete
source link keeps its address. Copying a block omits its identity comment.
Typing at the end of a line keeps the identity working. When comments are
visible, cutting and pasting treat them as ordinary text and can break or duplicate
an ID. `M-q` is the ordinary Emacs command and can break an ID in either state.

For text with a fixed line width, `M-x md-export-hard-wrap` shows a separate
copy with plain paragraphs broken at a column and without identity comments.
The note itself does not change. See
[Hard-wrapped copy](docs/block-links.md#hard-wrapped-copy).

Start with the [isolated trial and safety limits](docs/block-links.md), not
with a real note collection. Loading the package does not scan or mark notes.

## Development

Run the complete test suite with a TextUI checkout containing
`textui-tiles.el` and `textui-planner.el`:

```sh
emacs -Q --batch -L . -L test -L /path/to/textui \
  -l test/md-mode-tests.el -l test/md-align-tests.el \
  -l test/md-syntax-tests.el -l test/md-link-tests.el \
  -l test/md-note-syntax-tests.el -l test/md-code-tests.el \
  -l test/md-block-tests.el -l test/md-block-regression-tests.el \
  -l test/md-block-id-tests.el -l test/md-export-tests.el \
  -l test/md-backlinks-tests.el -l test/md-embed-tests.el \
  -l test/md-workspace-tests.el -l test/md-store-tests.el \
  -l test/md-store-sqlite-tests.el -l test/md-store-hybrid-tests.el \
  -l test/md-database-views-tests.el -l test/md-database-groups-tests.el \
  -l test/md-kanban-tests.el -l test/md-view-tests.el \
  -l test/md-wiki-tests.el -l test/md-view-links-tests.el \
  -l test/md-view-expr-tests.el \
  -l test/md-property-tests.el -l test/md-task-inline-tests.el \
  -l test/md-task-planner-tests.el -l test/md-tag-tests.el \
  -l test/md-board-tests.el \
  -l test/md-actions-tests.el -l test/md-graph-tests.el \
  -l test/md-graph-network-tests.el \
  -f ert-run-tests-batch-and-exit
```

To exercise board integration, add a built excali-mode directory with
`-L /path/to/excali-mode` on Emacs 31 or later. The native board tests use separate
batch processes so that Org dependencies stay isolated. The optional tests
also exercise Embark, Typst and Pandoc when available. The renderer is
split by concern and built on TextUI:

| File | Owns |
| --- | --- |
| `md-render.el` | Entry points: `md-render-replace-markup`, `md-render-convert` |
| `md-render-core.el` | Faces, options, protected ranges, render context, reconstruction, streaming watermark |
| `md-render-inline.el` | Emphasis, headings, inline code, links |
| `md-render-block.el` | Rules, callouts, block quotes, source panels, continuation layout |
| `md-render-media.el` | Images, LaTeX math and diagram previews |
| `md-align.el` | Measuring, cutting and aligning text in pixels; independent of Markdown |
| `md-render-table.el` | Text-grid tables and the TextUI `md-render-table-widget` |

Earlier versions of `md-render.el` were adapted from
[`agent-shell-markdown.el`](https://github.com/xenodium/agent-shell/blob/main/agent-shell-markdown.el).
The renderer has since been rewritten from scratch as the TextUI-based suite
above and no longer reuses any of agent-shell's Markdown rendering code.

`md-mode` and its renderer are licensed under GPLv3 or later.
