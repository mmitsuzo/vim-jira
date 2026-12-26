vim9script
# Tests for editing issues, adding comments and changing the status.

import autoload 'jira/issue.vim'
import autoload 'jira/adf.vim'
import './helper.vim' as h

def MakeIssue(summary: string, description: any = null): dict<any>
  return {key: 'ABC-1', fields: {summary: summary, description: description,
    status: {name: 'To Do'}}}
enddef

def P(text: string): dict<any>
  return {type: 'paragraph', content: [{type: 'text', text: text}]}
enddef

# --- text -> ADF --------------------------------------------------------------

def g:Test_adf_from_lines_empty()
  assert_equal(null, adf.FromLines([]))
  assert_equal(null, adf.FromLines(['', '  ']))
enddef

def g:Test_adf_from_lines_paragraphs()
  assert_equal({type: 'doc', version: 1, content: [
      {type: 'paragraph', content: [
        {type: 'text', text: 'a'}, {type: 'hardBreak'}, {type: 'text', text: 'b'}]},
      P('c')]},
    adf.FromLines(['a', 'b', '', 'c']))
enddef

def g:Test_adf_round_trip()
  # Text produced by ToLines() converts back to equivalent ADF.
  const lines = [
    '### Title', '',
    'Some text', 'second line', '',
    '- one', '  - nested', '- two', '',
    '3. three', '4. four', '',
    '```sh', 'ls', '', 'pwd', '```', '',
    '> quoted', '',
    '---', '',
    'end',
  ]
  const doc = adf.FromLines(lines)
  assert_equal(lines, adf.ToLines(doc))
  assert_equal({type: 'heading', attrs: {level: 1},
    content: [{type: 'text', text: 'Title'}]}, doc.content[0])
  assert_equal({type: 'codeBlock', attrs: {language: 'sh'},
    content: [{type: 'text', text: "ls\n\npwd"}]}, doc.content[4])
enddef

def Doc(...blocks: list<any>): dict<any>
  return {type: 'doc', version: 1, content: blocks}
enddef

def g:Test_adf_lost_nothing()
  assert_equal([], adf.Lost(null))
  assert_equal([], adf.Lost(Doc()))
  assert_equal([], adf.Lost(adf.FromLines([
    '### Title', '', 'Some text', 'second line', '', '- one', '  - nested', '- two', '',
    '3. three', '4. four', '', '```sh', 'ls', '', '  pwd', '```', '', '> quoted', '',
    '---', '', 'end'])))
  # Differences that cannot be seen
  const text = {type: 'text', text: 'a'}
  assert_equal([], adf.Lost(Doc(
    {type: 'paragraph', attrs: {localId: 'x'}, content: [text, text, {type: 'hardBreak'}]},
    {type: 'paragraph'},
    {type: 'orderedList', content: [{type: 'listItem', content: [P('b')]}]},
    {type: 'codeBlock', attrs: {}, content: [text]},
    {type: 'paragraph', content: []})))
enddef

def g:Test_adf_lost_content()
  def Marked(...marks: list<string>): dict<any>
    return {type: 'text', text: 'a', marks: marks->mapnew((_, m) => ({type: m}))}
  enddef
  const cell = {type: 'tableCell', content: [
    {type: 'paragraph', content: [{type: 'mention', attrs: {text: '@Bob'}}]}]}
  assert_equal(['mentions', 'tables'],
    adf.Lost(Doc(P('x'), {type: 'table', content: [{type: 'tableRow', content: [cell, cell]}]})))
  assert_equal(['images or attachments'],
    adf.Lost(Doc({type: 'mediaSingle', content: [{type: 'media'}]})))
  assert_equal(['bold', 'inline code', 'links'],
    adf.Lost(Doc({type: 'paragraph', content: [Marked('strong', 'link'), Marked('code')]})))
  assert_equal(['task lists'],
    adf.Lost(Doc({type: 'taskList', content: [{type: 'taskItem'}]})))
  # Inside a list, and a type that is not known
  assert_equal(['newThing'], adf.Lost(Doc({type: 'bulletList', content: [
    {type: 'listItem', content: [P('a'), {type: 'newThing'}]}]})))
  # Known types that do not survive the conversion to text and back
  for block in [
      {type: 'heading', attrs: {level: 6}, content: [{type: 'text', text: 'a'}]},
      P('- not a list'),
      {type: 'bulletList', content: [{type: 'listItem', content: [P('a'), P('b')]}]}]
    assert_equal(['some of the layout'], adf.Lost(Doc(block)), string(block))
  endfor
