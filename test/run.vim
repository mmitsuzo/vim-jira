vim9script
# Minimal test runner. Usage (from the repo root):
#   vim -Nu NONE -i NONE -es -S test/run.vim
# Exits with status 1 if a test fails or if there are no tests, else 0.
# The last line of the output is "N passed, N failed, N skipped".

# Independent of the locale; the default comes from $LANG.
set encoding=utf-8

const root = fnamemodify(expand('<sfile>:p'), ':h:h')
&runtimepath = root .. ',' .. &runtimepath
filetype plugin on
syntax on
execute 'source ' .. fnameescape(root .. '/plugin/jira.vim')

var output: list<string> = []
var passed = 0
var failed = 0
var skipped = 0

for file in glob(root .. '/test/test_*.vim', true, true)
  execute 'source ' .. fnameescape(file)
endfor

for name in getcompletion('Test_', 'function')
  const fname = substitute(name, '()$', '', '')
  v:errors = []
  var skip = ''
  try
    call('g:' .. fname, [])
  catch /^SKIP: /
    skip = v:exception
  catch
    add(v:errors, 'Exception: ' .. v:exception .. ' @ ' .. v:throwpoint)
  endtry
  if empty(v:errors) && !empty(skip)
    skipped += 1
    add(output, substitute(skip, ':', ' ' .. fname .. ':', ''))
  elseif empty(v:errors)
    passed += 1
    add(output, 'PASS ' .. fname)
  else
    failed += 1
    add(output, 'FAIL ' .. fname)
    output->extend(v:errors->mapnew((_, e) => '    ' .. e))
  endif
endfor

const ok = failed == 0 && passed + skipped > 0
add(output, passed .. ' passed, ' .. failed .. ' failed, ' .. skipped .. ' skipped')
# Tests may leave read-only buffers behind; print from a fresh one.
silent! only!
enew!
setlocal modifiable
# In silent Ex mode (-es) :print writes to stdout on every platform.
setline(1, output)
:%print
execute ok ? 'qall!' : 'cquit!'
