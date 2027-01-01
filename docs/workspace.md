# Local Markdown workspace

`C-c /` opens a searchable command menu. A plain slash inserts normally.
The workspace is opt-in. Set `md-block-directory` to the directory containing
your local Markdown notes, never to a home directory or a filesystem root.
Only regular `.md` notes underneath that directory participate. Nested
directories are included. No service, external database or persistent search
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
(setq md-block-directory (file-truename (make-temp-file "md-workspace-" t))
      md-render-wrap-lines t)
(let ((id "mb-0123456789abcdef0123456789abcdef")
      (default-directory (file-name-as-directory md-block-directory)))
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

When the reference appears, place point on the excerpt. Press `C-c b s`,
edit the draft, and press `C-c C-c`. The journal updates without acquiring a
second copy of the text. Press `C-c b S` to undo. Click the excerpt to visit
the harbour note. Use `C-c b B` there to see its incoming count. Close this
trial instance when done.

## Write and navigate

The following keys follow the `C-c b` prefix and are case-sensitive.

| Key | Command | What it does |
| --- | --- | --- |
| `n` | `md-notes-new` | Start an unsaved note with a heading at the root. |
| `f` | `md-notes-switch` | Choose a relative path, including open drafts. |
| `/` | `md-notes-search` | Find literal text, ignoring case, one hit per source line. |
| `a` | `md-notes-references` | Show incoming references and outgoing destinations. |
| `p` | `md-property-panel` | Inspect note or block fields. `C-u C-c b p` removes a note property. |
| `P` | `md-notes-set-property` | Add or change a note property directly. |
| `m` / `w` / `x` | `md-block-mark` / `md-block-copy` / `md-block-move-to` | Select, copy without IDs or move a block. |
| `l` / `E` | `md-block-insert-link` / `md-block-insert-embed` | Insert a link or standalone embed in source. |
| `v` | `md-block-toggle-ids` | Show or hide IDs, task property lines and source link markup. Folded links expand at point. |
| `B` / `g` | `md-block-backlinks-mode` / `md-block-refresh-backlinks` | Enable visual references in this buffer or refresh. |
| `e` / `o` | `md-block-toggle-backlinks` / `md-block-visit-backlink` | Open an inline preview or choose a referring line. |
| `s` / `S` | `md-block-edit-embed` / `md-block-undo-embed-edit` | Edit a referenced block or undo the last applied edit from this host. |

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

## Edit an embedded block

Only a standalone Markdown block link followed by ` <!-- md-embed -->`
expands. Use `C-c b E` on an empty, separate paragraph to insert one.
Enable `C-c b B` and enter the rendered view. The source stays a link;
expanding, editing and undoing do not paste the body into the host.

1. Place point on the excerpt and press `C-c b s`. An editable draft opens
   below the note. Its preview updates in place as you type.
2. `C-c C-k` cancels. `C-c C-c` applies the draft to the **original note's
   buffer**, not its file. Other enabled views refresh. Visit the original
   and save it normally when ready.
3. `C-c b S` from the host reverses its most recent applied edit while the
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
changes before canceling, refresh with `C-c b g` and reconcile in the source.
Draft previews are temporary, not an auto-save or recovery mechanism.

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
file or one of its unambiguous block IDs.

## Performance and limits

The visual reference worker runs in a separate local Emacs. It reads effective
note sources, including unsaved drafts, through a pipe and caches only the
requested results. Saves and applied edits trigger coalesced updates.
Use `C-c b g` after external edits, renames or uncommitted changes elsewhere.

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