enddef

# --- edit buffer parsing ----------------------------------------------------

def g:Test_parse_edit_lines()
  assert_equal({summary: 'Title', description: ['a', '', 'b']},
    issue.ParseEditLines([' Title ', '', '', 'a', '', 'b', '', '']))
  assert_equal({summary: 'Title', description: []}, issue.ParseEditLines(['Title']))
  # A missing blank line after the summary is tolerated.
  assert_equal({summary: 'T', description: ['x']}, issue.ParseEditLines(['T', 'x']))
enddef

def g:Test_changed_fields()
  const orig = {summary: 'S', description: ['d']}
  assert_equal({}, issue.ChangedFields(orig, {summary: 'S', description: ['d']}))
  assert_equal({summary: 'S2'}, issue.ChangedFields(orig, {summary: 'S2', description: ['d']}))
  const f = issue.ChangedFields(orig, {summary: 'S', description: ['new']})
  assert_equal(['description'], keys(f))
  assert_equal([P('new')], f.description.content)
  # Clearing the description sends null.
  assert_equal({description: null}, issue.ChangedFields(orig, {summary: 'S', description: []}))
enddef

def g:Test_transition_choices()
  assert_equal(['Change status of ABC-1:', '1. Start -> In Progress', '2. Done'],
    issue.TransitionChoices('ABC-1', [
      {id: '11', name: 'Start', to: {name: 'In Progress'}},
      {id: '31', name: 'Done', to: {name: 'Done'}}]))
enddef

def g:Test_find_transition()
  const ts = [{id: '11', name: 'Start', to: {name: 'In Progress'}},
    {id: '31', name: 'Done', to: {name: 'Done'}}]
  assert_equal(0, issue.FindTransition(ts, 'start'))
  assert_equal(0, issue.FindTransition(ts, 'IN PROGRESS'))
  assert_equal(1, issue.FindTransition(ts, 'Done'))
  assert_equal(-1, issue.FindTransition(ts, 'Nope'))
enddef

# --- against the fake curl ----------------------------------------------------

def g:Test_edit_issue()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!

  h.Respond(MakeIssue('Old title', {type: 'doc', version: 1, content: [P('Old text')]}))
  JiraIssue ABC-1
  JiraEdit
  assert_equal('jira://edit/ABC-1', bufname())
  assert_equal(2, winnr('$'))
  assert_equal('acwrite', &buftype)
  assert_equal(['Old title', '', 'Old text'], getline(1, '$'))

  # Unchanged: nothing is sent
  h.RespondSequence([])
  silent write
  h.RunTimers()
  assert_equal(0, h.RequestCount(dir))

  # Summary only: description is not sent, so its formatting is kept.
  # Requests: conflict check, PUT, refresh (issue and children).
  const desc = {type: 'doc', version: 1, content: [P('Old text')]}
  setline(1, 'New title')
  h.RespondSequence([MakeIssue('Old title', desc), '', MakeIssue('New title', desc)])
  silent write
  h.RunTimers()
  assert_equal(4, h.RequestCount(dir))
  const check = join(h.LastConfig(dir, 1), "\n")
  assert_match('request = "GET"', check)
  assert_match('issue/ABC-1?fields=summary"', check)
  const put = join(h.LastConfig(dir, 2), "\n")
  assert_match('request = "PUT"', put)
  assert_match('url = "https://x.atlassian.net/rest/api/3/issue/ABC-1"', put)
  assert_match('New title', put)
  assert_notmatch('description', put)
  # Editor closed, detail refreshed
  assert_equal(1, winnr('$'))
  assert_equal('jira://issue/ABC-1', bufname())
  assert_equal('# ABC-1: New title', getline(1))
  assert_equal(-1, bufnr('jira://edit/ABC-1'))

  # Description
  h.Respond(MakeIssue('New title', desc))
  JiraEdit
  setline(3, ['New text', '', '- item'])
  h.RespondSequence([MakeIssue('New title', desc), '', MakeIssue('New title')])
  silent write
  h.RunTimers()
  assert_match('issue/ABC-1?fields=description"', join(h.LastConfig(dir, 1)))
  const put2 = join(h.LastConfig(dir, 2), "\n")
  assert_match('bulletList', put2)
  assert_match('New text', put2)
  assert_notmatch('summary', put2)

  # Empty summary is rejected and the editor stays open
  JiraEdit
  setline(1, '')
  h.RespondSequence([])
  silent write
  h.RunTimers()
  assert_equal(0, h.RequestCount(dir))
  assert_equal('jira://edit/ABC-1', bufname())
  assert_true(&modified)
  bwipe!

  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_conflicts()
  const doc = {type: 'doc', content: [P('x')]}
  const original = {summary: 'S', description: doc}
  assert_equal([], issue.Conflicts(original, {summary: 'S', description: doc},
    {summary: 'new', description: {}}))
  assert_equal(['summary'], issue.Conflicts(original, {summary: 'T', description: doc},
    {summary: 'new'}))
  # Only fields being saved are checked
  assert_equal([], issue.Conflicts(original, {summary: 'T', description: doc},
    {description: {}}))
  # null vs dict does not raise a type error
  assert_equal(['description'], issue.Conflicts(original, {description: null},
    {description: {}}))
  assert_equal([], issue.Conflicts({description: null}, {description: null},
    {description: {}}))
