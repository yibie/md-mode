# Changelog

## Unreleased

### Added

- Read YAML lists in front matter and keep their form when editing. One
  unreadable field no longer hides the other properties of a note.
- Shared note, heading and block properties. Complete keys and previous
  values, edit in a TextUI panel, declare types in Markdown, preview
  conflicts, follow typed relationships and opt in to value inheritance.
- Opt-in local note workspace with persistent block IDs, block moves,
  backlink previews and embedded references. Edit a referenced block in a
  draft with a live preview, explicit apply, conflict checks and undo.
- Command menu, note switching, text search, incoming and outgoing reference
  navigation.
- Shared SQLite metadata cache for the table, graph and reference lists.
  Interactive directory scans run in a separate Emacs. Overlay live notes
  in memory before resolving links, filtering, sorting and paging. Use the
  session-only Elisp backend when SQLite is unavailable or unwanted.
- Preview Typst fences and Markdown formulas with Typst, and export notes as
  Typst source or PDF. Compiling fences automatically is off by default.
- Hard-wrapped export in a separate buffer without rewriting the original.

### Fixed

- Keep graphical tables within the available window width when column
  wrapping is enabled, even when their combined word-preserving column
  widths would exceed it. Long words now wrap inside their cells as needed,
  while short columns remain compact.
- Preserve complete graphemes and cell contents while shrinking columns.
  Windows too narrow to fit the graphemes, cell padding and borders can
  still overflow rather than truncate content.
- Limit Mermaid, PlantUML and Graphviz previews by
  `md-render-image-max-width` instead of a fixed 90% of the window width
  (#15).
- Preserve the leading whitespace of indented ATX headings when showing the
  source or saving from the rendered view.
- Keep emphasized text that touches inline code, and fenced blocks that hold
  a single blank line.
- Save, auto-save and restore the original Markdown from an unedited rendered
  view instead of rebuilding it from the rendered text.
- Draw the horizontal lines of tables without gaps before the joints.
- Draw no link underline across displayed images.
- On Emacs 29, keep the workspace index as it was when a refresh fails halfway.

### Changed

- Rendered tables use the font around them instead of `fixed-pitch`, and line up
  in proportional fonts. Customize the new face `md-render-table` to go back.
  Likewise, only the colors of `markdown-table-face` are reused.

### Tests

- Add regression coverage for eight-column tables with long identifiers
  and CJK text, including width limits, border alignment and content
  preservation, plus combined emoji at physically impossible widths.
- Check that diagram previews respect `md-render-image-max-width`.
