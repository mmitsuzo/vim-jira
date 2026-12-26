vim9script
# Issue list (:JiraIssues) and issue detail (:JiraIssue) buffers.

import autoload 'jira.vim'
import autoload 'jira/adf.vim'

const LIST_BUFFER = 'jira://issues'
const LIST_FIELDS = ['summary', 'status', 'assignee', 'issuetype', 'parent']
# Column headers of the list; lowercased they are the JQL fields to sort by.
const LIST_COLUMNS = ['KEY', 'TYPE', 'STATUS', 'ASSIGNEE', 'SUMMARY']
const MORE_NOTE = '-- more issues exist: narrow the JQL or raise g:jira_max_results --'
const DETAIL_FIELDS = ['summary', 'status', 'issuetype', 'priority', 'assignee',
  'reporter', 'created', 'updated', 'labels', 'parent', 'description', 'comment']
const KEY_PATTERN = '^\a[A-Za-z0-9_]*-\d\+$'

export def DefaultJql(): string
  return jira.Option('default_jql',
    'assignee = currentUser() AND resolution = Unresolved ORDER BY updated DESC')
enddef

# ----------------------------------------------------------------------------
# API

const PAGE_SIZE = 100

# Searches with JQL, following nextPageToken until all issues are loaded
# or g:jira_max_results (0 = no limit) is reached.
# Returns {issues, isLast}; isLast is false when the limit cut the result.
export def Search(jql: string): dict<any>
  const limit = jira.Option('max_results', 1000)
  var issues: list<any> = []
  var token = ''
  while true
    var request: dict<any> = {
      jql: jql,
      fields: LIST_FIELDS,
      maxResults: limit > 0 ? min([PAGE_SIZE, limit - len(issues)]) : PAGE_SIZE,
    }
    if !empty(token)
      request.nextPageToken = token
    endif
    const page = jira.Api('POST', '/rest/api/3/search/jql', json_encode(request))
    extend(issues, get(page, 'issues', []))
    token = Str(get(page, 'nextPageToken', ''))
    if get(page, 'isLast', empty(token)) || empty(token)
      return {issues: issues, isLast: true}
    elseif limit > 0 && len(issues) >= limit
      return {issues: issues[: limit - 1], isLast: false}
    endif
    redraw
    echo 'jira: loaded ' .. len(issues) .. ' issues...'
  endwhile
  return {}
enddef

# Key of the parent of issue, or ''.
def ParentKey(issue: dict<any>): string
  const parent = get(get(issue, 'fields', {}), 'parent', null)
  return type(parent) == v:t_dict ? Str(get(parent, 'key', '')) : ''
enddef

# Parent keys of issues that are not in known yet, and adds them to known.
def NewParents(issues: list<any>, known: dict<bool>): list<string>
  var keys: list<string> = []
  for issue in issues
    const key = ParentKey(issue)
    if !empty(key) && !has_key(known, key)
      known[key] = true
      add(keys, key)
    endif
  endfor
  return keys
enddef

# Fetches the ancestors of issues that are not in issues, level by level.
# Returns {ancestors, error}: ancestors by key, and the message if loading
# stopped because of an error, else ''. Jira leaves out keys that do not
# exist or that the user may not see.
export def LoadAncestors(issues: list<any>): dict<any>
  var ancestors: dict<any> = {}
  var known: dict<bool> = {}  # never requested (again)
  for issue in issues
    known[issue.key] = true
  endfor
  try
    var missing = NewParents(issues, known)
    while !empty(missing)
      var found: list<any> = []
      for start in range(0, len(missing) - 1, PAGE_SIZE)
        const keys = missing[start : start + PAGE_SIZE - 1]
        const response = jira.Api('POST', '/rest/api/3/issue/bulkfetch',
          json_encode({issueIdsOrKeys: keys, fields: LIST_FIELDS}))
        for issue in get(response, 'issues', [])
          # A moved issue is returned with its new key.
          if index(keys, issue.key) >= 0
            ancestors[issue.key] = issue
            add(found, issue)
          endif
        endfor
      endfor
      missing = NewParents(found, known)
    endwhile
  catch /^jira:/
    return {ancestors: ancestors, error: v:exception}
  endtry
  return {ancestors: ancestors, error: ''}
enddef

export def Fetch(key: string): dict<any>
  return jira.Api('GET', '/rest/api/3/issue/' .. key
    .. '?fields=' .. join(DETAIL_FIELDS, ','))
enddef

# Validates and normalizes an issue key ("abc-1" -> "ABC-1").
export def NormalizeKey(key: string): string
  const k = trim(key)
  if k !~ KEY_PATTERN
    throw 'jira: invalid issue key: ' .. key
  endif
  return toupper(k)
enddef

# ----------------------------------------------------------------------------
# Formatting (pure functions, unit tested)

# String value of a field; '' for null/missing.
def Str(value: any): string
  return type(value) == v:t_string ? value : ''
enddef

