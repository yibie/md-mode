# Key bindings and links

This reference covers the editing, navigation, and reading keys built into
`md-mode`, along with link following and custom Org link types.

Note and workspace commands have no default keys of their own; see
[Actions with Embark](embark.md) and the [local workspace guide](workspace.md).
For how lists, tables, and long lines behave in Rendered view, see
[Rendered view and Obsidian syntax](rendered-view.md).

## Headings and structure

| Key | Action |
|---|---|
| `C-c C-n` / `C-c C-p` | Next / previous heading |
| `TAB` / `S-TAB` | Cycle a section or block / cycle the whole document |
| `C-RET` | Insert a same-level heading |
| `M-Left` / `M-Right` | Promote / demote a heading subtree |
| `M-Up` / `M-Down` | Move the current heading, list item, or table row |
| `C-c C-u` | Move to the parent heading |
| `C-c C-f` / `C-c C-b` | Next / previous same-level heading |
| `C-c C-j` | Jump to a selected heading |
| `C-c C-t` | Toggle the live heading TOC (`md-mode-toggle-toc`) |
| `C-c @` | Mark the current subtree |
| `M-h` | Mark the current structural element |

## Rendered view

After `C-c C-v`, the buffer is read-only and these reading-oriented bindings
take precedence over the editing bindings. They disappear when the source
view is restored.

| Key | Action |
|---|---|
| `SPC` | Scroll down one page |
| `DEL` / `S-SPC` | Scroll up one page |
| `n` / `p` | Move to the next / previous heading |
| `TAB` | Move to the next heading, wrapping to first |
| `g` | Re-render from the current Markdown source |
| `C-c C-v` | Return to the editable source view |

## Lists and tasks

| Key | Action |
|---|---|
| `M-RET` | Continue an ordered or unordered list |
| `M-S-RET` | Insert an unchecked task |
| `C-c C-c` | Toggle the task at point |
| `C-c -` | Cycle unordered and ordered list markers |
| `M-Left` / `M-Right` | Outdent / indent a list item |
| `M-Up` / `M-Down` | Move a list item |

See [Rendered view and Obsidian syntax](rendered-view.md#lists-in-rendered-view)
for how bullets, numbering alignment, and task states appear in Rendered view.

## Code blocks

| Key | Action |
|---|---|
| `C-c C-c` | [Run the code](code-blocks.md) in either view |

## Tables

| Key | Action |
|---|---|
| `C-c \|` | Create or align (`md-mode-table`) |
| `M-x md-mode-insert-table` | Create a sized table (default: 3 × 2) |
| `TAB` | Align the table and move to the next cell |
| `C-c C-c` | Align the table |
| `M-Left` / `M-Right` | Move the current column |
| `M-Up` / `M-Down` | Move the current row |
| `M-S-Left` / `M-S-Right` | Delete / insert a column |
| `M-S-Up` / `M-S-Down` | Delete / insert a row |
| `M-x md-mode-delete-table` | Delete the complete table at point |

See [Rendered view and Obsidian syntax](rendered-view.md#tables-and-line-wrapping)
for wide-table scrolling, clipping, wrapping, and relayout details.

## Links and blocks

| Key | Action |
|---|---|
| `C-c C-l` | Insert or edit a web, file, email, image, or custom link |
| `C-c C-i` | Insert or edit an image |
| `C-c C-o` | Open the link at point |
| `C-c C-s q` | Insert a blockquote |
| `C-c C-s c` | Insert inline code or a fenced code block |
| `C-c C-s a` | Insert a callout that GitHub also shows |
| `C-c C-v` | Toggle editable source and rendered view |

Both views follow relative paths, percent-encoded file names, ATX heading
anchors (`note.md#heading` and `#heading`), and source lines (`file.txt#L12`
or `file.txt:12`). A numbered line in a rendered Markdown note opens its
source so the line number matches the file.

## Custom link types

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
