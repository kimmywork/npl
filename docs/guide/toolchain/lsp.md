# Language Server (npl lsp) and Editor Plugins

Start the built-in NPL Language Server directly from the `npl` CLI over standard I/O (JSON-RPC 2.0):

```sh
npl lsp
npl lsp --stdio
```

`tools/npl-lsp` also delegates to `npl lsp` when built, falling back to `npli tools/npl-lsp.scm`.

## Unified Toolchain Capabilities

`npl lsp` integrates the NPL toolchain into one server:

- **Formatting (`textDocument/formatting`)**: delegates to [`npl fmt`](./fmt.md) using the workspace `.nplfmt.scm` (default `2/2` `if` style, `define-indent-spec`, 80-column soft width). Syntax errors leave the editor buffer untouched.
- **On-Type Indentation (`textDocument/onTypeFormatting`)**: reuses the shared `npl fmt` indentation calculator when typing `\n` or `)`.
- **Diagnostics (`textDocument/publishDiagnostics`)**: combines syntax/delimiter checks with [`npl lint`](./lint.md) rules (tagged `source: "npl-lint"` with rule IDs and `.npl-lint.scm` / suppression support, guarded by [`npl rainbow`](./rainbow.md) balance checks).
- **Semantic Highlighting (`textDocument/semanticTokens/full`)**: emits LSP semantic tokens (`keyword`, `function`, `macro`, `variable`, `parameter`, `string`, `number`, `comment`, `operator`, `namespace`) from the lossless CST lexer.
- **Navigation, Refactoring & Structural Editing**: `documentSymbol`, `workspace/symbol`, `definition` (including precompiled `.nplm` interfaces), `references`, `hover`, scoped `rename`, `foldingRange`, `selectionRange`, and `completion` with balanced-paren snippets for common R7RS/NPL special forms.

## Editor Plugins (`tools/editor/`)

Official plugins live under `tools/editor/` and all launch `npl lsp` out of the box while providing zero-latency auto-closing parentheses and syntax highlighting on the editor side:

| Editor | Path | Highlights |
| --- | --- | --- |
| **VSCode** | `tools/editor/vscode/` | TextMate grammar, auto-closing/rainbow brackets (`language-configuration.json`), `vscode-languageclient` launching `npl lsp` (`npl.path` configurable). |
| **Zed** | `tools/editor/zed/` | Tree-sitter Scheme highlights/brackets/indents, auto-closing pairs, Rust `zed_extension_api` launching `npl lsp`. |
| **Vim / Neovim** | `tools/editor/vim/` | `ftdetect`/`ftplugin`/`syntax`, `formatprg=npl fmt --stdin`, `:NplFmt`, bracket auto-pairing, automatic `vim.lsp.config` / `vim.lsp.start` (Neovim) and `vim-lsp` (Vim) setup. |
| **Emacs** | `tools/editor/emacs/npl-mode.el` | `npl-mode` derived from `scheme-mode`, automatic `eglot` and `lsp-mode` registration for `("npl" "lsp")`, `electric-pair-local-mode`, and `C-c C-f` (`npl-fmt-buffer`). |

See `tools/editor/README.md` for per-editor installation commands.