# Display name of a user, status, priority, ... object.
def Name(obj: any): string
  if type(obj) != v:t_dict
    return ''
  endif
  return Str(get(obj, 'displayName', get(obj, 'name', '')))
enddef

# "2026-11-01T10:20:30.000+0900" -> "2026-11-01 10:20"
def Date(value: any): string
  return substitute(Str(value)[: 15], 'T', ' ', '')
enddef

# Truncates to at most width display cells.
def Truncate(s: string, width: number): string
  if strdisplaywidth(s) <= width
    return s
  endif
  var r = ''
  for c in split(s, '\zs')
    if strdisplaywidth(r .. c .. '~') > width
      break
    endif
    r ..= c
  endfor
  return r .. '~'
enddef

# Pads with spaces to width display cells (works for CJK text).
def Pad(s: string, width: number): string
  return s .. repeat(' ', width - strdisplaywidth(s))
enddef

# Orders issues as a tree, children below their parent, as a list of
# {depth, issue}. Siblings keep the order of issues. A parent that is not in
# issues is added in front of its first child. It is taken from ancestors (see
# LoadAncestors()), or else it is the short form (key, summary, status, type)
# that Jira returns in the parent field.
export def Tree(issues: list<any>, ancestors: dict<any> = {}): list<dict<any>>
  var known: dict<bool> = {}
  for issue in issues
    known[issue.key] = true
  endfor

  var children: dict<list<any>> = {'': []}  # parent key ('' = none) -> issues
  def Add(issue: dict<any>)
    const key = ParentKey(issue)
    if !empty(key) && !has_key(known, key)
      known[key] = true
      Add(get(ancestors, key, issue.fields.parent))
    endif
    if !has_key(children, key)
      children[key] = []
    endif
    add(children[key], issue)
  enddef
  for issue in issues
    Add(issue)
  endfor

  var rows: list<dict<any>> = []
  def Walk(key: string, depth: number)
    # remove(): an issue returned twice must not repeat its children.
    for issue in has_key(children, key) ? remove(children, key) : []
      add(rows, {depth: depth, issue: issue})
      Walk(issue.key, depth + 1)
    endfor
  enddef
  Walk('', 0)
  # Never drop an issue, even if Jira returned parents that form a cycle.
  for issue in issues
    Walk(ParentKey(issue), 0)
  endfor
  return rows
enddef

# Cells of an issue, in the order of LIST_COLUMNS.
def Row(issue: dict<any>, depth: number = 0): list<string>
  const f = get(issue, 'fields', {})
  const assignee = Truncate(Name(get(f, 'assignee', {})), 20)
  return [
    repeat('  ', depth) .. issue.key,
    Truncate(Name(get(f, 'issuetype', {})), 20),
    Truncate(Name(get(f, 'status', {})), 20),
    # The short form of a parent has no assignee field.
    !empty(assignee) ? assignee : has_key(f, 'assignee') ? '-' : '?',
    Str(get(f, 'summary', '')),
  ]
enddef

# Lines with the columns of rows aligned.
def Table(rows: list<list<string>>): list<string>
  var widths = [0, 0, 0, 0]
  for row in rows
    for i in range(4)
      widths[i] = max([widths[i], strdisplaywidth(row[i])])
    endfor
  endfor
  return rows->mapnew((_, row) => {
    const cells = widths->mapnew((i, width) => Pad(row[i], width))
    return trim(join(cells + [row[4]], '  '), ' ', 2)
  })
enddef

# result: see Search(), with the ancestors of LoadAncestors() if there are any.
export def ListLines(jql: string, result: dict<any>): list<string>
  const rows = Tree(get(result, 'issues', []), get(result, 'ancestors', {}))
    ->mapnew((_, node) => Row(node.issue, node.depth))
  if empty(rows)
    return ['JQL: ' .. jql, '', '(no issues)']
      + (get(result, 'isLast', true) ? [] : ['', MORE_NOTE])
  endif

  # The column header is line 3 (see ColumnAt()).
  var lines = ['JQL: ' .. jql, ''] + Table([LIST_COLUMNS] + rows)
  if !get(result, 'isLast', true)
    extend(lines, ['', MORE_NOTE])
  endif
  return lines
enddef

# Key of the issue on a line of the list, or ''.
def KeyOf(line: string): string
  return matchstr(line, '^\s*\zs\a[A-Za-z0-9_]*-\d\+\ze\s')
enddef

# 'foldexpr' of the list: an issue with children starts a fold. next is the
# line below line.
export def FoldLevel(line: string, next: string): string
  if empty(KeyOf(line))
    return '0'
  endif
  const depth = len(matchstr(line, '^ *')) / 2
  const has_children = !empty(KeyOf(next)) && len(matchstr(next, '^ *')) / 2 > depth
  return has_children ? '>' .. (depth + 1) : string(depth)
enddef

