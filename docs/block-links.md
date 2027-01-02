# Experimental source block links and moves

This feature is opt-in. It only searches an explicitly configured local
`md-notes-directory`. Try it with disposable notes first. It does not enable
an editable rendering, scan other directories, maintain a disk index, or change
heading/list levels.

## Isolated trial

Create a scratch directory and two notes, without touching your note collection:

```elisp
(require 'md-mode)
(require 'md-block-move)
(setq md-notes-directory (file-truename (make-temp-file "md-block-demo-" t)))
(setq md-block-recovery-directory
      (expand-file-name ".recovery" md-notes-directory))
(write-region "# Alpha\n\nFirst paragraph.\n" nil
              (expand-file-name "a.md" md-notes-directory))
(write-region "# Beta\n\nSecond paragraph.\n" nil
              (expand-file-name "b.md" md-notes-directory))
(find-file (expand-file-name "a.md" md-notes-directory))
```

Only regular `.md` notes inside this root participate. As in Obsidian, files
and directories whose names start with a dot, such as `.trash` and `.obsidian`,
are left out. Symbolic links to notes or directories are left out too and never
followed. Moves
also reject hard links, indirect buffers, custom file-writing handlers,
narrowing, and rendered/read-only buffers. No directory is inferred from the
current note. Setting `md-notes-directory` to nil disables these commands.

## Keyboard workflow

Choose these in `embark-act`, with `md-embark-mode` on, or by name in
`M-x md-act`. None has a key of its own.