enddef

def g:Test_edit_conflict()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!
  const desc = {type: 'doc', version: 1, content: [P('Old text')]}
  # Same text, but someone made it bold: invisible in Vim, still a conflict
  const bold = {type: 'doc', version: 1, content: [{type: 'paragraph', content: [
    {type: 'text', text: 'Old text', marks: [{type: 'strong'}]}]}]}

  h.Respond(MakeIssue('Title', desc))
  JiraIssue ABC-1
  JiraEdit
  setline(3, 'My text')
  h.RespondSequence([MakeIssue('Title', bold)])
  silent write
  h.RunTimers()
  assert_equal(1, h.RequestCount(dir))
  assert_equal('jira://edit/ABC-1', bufname())
  assert_true(&modified)
  assert_equal('My text', getline(3))

  # A summary-only save is not blocked by the description change
  setline(3, 'Old text')
  setline(1, 'New')
  h.RespondSequence([MakeIssue('Title', bold), '', MakeIssue('New', bold)])
  silent write
  h.RunTimers()
  assert_equal(4, h.RequestCount(dir))
  assert_notmatch('description', join(h.LastConfig(dir, 2)))
  assert_equal('jira://issue/ABC-1', bufname())

  # Summary changed by someone else: refused; :w! overwrites without checking
  h.Respond(MakeIssue('Title', desc))
  JiraEdit
  setline(1, 'Mine')
  h.RespondSequence([MakeIssue('Theirs', desc)])
  silent write
  h.RunTimers()
  assert_equal(1, h.RequestCount(dir))
  assert_true(&modified)
  h.RespondSequence(['', MakeIssue('Mine', desc)])
  silent write!
  h.RunTimers()
  assert_equal(3, h.RequestCount(dir))
  const put = join(h.LastConfig(dir, 1), "\n")
  assert_match('request = "PUT"', put)
  assert_match('Mine', put)
  assert_equal('jira://issue/ABC-1', bufname())

  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_refuse_to_lose_content()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!
  const rich = Doc(P('Text'), {type: 'mediaSingle', content: [{type: 'media'}]},
    {type: 'table', content: []})
  const other = Doc(P('Changed by someone'))
  const lost = 'images or attachments, tables'

  # Editing only the summary is not affected
  h.Respond(MakeIssue('Title', rich))
  JiraEdit ABC-1
  setline(1, 'New')
  h.Respond(MakeIssue('Title', rich))
  silent write
  h.RunTimers()
  assert_equal('', bufname())
  assert_match('request = "PUT"', join(h.LastConfig(dir, 2)))

  # A changed description is refused, and what would be lost is named
  JiraEdit ABC-1
  setline(3, 'My text')
  h.Respond(MakeIssue('Title', rich))
  var output = execute('write')
  h.RunTimers()
  assert_match('contains ' .. lost .. '.*:w! saves anyway', output)
  assert_equal(1, h.RequestCount(dir))
  assert_equal('jira://edit/ABC-1', bufname())
  assert_equal('My text', getline(3))
  assert_true(&modified)

  # ":w!" accepts the loss, but a new conflict is reported first
  h.Respond(MakeIssue('Title', other))
  output = execute('write!')
  h.RunTimers()
  assert_match('description changed in Jira.*:w! overwrites (and loses ' .. lost, output)
  assert_equal(1, h.RequestCount(dir))
  assert_true(&modified)
  h.Respond(MakeIssue('Title', other))
  silent write!
  h.RunTimers()
  assert_match('request = "PUT"', join(h.LastConfig(dir, 1)))
  assert_equal('', bufname())

  # ":w!" without a conflict saves
  h.Respond(MakeIssue('Title', rich))
  JiraEdit ABC-1
  setline(3, 'My text')
  silent write
  h.Respond(MakeIssue('Title', rich))
  silent write!
  h.RunTimers()
  assert_match('request = "GET"', join(h.LastConfig(dir, 1)))
  assert_match('request = "PUT"', join(h.LastConfig(dir, 2)))
  assert_equal('', bufname())

  # Both at once: the conflict is reported, with what would be lost
  h.Respond(MakeIssue('Title', rich))
  JiraEdit ABC-1
  setline(3, 'My text')
  h.Respond(MakeIssue('Title', other))
  output = execute('write')
  assert_match('description changed in Jira.*:w! overwrites (and loses ' .. lost, output)
  assert_equal(1, h.RequestCount(dir))
  bwipe!

  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_add_comment()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!

  h.Respond({isLast: true, issues: [{key: 'ABC-1', fields: {summary: 'x'}}]})
  JiraIssues
  :4
  normal c
  assert_equal('jira://comment/ABC-1', bufname())
  assert_equal([''], getline(1, '$'))

  # Empty comment is not posted
  h.RespondSequence([])
  silent write
  h.RunTimers()
  assert_equal(0, h.RequestCount(dir))
  assert_equal('jira://comment/ABC-1', bufname())

  setline(1, ['Looks good', 'thanks'])
  h.RespondSequence(['{"id":"1"}', {isLast: true, issues: []}])
  silent write
  h.RunTimers()
  const post = join(h.LastConfig(dir, 1), "\n")
  assert_match('request = "POST"', post)
  assert_match('url = "https://x.atlassian.net/rest/api/3/issue/ABC-1/comment"', post)
  assert_match('Looks good.*hardBreak.*thanks', post)
  # Editor closed and the list refreshed
  assert_equal('jira://issues', bufname())
  assert_equal(1, winnr('$'))
  assert_equal(2, h.RequestCount(dir))

  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_comment_may_have_been_posted()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!
  const timeout = 'curl: (28) Operation timed out after 30001 milliseconds with 0 bytes received'
  JiraComment ABC-1
  setline(1, 'My text')
  for [code, message, expected] in [[28, timeout, true],
      [6, 'curl: (6) Could not resolve host: x', false]]
    h.RespondExit(code, message)
    const output = execute('write')
    h.RunTimers()
    assert_match('\V' .. message, output)
    assert_equal(expected, output =~ 'may have been posted.*check ABC-1.*before saving again', message)
    assert_equal('jira://comment/ABC-1', bufname())
    assert_equal('My text', getline(1))
    assert_true(&modified)
  endfor

  # The user can still save again
  h.Respond({id: '1'})
  silent write
  h.RunTimers()
  assert_equal(1, h.RequestCount(dir))
  assert_equal('', bufname())

  # Saving an edit twice does no harm
  h.Respond(MakeIssue('Title'))
  JiraEdit ABC-1
  setline(1, 'New')
  h.RespondExit(28, timeout)
  assert_notmatch('posted', execute('write!'))
  assert_true(&modified)
  bwipe!
  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_transition()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!

  h.Respond(MakeIssue('x'))
  JiraIssue ABC-1
  const transitions = {transitions: [
    {id: '11', name: 'Start', to: {name: 'In Progress'}},
    {id: '31', name: 'Done', to: {name: 'Done'}}]}

  # By target status name, case-insensitive (the menu needs a terminal)
  h.RespondSequence([transitions, '', MakeIssue('x')])
  silent JiraTransition in progress
  assert_equal(4, h.RequestCount(dir))
  assert_match('url = ".*/rest/api/3/issue/ABC-1/transitions"', join(h.LastConfig(dir, 1)))
  const post = join(h.LastConfig(dir, 2), "\n")
  assert_match('request = "POST"', post)
  assert_match('url = ".*/rest/api/3/issue/ABC-1/transitions"', post)
  assert_match('"id\\":\\"11', post)

  # With an explicit key, by transition name
  enew!
  h.RespondSequence([transitions, ''])
  silent JiraTransition abc-1 Done
  assert_match('"id\\":\\"31', join(h.LastConfig(dir, 2), "\n"))

  # Unknown status: nothing is posted
  h.RespondSequence([transitions])
  silent JiraTransition ABC-1 Nope
  assert_equal(1, h.RequestCount(dir))

  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_context_key_required()
  only!
  enew!
  # No key and not in a jira buffer: error message, no exception
  silent JiraEdit
  silent JiraComment
  silent JiraTransition
  assert_equal('', bufname())