# 'foldtext' of the list: the row of the parent and the number of hidden rows,
# as wide as the text area, so that Vim does not fill the line with dashes.
export def FoldText(): string
  const width = winwidth(0) - getwininfo(win_getid())[0].textoff
  const hidden = '  [+' .. (v:foldend - v:foldstart) .. ']'
  return Pad(Truncate(getline(v:foldstart), width - len(hidden)) .. hidden, width)
enddef

# JQL field of the list column at display column vcol of the header line
# (KEY, STATUS, ...), or '' if there is none.
export def ColumnAt(header: string, vcol: number): string
  var name = ''
  var start = 0
  while true
    const [word, s, e] = matchstrpos(header, '\S\+', start)
    if s < 0 || s >= vcol
      break
    endif
    name = word
    start = e
  endwhile
  return index(LIST_COLUMNS, name) >= 0 ? tolower(name) : ''
enddef

# jql with its ORDER BY replaced by "ORDER BY field ASC", or DESC if it is
# already ordered by field ascending.
export def SortJql(jql: string, field: string): string
  # The last ORDER BY and everything after it.
  const pat = '\c\s*\<order\s\+by\>\%(.*\<order\s\+by\>\)\@!\(.*\)$'
  const order = trim(get(matchlist(jql, pat), 1, ''))
  const dir = order =~? '^' .. field .. '\s\+asc\>' ? 'DESC' : 'ASC'
  const base = trim(substitute(jql, pat, '', ''))
  return (empty(base) ? '' : base .. ' ') .. 'ORDER BY ' .. field .. ' ' .. dir
enddef

# "ABC-1 Summary" of the parent field, or '' if there is no parent.
def ParentText(parent: any): string
  if type(parent) != v:t_dict
    return ''
  endif
  return trim(Str(get(parent, 'key', '')) .. ' '
    .. Str(get(get(parent, 'fields', {}), 'summary', '')))
enddef

# children: search result (see Search()) with the child issues.
export def DetailLines(issue: dict<any>, children: dict<any> = {}): list<string>
  const key = Str(get(issue, 'key', ''))
  const f = get(issue, 'fields', {})
  const labels = get(f, 'labels', [])

  var lines = ['# ' .. key .. ': ' .. Str(get(f, 'summary', '')), '']
  for [label, value] in [
      ['Type', Name(get(f, 'issuetype', {}))],
      ['Status', Name(get(f, 'status', {}))],
      ['Priority', Name(get(f, 'priority', {}))],
      ['Assignee', Name(get(f, 'assignee', {}))],
      ['Reporter', Name(get(f, 'reporter', {}))],
      ['Created', Date(get(f, 'created', ''))],
      ['Updated', Date(get(f, 'updated', ''))],
      ['Labels', type(labels) == v:t_list ? join(labels, ', ') : ''],
      ['Parent', ParentText(get(f, 'parent', null))],
      ['URL', jira.BrowseUrl(key)],
    ]
    add(lines, '- ' .. Pad(label .. ':', 10) .. (empty(value) ? '-' : value))
  endfor

  const rows = get(children, 'issues', [])->mapnew((_, child) => Row(child))
  if !empty(rows)
    extend(lines, ['', '## Children (' .. len(rows) .. ')', ''])
    extend(lines, Table(rows)->map((_, line) => '- ' .. line))
    if !get(children, 'isLast', true)
      extend(lines, ['', MORE_NOTE])
    endif
  endif

  extend(lines, ['', '## Description', ''])
  const description = adf.ToLines(get(f, 'description', {}))
  extend(lines, empty(description) ? ['(no description)'] : description)

  const comment = get(f, 'comment', {})
  const comments = type(comment) == v:t_dict ? get(comment, 'comments', []) : []
  # Jira returns only a part of many comments.
  const total = type(comment) == v:t_dict ? get(comment, 'total', 0) : 0
  extend(lines, ['', '## Comments (' .. len(comments)
    .. (total > len(comments) ? ' of ' .. total : '') .. ')'])
  for c in comments
    extend(lines, ['', '### ' .. Name(get(c, 'author', {})) .. ' - '
      .. Date(get(c, 'created', '')), ''])
    extend(lines, adf.ToLines(get(c, 'body', {})))
  endfor
  return lines
enddef

# ----------------------------------------------------------------------------
# Buffers

def ErrorMsg(msg: string)
  redraw
  echohl ErrorMsg
  echomsg msg
  echohl None
enddef

