# Typst snippets and export

```typst
#align(center)[A familiar identity]
$ a^2 + b^2 = c^2 $
```

Place point in a complete backtick fence labeled `typst` or `typ` and choose
**Preview this fence** via `md-act` or use `M-x md-typst-preview`. In either
view this compiles only that snippet into an asynchronous SVG preview in a
separate buffer. The compiler uses a fresh temporary project root, not the
note directory. Use self-contained, single-page snippets. For trusted notes
only, set `md-render-typst-enabled` to `t` to preview all matching fences in
Rendered view.

On a Markdown formula such as `$x^2$` or `$$\frac{1}{x}$$`, choose **Preview
with Typst**. This translates the selected formula through Pandoc, then
previews the result with Typst. It does not change the default LaTeX renderer.
Use a `typst` fence for native Typst syntax.

`M-x md-export-typst` uses Pandoc's Typst writer (`--sandbox`) on the entire
current Markdown source, including unsaved edits, in either view. The result
is an editable buffer you can save as `.typ`. Block ID comments are omitted;
fenced examples remain code, not executable Typst.

`M-x md-export-typst-pdf` compiles that conversion with the local Typst CLI.
Pick a new local `.pdf` name. Existing files are not overwritten. The
compiler runs in an empty project, so images and other assets next to the
note are not available. For notes with external assets, save the `.typ`
source and compile it in the intended project. Neither command modifies the
Markdown note.

Previewing fenced `typst`/`typ` snippets requires the local `typst` executable
(`md-render-typst-command`) and a graphical Emacs with SVG support. Automatic
compilation is off by default. Typst can download imported packages; preview
only trusted snippets.
