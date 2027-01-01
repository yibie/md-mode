# SQLite vs. the in-memory Markdown index

**Experiment only.** Nothing in md-mode loads the SQL prototype. The two
backends see the same synthetic Markdown in separate processes. No user
notes, settings or databases are involved.

For 50,000 short files, SQLite paid more on the initial build and for an
individual lookup. It used roughly a third of the incremental resident
memory. Reopening was much faster, even including a full filesystem check.
The choice also changes the distribution of redraw times, not just the median.

## What was compared

- macOS arm64, Emacs 32.0.50, SQLite 3.54.1, byte-compiled Elisp, isolated
  HOME and `-Q`. Sequential runs, one fresh process per size and backend.
  Empty index, warm OS file cache. Fixture creation, loading code and
  cleanup excluded. Each file is about 211 bytes, four flat fields, a
  Chinese title, a paragraph, tags, one block ID and one ring link. The
  two blocks per note are not two IDs.
- Both use the same file checks, source decoder and Markdown parser.
  Elisp uses the existing store. SQL uses native parameter binding with
  notes, fields, tags, blocks and links. It stores both searchable fields
  and JSON display cells. The database uses the default delete journal and
  FULL synchronization. A full build uses one data transaction. A single
  update includes a fixture write, parse and, for SQL, a separate commit.
- The query returns **paths**, not just a count: category c0, status open,
  rating >= 4. The aggregate groups open notes by category and returns
  count and mean rating. Incoming links return distinct files pointing to
  a note or its uniquely owned blocks. A targeted update changes one file.
- The table uses the same fixed fixture layout, cell styling and
  `tabulated-list-print`. For each draw both backends request the global
  count and first 200 rows in title/path order. Elisp sorts the matches
  in memory. SQL uses ORDER BY and LIMIT, decoding only visible rows.
  The unfiltered SQL page uses an ordered index and separate count subquery.
  The filtered page uses a window count. Column discovery, opening a view
  and navigating an already sorted page are **not** measured by this test.
- The runs checked 14, 134 and 667 filtered hits, respectively. The sorted
  path digests, group counts and averages, and the plain-text digests of
  both rendered pages matched across backends at every size. The ring
  backlink check also passed. These are not general SQL/Elisp equivalence
  claims.

## Batch results

Times in milliseconds unless noted. One observation per build, full check
and restart. RSS is the process resident size after forced GC minus its
pre-build size, not peak memory or a count of live Lisp objects. Disk is
the main database file after the commit; the Elisp index does not persist.

| Files | Backend | Build (s) | Restart + check + query (s) | Full check (s) | RSS Δ (MiB) | Disk (MiB) | Forced GC (ms) |
|---:|:---|---:|---:|---:|---:|---:|---:|
| 1,000 | Elisp | 0.116 | 0.116 | 0.035 | 21.0 | 0 | 7.18 |
| 1,000 | SQLite | 0.145 | 0.036 | 0.034 | 24.6 | 1.1 | 5.98 |
| 10,000 | Elisp | 1.215 | 1.197 | 0.316 | 52.8 | 0 | 18.29 |
| 10,000 | SQLite | 1.445 | 0.349 | 0.332 | 38.6 | 10.6 | 6.01 |
| 50,000 | Elisp | 7.137 | 7.193 | 1.915 | 165.0 | 0 | 68.91 |
| 50,000 | SQLite | 8.073 | 1.951 | 2.109 | 56.9 | 53.3 | 6.79 |

Restart runs in a new batch Emacs after closing the parent database. The
child first opens SQLite and queries the last snapshot without checking
files (0.39 / 0.91 / 3.20 ms). **That answer can be stale.** It then closes
and reopens the database, enumerates files, compares revisions and queries
again. The table reports the latter measurement, not the sum of the two.
Elisp rebuilds on restart. Neither measurement includes launching Emacs.

| Files | Backend | Query median / p95 | Group | Incoming | Update | Full list + page | Filter + page median / p95 |
|---:|:---|---:|---:|---:|---:|---:|---:|
| 1,000 | Elisp | 0.015 / 0.016 | 0.094 | 0.001 | 0.686 | 10.50 | 0.23 / 7.74 |
| 1,000 | SQLite | 0.035 / 0.036 | 0.135 | 0.015 | 0.972 | 9.48 | 0.29 / 6.43 |
| 10,000 | Elisp | 0.175 / 0.187 | 0.986 | 0.001 | 0.680 | 23.23 | 2.29 / 19.89 |
| 10,000 | SQLite | 0.269 / 0.340 | 1.360 | 0.016 | 0.973 | 9.62 | 8.84 / 9.37 |
| 50,000 | Elisp | 0.966 / 1.798 | 8.498 | 0.001 | 0.688 | 26.97 | 4.61 / 75.13 |
| 50,000 | SQLite | 2.647 / 10.063 | 8.054 | 0.016 | 1.127 | 11.04 | 13.51 / 13.89 |