# Opens buffer name in the current window and fills it with lines.
# opencmd: 'edit' or 'split'.
def Show(opencmd: string, name: string, lines: list<string>, state: dict<any>)
  if bufname() == name
    # Already shown: just refill it. Re-editing a nofile buffer would clear
    # its syntax highlighting.
  elseif opencmd == 'edit' && &modified && !&hidden
    execute 'silent keepalt split ' .. fnameescape(name)
  else
    execute 'silent keepalt ' .. opencmd .. ' ' .. fnameescape(name)
  endif
  const first = !exists('b:jira')
  setlocal buftype=nofile bufhidden=hide noswapfile nobuflisted
  setlocal modifiable
  # keepjumps: CTRL-O must go straight back to the previous issue.
  silent keepjumps :%delete _
  setline(1, lines)
  setlocal nomodifiable nomodified
  b:jira = state
  if first
    nnoremap <buffer> <nowait> <silent> r <ScriptCmd>Refresh()<CR>
    nnoremap <buffer> <nowait> <silent> q <ScriptCmd>Close()<CR>
    nnoremap <buffer> <nowait> <silent> e <ScriptCmd>Edit()<CR>
    nnoremap <buffer> <nowait> <silent> c <ScriptCmd>Comment()<CR>
    nnoremap <buffer> <nowait> <silent> s <ScriptCmd>Transition()<CR>
    nnoremap <buffer> <nowait> <silent> <CR> <ScriptCmd>OpenUnderCursor()<CR>
    if state.kind == 'list'
      nnoremap <buffer> <nowait> <silent> o <ScriptCmd>Sort()<CR>
      setlocal filetype=jiraissues
      autocmd! BufEnter,BufWinEnter <buffer> SetFoldOptions()
    else
      setlocal filetype=markdown
    endif
  endif
enddef

const FOLDEXPR = 'jira#issue#FoldLevel(getline(v:lnum), getline(v:lnum + 1))'

# Makes the tree foldable in the current window. The options are local to the
# list in this window; Vim restores them when the list is shown again.
def SetFoldOptions()
  if &l:foldexpr == FOLDEXPR
    return
  endif
  &l:foldexpr = FOLDEXPR
  &l:foldtext = 'jira#issue#FoldText()'
  setlocal foldmethod=expr foldlevel=99 foldminlines=1 foldenable
enddef

# Calls F in every window that shows the list, which is the current buffer.
def InListWindows(F: func(number))
  const current = win_getid()
  for w in win_findbuf(bufnr())
    noautocmd call win_gotoid(w)
    F(w)
  endfor
  noautocmd call win_gotoid(current)
enddef

# Keys of the closed folds in the current window, also of nested ones. Opens
# them, because the folds inside a closed fold cannot be seen.
def TakeClosedFolds(): list<string>
  var closed: list<string> = []
  for lnum in range(1, line('$'))
    if foldclosed(lnum) == lnum
      add(closed, KeyOf(getline(lnum)))
      execute ':' .. lnum .. 'foldopen'
    endif
  endfor
  return closed
enddef

# Opens all folds in the current window except those of the issues in closed.
def SetClosedFolds(closed: list<string>)
  setlocal foldlevel=99
  # From the bottom, so that nested folds are closed first.
  for lnum in range(line('$'), 1, -1)
    if index(closed, KeyOf(getline(lnum))) >= 0
        && FoldLevel(getline(lnum), getline(lnum + 1)) =~ '^>'
      # There may be no fold (E490) if the user changed 'foldmethod'.
      silent! execute ':' .. lnum .. 'foldclose'
    endif
  endfor
enddef

# Cursor and closed folds of the current window, for RestoreView(). In a closed
# fold the cursor is on the row that is shown.
def TakeView(): dict<any>
  const key = KeyUnderCursor()
  var pos = getcurpos()
  if foldclosed('.') > 0
    pos[1] = foldclosed('.')
  endif
  return {key: key, pos: pos, closed: TakeClosedFolds()}
enddef

# Puts the cursor on the issue it was on, or on the same line if by_key is
# false or the issue is gone. Returns the key of an issue that is gone, or ''.
def RestoreView(view: dict<any>, by_key: bool): string
  SetClosedFolds(view.closed)
  const index = by_key && !empty(view.key)
    ? getline(1, '$')->map((_, line) => KeyOf(line))->index(view.key) : -1
  var pos = copy(view.pos)
  if index >= 0
    pos[1] = index + 1
  endif
  setpos('.', pos)
  # The issue may have moved into a closed fold.
  while index >= 0 && foldclosed('.') > 0 && foldclosed('.') < line('.')
    foldopen
  endwhile
  return by_key && index < 0 ? view.key : ''
enddef

# keep: what each window keeps when the current buffer is the list already:
# '' = nothing (a new search), 'line' = closed folds and the cursor line,
# 'issue' = closed folds and the issue under the cursor.
# Returns the keys of issues under a cursor that are no longer in the list.
def ShowList(opencmd: string, jql: string, keep: string = ''): list<string>
  echo 'jira: searching...'
  var gone: list<string> = []
  var error = ''
  try
    var result = Search(jql)
    const loaded = LoadAncestors(result.issues)
    result.ancestors = loaded.ancestors
    error = loaded.error
    const lines = ListLines(jql, result)
    var views: dict<dict<any>> = {}  # by window
    if !empty(keep)
      InListWindows((w) => {
        views[w] = TakeView()
      })
    endif
    Show(opencmd, LIST_BUFFER, lines, {kind: 'list', jql: jql})
    SetFoldOptions()
    InListWindows((w) => {
      if has_key(views, w)
        add(gone, RestoreView(views[w], keep == 'issue'))
      else
        SetClosedFolds([])
      endif
    })
  catch /^jira:/
    ErrorMsg(v:exception)
    return []
  endtry
  redraw | echo ''
  if !empty(error)
    echohl WarningMsg
    echomsg Truncate('jira: the hierarchy may be incomplete: '
      .. substitute(error, '^jira: ', '', ''), v:echospace)
    echohl None
  endif
  return gone->filter((_, key) => !empty(key))
