vim9script
# Tests for the issue list / detail views and the ADF converter.

import autoload 'jira/issue.vim'
import autoload 'jira/adf.vim'
import './helper.vim' as h

def Doc(...blocks: list<any>): dict<any>
  return {type: 'doc', version: 1, content: blocks}
enddef

def P(...inline: list<any>): dict<any>
  return {type: 'paragraph', content: inline}
enddef

def T(text: string, marks: list<any> = []): dict<any>
  return empty(marks) ? {type: 'text', text: text} : {type: 'text', text: text, marks: marks}
enddef

const SEARCH_RESULT = {
  isLast: true,
  issues: [
    {key: 'ABC-1', fields: {summary: 'First issue', issuetype: {name: 'Story'},
      status: {name: 'To Do'}, assignee: {displayName: 'Alice'}}},
    {key: 'ABC-12', fields: {summary: '日本語の課題', issuetype: {name: 'Bug'},
      status: {name: '進行中'}, assignee: v:null}},
  ],
}

const ISSUE = {
  key: 'ABC-1',
  fields: {
    summary: 'First issue',
    issuetype: {name: 'Bug'},
    status: {name: 'To Do'},
    priority: {name: 'High'},
    assignee: {displayName: 'Alice'},
    reporter: {displayName: 'Bob'},
    created: '2026-11-01T10:20:30.000+0900',
    updated: '2026-11-02T08:00:00.000+0900',
    labels: ['ui', 'urgent'],
    description: Doc(P(T('Hello '), T('world', [{type: 'strong'}]))),
    comment: {comments: [
      {author: {displayName: 'Carol'}, created: '2026-11-03T09:00:00.000+0900',
        body: Doc(P(T('Looks good')))},
    ]},
  },
}

# --- ADF --------------------------------------------------------------------

def g:Test_adf_paragraphs_and_breaks()
  assert_equal([], adf.ToLines(v:null))
  assert_equal(['a', '', 'b', 'c'], adf.ToLines(Doc(
    P(T('a')), P(), P(T('b'), {type: 'hardBreak'}, T('c')))))
enddef

def g:Test_adf_marks_and_inline_nodes()
  assert_equal(['`x` site <https://e.com> @Alice :smile: https://card [DONE]'],
    adf.ToLines(Doc(P(
      T('x', [{type: 'code'}]), T(' '),
      T('site', [{type: 'link', attrs: {href: 'https://e.com'}}]), T(' '),
      {type: 'mention', attrs: {text: '@Alice'}}, T(' '),
      {type: 'emoji', attrs: {shortName: ':smile:'}}, T(' '),
      {type: 'inlineCard', attrs: {url: 'https://card'}}, T(' '),
      {type: 'status', attrs: {text: 'DONE'}}))))
enddef

def g:Test_adf_blocks()
  const doc = Doc(
    {type: 'heading', attrs: {level: 1}, content: [T('Title')]},
    {type: 'bulletList', content: [
      {type: 'listItem', content: [P(T('one')),
        {type: 'bulletList', content: [{type: 'listItem', content: [P(T('nested'))]}]}]},
      {type: 'listItem', content: [P(T('two'))]}]},
    {type: 'orderedList', attrs: {order: 3}, content: [
      {type: 'listItem', content: [P(T('three'))]}]},
    {type: 'codeBlock', attrs: {language: 'sh'}, content: [T("ls\npwd")]},
    {type: 'blockquote', content: [P(T('quoted'))]},
    {type: 'rule'},
    {type: 'table', content: [
      {type: 'tableRow', content: [
        {type: 'tableHeader', content: [P(T('A'))]},
        {type: 'tableHeader', content: [P(T('B'))]}]}]},
    {type: 'mediaSingle', content: [{type: 'media'}]},
    {type: 'unknownBlock', content: [P(T('fallback'))]})
  assert_equal([
    '### Title', '',
    '- one', '  - nested', '- two', '',
    '3. three', '',
    '```sh', 'ls', 'pwd', '```', '',
    '> quoted', '',
    '---', '',
    '| A | B |', '',
    '[attachment]', '',
    'fallback',
  ], adf.ToLines(doc))
enddef

def g:Test_adf_task_list()
  def Item(state: string, ...inline: list<any>): dict<any>
    return {type: 'taskItem', attrs: {localId: '1', state: state}, content: inline}
  enddef
  assert_equal([
    '- [x] Write tests',
    '- [ ] one',
    '  two',
    '  - [ ] nested',
    '- [ ] ',
  ], adf.ToLines(Doc({type: 'taskList', content: [
    Item('DONE', T('Write '), T('tests', [{type: 'strong'}])),
    Item('TODO', T('one'), {type: 'hardBreak'}, T('two')),
    {type: 'taskList', content: [Item('TODO', T('nested'))]},
    Item('TODO')]})))
enddef

# --- formatting ---------------------------------------------------------------