enddef

# --- keeping the user's text safe -------------------------------------------

# An extra tab stays open, so that a bug cannot quit the Vim running the tests.
def SetupEditorTest(): string
  const dir = h.SetupFakeCurl()
  silent! :%bwipe!  # also hidden editors of earlier tests
  tabnew
  h.Respond(MakeIssue('Title', {type: 'doc', version: 1, content: [P('Text')]}))
  return dir
enddef

def TeardownEditorTest(dir: string)
  silent! tabonly!
  silent! only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_reopen_editor_keeps_text()
  h.RequireShell()
  const dir = SetupEditorTest()
  for cmd in ['JiraEdit', 'JiraComment']
    execute cmd 'ABC-1'
    const win = win_getid()
    const name = bufname()
    setline(1, ['My text', '', 'More'])
    b:jira.marker = cmd

    # From another tab, and from another window in the same tab
    for open in ['tabnew', 'new']
      execute open
      const other = win_getid()
      execute cmd 'abc-1'
      assert_equal(win, win_getid(), cmd .. ' after ' .. open)
      assert_equal(name, bufname())
      assert_equal(['My text', '', 'More'], getline(1, '$'))
      assert_true(&modified)
      assert_equal(cmd, get(b:jira, 'marker', ''))
      assert_equal(1, len(win_findbuf(bufnr())))
      assert_equal(1, len(autocmd_get({event: 'BufWriteCmd', bufnr: bufnr()})))
      win_execute(other, 'close!')
      win_gotoid(win)
    endfor
    bwipe!
  endfor
  TeardownEditorTest(dir)