enddef

def ShowIssue(opencmd: string, key: string): bool
  echo 'jira: loading ' .. key .. '...'
  try
    const lines = DetailLines(Fetch(key), Search('parent = ' .. key .. ' ORDER BY key'))
    Show(opencmd, 'jira://issue/' .. key, lines, {kind: 'issue', key: key})
  catch /^jira:/
    ErrorMsg(v:exception)
    return false
  endtry
  redraw | echo ''
  return true
enddef

# Window in the current tab showing an issue detail buffer, or 0.
def DetailWindow(): number
  for w in gettabinfo(tabpagenr())[0].windows
    const vars = getbufvar(winbufnr(w), 'jira', {})
    if get(vars, 'kind', '') == 'issue'
      return w
    endif
  endfor
  return 0
enddef

# In a closed fold it is the issue whose row is shown.
def KeyUnderCursor(): string
  return KeyOf(getline(foldclosed('.') > 0 ? foldclosed('.') : line('.')))
enddef

# Key of the parent or child issue on the cursor line of a detail buffer.
def RelatedKeyUnderCursor(): string
  if search('^## Description$', 'bcnW') > 0
    return ''  # free text from here on
  endif
  return matchstr(getline('.'),
    '^- \%(Parent:\s\+\)\=\zs\a[A-Za-z0-9_]*-\d\+\ze\%(\s\|$\)')
enddef

def OpenUnderCursor()
  if b:jira.kind == 'issue'
    const related = RelatedKeyUnderCursor()
    if !empty(related)
      ShowIssue('edit', related)
    endif
    return
  endif
  const key = KeyUnderCursor()
  if empty(key)
    return
  endif
  const win = DetailWindow()
  if win != 0
    win_gotoid(win)
    ShowIssue('edit', key)
  else
    ShowIssue('split', key)
  endif
enddef

# Reloads the list or detail buffer in the current window. Returns the keys of
# issues that are no longer in the list, see ShowList().
def Reload(): list<string>
  const state = get(b:, 'jira', {})
  if get(state, 'kind', '') == 'list'
    return ShowList('edit', state.jql, 'issue')
  elseif get(state, 'kind', '') == 'issue'
    const pos = getcurpos()
    ShowIssue('edit', state.key)
    setpos('.', pos)
  endif
  return []
enddef

# Shows what was done to issue key, and which issues are no longer in the list.
# key is not repeated: Vim cuts out the middle of a long message.
def Report(key: string, done: string, gone: list<string>)
  const keys = uniq(sort(copy(gone)))
  var parts = empty(done) ? [] : [key .. done]
  if !empty(keys)
    add(parts, (keys == [key] ? '' : join(keys, ', ') .. ' ') .. 'no longer in the list')
  endif
  if !empty(parts)
    echomsg 'jira: ' .. join(parts, '; ')
  endif
enddef

def Refresh()
  Report('', '', Reload())
enddef

# Searches again, ordered by the column under the cursor (see SortJql()).
def Sort()
  const field = ColumnAt(getline(3), virtcol('.'))
  if empty(field)
    return
  endif
  # The cursor stays in the column, so that "o" again reverses the order.
  ShowList('edit', SortJql(b:jira.jql, field), 'line')
enddef

def Close()
  if winnr('$') > 1
    close
  elseif bufnr('#') > 0 && bufexists(bufnr('#'))
    buffer #
  else
    enew
  endif
enddef

# ----------------------------------------------------------------------------
# Updating issues

# The issue to act on: the argument, else the issue shown in the current
# jira buffer, else the issue under the cursor in the list.
def ContextKey(arg: string): string
  if !empty(trim(arg))
    return NormalizeKey(arg)
  endif
  const state = get(b:, 'jira', {})
  const key = get(state, 'kind', '') == 'list' ? KeyUnderCursor() : get(state, 'key', '')
  if empty(key)
    throw 'jira: no issue: give a key or use this in a jira buffer'
  endif
  return key  # not a throw at the end: E1027 in Vim 9.0
enddef

# Re-fetches the list and the detail buffer of key in the current tab.
# Returns the keys of issues that are no longer in the list.
def RefreshViews(key: string): list<string>
  const current = win_getid()
  var gone: list<string> = []
  for w in gettabinfo(tabpagenr())[0].windows
    const state = getbufvar(winbufnr(w), 'jira', {})
    if get(state, 'kind', '') == 'list'
        || (get(state, 'kind', '') == 'issue' && state.key == key)
      win_gotoid(w)
      extend(gone, Reload())
    endif
  endfor
  win_gotoid(current)
  return gone
