" tools/editor/vim/plugin/npl.vim — Register `npl lsp` for Neovim and Vim (vim-lsp)
if exists('g:loaded_npl_lsp')
  finish
endif
let g:loaded_npl_lsp = 1

let s:npl_bin = get(g:, 'npl_executable', 'npl')

" Neovim built-in LSP (0.10+ / 0.11+)
if has('nvim')
  lua << EOF
  local npl_bin = vim.g.npl_executable or "npl"
  if vim.lsp and vim.lsp.config then
    vim.lsp.config("npl", {
      cmd = { npl_bin, "lsp" },
      filetypes = { "npl", "scheme" },
      root_markers = { "npl.toml", ".nplfmt.scm", ".git" },
    })
    vim.lsp.enable("npl")
  else
    vim.api.nvim_create_autocmd("FileType", {
      pattern = { "npl", "scheme" },
      callback = function(ev)
        vim.lsp.start({
          name = "npl-lsp",
          cmd = { npl_bin, "lsp" },
          root_dir = vim.fs.root(ev.buf, { "npl.toml", ".nplfmt.scm", ".git" }),
        })
      end,
    })
  end
EOF
" Classic Vim with prabirshrestha/vim-lsp (register regardless of plugin load order)
else
  augroup npl_vim_lsp
    autocmd!
    autocmd User lsp_setup call lsp#register_server({
          \ 'name': 'npl-lsp',
          \ 'cmd': {server_info -> [get(g:, 'npl_executable', s:npl_bin), 'lsp']},
          \ 'allowlist': ['npl', 'scheme'],
          \ })
  augroup END
endif