enddef

# bufwinid() and bufnr() also match a part of a buffer name.
def g:Test_reopen_editor_exact_key()
  h.RequireShell()
  const dir = SetupEditorTest()
  JiraComment ABC-12
  JiraComment ABC-1
  assert_equal('jira://comment/ABC-1', bufname())
  assert_equal('ABC-1', b:jira.key)
  TeardownEditorTest(dir)
enddef

def g:Test_save_closes_only_the_editor()
  h.RequireShell()
  const dir = SetupEditorTest()
  for editor in ['JiraEdit', 'JiraComment']
    for cmd in ['write', 'wq', 'legacy xit', 'normal! ZZ']
      const what = editor .. ' ' .. cmd
      # Two other windows
      h.Respond(MakeIssue('Title'))
      JiraIssue ABC-1
      new
      wincmd p
      execute editor
      setline(1, 'New')
      h.Respond(MakeIssue('Title'))
      execute 'silent' cmd
      h.RunTimers()
      assert_equal(2, winnr('$'), what)
      assert_equal(2, tabpagenr('$'), what)
      assert_equal([], getbufinfo()->filter((_, b) => b.name =~ '^jira://\(edit\|comment\)'), what)
      # edit: check, PUT; comment: POST; then the issue and its children
      assert_equal(editor == 'JiraEdit' ? 4 : 3, h.RequestCount(dir), what)

      # The editor is the only window in its tab
      only!
      silent edit previous
      silent edit current
      execute editor 'ABC-1'
      only
      setline(1, 'New')
      execute 'silent' cmd
      h.RunTimers()
      assert_equal('previous', bufname(), what)
      assert_equal(2, tabpagenr('$'), what)
      assert_equal(1, winnr('$'), what)
      assert_notmatch('^jira://\(edit\|comment\)', bufname(), what)
      if tabpagenr('$') < 2
        tabnew
      endif
    endfor
  endfor

  # Writing again before the editor is closed does not post twice
  JiraComment ABC-1
  setline(1, 'New')
  h.Respond(MakeIssue('Title'))
  silent write | silent write
  assert_equal(1, h.RequestCount(dir))
  h.RunTimers()
  TeardownEditorTest(dir)