def g:Test_normalize_key()
  assert_equal('ABC-1', issue.NormalizeKey(' abc-1 '))
  assert_equal('A1_B-22', issue.NormalizeKey('A1_B-22'))
  for bad in ['', 'ABC', '1ABC-1', 'ABC-1/../x', 'ABC-1?x=1']
    h.AssertThrows(() => issue.NormalizeKey(bad), 'invalid issue key')
  endfor
enddef

def g:Test_list_lines()
  const lines = issue.ListLines('project = ABC', SEARCH_RESULT)
  assert_equal([
    'JQL: project = ABC',
    '',
    'KEY     TYPE   STATUS  ASSIGNEE  SUMMARY',
    'ABC-1   Story  To Do   Alice     First issue',
    'ABC-12  Bug    進行中  -         日本語の課題',
  ], lines)
enddef

def Node(key: string, parent: any = v:null): dict<any>
  return {key: key, fields: {summary: 'S' .. key, issuetype: {name: 'Task'},
    status: {name: 'Open'}, assignee: v:null, parent: parent}}
enddef

def TreeKeys(issues: list<any>): list<string>
  return issue.Tree(issues)->mapnew((_, n) => repeat('  ', n.depth) .. n.issue.key)
enddef

def g:Test_tree()
  assert_equal([], TreeKeys([]))
  # Children may come before their parent; siblings keep their order
  assert_equal(['A-9', 'A-1', '  A-5', '    A-7', '  A-2', 'A-3'], TreeKeys([
    Node('A-7', {key: 'A-5'}), Node('A-9'), Node('A-5', {key: 'A-1'}),
    Node('A-1'), Node('A-2', {key: 'A-1'}), Node('A-3')]))
  # A parent that was not found is added once, before its first child
  assert_equal(['A-4', 'A-1', '  A-2', '  A-3', 'A-5'], TreeKeys([
    Node('A-4'), Node('A-2', {key: 'A-1'}), Node('A-5'), Node('A-3', {key: 'A-1'})]))
  # An issue returned twice does not repeat its children
  assert_equal(['A-1', '  A-2', 'A-1'], TreeKeys([
    Node('A-1'), Node('A-2', {key: 'A-1'}), Node('A-1')]))
enddef

def g:Test_tree_with_ancestors()
  # The story A-20 between two search results
  const story = {'A-20': Node('A-20', {key: 'A-1'})}
  assert_equal(['A-1', '  A-20', '    A-30'],
    issue.Tree([Node('A-1'), Node('A-30', {key: 'A-20'})], story)
      ->mapnew((_, n) => repeat('  ', n.depth) .. n.issue.key))
  # Several levels up; an added ancestor is in front of its first child
  const levels = {'A-3': Node('A-3', {key: 'A-2'}), 'A-2': Node('A-2', {key: 'A-1'}),
    'A-1': Node('A-1')}
  assert_equal(['A-8', 'A-1', '  A-7', '  A-2', '    A-3', '      A-4', '      A-5', 'A-9'],
    issue.Tree([Node('A-8'), Node('A-7', {key: 'A-1'}), Node('A-4', {key: 'A-3'}),
      Node('A-9'), Node('A-5', {key: 'A-3'})], levels)
      ->mapnew((_, n) => repeat('  ', n.depth) .. n.issue.key))
  # A cycle (impossible in Jira) neither hangs nor hides an issue
  assert_equal(['A-1', 'A-2'], TreeKeys([
    Node('A-1', {key: 'A-2'}), Node('A-2', {key: 'A-1'})])->mapnew((_, k) => trim(k))->sort())
  assert_equal(['A-1'], TreeKeys([Node('A-1', {key: 'A-1'})]))
enddef

def g:Test_list_lines_hierarchy()
  const epic = {key: 'A-1', fields: {summary: 'Big', issuetype: {name: 'Epic'},
    status: {name: 'Doing'}}}
  assert_equal([
    'KEY      TYPE  STATUS  ASSIGNEE  SUMMARY',
    'A-1      Epic  Doing   ?         Big',
    '  A-2    Task  Open    -         SA-2',
    '    A-3  Task  Open    -         SA-3',
  ], issue.ListLines('x', {issues: [Node('A-3', {key: 'A-2'}), Node('A-2', epic)]})[2 :])
enddef

def g:Test_column_at()
  const header = 'KEY     TYPE   STATUS  ASSIGNEE  SUMMARY'
  assert_equal('key', issue.ColumnAt(header, 1))
  assert_equal('key', issue.ColumnAt(header, 8))
  assert_equal('type', issue.ColumnAt(header, 9))
  assert_equal('status', issue.ColumnAt(header, 16))
  assert_equal('assignee', issue.ColumnAt(header, 24))
  assert_equal('summary', issue.ColumnAt(header, 99))
  assert_equal('', issue.ColumnAt('(no issues)', 1))
enddef

