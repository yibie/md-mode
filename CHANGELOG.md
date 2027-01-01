# Changelog

## Unreleased

### Added

- Opt-in persistent block IDs, links to blocks, and block moves within and
  across notes with recovery and undo. IDs stay hidden in both views.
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

### Changed

- Rendered tables use the font around them instead of `fixed-pitch`, and line up
  in proportional fonts. Customize the new face `md-render-table` to go back.
  Likewise, only the colors of `markdown-table-face` are reused.

### Tests

- Add regression coverage for eight-column tables with long identifiers
  and CJK text, including width limits, border alignment and content
  preservation, plus combined emoji at physically impossible widths.
- Check that diagram previews respect `md-render-image-max-width`.