enddef

def EditorName(kind: string, key: string): string
  return 'jira://' .. kind .. '/' .. key
enddef

# Jumps to the editor of an issue if it is open in any tab, or shows it again
# if it was hidden with unsaved text. Its text is not touched. Returns false
# if there is none.
def GotoEditor(kind: string, key: string): bool
  const name = EditorName(kind, key)
  # Not bufnr(name): it also matches a part of a name (ABC-1 in ABC-12).
  for buf in getbufinfo()
    if bufname(buf.bufnr) != name
      continue
    elseif !empty(buf.windows)
      const here = bufwinid(buf.bufnr)
      return win_gotoid(here != -1 ? here : buf.windows[0])
    elseif buf.changed
      execute 'silent keepalt sbuffer' buf.bufnr
      return true
    endif
    # Closed without unsaved text: start again with the current version.
    execute 'silent bwipeout' buf.bufnr
  endfor
  return false
enddef

# Opens a writable scratch buffer; :w calls SaveEditor().
def OpenEditor(lines: list<string>, state: dict<any>, hint: string)
  execute 'silent keepalt split ' .. fnameescape(EditorName(state.kind, state.key))
  setlocal buftype=acwrite bufhidden= noswapfile nobuflisted
  setlocal filetype=markdown
  setline(1, lines)
  setlocal nomodified
  b:jira = state
  autocmd! BufWriteCmd <buffer> SaveEditor()
  redraw
  echo hint
enddef

# Strips leading and trailing blank lines.
def TrimLines(lines: list<string>): list<string>
  var first = 0
  var last = len(lines) - 1
  while first <= last && lines[first] =~ '^\s*$'
    first += 1
  endwhile
  while last >= first && lines[last] =~ '^\s*$'
    last -= 1
  endwhile
  return lines[first : last]
enddef

# Splits an edit buffer into summary (line 1) and description (after the
# first blank line, like a git commit message).
export def ParseEditLines(lines: list<string>): dict<any>
  const summary = trim(get(lines, 0, ''))
  const rest = lines[1 :]
  return {
    summary: summary,
    description: TrimLines(get(rest, 0, '') =~ '^\s*$' ? rest[1 :] : rest),
  }
enddef

# Fields that changed between the original and the edited text.
export def ChangedFields(orig: dict<any>, edited: dict<any>): dict<any>
  var fields: dict<any> = {}
  if edited.summary != orig.summary
    fields.summary = edited.summary
  endif
  if edited.description != orig.description
    fields.description = adf.FromLines(edited.description)
  endif
  return fields
enddef

# Deep equality that is false (not an error) for values of different types,
# e.g. a description dict versus null.
def Same(a: any, b: any): bool
  return type(a) == type(b) && a == b
enddef

# Names of the fields about to be saved that were changed in Jira since
# the editor was opened. original holds the values Jira returned at that
# time, current the values Jira returns now. The description is compared
# in Jira's own format, so formatting-only changes are noticed too.
export def Conflicts(original: dict<any>, current: dict<any>, fields: dict<any>): list<string>
  return keys(fields)->sort()->filter((_, name) =>
    !Same(get(original, name, null), get(current, name, null)))
enddef

# lost: what ":w!" would lose, see adf.Lost().
def CheckConflicts(state: dict<any>, fields: dict<any>, lost: list<string>)
  const current = get(jira.Api('GET', '/rest/api/3/issue/' .. state.key
    .. '?fields=' .. join(keys(fields)->sort(), ',')), 'fields', {})
  const conflicts = Conflicts(state.original, current, fields)
  if !empty(conflicts)
    state.loss_refused = false
    throw 'jira: ' .. state.key .. ' ' .. join(conflicts, ' and ')
      .. ' changed in Jira since you opened this editor. Your text is kept.'
      .. ' :w! overwrites' .. (empty(lost) ? '' : ' (and loses ' .. join(lost, ', ') .. ')')
      .. ', or :q! and press e to start from the current version'
  endif
enddef

# Shows the editor again after ":wq file" failed: Vim closes the window even
# if BufWriteCmd could not write the file.
def ReopenEditor(buf: number)
  try
    if empty(win_findbuf(buf))
      execute 'silent keepalt sbuffer' buf
    endif
    setbufvar(buf, '&bufhidden', '')
  catch /^Vim/
    ErrorMsg('jira: your text is in hidden buffer ' .. buf .. ': ' .. v:exception)
  endtry
enddef

# ":w file" in an editor: writes the file like Vim does, nothing is sent.
def WriteFile(file: string)
  const modified = &modified
  setlocal buftype=  # else :saveas fails with E676
  try
    execute 'keepalt noautocmd write' .. (v:cmdbang ? '!' : '') v:cmdarg fnameescape(file)
  catch /^Vim/
    ErrorMsg('jira: ' .. matchstr(v:exception, 'E\d\+:.*'))
    setlocal bufhidden=hide
    const buf = bufnr()
    timer_start(0, (_) => ReopenEditor(buf))
  endtry
  setlocal buftype=acwrite
  # After :saveas the buffer belongs to the file, which is written now.
  if bufname() == EditorName(b:jira.kind, b:jira.key)
    &l:modified = modified
  endif