def g:Test_sort_jql()
  assert_equal('project = A ORDER BY status ASC',
    issue.SortJql('project = A', 'status'))
  assert_equal('project = A ORDER BY key ASC',
    issue.SortJql('project = A order by updated DESC, key', 'key'))
  assert_equal('project = A ORDER BY key DESC',
    issue.SortJql('project = A ORDER BY key ASC', 'key'))
  assert_equal('project = A ORDER BY key ASC',
    issue.SortJql('project = A ORDER BY key DESC', 'key'))
  assert_equal('ORDER BY summary ASC', issue.SortJql('ORDER BY created', 'summary'))
  # Only the last ORDER BY is replaced
  assert_equal('text ~ "order by" ORDER BY key ASC',
    issue.SortJql('text ~ "order by" ORDER BY created', 'key'))
enddef

def g:Test_list_lines_empty_and_more()
  assert_equal(['JQL: x', '', '(no issues)'],
    issue.ListLines('x', {issues: [], isLast: true}))
  const lines = issue.ListLines('x', {issues: [], isLast: false})
  assert_match('^-- more issues exist', lines[-1])
enddef

def g:Test_detail_lines()
  g:jira_url = 'https://x.atlassian.net'
  const lines = issue.DetailLines(ISSUE)
  unlet g:jira_url
  assert_equal([
    '# ABC-1: First issue',
    '',
    '- Type:     Bug',
    '- Status:   To Do',
    '- Priority: High',
    '- Assignee: Alice',
    '- Reporter: Bob',
    '- Created:  2026-11-01 10:20',
    '- Updated:  2026-11-02 08:00',
    '- Labels:   ui, urgent',
    '- Parent:   -',
    '- URL:      https://x.atlassian.net/browse/ABC-1',
    '',
    '## Description',
    '',
    'Hello world',
    '',
    '## Comments (1)',
    '',
    '### Carol - 2026-11-03 09:00',
    '',
    'Looks good',
  ], lines)
enddef

def g:Test_detail_lines_parent_and_children()
  const parent = {key: 'A-1', fields: {summary: 'Big'}}
  const child = {key: 'A-10', fields: {summary: 'Child', issuetype: {name: 'Sub-task'},
    status: {name: 'Done'}, assignee: {displayName: 'Alice'}}}
  var lines = issue.DetailLines(Node('A-2', parent), {issues: [Node('A-3'), child], isLast: true})
  assert_true(index(lines, '- Parent:   A-1 Big') >= 0)
  const start = index(lines, '## Children (2)')
  assert_equal([
    '## Children (2)',
    '',
    '- A-3   Task      Open  -      SA-3',
    '- A-10  Sub-task  Done  Alice  Child',
    '',
    '## Description',
  ], lines[start : start + 5])
  # No section without children; a note when not all were loaded
  assert_equal(-1, match(issue.DetailLines(Node('A-2'), {issues: []}), '^## Children'))
  lines = issue.DetailLines(Node('A-2'), {issues: [child], isLast: false})
  assert_true(match(lines, '^-- more issues exist') >= 0)
enddef

def g:Test_detail_jump()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!

  var story = Node('A-2', {key: 'A-1', fields: {summary: 'Big'}})
  story.fields.description = Doc(P(T('- A-9 in the text')))
  h.RespondSequence([story, {isLast: true, issues: [Node('A-3', {key: 'A-2'})]}])
  JiraIssue A-2
  assert_equal(2, h.RequestCount(dir))
  assert_match('issue/A-2?fields=.*,parent,', join(h.LastConfig(dir, 1)))
  assert_match('parent = A-2 ORDER BY key', join(h.LastConfig(dir, 2)))

  # <CR> elsewhere does nothing, also on a key in the description
  h.RespondSequence([])
  for pat in ['^# A-2', '^- Status:', '^## Children', '^- A-9 in the text']
    assert_true(search(pat, 'w') > 0, pat)
    execute "normal \<CR>"
    assert_equal('jira://issue/A-2', bufname())
  endfor
  assert_equal(0, h.RequestCount(dir))

  # Jump to the child in the same window, and back with CTRL-O
  search('^- A-3 ', 'w')
  h.RespondSequence([Node('A-3', {key: 'A-2'}), {isLast: true, issues: []}])
  execute "normal \<CR>"
  assert_equal('jira://issue/A-3', bufname())
  assert_equal('# A-3: SA-3', getline(1))
  assert_equal(1, winnr('$'))
  execute "normal! \<C-O>"
  assert_equal('jira://issue/A-2', bufname())
  assert_match('^- A-3 ', getline('.'))
  assert_equal('markdown', &filetype)

  # Jump to the parent
  search('^- Parent:', 'w')
  h.RespondSequence([Node('A-1'), {isLast: true, issues: [story]}])
  execute "normal \<CR>"
  assert_equal('jira://issue/A-1', bufname())
  assert_equal('# A-1: SA-1', getline(1))

  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_detail_lines_missing_fields()
  const lines = issue.DetailLines({key: 'ABC-2', fields: {summary: 'x',
    assignee: v:null, description: v:null, labels: []}})
  assert_true(index(lines, '- Assignee: -') >= 0)
  assert_true(index(lines, '(no description)') >= 0)
  assert_true(index(lines, '## Comments (0)') >= 0)
