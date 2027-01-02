# Development

## Running the tests

Run the complete test suite with a TextUI checkout containing
`textui-tiles.el` and `textui-planner.el`:

```sh
emacs -Q --batch -L . -L test -L /path/to/textui \
  -l test/md-mode-tests.el -l test/md-align-tests.el \
  -l test/md-syntax-tests.el -l test/md-link-tests.el \
  -l test/md-list-tests.el -l test/md-note-syntax-tests.el \
  -l test/md-code-tests.el -l test/md-card-tests.el \
  -l test/md-video-tests.el -l test/md-daily-tests.el \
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
`-L /path/to/excali-mode` on Emacs 31 or later. The native board tests use
separate batch processes so that Org dependencies stay isolated. The optional
tests also exercise Embark, Typst and Pandoc when available.

## Renderer layout

The renderer is split by concern and built on TextUI:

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

## License

`md-mode` and its renderer are licensed under GPLv3 or later; see
[LICENSE](../LICENSE).