enddef

# Whether buf is an editor whose text was sent, which is about to be closed.
def IsSent(buf: number): bool
  return has_key(getbufvar(buf, 'jira', {}), 'sent')
enddef

# If the editor is the last window of the tab page, opens another one, so that
# closing the editor (also by the "q" of :wq) does not quit Vim. It is a tab
# page because there may be no room for a split. Returns its window, or 0.
def KeepOtherWindow(): number
  const others = gettabinfo(tabpagenr())[0].windows->filter((_, w) =>
    winbufnr(w) != bufnr() && !IsSent(winbufnr(w))
      && getwinvar(w, '&buftype') != 'help' && !getwinvar(w, '&previewwindow'))
  if !empty(others) || !empty(win_gettype())
    return 0
  endif
  const editor = win_getid()
  const previous = bufnr('#')
  try
    silent keepalt tab split
    if previous > 0 && bufexists(previous) && !IsSent(previous)
      execute 'silent buffer' previous
    else
      silent enew
    endif
  catch
    # An autocommand failed. The text was sent, so this is not an error.
  endtry
  const other = win_getid()
  win_gotoid(editor)
  return other == editor ? 0 : other
enddef

# Closes an editor after its text was sent, if :wq has not done that already.
def FinishEditor(buf: number, state: dict<any>)
  try
    # Text typed since then must not be lost.
    if !getbufvar(buf, '&modified', false)
      # :bwipeout keeps the window if there is no other listed buffer.
      for w in win_findbuf(buf)
        win_execute(w, 'close')
      endfor
      if bufexists(buf)
        execute 'silent bwipeout' buf
      endif
    endif
  catch /^Vim/
    ErrorMsg('jira: saved, but the editor cannot be closed: ' .. v:exception)
  endtry
  const gone = RefreshViews(state.key)
  Report(state.key, state.kind == 'edit' ? ' updated' : ': comment added', gone)
enddef

# Whether to ask before sending: with these options Vim also writes buffers
# without being told to, e.g. for :make or :next. force: ":w!" was used.
export def AskBeforeSending(force: bool): bool
  return !force && (&autowrite || &autowriteall)
enddef

def ConfirmSending(key: string, force: bool)
  if AskBeforeSending(force)
      && confirm('Send your text for ' .. key .. ' to Jira?', "&Yes\n&No", 2) != 1
    throw 'jira: not sent, your text is kept'
  endif
enddef

# BufWriteCmd of the editors.
def SaveEditor()
  const state = b:jira
  # The name is compared with the one the editor was opened with, because
  # :saveas renames the buffer before writing.
  if expand('<afile>') != EditorName(state.kind, state.key)
    WriteFile(expand('<afile>'))
    return
  endif
  const lines = getline(1, '$')
  if IsSent(bufnr()) && state.sent == lines
    # Never send the same text twice.
    setlocal nomodified
    return
  endif
  const force = v:cmdbang == 1
  try
    if state.kind == 'edit'
      const edited = ParseEditLines(lines)
      if empty(edited.summary)
        throw 'jira: summary (line 1) must not be empty'
      endif
      const fields = ChangedFields(state, edited)
      if empty(fields)
        setlocal nomodified
        const editor = win_getid()
        const other = KeepOtherWindow()
        timer_start(0, (_) => {
          # Needed only if :wq has closed the editor
          if other != 0 && win_id2tabwin(editor)[0] != 0
            win_execute(other, 'close')
          endif
        })
        echo 'jira: no changes'
        return
      endif
      ConfirmSending(state.key, force)
      const lost = has_key(fields, 'description') ? adf.Lost(state.original.description) : []
      # ":w!" after the message below accepts the loss, but not a conflict that
      # the user has not been told about.
      if !force || get(state, 'loss_refused', false)
        CheckConflicts(state, fields, lost)
      endif
      if !force && !empty(lost)
        state.loss_refused = true
        throw 'jira: not saved, your text is kept. The description in Jira contains '
          .. join(lost, ', ') .. ', which would be lost. :w! saves anyway'
      endif
      jira.Api('PUT', '/rest/api/3/issue/' .. state.key, json_encode({fields: fields}))
    else
      const body = adf.FromLines(TrimLines(lines))
      if body == null
        throw 'jira: empty comment, not posted'
      endif
      ConfirmSending(state.key, force)
      try
        jira.Api('POST', '/rest/api/3/issue/' .. state.key .. '/comment',
          json_encode({body: body}))
      catch /^jira: curl failed/
        throw !jira.MayBeSent(v:exception) ? v:exception
          : 'jira: the comment may have been posted: check ' .. state.key
            .. ' in Jira before saving again, or it is posted twice. Your text is kept. '
            .. substitute(v:exception, '^jira: ', '', '')
      endtry
    endif
  catch /^jira:/
    ErrorMsg(v:exception)
    # A buffer that is still modified makes :wq fail and stay open.
    setlocal modified
    return
  endtry
  state.sent = lines
  setlocal nomodified
  KeepOtherWindow()
  # Not closed here: the "q" of :wq would then close another window.
  const buf = bufnr()
  timer_start(0, (_) => FinishEditor(buf, state))
