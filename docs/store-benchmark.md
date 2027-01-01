# Pure Elisp workspace index: first measurements

The table, references and graph now share one in-memory metadata index.
The figures below describe local synthetic workloads, not a guarantee for
a particular vault. The main remaining costs are **cold builds and GC**.
This experiment did not compare database engines.

## Method

Emacs 32.0.50, macOS arm64, local storage, isolated HOME, no user init.
Each size starts a new process. Fixture creation, package loading and cleanup
are excluded. The Elisp index starts empty; the OS file cache is warm.
Each short note (about 211 bytes) has four scalar properties, a heading, a
Chinese paragraph, tags, one persistent ID and one link to the next note in
a ring. The index records two blocks per file, not two persistent IDs.

The query asks for category c0 AND status open AND rating >= 4. It returns
14, 134 and 667 paths respectively. The test checks counts, both directions
of a reference and the graph size. Query timings do not include displaying
results. UI measurements include filtering and sorting **all** matches,
then printing up to 200 rows. Batch timings do not include GUI redisplay.

- Times in milliseconds unless specified. Index build, disk reconciliation,
  graph construction and initial table view are single runs per size.
- Medians: 101 queries, 101 neighborhood lookups, 31 single-file changes,
  21 filtered table draws, 3 forced collections. P95 is the nearest-rank
  observation, not a promise about the worst case.
- A single change includes writing one synthetic file and explicitly updating
  that path. Full reconciliation checks names and revisions without changing
  files. No note buffers were open during the query benchmarks.
- RSS delta is the process resident size after forced GC minus the pre-index
  size. It includes allocator overhead and retained pages, not just objects.
  GC percentage was 0.1. The index build temporarily raises the allocation
  threshold to at least 32 MiB; table selection uses at least 16 MiB.
- The GUI trial used a separate graphical Emacs process. Timings precede a
  cosmetic adjustment to the filter label in the mode line.

## Byte-compiled Elisp, batch

| Notes | Blocks | Cold build | Full check | Query median / p95 | One change | Query + page median / p95 | RSS delta |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 1,000 | 2,000 | 115 | 36 | 0.016 / 0.017 | 0.75 | 0.23 / 7.18 | 20.7 MiB |
| 10,000 | 20,000 | 1,179 | 328 | 0.163 / 0.188 | 0.74 | 2.54 / 21.98 | 52.7 MiB |
| 50,000 | 100,000 | 7,235 | 2,039 | 0.979 / 1.442 | 0.80 | 5.96 / 79.77 | 166.2 MiB |

A denser run with 10,000 notes and eight extra 70-character Chinese
paragraphs per note (about 1,931 bytes each, 100,000 blocks) built in
2.31 seconds. Query median: 0.194 ms. One change: 0.94 ms. RSS delta:
67.9 MiB. More distinct property values, longer notes and higher link
fan-out may change these costs substantially.

With 50,000 notes, the old byte-compiled graph scan took 8.42 seconds and
the old table load took 8.33 seconds. The new shared build took 7.23 seconds,
then constructing the graph from the index took 129 ms and opening the table
took 152 ms. The old table printed all 50,000 rows, not just the first page;
the difference includes both sharing and pagination. The existing literal
substring filter plus redraw (5 trials) dropped from 286 ms to 33 ms median.

## Source-loaded Elisp, batch

This is closer to loading a checkout directly with no compiled files.

| Notes | Cold build | Query median / p95 | One change | Query + page median / p95 | RSS delta |
|---:|---:|---:|---:|---:|---:|
| 1,000 | 200 | 0.087 / 9.87 | 0.86 | 0.42 / 10.85 | 31.5 MiB |
| 10,000 | 2,071 | 0.620 / 19.06 | 0.87 | 3.67 / 27.35 | 56.2 MiB |
| 50,000 | 12,527 | 3.511 / 80.88 | 0.86 | 10.70 / 95.14 | 177.7 MiB |

In an early unpaged source build drawing the warm 50,000-row table took
4.39 seconds. With global sorting and pagination it took 381 ms.

## Graphical Emacs, 50,000 notes, byte-compiled

Cold build: 7.07 s, including 1.25 s spent collecting garbage. Reconciliation:
2.01 s. Compound query: 0.93 ms median. Query, sort and redraw with forced
redisplay: 9.44 ms median, 80.33 ms p95. A forced GC took 67.4 ms median.

Typing into a separate synthetic md-mode buffer (200 commands with forced
redisplay) had a median of 0.156 ms before building and 0.147 ms with the
index and graph resident. There was no collection in the latter sample.
These figures do **not** mean typing got faster or that GC cannot interrupt
editing. They measure typing after the build, not during it. A cold build
still runs in the foreground and can block interaction.

## Reproduce

From the checkout, point the second load path at the existing TextUI package.
Use a disposable HOME. Load byte-compiled modules from a separate build
directory instead of the first load path for the compiled variant.

```sh
for count in 1000 10000 50000; do
  emacs -Q --batch -L . -L /path/to/textui \
    -l test/md-store-benchmark.el \
    --eval "(md-store-benchmark-run $count)"
done
```

For the denser workload, set `md-store-benchmark-extra-paragraphs` to 8
before calling the benchmark. A non-nil second argument runs the legacy
graph and table path with a pre-index checkout on the load path. Use a
fresh graphical instance without `--batch` for the redisplay measurements.
The benchmark creates and deletes its own temporary directory and never
uses a configured note collection.