enddef

def g:Test_detail_comment_count()
  var node = Node('A-1')
  const comment = {author: {displayName: 'Bob'}, body: Doc(P(T('x')))}
  for [field, expected] in [
      [{comments: [comment, comment], total: 250}, '## Comments (2 of 250)'],
      [{comments: [comment, comment], total: 2}, '## Comments (2)'],
      [{comments: [comment]}, '## Comments (1)'],
      [{comments: [], total: 0}, '## Comments (0)']]
    node.fields.comment = field
    assert_equal([expected], issue.DetailLines(node)->filter((_, l) => l =~ '^## Comments'))
  endfor
enddef

# --- paging, against the fake curl -------------------------------------------

def Page(keys: list<string>, token: string = ''): dict<any>
  var page: dict<any> = {issues: keys->mapnew((_, k) => ({key: k, fields: {}}))}
  if empty(token)
    page.isLast = true
  else
    page.isLast = false
    page.nextPageToken = token
  endif
  return page
enddef

def g:Test_search_follows_next_page_token()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  unlet! g:jira_max_results
  h.RespondSequence([Page(['A-1', 'A-2'], 'tok1'), Page(['A-3'], 'tok2'), Page(['A-4'])])
  const result = issue.Search('project = A')
  assert_equal(['A-1', 'A-2', 'A-3', 'A-4'], result.issues->mapnew((_, i) => i.key))
  assert_true(result.isLast)
  assert_equal(3, h.RequestCount(dir))
  assert_notmatch('nextPageToken', join(h.LastConfig(dir, 1)))
  assert_match('maxResults.*100', join(h.LastConfig(dir, 1)))
  assert_match('nextPageToken.*tok1', join(h.LastConfig(dir, 2)))
  assert_match('nextPageToken.*tok2', join(h.LastConfig(dir, 3)))
  h.TeardownFakeCurl(dir)
enddef

def g:Test_search_respects_max_results()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  g:jira_max_results = 3
  h.RespondSequence([Page(['A-1', 'A-2'], 'tok1'), Page(['A-3', 'A-4'], 'tok2')])
  const result = issue.Search('x')
  assert_equal(['A-1', 'A-2', 'A-3'], result.issues->mapnew((_, i) => i.key))
  assert_false(result.isLast)
  assert_equal(2, h.RequestCount(dir))
  assert_match('maxResults.*3', join(h.LastConfig(dir, 1)))
  assert_match('maxResults.*1', join(h.LastConfig(dir, 2)))

  # 0 means no limit
  g:jira_max_results = 0
  h.RespondSequence([Page(['A-1'], 'tok1'), Page(['A-2'])])
  assert_equal(2, len(issue.Search('x').issues))
  assert_match('maxResults.*100', join(h.LastConfig(dir, 1)))
  unlet g:jira_max_results
  h.TeardownFakeCurl(dir)
enddef

# --- ancestors, against the fake curl ---------------------------------------

# Keys requested by request n, which must be a bulkfetch.
def RequestedKeys(dir: string, n: number): list<string>
  const config = join(h.LastConfig(dir, n), "\n")
  assert_match('request = "POST"', config)
  assert_match('/rest/api/3/issue/bulkfetch"', config)
  assert_match('fields.*summary.*status.*assignee.*issuetype.*parent', config)
  const keys = matchstr(config, 'issueIdsOrKeys\\":\[\zs[^]]*')
  return split(substitute(keys, '[\\"]', '', 'g'), ',')
enddef

def g:Test_load_ancestors()
  h.RequireShell()
  const dir = h.SetupFakeCurl()

  # No parent is missing: no request
  h.RespondSequence([])
  var loaded = issue.LoadAncestors([Node('A-1'), Node('A-2', {key: 'A-1'})])
  assert_equal({ancestors: {}, error: ''}, loaded)
  assert_equal(0, h.RequestCount(dir))

  # Several levels; a shared parent is requested once; any order of the
  # response; A-6 is missing in it; X-1 was not requested (a moved issue)
  h.RespondSequence([
    {issues: [Node('A-5', {key: 'A-1'}), Node('X-1', {key: 'X-2'}),
      Node('A-4', {key: 'A-3'})], issueErrors: []},
    {issues: [Node('A-3', {key: 'A-2'})]},
    {issues: [Node('A-2', {key: 'A-1'})]}])
  loaded = issue.LoadAncestors([Node('A-7', {key: 'A-4'}), Node('A-8', {key: 'A-5'}),
    Node('A-9', {key: 'A-4'}), Node('A-10', {key: 'A-6'}), Node('A-1')])
  assert_equal('', loaded.error)
  assert_equal(['A-2', 'A-3', 'A-4', 'A-5'], keys(loaded.ancestors)->sort())
  assert_equal(3, h.RequestCount(dir))
  assert_equal(['A-4', 'A-5', 'A-6'], RequestedKeys(dir, 1))
  assert_equal(['A-3'], RequestedKeys(dir, 2))
  assert_equal(['A-2'], RequestedKeys(dir, 3))

  # A cycle of parents ends
  h.RespondSequence([{issues: [Node('A-2', {key: 'A-3'})]},
    {issues: [Node('A-3', {key: 'A-2'})]}])
  issue.LoadAncestors([Node('A-1', {key: 'A-2'})])
  assert_equal(2, h.RequestCount(dir))
  h.TeardownFakeCurl(dir)
