# Run code blocks

Put point in a fenced code block and press `C-c C-c`, in either view.
`md-mode` asks first, runs the code and keeps what it printed in a `result`
block below:

````markdown
```python
print(6 * 7)
```

```result
42
```
````

Running the block again replaces that `result` block. Undo in Edit view brings
the old one back.

Org Babel runs the code, so enable your languages there. Only Emacs Lisp is
enabled by default:

```elisp
(with-eval-after-load 'org
  (org-babel-do-load-languages
   'org-babel-load-languages
   '((emacs-lisp . t) (python . t) (shell . t))))
```

- Emacs Lisp blocks show the value of the last expression. Other languages show
  what the code prints.
- Errors appear in the `*Org-Babel Error Output*` buffer, not in the note. Code
  that fails without printing anything leaves the old result in place.
- Emacs waits until the code has finished. Press `C-g` to stop it.
- Each block runs on its own, without variables or sessions shared with other
  blocks. Opening, rendering and exporting a note never run code.
- Code runs in the directory of the note with your permissions. Read code from
  other people before you run it.

| Option | Default | Purpose |
|---|---|---|
| `md-code-confirm` | `t` | Ask before running. Set it to `nil`, or to a function of the language and the code |
| `md-code-languages` | `py`, `js`, `elisp` and others | Map fence languages to Org Babel languages |
