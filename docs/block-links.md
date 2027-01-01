# Experimental source block links and moves

This feature is opt-in. It only searches an explicitly configured local
`md-block-directory`. Try it with disposable notes first. It does not enable
an editable rendering, scan other directories, maintain a disk index, or change
heading/list levels.

## Isolated trial

Create a scratch directory and two notes, without touching your note collection:

```elisp
(require 'md-mode)
(require 'md-block-move)
(setq md-block-directory (file-truename (make-temp-file "md-block-demo-" t)))
(setq md-block-recovery-directory
      (expand-file-name ".recovery" md-block-directory))
(write-region "# Alpha\n\nFirst paragraph.\n" nil
              (expand-file-name "a.md" md-block-directory))
(write-region "# Beta\n\nSecond paragraph.\n" nil
              (expand-file-name "b.md" md-block-directory))
(find-file (expand-file-name "a.md" md-block-directory))
```

Only regular `.md` notes inside this root participate. Directory symlinks are
not traversed; symbolic note files cause an incomplete-search error. Ordinary
Emacs lock symlinks for matching open notes are ignored, never followed. Moves
also reject hard links, indirect buffers, custom file-writing handlers,
narrowing, and rendered/read-only buffers. No directory is inferred from the
current note. Setting `md-block-directory` to nil disables these commands.

## Keyboard workflow

The `md-mode` prefix is `C-c b`:

- `m`: `md-block-mark`, select the entire source block at point.
- `x`: `md-block-move-to`, choose a destination block, then **before** or **after**.
- `i`: `md-block-add-id`, explicitly consent to an identity comment.
- `l`: `md-block-insert-link`, choose a target; ask before marking an unmarked target.
- `j`: `md-block-jump`, choose a note, heading path and first line.
- `b`: `md-block-show-backlinks`, choose an identified block and an exact backlink.
- `w`: `md-block-copy`, copy a block and descendants **without their identities**.
- `u`: `md-block-undo-move`, undo the most recent completed two-note move.
- `r`: `md-block-recover`, inspect and recover a pending interrupted move.
- `v`: `md-block-toggle-ids`, toggle identity comments and source link addresses.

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
Only explicit marking or link creation can generate an ID. Marking changes
an unsaved draft; moving alone never creates IDs or marks an entire library.

### Hidden identities

Both views hide identity comments by default. In editable source the link
above also folds to **Topic in its original note**. Move point inside the
link to reveal its brackets and address. Move outside to fold it again.
The label stays clickable. Copying the complete source link keeps its
Markdown destination; unlike an identity comment, it is a reference.
Ordinary URLs, images and literal examples in code stay unchanged in source.

`C-c b v` toggles identity comments and source link syntax together in the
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