enddef

def g:Test_load_ancestors_in_batches()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  h.Respond({issues: []})
  issue.LoadAncestors(range(1, 101)->mapnew((_, i) =>
    Node('A-' .. i, {key: 'B-' .. i})))
  assert_equal(2, h.RequestCount(dir))
  assert_equal(range(1, 100)->mapnew((_, i) => 'B-' .. i), RequestedKeys(dir, 1))
  assert_equal(['B-101'], RequestedKeys(dir, 2))
  h.TeardownFakeCurl(dir)
enddef

def g:Test_list_with_ancestors()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!
  const found = {isLast: true, issues: [Node('A-1'),
    Node('A-30', {key: 'A-20', fields: {summary: 'Short'}})]}

  # Epic and sub-task match, the story between them does not
  h.RespondSequence([found, {issues: [Node('A-20', {key: 'A-1'})]}])
  var output = execute('JiraIssues project = A')
  assert_equal([
    'A-1         Task  Open  -         SA-1',
    '  A-20      Task  Open  -         SA-20',
    '    A-30    Task  Open  -         SA-30',
  ]->mapnew((_, l) => split(l)), getline(4, '$')->mapnew((_, l) => split(l)))
  assert_equal(['A-1', '  A-20', '    A-30'],
    getline(4, '$')->mapnew((_, l) => matchstr(l, '^ *\S\+')))
  assert_equal(2, h.RequestCount(dir))
  assert_notmatch('incomplete', output)

  # Not in the response: short form, no warning
  h.RespondSequence([found, {issues: []}])
  output = execute('JiraIssues project = A')
  assert_match('^A-20 .* ? .*Short$', getline(5))
  assert_match('^  A-30 ', getline(6))
  assert_notmatch('incomplete', output)

  # An error: the list opens with what was loaded, and a one-line warning
  h.RespondSequence([found, {issues: [Node('A-20', {key: 'A-10',
    fields: {summary: 'Epic'}})]}, {errorMessages: [repeat('Too long ', 50)]}])
  h.RespondStatus(3, 500)
  output = execute('JiraIssues project = A')
  assert_equal(['A-1', 'A-10', '  A-20', '    A-30'],
    getline(4, '$')->mapnew((_, l) => matchstr(l, '^ *\S\+')))
  assert_match('^A-10 .* ? .*Epic$', getline(5))
  const warning = split(output, "\n")->filter((_, l) => l =~ 'incomplete')
  assert_equal(1, len(warning))
  assert_match('^jira: the hierarchy may be incomplete: HTTP 500', warning[0])
  assert_true(strdisplaywidth(warning[0]) <= v:echospace)

  # Ancestors do not count towards the limit and do not cause the note
  g:jira_max_results = 2
  h.RespondSequence([found, {issues: [Node('A-20', {key: 'A-1'})]}])
  JiraIssues project = A
  assert_equal(3, len(getline(4, '$')))
  unlet g:jira_max_results

  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

# --- folding ------------------------------------------------------------------

def g:Test_fold_level()
  const lines = issue.ListLines('x', {isLast: false, issues: [Node('A-1'),
    Node('A-2', {key: 'A-1'}), Node('A-3', {key: 'A-2'}), Node('A-4', {key: 'A-1'}),
    Node('A-5'), Node('A-6'), Node('A-7', {key: 'A-6'})]})
  assert_equal(['0', '0', '0', '>1', '>2', '2', '1', '0', '>1', '1', '0', '0'],
    lines->mapnew((i, l) => issue.FoldLevel(l, get(lines, i + 1, ''))))
enddef

# A-1 (A-2 (A-3), A-4), A-5 (A-6)
const TREE = {isLast: true, issues: [Node('A-1'), Node('A-2', {key: 'A-1'}),
  Node('A-3', {key: 'A-2'}), Node('A-4', {key: 'A-1'}), Node('A-5'),
  Node('A-6', {key: 'A-5'})]}

# Keys of the rows that are visible in the current window.
def VisibleKeys(): list<string>
  return range(4, line('$'))
    ->filter((_, l) => foldclosed(l) == -1 || foldclosed(l) == l)
    ->mapnew((_, l) => matchstr(getline(l), '\S\+'))
enddef