Medians of 101 queries, 21 groupings, 101 incoming lookups, 31 updates,
7 unfiltered and 21 filtered page draws, 3 forced collections. Nearest-rank
p95. Batch page timings exclude screen redisplay.

## Graphical Emacs, 50,000 notes / 100,000 blocks

Separate native macOS frames, 95 columns by 30 lines, default GC settings
with the benchmark's per-operation thresholds. Timings include forced
redisplay. GUI figures are not the batch figures above.

| Operation (ms) | Elisp median / p95 | SQLite median / p95 |
|:---|---:|---:|
| Unfiltered first page | 44.13 / 116.87 | 16.27 / 30.08 |
| Filter, sort and redraw | 9.73 / 85.03 | 19.07 / 20.42 |
| Self-insert after build | 0.156 / 0.210 | 0.143 / 0.199 |

During 21 filtered draws, Elisp collected 3 times (226 ms total), SQLite
21 times (164 ms total). The shorter pauses came more often. Typing uses
200 self-inserts in a separate short note, not typing while building.
There were zero and one collections during those typing runs, respectively.
These short samples do not establish a general typing speed advantage.

In a separate sensitivity check, both processes held `gc-cons-threshold`
at 16 MiB for the entire table trial, not just within each draw. The run
order was reversed. Filtered median / p95 became 9.43 / 81.41 ms (Elisp,
2 collections) and 11.10 / 20.43 ms (SQLite, 3 collections). This was a
temporary binding in a separate experiment, **not** a change to user
settings or md-mode defaults.

## Boundaries

This is a read-side experiment, not a proposed backend switch. The SQL
prototype refuses to sync with live note buffers. It tests closed files
only, and has no general query compiler, graph construction, user database
migration, background worker, or unsaved-buffer overlay. Comparing its line
count directly with the full store would be misleading. SQL handles joins,
aggregation, foreign-key cleanup and rollback; Elisp still owns extraction,
file reconciliation and the UI. Both full checks enumerate the directory
on the main thread. A real implementation would have to keep unsaved
changes in memory and apply them before sorting, grouping or limiting;
stale snapshots must never authorize edits or jumps.

The small synthetic notes have low-cardinality fields and one outgoing
link each. Longer documents, many unique fields, heavily referenced blocks,
concurrent writers and cold filesystem caches are not represented here.
Short timing series are useful for choosing experiments, not for predicting
a particular library's worst case.

## Reproduce

Use Emacs with built-in SQLite. Set `TEXTUI` to the directory of the existing
TextUI package. From the repository root, run in a disposable environment.
The following Bash commands compile copies outside the source tree:

```bash
set -eu
work=$(mktemp -d)
mkdir -p "$work/home" "$work/tmp" "$work/build/test"
export HOME="$work/home" TMPDIR="$work/tmp/"
cp md*.el "$work/build/"
cp test/md-store*.el "$work/build/test/"
cd "$work/build"
args=(-Q --batch -L . -L test -L "$TEXTUI" --eval '(setq native-comp-jit-compilation nil)')
emacs "${args[@]}" -f batch-byte-compile md*.el test/md-store-benchmark.el \
  test/md-store-sqlite.el test/md-store-sqlite-benchmark.el test/md-store-sqlite-tests.el
emacs "${args[@]}" -l md-store-sqlite-tests -f ert-run-tests-batch-and-exit
for n in 1000 10000 50000; do
  for backend in elisp sqlite; do
    emacs "${args[@]}" -l md-store-sqlite-benchmark \
      --eval "(md-store-sqlite-benchmark-run $n '$backend)" > "$work/$backend-$n.txt"
  done
  diff <(grep -E 'digest=|^groups=' "$work/elisp-$n.txt") \
       <(grep -E 'digest=|^groups=' "$work/sqlite-$n.txt")
done
echo "Logs and compiled copies: $work"
```

For GUI trials use a fresh graphical Emacs with the same load paths,
without `--batch`. Start the benchmark after the frame is visible, e.g.
`(with-output-to-string (md-store-sqlite-benchmark-run 50000 'sqlite))`.
Use a separate instance for Elisp. The child restart test is batch-only.
