# diff-review

Neovim plugin for reading a review diff and its `.answer` file. It pins the current file and hunk at the top of the window, and jumps between inline `AI #n` / `Disagreement #n` notes and the summary at the bottom. 100% vibe-coded.

## Install with lazy.nvim

```lua
{
  "GalLalouche/diff-review",
  opts = {},
}
```

`opts` is optional. With no `opts` and no `config` function, the plugin calls `setup()` with its defaults. This spec loads the plugin at startup, so `.answer` is registered before you open a file.

### Lazy-load on the diff filetype

`ft = "diff"` waits to load the plugin until a buffer's filetype is `diff`. Neovim already does that for `*.diff` and `*.patch`. A `*.answer` file becomes `diff` only because this plugin registers the extension, and that registration is inside `setup()`, which runs after the plugin loads. Put the registration in `init`, which lazy runs at startup while the plugin is still unloaded:

```lua
{
  "GalLalouche/diff-review",
  ft = "diff",
  init = function()
    vim.filetype.add({ extension = { answer = "diff" } })
  end,
  opts = {},
}
```

Opening `foo.answer` then sets the filetype to `diff`, and lazy loads the plugin.

## Keys

These apply in `diff` buffers, including `.answer` files.

| Key | Action |
| --- | --- |
| `gd` | Jump between an inline `AI #n` or `Disagreement #n` and its summary entry |
| `gO` | Outline of files, hunks, and review notes |
| `K` | Hover the other side of the note under the cursor, when `K` was not already mapped |
| `]f` / `[f` | Next / previous file |
| `]a` / `[a` | Next / previous inline action item |

The outline is an in-process language server named `diff-review`. `vim.lsp.buf.document_symbol()` and outline plugins (Aerial, Telescope) see the same tree: each diff file, the hunks that contain a note, and the note (`Q`, `QD`, `PM`, `D #n`, `AI #n`, or more information needed). `textDocument/definition` is the same jump as `gd`.

`:DiffReview` toggles the sticky file and hunk header.

Pass `opts` to change the keys. Omitted keys keep their defaults.

```lua
opts = {
  keymaps = {
    goto_link = "gd",
    next_file = "]f",
    prev_file = "[f",
    next_action_item = "]a",
    prev_action_item = "[a",
    document_symbol = "gO",
  },
}
```