enddef

# :JiraEdit [key] - edit summary and description.
export def Edit(arg: string = '')
  try
    const key = ContextKey(arg)
    if GotoEditor('edit', key) || !jira.EnsureCredentials()
      return
    endif
    const f = get(Fetch(key), 'fields', {})
    const lines = [Str(get(f, 'summary', '')), '']
      + adf.ToLines(get(f, 'description', {}))
    # summary, description: parsed like the edited text will be, so that text
    # that was not edited is never seen as changed.
    # original: the values as Jira returned them, for the conflict check.
    OpenEditor(lines, ParseEditLines(lines)->extend({kind: 'edit', key: key,
        original: {summary: get(f, 'summary', null),
          description: get(f, 'description', null)}}),
      'Line 1: summary, from line 3: description. :w saves, :q! cancels')
  catch /^jira:/
    ErrorMsg(v:exception)
  endtry
enddef

# :JiraComment [key] - write a new comment.
export def Comment(arg: string = '')
  try
    const key = ContextKey(arg)
    if GotoEditor('comment', key) || !jira.EnsureCredentials()
      return
    endif
    OpenEditor([], {kind: 'comment', key: key},
      'Write a comment on ' .. key .. '. :w posts, :q! cancels')
  catch /^jira:/
    ErrorMsg(v:exception)
  endtry
enddef

# Menu lines for the available transitions.
export def TransitionChoices(key: string, transitions: list<any>): list<string>
  var choices = ['Change status of ' .. key .. ':']
  for i in range(len(transitions))
    const t = transitions[i]
    const name = Str(get(t, 'name', ''))
    const to = Name(get(t, 'to', {}))
    add(choices, (i + 1) .. '. ' .. name .. (empty(to) || to == name ? '' : ' -> ' .. to))
  endfor
  return choices
enddef

# Index of the transition whose name or target status equals name
# (ignoring case), or -1.
export def FindTransition(transitions: list<any>, name: string): number
  for i in range(len(transitions))
    const t = transitions[i]
    if Str(get(t, 'name', '')) ==? name || Name(get(t, 'to', {})) ==? name
      return i
    endif
  endfor
  return -1
enddef

# :JiraTransition [key] [status] - change the status via a workflow
# transition. Without status, a menu of the allowed transitions is shown.
export def Transition(arg: string = '')
  try
    const first = matchstr(arg, '^\s*\zs\S\+')
    const has_key = first =~ KEY_PATTERN
    const key = ContextKey(has_key ? first : '')
    const status = trim(has_key ? substitute(arg, '^\s*\S\+', '', '') : arg)
    if !jira.EnsureCredentials()
      return
    endif
    const transitions = get(jira.Api('GET', '/rest/api/3/issue/' .. key
      .. '/transitions'), 'transitions', [])
    if empty(transitions)
      throw 'jira: no transitions available for ' .. key
    endif
    var index: number
    if empty(status)
      index = inputlist(TransitionChoices(key, transitions)) - 1
      if index < 0 || index >= len(transitions)
        redraw
        echo 'jira: cancelled'
        return
      endif
    else
      index = FindTransition(transitions, status)
      if index < 0
        throw 'jira: "' .. status .. '" is not available for ' .. key .. '; choose from: '
          .. join(transitions->mapnew((_, t) => Str(get(t, 'name', ''))), ', ')
      endif
    endif
    const t = transitions[index]
    jira.Api('POST', '/rest/api/3/issue/' .. key .. '/transitions',
      json_encode({transition: {id: t.id}}))
    const gone = RefreshViews(key)
    redraw
    const target = Name(get(t, 'to', {}))
    Report(key, ' -> ' .. (empty(target) ? Str(get(t, 'name', '')) : target), gone)
  catch /^jira:/
    ErrorMsg(v:exception)
  endtry
enddef

# ----------------------------------------------------------------------------
# Commands

# :JiraIssues [JQL]
export def Issues(jql: string = '')
  if !jira.EnsureCredentials()
    return
  endif
  ShowList('edit', empty(trim(jql)) ? DefaultJql() : trim(jql))
enddef

# :JiraIssue {key}
export def Issue(key: string)
  var k: string
  try
    k = NormalizeKey(key)
  catch /^jira:/
    ErrorMsg(v:exception)
    return
  endtry
  if !jira.EnsureCredentials()
    return
  endif
  ShowIssue('edit', k)
enddef