def g:Test_folding()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!
  h.Respond(TREE)
  JiraIssues project = A
  assert_equal(['A-1', 'A-2', 'A-3', 'A-4', 'A-5', 'A-6'], VisibleKeys())

  # A closed fold shows the row of the parent and the number of hidden rows
  normal! zM
  assert_equal(['A-1', 'A-5'], VisibleKeys())
  assert_equal(getline(4) .. '  [+3]', trim(foldtextresult(4), ' ', 2))
  assert_equal(getline(8) .. '  [+1]', trim(foldtextresult(8), ' ', 2))
  normal! zR
  assert_equal(6, len(VisibleKeys()))
  cursor(5, 1)
  normal! za
  assert_equal(['A-1', 'A-2', 'A-4', 'A-5', 'A-6'], VisibleKeys())

  # <CR> in a closed fold opens the issue that is shown
  normal! zM
  cursor(6, 1)
  h.Respond({key: 'A-1', fields: {summary: 'x'}})
  execute "normal \<CR>"
  assert_equal('jira://issue/A-1', bufname())
  close

  # A new search opens all folds
  h.Respond(TREE)
  JiraIssues project = A
  assert_equal(6, len(VisibleKeys()))
  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_folds_stay_closed()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!
  h.Respond(TREE)
  JiraIssues project = A

  # Close A-2, then A-1 around it. The rows move: remembered by key.
  :5foldclose
  :4foldclose
  assert_equal(['A-1', 'A-5', 'A-6'], VisibleKeys())
  h.Respond({isLast: true, issues: [Node('A-9')] + TREE.issues[4 :] + TREE.issues[: 3]})
  normal r
  assert_equal(['A-9', 'A-5', 'A-6', 'A-1'], VisibleKeys())
  # The nested fold is still closed as well
  :7foldopen
  assert_equal(['A-9', 'A-5', 'A-6', 'A-1', 'A-2', 'A-4'], VisibleKeys())

  # Sorting; zM closes all folds, but not those of issues that are new
  normal! zM
  h.Respond({isLast: true, issues: TREE.issues + [Node('A-7'), Node('A-8', {key: 'A-7'})]})
  cursor(4, 1)
  normal o
  assert_match('ORDER BY key ASC$', getline(1))
  assert_equal(['A-1', 'A-5', 'A-7', 'A-8'], VisibleKeys())

  # An issue without children any more does not close its parent
  normal! zR
  :5foldclose
  h.Respond({isLast: true, issues: TREE.issues[: 1] + TREE.issues[3 :]})
  normal r
  assert_equal(['A-1', 'A-2', 'A-4', 'A-5', 'A-6'], VisibleKeys())

  # A comment, an edit and a status change reload the list; each window
  # keeps its own folds
  h.Respond(TREE)
  normal r
  :8foldclose
  split
  normal! zR
  :5foldclose
  const windows = [win_getid(), win_getid(winnr('#'))]
  const expected = [['A-1', 'A-2', 'A-4', 'A-5', 'A-6'], ['A-1', 'A-2', 'A-3', 'A-4', 'A-5']]
  def Check(what: string)
    for i in [0, 1]
      win_gotoid(windows[i])
      assert_equal(expected[i], VisibleKeys(), what .. ' ' .. i)
    endfor
  enddef
  Check('before')
  JiraComment A-1
  setline(1, 'Text')
  silent write
  h.RunTimers()
  Check('comment')
  h.Respond({key: 'A-1', fields: {summary: 'x'}})
  JiraEdit A-1
  setline(1, 'New')
  h.Respond(TREE)
  silent write!
  h.RunTimers()
  Check('edit')
  h.Respond(extend({transitions: [{id: '1', name: 'Done'}]}, TREE))
  silent JiraTransition A-1 Done
  Check('status')

  # After an error the list and its folds are unchanged
  h.Respond({errorMessages: ['Down']}, 500)
  silent normal r
  Check('error')
  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_fold_text_fits_window()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!
  for summary in [repeat('Long ', 60), repeat('日本語', 60), 'a' .. repeat('日本語', 60)]
    var parent = Node('A-1')
    parent.fields.summary = summary
    h.Respond({isLast: true, issues: [parent, Node('A-2', {key: 'A-1'})]})
    JiraIssues project = A
    normal! zM
    for options in ['nonumber signcolumn=no foldcolumn=0', 'number signcolumn=yes foldcolumn=3']
      execute 'setlocal' options
      const width = winwidth(0) - (options =~ '^no' ? 0 : &numberwidth + 2 + 3)
      const text = foldtextresult(4)
      assert_match('^A-1 .*\~  \[+1\] *$', text, options)
      assert_equal(width, strdisplaywidth(text), options)
    endfor
    setlocal nonumber signcolumn=auto foldcolumn=0
  endfor
  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_reload_with_other_foldmethod()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!
  h.Respond(TREE)
  JiraIssues project = A
  for method in ['manual', 'indent', 'marker', 'syntax']
    setlocal foldmethod=expr
    normal! zM
    execute 'setlocal foldmethod=' .. method
    # An error would be thrown here and fail the test
    normal r
    assert_equal(9, line('$'), method)
    assert_equal(method, &l:foldmethod)
  endfor
  setlocal foldmethod=expr
  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_cursor_stays_on_issue()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!
  # A-5, A-6, A-1, A-2, A-3, A-4
  const moved = {isLast: true, issues: TREE.issues[4 :] + TREE.issues[: 3]}
  h.Respond(TREE)
  JiraIssues project = A

  # Three windows, one of them in another tab page
  cursor(5, 4)
  var windows = {[win_getid()]: 'A-2'}
  split
  cursor(8, 1)
  windows[win_getid()] = 'A-5'
  const current = win_getid()
  tab split
  cursor(9, 3)
  windows[win_getid()] = 'A-6'
  win_gotoid(current)
  def Check(what: string)
    assert_equal(current, win_getid(), what)
    for [w, key] in items(windows)
      win_gotoid(str2nr(w))
      assert_equal(key, matchstr(getline('.'), '\S\+'), what)
      assert_equal({'A-2': 4, 'A-5': 1, 'A-6': 3}[key], col('.'), what)
    endfor
    win_gotoid(current)
  enddef
  h.Respond(moved)
  normal r
  Check('r')

  h.Respond(extend({transitions: [{id: '1', name: 'Done'}]}, TREE))
  silent JiraTransition Done
  Check('status')

  JiraComment
  setline(1, 'Text')
  h.Respond(moved)
  silent write
  h.RunTimers()
  Check('comment')

  h.Respond({key: 'A-5', fields: {summary: 'x'}})
  JiraEdit
  setline(1, 'New')
  h.Respond(TREE)
  silent write!
  h.RunTimers()
  Check('edit')

  # Sorting keeps line and column instead
  h.Respond(moved)
  cursor(8, 2)
  normal o
  assert_equal([8, 2], [line('.'), col('.')])
  assert_match('ORDER BY key ASC$', getline(1))
  normal o
  assert_equal([8, 2], [line('.'), col('.')])
  assert_match('ORDER BY key DESC$', getline(1))
  tabonly
  only

  # In a closed fold: the issue whose row is shown; the fold stays closed
  h.Respond(TREE)
  JiraIssues project = A
  :4foldclose
  cursor(6, 1)
  h.Respond(moved)
  normal r
  assert_equal(6, line('.'))
  assert_equal(6, foldclosed('.'))
  assert_equal(['A-5', 'A-6', 'A-1'], VisibleKeys())

  # The issue got a parent whose fold is closed
  cursor(5, 1)
  h.Respond({isLast: true, issues: TREE.issues[: 4] + [Node('A-6', {key: 'A-1'})]})
  normal r
  assert_equal('A-6', matchstr(getline('.'), '\S\+'))
  assert_equal(-1, foldclosed('.'))
  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_issue_no_longer_in_list()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!
  h.Respond(TREE)
  JiraIssues project = A
  cursor(3, 1)
  assert_notmatch('no longer', execute('normal r'))
  cursor(5, 1)
  assert_notmatch('no longer', execute('normal r'))

  # A-2 and A-3 are gone: same line, and a message
  h.Respond({isLast: true, issues: TREE.issues[: 0] + TREE.issues[3 :]})
  assert_match('jira: A-2 no longer in the list', execute('normal r'))
  assert_equal(5, line('.'))

  # A-4 is gone after its status was changed; two windows, one message
  split
  h.Respond({isLast: true, issues: TREE.issues[: 0] + TREE.issues[4 :],
    transitions: [{id: '1', name: 'Done'}]})
  const output = execute('JiraTransition Done')
  assert_match('jira: A-4 -> Done; no longer in the list', output)
  assert_equal(1, count(output, 'no longer'))
  assert_equal(5, line('.'))
  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