enddef

def g:Test_failed_save_keeps_editor()
  h.RequireShell()
  const dir = SetupEditorTest()
  for editor in ['JiraEdit', 'JiraComment']
    for cmd in ['write', 'wq', 'legacy xit', 'normal! ZZ']
      const what = editor .. ' ' .. cmd
      h.Respond(MakeIssue('Title'))
      execute editor 'ABC-1'
      const win = win_getid()
      setline(1, 'My text')
      h.Respond({errorMessages: ['No permission']}, 403)
      execute 'silent' cmd
      h.RunTimers()
      assert_equal(win, win_getid(), what)
      assert_equal('My text', getline(1), what)
      assert_true(&modified, what)
      if win_getid() == win
        bwipe!
      endif
    endfor
  endfor

  # Also when the buffer was not modified
  JiraComment ABC-1
  silent wq
  h.RunTimers()
  assert_equal('jira://comment/ABC-1', bufname())
  TeardownEditorTest(dir)
enddef

def g:Test_write_editor_to_other_file()
  h.RequireShell()
  const dir = SetupEditorTest()
  const file = tempname() .. ' x.txt'
  for editor in ['JiraEdit', 'JiraComment']
    h.Respond(MakeIssue('Title'))
    execute editor 'ABC-1'
    const win = win_getid()
    const name = bufname()
    setline(1, ['My text', '', 'More'])
    h.Respond(MakeIssue('Title'))
    execute 'silent write' fnameescape(file)
    h.RunTimers()
    assert_equal(0, h.RequestCount(dir), editor)
    assert_true(filereadable(file), editor)
    assert_equal(['My text', '', 'More'], filereadable(file) ? readfile(file) : [])
    assert_equal(win, win_getid(), editor)
    assert_equal(name, bufname(), editor)
    assert_true(&modified, editor)
    if win_getid() != win
      continue
    endif

    # An existing file needs !, as usual
    setline(1, 'Newer')
    try
      execute 'silent write' fnameescape(file)
    catch /E13:/
    endtry
    assert_equal('My text', readfile(file)[0])
    execute 'silent write!' fnameescape(file)
    assert_equal('Newer', readfile(file)[0])

    # The file cannot be written: the text must not be lost, also with :wq
    for cmd in ['write', 'wq']
      const what = editor .. ' ' .. cmd
      const windows = winnr('$')
      execute 'silent' cmd fnameescape(file .. '/no/such/dir')
      h.RunTimers()
      assert_equal(windows, winnr('$'), what)
      assert_equal(name, bufname(), what)
      assert_equal('Newer', getline(1), what)
      assert_true(&modified, what)
      assert_equal(0, h.RequestCount(dir), what)
    endfor

    # A plain :w still goes to Jira
    silent write
    h.RunTimers()
    assert_true(h.RequestCount(dir) > 0, editor)
    delete(file)

    # :saveas renames the buffer before writing; it is not sent either
    execute editor 'ABC-1'
    setline(1, 'My text')
    h.Respond(MakeIssue('Title'))
    execute 'silent saveas' fnameescape(file)
    h.RunTimers()
    assert_equal(0, h.RequestCount(dir), editor)
    assert_equal('My text', readfile(file)[0], editor)
    bwipe!
    delete(file)
  endfor
  TeardownEditorTest(dir)
enddef