- **Select**: `md-block-mark`, select the entire source block at point.
- **Move**: `md-block-move-to`, choose a destination block, then **before** or **after**.
- **Copy link to this block**: `md-block-copy-link` (`l` in `embark-act`), give the block at point an ID if it has none and copy a link to it. Yank the link in any note.
- **Insert link to a block**: `md-block-insert-link`, choose a target; a target with no ID gets one.
- **Add block ID**: `md-block-add-id`, give the block at point an ID without copying a link.
- **Insert embedded block**: `md-block-insert-embed`, insert a standalone embedded reference.
- **Edit original** / **Undo the last edit**: [edit the embedded source or undo its last edit](workspace.md#edit-an-embedded-block).
- **Jump to block**: `md-block-jump`, choose a note, heading path and first line.
- **List backlinks**: `md-block-show-backlinks`, choose an identified block and an exact backlink.
- **Toggle visual backlinks**: `md-block-backlinks-mode`, toggle visual backlinks in this buffer.
- **Expand or collapse**: `md-block-toggle-backlinks`, expand or collapse the count on this line.
- **Visit a reference**: `md-block-visit-backlink`, visit a reference to the block on this line.
- **Backlinks: Refresh**: `md-block-refresh-backlinks`, refresh the whole backlink snapshot.
- **Copy without IDs**: `md-block-copy`, copy a block and descendants **without their identities**.
- **Undo cross-note move**: `md-block-undo-move`, undo the most recent completed two-note move.
- **Recover a block**: `md-block-recover`, inspect and recover a pending interrupted move.
- **Toggle block IDs**: `md-block-toggle-ids`, toggle identity comments and source link addresses.

Use source view for edits (`C-c C-v` toggles views). A heading's selection includes its
subtree. A list item's selection includes recognized continuation lines and
child items. Completion labels include the relative note name, heading path,
first source line, and source position. Empty notes offer an EOF destination.
No drag-and-drop or automatic level adjustment is implemented.

The conservative editing grammar supports column-zero ATX headings, ordinary
paragraphs, and unordered/task items. Nested list indentation must exactly
match the parent's content column. Tight sibling lists retain their spacing.
Loose/lazy or ambiguous continuations, ordered lists, quotes, tables, Setext
headings, code blocks, raw HTML and other opaque containers are not movable.
An unsafe descendant makes its container unsafe. Raw HTML is conservatively
opaque through EOF; apparent block syntax there produces an explicit error,
not an assumed match. Ordinary comments and fenced, indented and inline code
cannot supply active identities or backlinks.

Only structurally safe before/after boundaries are offered/accepted.
Cross-file link checks intersect the selected block with active spans from
the original whole document. Nested list items keep their parent context;
an empty or unreliable analysis is refused, never treated as link-free. A nested
item needs a same-indent sibling destination. A heading may be placed before
a peer/lower-level heading or at EOF, not where it would absorb a paragraph.
The preview includes the resulting target source so its context is visible.
Additional blank separators may be inserted between standalone flow blocks;
existing block bodies and identity comments are not rewritten.

## Visual backlinks

In the isolated trial, add a link in `b.md` with `M-x md-block-insert-link`, choose the first
paragraph of `a.md`, and approve adding an ID. Return to `a.md` and press
**Toggle visual backlinks** in `embark-act`. When the scan finishes, the paragraph should show
`↩ 1`. Displaying backlinks never assigns IDs or saves either note.

- Click the count or press **Expand or collapse** in `embark-act` on the block's **first line**. Each row
  shows a relative filename, source line number and short excerpt. Click a
  row to visit the link in source view. With **Visit a reference** in `embark-act`, a single hit opens
  directly; otherwise choose from all hits, including those not previewed.
- Each active link counts, even two on the same line. Images, code and
  comments do not count. Blocks without hits have no label. One preview can
  be open at a time; `md-backlinks-preview-limit` defaults to 5 rows.
- Counts and excerpts are overlays, not Markdown. They are absent from
  copies, undo history, saves and exports. They work in both views, whether
  IDs are visible or hidden. Press **Toggle visual backlinks** in `embark-act` again to remove the overlays,
  cancel pending work and discard the in-memory snapshot.

Enabling the mode or pressing **Backlinks: Refresh** in `embark-act` starts a local batch Emacs to scan
the configured directory for the IDs in this buffer. Open notes contribute
their current source, including unsaved drafts, via a private process pipe.
No note text goes into the command line or a temporary index. With no IDs, there is nothing to scan.

Saves in this Emacs instance are batched. When the target IDs are unchanged
and the previous query is complete, only saved notes are queried again.
Typing, scrolling, expanding and switching views do not scan the directory.
The snapshot can be stale after unsaved edits, external changes, renames or
deletions. Use **Backlinks: Refresh** in `embark-act` to rescan. If a referring note changed, a jump
refuses the old position instead of guessing. Widen a narrowed referring
note before jumping.

The mode line shows `↩…` during a query and `↩!` if it failed. Incomplete
reads, ambiguous block syntax or duplicate target IDs clear the counts;
check the message, fix the cause and refresh. The separate **List backlinks** in `embark-act` command
still performs an exact lookup without using the visual snapshot.

## Embedded blocks

Use **Insert embedded block** in `embark-act` in an empty paragraph separated from surrounding prose by
blank lines. Choose a block as for an ordinary link. Approve a new identity
only if needed. Neither file is saved automatically. The host stores:

```markdown
[Travel](md-block:mb-0123456789abcdef0123456789abcdef) <!-- md-embed -->
```

This is one backlink. The label is not an address. Removing just the marker
turns it into an ordinary link. Code examples and inline links do not
expand. With **Toggle visual backlinks** in `embark-act` enabled, switch to the rendered view (`C-c C-v`) to
see a read-only excerpt with its source note and heading. Click it or press
RET to visit the original. On narrow screens set `md-render-wrap-lines` to
non-nil for wrapping instead of horizontal scrolling.

The local query reads unsaved drafts, updates after saves and uses the same
manual refresh (**Backlinks: Refresh** in `embark-act`) as backlink counts. A missing or duplicate ID
shows an error instead of another block. An excerpt is rendered as the block
shows in its own note: a heading or a list item comes with everything below
it, with bullets, emphasis, links, tables, code and local pictures. It shows
up to 40 lines, with an ellipsis for more, because Emacs cannot scroll inside
one embed taller than the window. It does not expand the embeds or cards
inside it and fetches nothing. Its body is never added to the host's source,
clipboard, save or auto-save.

To turn a block link you already have into an embed, put point on its line
and choose **Turn into an embed** in `embark-act`; choose **Turn
into a link** there for a plain link again. These have no keys of their
own. The link must be a paragraph of its own or the whole text of a list
item; in a list the embed sits under the item's bullet, and the item may
have items below it.

![Standalone embedded list and heading section with a table and code block in Rendered view](images/embedded-block.png)

*Embedded blocks in Rendered view, showing a nested list with children and a heading section with a table and code block.*

![Embedded block shown inside a list item and as a standalone paragraph in Rendered view](images/embedded-block-list.png)

*An embedded block nested inside a list item (top) and as a standalone paragraph (bottom).*

To reuse a block as a starting point, choose **Copy what is below the
block** on such a link. The
items below the linked block, or the text below a linked heading, are copied
to below the link, indented under it in a list. The copy is separate text:
it has no block IDs, and later changes on either side stay there. The link
remains, and an embed becomes a plain link so the text does not show twice.

## Persistent syntax

A block's first line carries a suffix such as:

```markdown
# Topic <!-- md-block:mb-0123456789abcdef0123456789abcdef -->

A paragraph <!-- md-block:mb-fedcba9876543210fedcba9876543210 -->

[Topic in its original note](md-block:mb-0123456789abcdef0123456789abcdef)
```

For closed ATX headings, the comment goes **before** the optional closing
hashes. IDs are fixed random `mb-` plus 32 lowercase hexadecimal digits.
The label is only a human hint; neither the original filename nor its path
is part of identity. Moving or renaming the note does not require redirects.
Unless `md-block-auto-id` is set, only marking a block or making a link
to it generates an ID. Marking changes an unsaved draft; moving alone never
creates IDs or marks an entire library.

### Where a link counts

A link to a block is followed and listed as a backlink wherever it is read
as text: in a paragraph, a heading, a bulleted or numbered list, a table,
a quotation or a callout. A link in code or in raw HTML is an example, not
a link. A bulleted item keeps its ID whatever is written below its first
line; text in a quotation, a numbered list or a table is no block and an
ID comment there does nothing.

### An ID for every block

A block gets its ID when a link to it is first made. Set
`md-block-auto-id` to `t` and saving a note gives an ID to every heading,
paragraph and list item that has none, so a link to any block changes only
the note the link is in. `M-x md-block-add-missing-ids` does this once for
the current note, without saving it. Notes that are not opened and saved
keep the IDs they have.

A line is left without an ID when a comment after it would change it: one
that ends in a space or a backslash, holds another comment or HTML, or is
only a picture. Numbered list items and text inside quotations, callouts,
tables, code, display math and `%%` comments get none.

Copying a note file outside Emacs copies its IDs, and a link to an ID that
two blocks have cannot be followed until one of them is removed.

### Hidden identities

Both views hide identity comments by default. In editable source the link
above also folds to **Topic in its original note**. Move point inside the
link to reveal its brackets and address. Move outside to fold it again.
The label stays clickable. Copying the complete source link keeps its
Markdown destination; unlike an identity comment, it is a reference.
Ordinary URLs, images and literal examples in code stay unchanged in source.

**Toggle block IDs** in `embark-act` toggles identity comments and source link syntax together in the
current buffer. Set `md-block-hide-ids` to nil to start with both shown.
The read-only rendered view always displays link labels, not addresses.
This changes only the display: the source, the saved and auto-saved
bytes, undo history and the modified flag stay the same. Only comments that
work as an identity are hidden. Literal examples in code, other comments and
comments in unsupported places stay visible. Block completion lists and
heading lists still show the raw comment.

In both states, writing around an identity keeps it at the end of its block's
first line, and ordinary copies leave it out:

- Text typed or pasted at the end of the line, even after a shown comment,
  joins the text before the comment. Splitting a block leaves the identity on
  its first line.
- Joining two identified blocks keeps the first identity. The second stays as
  a visible, inactive comment, so links to it are reported as missing.
- Deleting all text of a block's first line, but not the line itself, also
  leaves its comment visible and inactive.
- Copying omits identities, in the source and rendered views. Literal examples
  in code are copied unchanged.

Cutting and pasting depend on whether identities are shown:

| | Hidden | Shown |
|---|---|---|
| Cut | From the start of the first line, the identity moves along. Cutting only a later part of the line leaves it with the block. | Exactly the selected text, including any comment in it. Nothing is put back. |
| Paste | A cut identity stays with the first paste. Later pastes, or a paste after undoing the cut, have none. | The text is inserted unchanged, including its comments. |

While identities are shown, these commands can therefore break links:

- Pasting the same cut text twice creates a duplicate ID. Following its links
  or listing its backlinks then reports `Duplicate block ID` and selects no
  target. Nothing warns at the time of pasting.
- Cutting a comment without pasting it, or cutting the line break after it,
  leaves the ID missing or inactive. Its links report `Missing block ID`.

Undo restores the previous text. To avoid this, hide identities before cutting.

`M-q` is Emacs's own `fill-paragraph`. It does not protect identities, whether
they are hidden or shown. It treats the comment as words of the paragraph, so
an ID stops working when the next line is joined to the first one, or when the
line is broken before or inside the comment. A comment that stopped working
becomes visible, and links to it report `Missing block ID` until you undo. For
text with a fixed line width, use the copy described next instead.

### Hard-wrapped copy

`M-x md-export-hard-wrap` asks for a column, 80 by default, and shows a copy of
the note with its plain paragraphs broken at that width. The width counts
displayed columns, so a Chinese character takes two. The note, its file, its
identities and the kill ring do not change. The copy is a read-only buffer
without a file; use `C-x C-w` there to save it. The next export of the same
note replaces it.

- The copy is the whole note as it is in the buffer, including unsaved edits
  and any text outside a narrowed region. It works in both views. If the
  rendered text was changed by other code, so that its exact source is not
  known, it asks you to switch to the source view.
- Only paragraphs that are certainly plain text are wrapped. Headings, lists,
  quotes, code, tables, HTML, front matter, link and footnote definitions and
  display math stay as they are. So do whole paragraphs with inline HTML,
  `<...>` links, comments, tabs, `|`, template tags, or code that spans lines.
- Hard breaks (two spaces or a backslash at the end of a line) stay. Other
  line breaks in a wrapped paragraph may move. Lines are joined with a space,
  but without one between Chinese characters. A line break between Chinese
  text and emphasis such as `**` stays, because joining there could change
  what is emphasized.
- Links, inline code, math, URLs and long words are not broken, so a line that
  holds one can be wider than the column. A bare URL goes on until the next
  space, as on GitHub, even through Chinese text. A line can also be wider when a break
  would start a list, heading or other block.
- Working identity comments are removed. Examples in code, other comments and
  `md-block:` link targets stay.

To change a marker itself, show it first. A command that changes or copies
nothing but characters of one shown comment, from the space before `<!--`
through `-->`, is meant for the marker. Examples are typing between those ends,
DEL right after `-->`, or copying a selection inside it. The result is kept
literally, so a damaged marker stops working and links to it are missing.
Typing right before or after the comment, or deleting or copying a selection
that also covers other text, is meant for the block instead.

While identities are hidden, a comment cannot be edited, and deleting at the
visible end of the line acts on the visible text. Search does not find hidden
comments, so show them to search for an ID.

ID lookup uses batched fixed-string `grep`, then structural verification.
Before byte filtering, each closed note is read and its encoding is validated.
UTF-8 (including ASCII and optional BOM) and BOM-marked UTF-16LE/BE are
supported. UTF-16 notes bypass the ASCII byte filter and are structurally
checked after decoding, even when no buffer visits them. UTF-32, unmarked
NUL-containing data, UTF-7 signatures, invalid Unicode and files that fail an
encoding round trip stop the query as incomplete; they cannot silently hide
a duplicate ID. Unmarked files are interpreted as UTF-8, not guessed as an
arbitrary legacy encoding. CRLF is decoded with Emacs's detected line ending.
Decoded candidate data exists only during the query; there is still no index.
This validation adds full closed-note reads to each query and costs more than
measuring grep alone.
All open notes overlay disk candidates using their current effective source,
including unsaved and unedited rendered views. Missing IDs, duplicates,
ambiguous live buffers, incomplete grep results and read errors stop lookup.
There is no “first match wins” fallback. The `md-block:` target is intercepted
in both source and rendered links and is **never sent to a browser**, even
when disabled or malformed. Other Markdown readers see an unsupported custom
scheme; this is not a portable web link.

Use `md-block-copy` for copies that should acquire a new identity later.
Ordinary copying in `md-mode` omits identities too, but text from elsewhere can
still bring in a duplicate. Duplicate active IDs make lookup and movement fail
until the duplicate marker is explicitly removed.
Literal marker-looking text inside protected syntax is preserved by the
special copy command.

## Cross-file safety and saving

Relative URLs/images, local anchors, reference-link syntax and unrecognized
link forms in the moved block are rejected rather than rewritten. Supported
inline targets are `http:`, `https:`, `mailto:` and exact `md-block:` targets.
Known in-scope conventional inline heading-anchor links to a heading's source
note also prevent its cross-file move. External incoming links are outside
the configured search scope and cannot be guaranteed; use block links for
references that must follow moves.

A same-note move is an unsaved atomic buffer edit with normal undo.
A cross-note move follows this protocol:

1. Show both absolute filenames, the exact block, landing, resulting target,
   and the **entire contents** of each dirty draft. Unrelated edits are included.
2. Ask for confirmation. Initial cancellation writes nothing, including no
   recovery directory. Only these two dirty buffers are pre-saved, source first.
3. Stop on external changes or save failure, naming saved and unsaved notes.
   Save hooks run once and their errors cannot be swallowed by `save-buffer`.
   If hooks alter either draft, recompute ranges and show a fresh confirmation.
   Cancelling this later confirmation does not undo already confirmed draft saves.
4. Use the two **post-draft** versions as recovery baselines. Write a private
   local record, then save and verify the target before saving the source.
5. Verify both results and remove the record. There is no two-file atomic
   filesystem commit. Disk/version checks narrow races but cannot eliminate
   an external writer racing between the final check and a file replacement.

Records contain complete note contents. The default directory is
`md-block-recovery` under `user-emacs-directory`; it must be locally owned and
private (directory 0700, records 0600). Use a local, non-synced location for
real use. Nothing is created on package load. Successful operations remove
records; conflicts deliberately retain them, with their path in the error.

On a failure, rollback only accepts recognized disk versions and unchanged
or transaction-owned drafts. Every recovery write is checked against the
expected bytes and its observed version before its stamp is recorded. Both
notes are rechecked before removing the other copy and before deleting the
journal. An unknown version detected at those checks stops recovery and
retains the complete recorded baselines; it is never reported as success. Unknown external content or new edits are never
overwritten. On restart, configure the same root and recovery directory, then
run `md-block-recover`. It checks both notes before restoring their post-draft
baselines. Pending records block further cross-note moves. A conflict needs
manual inspection of the notes and private record; do not delete the only
recovery copy merely to silence the error. Recovery itself can be retried
after an interruption.

Normal single-buffer undo cannot cross a completed two-note operation.
The dedicated undo restores **both** post-draft versions, not the earlier
on-disk drafts. It refuses new edits, external changes, closed buffers and
pending recovery. Only the last completed move has an in-memory undo record;
it does not survive restart. No undo history for a whole transaction is
exposed as independent per-note edits.

## Read-only node interface and tests

`md-syntax-nodes` / `md-syntax-node-at` retain the experimental read-only
interface from `e73291d`. New `md-syntax-blocks`, `md-syntax-block-at` and
`md-syntax-active-spans` supply the shared conservative ranges, parent
relationships and protected spans used by selection, IDs, backlinks and moves.
`md-mode-source-string` reads the effective whole source without changing views.

Run tests with an existing TextUI checkout, without project setup or installs:

```sh
HOME="$(mktemp -d)" emacs -Q --batch -L . -L /path/to/textui \
  -l test/md-mode-tests.el -l test/md-syntax-tests.el \
  -l test/md-block-tests.el -l test/md-block-regression-tests.el \
  -l test/md-block-id-tests.el -l test/md-export-tests.el \
  -l test/md-backlinks-tests.el -l test/md-embed-tests.el \
  -l test/md-workspace-tests.el \
  -f ert-run-tests-batch-and-exit
```

New tests create every note, save artifact and recovery record inside isolated
scratch directories and clean them up. They inject hook/write failures and
interruptions instead of touching real notes. A passing injected-recovery
suite is not a power-loss or filesystem durability guarantee.