def g:Test_fold_options_do_not_leak()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!
  def FoldOptions(): list<any>
    return [&l:foldmethod, &l:foldexpr, &l:foldtext, &l:foldlevel, &l:foldminlines,
      &l:foldenable, &l:fillchars]
  enddef
  const default = FoldOptions()
  h.Respond(TREE)
  JiraIssues project = A
  const in_list = FoldOptions()
  assert_notequal(default, in_list)
  normal! zM
  for cmd in ['edit other', 'enew', 'JiraIssue A-1', 'help']
    h.Respond(cmd =~ 'Issue' ? {key: 'A-1', fields: {summary: 'x'}} : TREE)
    execute 'silent' cmd
    if cmd != 'help'
      assert_equal(default, FoldOptions(), cmd)
    else
      assert_notequal(in_list[1], &l:foldexpr)
      close
    endif
    # Back in the list
    execute 'buffer' bufnr('^jira://issues$')
    assert_equal('jira://issues', bufname())
    assert_equal(in_list[: 2] + in_list[4 :], FoldOptions()[: 2] + FoldOptions()[4 :], cmd)
  endfor

  # The list in a window that has not shown it yet
  new
  assert_equal(default, FoldOptions())
  execute 'buffer' bufnr('^jira://issues$')
  assert_equal('expr', &l:foldmethod)
  enew
  assert_equal(default, FoldOptions())
  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef

