# NPL Editor Plugins (`tools/editor/`)

All official editor integrations connect to the unified Language Server exposed via:

```sh
npl lsp
```

This provides shared formatting (`npl fmt`), lint & syntax diagnostics (`npl lint` + `npl rainbow`), semantic highlighting, S-expression folding/selection, and balanced-paren snippet completion across every editor.

## Supported Editors

- **VSCode** (`tools/editor/vscode/`): TextMate grammar, auto-closing/rainbow brackets (`language-configuration.json`), and `vscode-languageclient` launching `npl lsp`.
  ```sh
  cd tools/editor/vscode && npm install && npm run compile
  # Launch in an Extension Development Host:
  code --extensionDevelopmentPath="$PWD"
  # Or package and install a VSIX:
  npx @vscode/vsce package && code --install-extension npl-lang-0.1.0.vsix
  ```
- **Zed** (`tools/editor/zed/`): Tree-sitter Scheme grammar (`highlights.scm`, `brackets.scm`, `indents.scm`), auto-closing pairs, and `zed_extension_api` launching `npl lsp`. Load via **Zed → Extensions → Install Dev Extension** pointing to `tools/editor/zed`.
- **Vim / Neovim** (`tools/editor/vim/`): Filetype detection, syntax highlighting, `formatprg` using `npl fmt --stdin`, `:NplFmt`, bracket auto-pairing, and automatic LSP setup for Neovim (`vim.lsp.config` / `vim.lsp.start`) and Vim (`vim-lsp`). Add `tools/editor/vim` to your `runtimepath`.
- **Emacs** (`tools/editor/emacs/npl-mode.el`): `npl-mode` derived from `scheme-mode`, automatic `eglot` & `lsp-mode` registration for `("npl" "lsp")`, `electric-pair-local-mode`, and `C-c C-f` (`npl-fmt-buffer`).
