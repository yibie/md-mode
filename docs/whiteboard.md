# Whiteboard references (optional)

The graph explores links in Markdown. An excali board is a separate drawing.
Drawing, labeling, moving or deleting an arrow never edits a note. Deleting
a card does not delete its source. Only an explicit, confirmed **knowledge
relation** action writes a Markdown property.

For the optional bridge, use graphical Emacs 31 or later on macOS, or
Emacs 32 with Canvas elsewhere, a built excali-mode providing
`excali-board-set-provider`, both packages on `load-path`, and a local
`md-notes-directory`. The graph and editor work without excali-mode. No new
key bindings are installed.

1. On a note or a block with a persistent ID in the graph, use `M-x md-act`
   and choose **Send to board**. You can also use `md-embark-mode` with
   your own Embark binding, or `M-x md-graph-send-to-board` directly.
   On the diagram, choose one visible node. Pick **[Scratch board]** for
   an unsaved board, a live board, or **[Open board...]**. Each invocation
   places one card without moving existing cards.
2. From a note, `md-board-add-note` needs no ID. From source,
   `md-board-add-block` adds a missing ID to the draft.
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

## Write a relationship from the board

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
appear in the block graph. The [workspace guide](workspace.md#board-relationships)
explains indexing, conflicts and undo.

On a linked arrow, **Rename relation** changes the field name, **Reverse
relation** moves the field to the other owner and **Remove relation from
Markdown** removes the field but keeps a plain arrow. **Detach arrow only**
forgets the association without editing Markdown. Use **Undo last relation
edit** before saving or making other edits. Ordinary board undo affects
the drawing only.
