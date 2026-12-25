" tools/editor/vim/ftplugin/npl.vim
if exists('b:did_ftplugin')
  finish
endif
let b:did_ftplugin = 1

setlocal lisp
setlocal expandtab
setlocal shiftwidth=2
setlocal softtabstop=2
setlocal tabstop=2
setlocal commentstring=;\ %s
setlocal comments=:;;;;,:;;;,:;;,:;
let &l:formatprg = shellescape(get(g:, 'npl_executable', 'npl')) . ' fmt --stdin'
setlocal showmatch
setlocal matchpairs=(:),[:]

" Lightweight auto-closing parentheses/brackets (disable via g:npl_no_autopairs = 1)
if !get(g:, 'npl_no_autopairs', 0)
  inoremap <buffer> ( ()<Left>
  inoremap <buffer> [ []<Left>
  inoremap <buffer> " ""<Left>
endif

" Buffer-local format command invoking `npl fmt --stdin`
command! -buffer NplFmt call s:NplFmtBuffer()

function! s:NplFmtBuffer() abort
  let l:view = winsaveview()
  let l:cmd = shellescape(get(g:, 'npl_executable', 'npl')) . ' fmt --stdin'
  let l:out = systemlist(l:cmd, getline(1, '$'))
  if v:shell_error == 0
    silent %delete _
    call setline(1, l:out)
  else
    echohl ErrorMsg
    echom 'npl fmt failed: ' . join(l:out, ' ')
    echohl None
  endif
  call winrestview(l:view)
endfunction