def g:Test_unedited_fields_are_not_sent()
  h.RequireShell()
  const dir = SetupEditorTest()
  const text = {type: 'text', text: 'Text'}
  const br = {type: 'hardBreak'}
  for [summary, inline] in [['Title', [br, text]], [' Title', [text, br]],
      ['Title  ', [br, br, text, br, br]]]
    const desc = {type: 'doc', version: 1, content: [{type: 'paragraph', content: inline}]}
    const what = string([summary, len(inline)])
    const reply = MakeIssue(summary, desc)

    # Nothing edited
    h.Respond(reply)
    JiraEdit ABC-1
    h.Respond(reply)
    silent write
    h.RunTimers()
    assert_equal(0, h.RequestCount(dir), what)

    # Only the summary edited
    setline(1, 'New')
    silent write
    h.RunTimers()
    var put = join(h.LastConfig(dir, 2), "\n")
    assert_match('request = "PUT"', put, what)
    assert_match('New', put, what)
    assert_notmatch('description', put, what)

    # Only the description edited
    h.Respond(reply)
    JiraEdit ABC-1
    append('$', 'More')
    h.Respond(reply)
    silent write
    h.RunTimers()
    put = join(h.LastConfig(dir, 2), "\n")
    assert_match('More', put, what)
    assert_notmatch('summary', put, what)
  endfor
  TeardownEditorTest(dir)
enddef

def g:Test_saveas_makes_a_normal_file()
  h.RequireShell()
  const dir = SetupEditorTest()
  const file = tempname()
  JiraEdit ABC-1
  setline(1, 'My text')
  h.Respond(MakeIssue('Title'))
  execute 'silent saveas' fnameescape(file)
  assert_equal('My text', readfile(file)[0])
  assert_notmatch('^jira:', bufname())
  assert_false(&modified)

  # Later changes go to the file as well
  setline(1, 'Newer')
  assert_true(&modified)
  silent write
  h.RunTimers()
  assert_equal('Newer', readfile(file)[0])
  assert_false(&modified)
  assert_equal(0, h.RequestCount(dir))

  # The issue can be edited again
  const saved = bufnr()
  JiraEdit ABC-1
  assert_equal('jira://edit/ABC-1', bufname())
  assert_equal('Title', getline(1))
  bwipe!
  execute 'bwipe!' saved
  delete(file)
  TeardownEditorTest(dir)
enddef

def EditorBuffers(): list<string>
  return getbufinfo()->mapnew((_, b) => bufname(b.bufnr))
    ->filter((_, name) => name =~ '^jira://\(edit\|comment\)')
enddef

def g:Test_hidden_editor_comes_back()
  h.RequireShell()
  const dir = SetupEditorTest()
  for cmd in ['JiraEdit', 'JiraComment']
    for close in ['hide', 'set hidden | quit | set nohidden']
      const what = cmd .. ' ' .. close
      h.Respond(MakeIssue('Title'))
      execute cmd 'ABC-1'
      setline(1, ['My text', '', 'More'])
      execute close
      assert_equal(1, winnr('$'), what)
      execute cmd 'ABC-1'
      assert_equal(2, winnr('$'), what)
      assert_equal(['My text', '', 'More'], getline(1, '$'), what)
      assert_true(&modified, what)

      # Saving still works, and then the buffer is gone
      h.Respond(MakeIssue('Title'))
      silent write
      h.RunTimers()
      assert_equal(cmd == 'JiraEdit' ? 2 : 1, h.RequestCount(dir), what)
      assert_equal([], EditorBuffers(), what)
      silent! :%bwipe!
      tabnew
    endfor
  endfor
  JiraComment ABC-1
  assert_equal([''], getline(1, '$'))
  close

  # Without unsaved text the current version is loaded
  JiraEdit ABC-1
  hide
  h.Respond(MakeIssue('Changed'))
  JiraEdit ABC-1
  assert_equal('Changed', getline(1))

  # :q still warns about unsaved text
  setline(1, 'My text')
  h.AssertThrows(() => execute('quit'), 'E37:')
  assert_equal('My text', getline(1))
  bwipe!
  TeardownEditorTest(dir)
enddef

def g:Test_save_all_when_only_editors_are_open()
  h.RequireShell()
  const dir = SetupEditorTest()
  tabonly
  JiraComment ABC-1
  only
  setline(1, 'One')
  JiraComment ABC-2
  setline(1, 'Two')
  h.Respond({id: '1'})
  silent wall
  h.RunTimers()
  assert_equal(2, h.RequestCount(dir))
  assert_equal([], EditorBuffers())
  assert_equal([1, 1], [tabpagenr('$'), winnr('$')])
  assert_true(&modifiable)
  TeardownEditorTest(dir)
enddef