# --- buffers, against the fake curl ----------------------------------------

def g:Test_issues_and_detail_buffers()
  h.RequireShell()
  const dir = h.SetupFakeCurl()
  only!
  enew!

  # :JiraIssues with the default JQL
  h.Respond(SEARCH_RESULT)
  JiraIssues
  assert_equal('jira://issues', bufname())
  assert_equal('jiraissues', &filetype)
  assert_false(&modifiable)
  assert_equal('JQL: ' .. issue.DefaultJql(), getline(1))
  assert_equal('KEY     TYPE   STATUS  ASSIGNEE  SUMMARY', getline(3))
  assert_equal('ABC-1   Story  To Do   Alice     First issue', getline(4))
  var cfg = h.LastConfig(dir)
  assert_true(index(cfg, 'request = "POST"') >= 0)
  assert_true(index(cfg, 'url = "https://x.atlassian.net/rest/api/3/search/jql"') >= 0)
  assert_match('data-binary = .*currentUser()', join(cfg, "\n"))

  # o sorts by the column under the cursor; again reverses the order
  const jql = getline(1)
  cursor(4, 16)
  normal o
  assert_equal('JQL: assignee = currentUser() AND resolution = Unresolved'
    .. ' ORDER BY status ASC', getline(1))
  assert_match('data-binary = .*ORDER BY status ASC', join(h.LastConfig(dir), "\n"))
  assert_equal([4, 16], [line('.'), col('.')])
  normal o
  assert_match('ORDER BY status DESC$', getline(1))
  # r keeps the sort order
  normal r
  assert_match('ORDER BY status DESC$', getline(1))
  # sorting and refreshing keep the syntax highlighting
  assert_equal('jiraIssuesKey', synIDattr(synID(4, 1, 1), 'name'))
  JiraIssues
  assert_equal(jql, getline(1))

  # <CR> on the JQL or the column header does nothing; on an issue opens
  # the detail in a split
  for l in [1, 3]
    execute ':' .. l
    execute "normal \<CR>"
    assert_equal(1, winnr('$'))
  endfor
  :4
  h.Respond(ISSUE)
  execute "normal \<CR>"
  assert_equal(2, winnr('$'))
  assert_equal('jira://issue/ABC-1', bufname())
  assert_equal('markdown', &filetype)
  assert_equal('# ABC-1: First issue', getline(1))
  cfg = h.LastConfig(dir, 1)
  assert_match('url = "https://x.atlassian.net/rest/api/3/issue/ABC-1?fields=summary,',
    join(cfg, "\n"))

  # Opening another issue from the list reuses the detail window
  wincmd p
  assert_equal('jira://issues', bufname())
  :5
  h.Respond({key: 'ABC-12', fields: {summary: '日本語の課題'}})
  execute "normal \<CR>"
  assert_equal(2, winnr('$'))
  assert_equal('# ABC-12: 日本語の課題', getline(1))

  # r refreshes, q closes the detail window
  h.Respond({key: 'ABC-12', fields: {summary: 'Renamed'}})
  normal r
  assert_equal('# ABC-12: Renamed', getline(1))
  normal q
  assert_equal(1, winnr('$'))
  assert_equal('jira://issues', bufname())

  # <CR> also works on an indented child issue
  h.Respond({isLast: true, issues: [Node('ABC-2', {key: 'ABC-1'})]})
  JiraIssues
  :5
  assert_match('^  ABC-2 ', getline('.'))
  assert_equal('jiraIssuesKey', synIDattr(synID(5, 3, 1), 'name'))
  h.Respond({key: 'ABC-2', fields: {summary: 'Child'}})
  execute "normal \<CR>"
  assert_equal('# ABC-2: Child', getline(1))
  normal q

  # :JiraIssues with custom JQL, :JiraIssue with a key
  h.Respond({issues: [], isLast: true})
  JiraIssues project = "ABC"
  assert_equal('JQL: project = "ABC"', getline(1))
  assert_match('data-binary = .*project = \\\\\\"ABC\\\\\\"', join(h.LastConfig(dir), "\n"))
  h.Respond(ISSUE)
  JiraIssue abc-1
  assert_equal('jira://issue/ABC-1', bufname())

  # API errors are reported and leave the current buffer alone
  h.Respond({errorMessages: ["Error in the JQL Query"]}, 400)
  # (messages are not kept in -es mode, so check the effects instead)
  silent JiraIssues bad jql
  assert_match('bad jql', join(h.LastConfig(dir), "\n"))
  assert_equal('jira://issue/ABC-1', bufname())
  assert_equal('# ABC-1: First issue', getline(1))
  h.AssertThrows(() => issue.Search('bad jql'), 'HTTP 400: Error in the JQL Query')

  only!
  enew!
  h.TeardownFakeCurl(dir)
enddef
