# Customization

Use `M-x customize-group RET md RET` for editing behavior and
`M-x customize-group RET md-render RET` for renderer faces and options.
`setopt` is recommended in Emacs configuration because it runs each option's
Custom setter.

## Option reference

Editing and structure:

| Option | Default | Purpose |
|--------|---------|---------|
| `md-mode-auto-align-tables` | `nil` | Align Markdown tables when entering `md-mode` when explicitly enabled |
| `md-mode-clip-wide-tables` | `nil` | Leave wide table rows overflowing the window edge and scrollable; `t` clips them at the edge with fringe dots |
| `md-mode-fold-front-matter-on-open` | `nil` | Start with front matter folded |
| `md-mode-use-markdown-mode-faces` | `t` | Reuse compatible faces when `markdown-mode` faces are already loaded |
| `md-mode-toc-side` | `left` | Open the TOC on the left or right |
| `md-mode-toc-width` | `30` | Set the TOC width in columns |
| `md-mode-heading-scaling-values` | `(1.5 1.3 1.2 1.1 1.0 1.0)` | Set relative sizes for heading levels one through six |
| `md-mode-table-relayout-delay` | `0.15` | Idle seconds to wait after a window resize before relaying out rendered tables; `0` relayouts immediately |

Rendered images and tables:

| Option | Default | Purpose |
|--------|---------|---------|
| `md-render-image-max-width` | `0.4` | Limit inline images and diagram previews by a window-width ratio or pixel count |
| `md-render-prettify-tables` | `t` | Render tables with aligned columns |
| `md-render-table-use-unicode-borders` | `t` | Use Unicode rather than ASCII table borders |
| `md-render-table-wrap-columns` | `t` | Wrap table cells to fit the window; `nil` renders wide tables at natural width (scrollable) |
| `md-render-table-max-width-fraction` | `0.9` | Limit wrapped tables to a fraction of the window width |
| `md-render-table-zebra-stripe` | `t` | Alternate table row backgrounds |
| `md-render-wrap-lines` | `nil` | Wrap long rendered lines; continuation lines preserve list and heading structure |

Local media rendering:

| Option | Default | Purpose |
|--------|---------|---------|
| `md-render-math-enabled` | `t` | Render supported LaTeX math when local tools are available |
| `md-render-math-scale` | `1.0` | Scale generated math previews |
| `md-render-mermaid-enabled` | `t` | Render Mermaid fenced blocks |
| `md-render-mermaid-command` | `"mmdc"` | Select the Mermaid CLI executable |
| `md-render-mermaid-browser` | `nil` | Select a browser executable, or auto-detect one |
| `md-render-plantuml-enabled` | `t` | Render PlantUML fenced blocks |
| `md-render-plantuml-command` | `"plantuml"` | Select the PlantUML executable |
| `md-render-graphviz-enabled` | `t` | Render Graphviz fenced blocks |
| `md-render-graphviz-command` | `"dot"` | Select the Graphviz executable |
| `md-render-typst-enabled` | `nil` | Automatically preview trusted Typst fences in Rendered view |
| `md-render-typst-command` | `"typst"` | Select the Typst executable |
| `md-render-cache-directory` | `(locate-user-emacs-file "md-render/")` | Store generated preview files |

Advanced renderer integration:

| Option | Default | Purpose |
|--------|---------|---------|
| `md-render-source-block-copy-symbol` | `"⎘"` | Symbol after a source block's language label; RET or a click on the label copies the block |
| `md-render-callout-tint` | `0.15` | How strongly a callout's accent color tints its panel background |
| `md-render-language-mapping` | Common language aliases | Map fenced-block language names to Emacs major modes |
| `md-render-render-functions` | `(md-render--render-media)` | Register renderers that claim and freeze regions before styling |

Tables retain their original spacing when `md-mode` starts. Enable automatic
source alignment explicitly if desired:

```elisp
(setq md-mode-auto-align-tables t)
```

The TOC opens on the left at 30 columns. Change either default without
affecting Imenu or heading navigation:

```elisp
(setq md-mode-toc-side 'right
      md-mode-toc-width 36)
```

The TOC works in Edit view and Rendered view. Press `RET` or click an entry to
jump, `g` to refresh manually, and `q` to close its window.

Front matter and fenced code blocks fold with `TAB` on their opening
delimiter. To start with front matter folded:

```elisp
(setq md-mode-fold-front-matter-on-open t)
```

When `markdown-mode` faces are already defined, `md-mode` reuses compatible
emphasis, link, quote, table, and code faces buffer-locally. It does not load
or depend on `markdown-mode`. Disable compatibility with:

```elisp
(setq md-mode-use-markdown-mode-faces nil)
```

## Heading sizes

Customize `md-mode-heading-scaling-values` to set the relative size of heading
levels one through six:

```elisp
(setopt md-mode-heading-scaling-values
        '(1.8 1.6 1.4 1.2 1.0 1.0))
```

Like Org, each level also has its own face. Use `M-x customize-face` with
`md-render-header-1` through `md-render-header-6` to override an individual
level. A saved face customization takes precedence over the scaling values,
which remain independent of `markdown-mode` face compatibility.

Graphical frames keep these faces color-neutral and distinguish levels with
the configured relative heights. Terminal frames cannot vary font size, so
they use separate high-contrast palettes for dark and light backgrounds while
inheriting other attributes from `org-level-1` through `org-level-6`. Users can
override any level with `M-x customize-face`, and themes may customize the
`md-render-header-*` faces directly.

## CJK font sizing

Heading faces use relative heights. If a CJK fallback font is configured with
an absolute `:size`, Emacs keeps that size instead of scaling it with the
heading, so Latin and CJK text can appear at different sizes. Configure the
fallback family without `:size`:

```elisp
(dolist (script '(kana han cjk-misc bopomofo))
  (set-fontset-font
   t script (font-spec :family "Noto Sans CJK SC")))
```

The fallback font will still inherit the default body size, while headings
scale normally. The same rule applies to Org and `markdown-mode` heading
faces.

## Proportional fonts

Rendered tables, `md-view` blocks and the property database line up in any
font, so a whole note can use a proportional one:

```elisp
(add-hook 'md-mode-hook #'variable-pitch-mode)
(add-hook 'md-database-mode-hook #'variable-pitch-mode)
```

In graphical frames, each cell is measured as it is drawn and the next one
starts at a fixed position. Table borders and the Markdown source of a table
stay in `fixed-pitch`. Inline code looks the same inside and outside tables:
its font is that of `md-render-inline-code`. To keep all text of rendered
tables in a fixed-pitch font:

```elisp
(set-face-attribute 'md-render-table nil :inherit 'fixed-pitch)
```

Text terminals have a single cell size and keep counting characters.

## Example configuration with a custom prefix

Here is a ready-to-copy configuration with the main commands grouped under
`C-c m`; replace the keys to match your setup:

```elisp
(use-package md-mode
  :straight (:type git :host github :repo "yibie/md-mode")
  :mode ("\\.md\\'" . md-mode)
  :bind (:map md-mode-map
              ("C-c m v" . md-mode-toggle-markup)
              ("C-c m t" . md-mode-toggle-toc)
              ("C-c m j" . md-mode-goto-heading)
              ("C-c m b" . md-mode-cycle-block)
              ("C-c m |" . md-mode-table))
  :custom
  (md-mode-fold-front-matter-on-open t)
  (md-mode-toc-side 'left)
  (md-mode-toc-width 30))
```