def g:Test_save_without_room_to_split()
  h.RequireShell()
  const dir = SetupEditorTest()
  for cmd in ['write', 'wq']
    JiraComment ABC-1
    only
    setline(1, 'My text')
    # The window must keep its full height: a split fails
    &winheight = winheight(0)
    &winminheight = winheight(0)
    h.AssertThrows(() => execute('split'), 'E36:')
    h.Respond({id: '1'})
    execute 'silent' cmd
    h.RunTimers()
    set winminheight& winheight&
    assert_equal(1, h.RequestCount(dir), cmd)
    assert_equal([], EditorBuffers(), cmd)
    assert_equal([2, 1], [tabpagenr('$'), winnr('$')], cmd)
    assert_true(&modifiable, cmd)
  endfor
  TeardownEditorTest(dir)
enddef

def g:Test_editor_that_cannot_be_closed()
  h.RequireShell()
  const dir = SetupEditorTest()
  # No window can be opened to replace the last one
  for cmd in ['autocmd WinNew * throw "no new window"',
      'silent! setlocal winfixbuf']
    silent! tabonly!
    JiraComment ABC-1
    only
    setline(1, 'My text')
    h.Respond({id: '1'})
    execute cmd
    try
      silent write
      h.RunTimers()
    finally
      autocmd! WinNew
      silent! set nowinfixbuf
    endtry
    assert_equal(1, h.RequestCount(dir), cmd)
    assert_true(&modifiable, cmd)
    assert_false(&modified, cmd)
    silent! :%bwipe!
  endfor

  # Text typed before the editor is closed is kept
  JiraComment ABC-1
  setline(1, 'My text')
  h.Respond({id: '1'})
  silent write
  setline(1, 'Another text')
  h.RunTimers()
  assert_equal('jira://comment/ABC-1', bufname())
  assert_equal('Another text', getline(1))
  assert_true(&modified)
  assert_equal(1, h.RequestCount(dir))
  # The same text is never posted again, a changed one is
  setline(1, 'My text')
  silent write
  assert_equal(1, h.RequestCount(dir))
  assert_false(&modified)
  setline(1, 'Another text')
  silent write
  h.RunTimers()
  assert_equal(2, h.RequestCount(dir))
  assert_equal([], EditorBuffers())
  TeardownEditorTest(dir)
enddef

def g:Test_unchanged_editor_in_last_window()
  h.RequireShell()
  const dir = SetupEditorTest()
  # :wq closes only the editor
  JiraEdit ABC-1
  only
  silent wq
  h.RunTimers()
  assert_equal([2, 1], [tabpagenr('$'), winnr('$')])
  assert_notmatch('^jira://edit', bufname())
  # :w leaves it open, and nothing else
  if tabpagenr('$') == 1
    tabnew
  endif
  JiraEdit ABC-1
  only
  silent write
  h.RunTimers()
  assert_equal([2, 1], [tabpagenr('$'), winnr('$')])
  assert_equal('jira://edit/ABC-1', bufname())
  bwipe!
  TeardownEditorTest(dir)
enddef

def g:Test_ask_before_sending()
  assert_false(issue.AskBeforeSending(false))
  for option in ['autowrite', 'autowriteall']
    execute 'set' option
    assert_true(issue.AskBeforeSending(false), option)
    assert_false(issue.AskBeforeSending(true), option)
    execute 'set no' .. option
  endfor
enddef

# In -es mode confirm() returns its default, "No".
def g:Test_autowrite_declined()
  h.RequireShell()
  const dir = SetupEditorTest()
  for editor in ['JiraEdit', 'JiraComment']
    execute editor 'ABC-1'
    setline(1, 'Half written')
    h.Respond(MakeIssue('Title'))
    # An earlier "!" must not count for the automatic write
    execute 'silent write!' fnameescape(tempname())
    set autowrite
    for cmd in ['!true', 'write', 'wq']
      execute 'silent' cmd
      h.RunTimers()
      const what = editor .. ' ' .. cmd
      assert_equal(0, h.RequestCount(dir), what)
      assert_match('^jira://\(edit\|comment\)', bufname(), what)
      assert_equal('Half written', getline(1), what)
      assert_true(&modified, what)
    endfor
    # :w! does not ask
    silent write!
    h.RunTimers()
    assert_true(h.RequestCount(dir) > 0, editor)
    set noautowrite
  endfor
  TeardownEditorTest(dir)
enddef
