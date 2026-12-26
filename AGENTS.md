# Guide for AI agents (and humans) working on vim-jira

vim-jira (`jira.vim`) is a Vim plugin to work with **Jira Cloud** issues:
list, view, edit summary/description, comment, and change status.
Repository: https://github.com/mmitsuzo/vim-jira

User-facing documentation is `doc/jira.txt` (`:help jira`) and `README.md`.
Read `doc/jira.txt` first to see the current behaviour.

## Requirements

These are decisions made by the project owner. Do not change them without
being asked.

- **The most important goal is to let the user review hierarchical Jira
  issues efficiently.**
- **Simple and clean** is the most important quality of the code. Prefer small, obvious
  code and few commands, mappings and options. Avoid adding features or
  options that were not requested.
- **Jira Cloud only** (`https://<site>.atlassian.net`, REST API v3). No Jira
  Server / Data Center support.
- **Vim 9.0+ in Vim9 script.** Older Vim and Neovim must skip the plugin
  silently (guard at the top of `plugin/jira.vim`). Tested in CI on Vim
  9.0.0000, the latest Vim and the Vim of Git for Windows (see Testing).
- **Git-Bash on Windows must work** (the MSYS2 Vim bundled with Git for
  Windows). Native Windows Vim, Linux and macOS should work too.
- **Minimal external dependencies:** curl is the only one. No Python, Lua,
  Node.js, jq, base64, etc. Everything else is done in Vim script.
- **vim-plug must be supported**, including on-demand loading (`'on'`).
- **Vim help must be provided** and kept up to date (`doc/jira.txt`).

### Credentials

- Account email + API token (HTTP Basic auth, done by curl).
- Settings come from `g:jira_url` / `g:jira_user`, else `$JIRA_URL` /
  `$JIRA_USER`.
- The token comes from the environment variable (`$JIRA_API_TOKEN`, name
  configurable with `g:jira_token_env`) or is typed at `:JiraLogin` with
  `inputsecret()` and kept in memory for the session only.
  **The environment variable always takes precedence over a typed token.**
- The token must never be written to disk or put on a command line. It is
  sent to curl on stdin as a config file (`curl -K -`), see
  `jira.CurlConfig()`.

### Safeguards when updating issues (important to the owner)

- Only fields that actually changed are sent (`issue.ChangedFields()`).
  Editing only the summary must never touch the description, because
  converting the description to text and back loses rich formatting.
- Before saving, the changed fields are fetched again and compared with the
  values Jira returned when the editor was opened, in Jira's raw format
  (`issue.Conflicts()`). On a conflict nothing is saved and the user's text
  is kept; `:w!` overwrites. Changes to fields that are not being saved do
  not block the save.
- A changed description is not saved if the original contains anything that
  `adf.FromLines()` cannot restore (`adf.Lost()`); the error names it and `:w!`
  saves anyway. That `:w!` still checks for conflicts, unless the user has
  been told about one. When `FromLines()` learns a new node type, add it to
  `RESTORED` and `Shape()`.
- If curl fails when a comment may already have reached Jira
  (`jira.MayBeSent()`), the error says so, because saving again could post it
  twice.
- Empty summaries and empty comments are refused.

## Language

- Everything in the repository is written in English, also when the
  conversation is in another language: code, identifiers, comments, messages
  shown to the user, documentation and file names. The same applies to commit
  messages, branch names, and pull request titles and descriptions.
- Exception: test data may contain Japanese or other non-ASCII text where a
  test needs it, e.g. for column alignment.
- Reply to the user in the language they use.

## Layout

| Path | Purpose |
|------|---------|
| `plugin/jira.vim` | Version guard, `:Jira*` commands only. No logic. |
| `autoload/jira.vim` | Options, platform detection, credentials, login, HTTP (`Request()`, `Api()`), `:JiraCheck` |
| `autoload/jira/issue.vim` | Issue list/detail buffers, paging, edit/comment buffers, transitions, conflict check |
| `autoload/jira/adf.vim` | Atlassian Document Format ↔ Markdown-like text (`ToLines()`, `FromLines()`) |
| `syntax/jiraissues.vim` | Highlighting of the issue list buffer |
| `doc/jira.txt` | Vim help |
| `test/run.vim` | Test runner |
| `test/helper.vim` | Shared test helpers (fake curl, `AssertThrows()`, ...) |
| `test/test_*.vim` | Tests |
| `.github/workflows/test.yml` | CI |
| `.claude/settings.json` | Shared Claude Code settings: permissions and the test hook |
| `.claude/hooks/run-tests.sh` | The hook: runs the tests when Claude finishes, if `.vim` files have changed |

### Design notes

- Buffers are named `jira://issues`, `jira://issue/KEY`, `jira://edit/KEY`,
  `jira://comment/KEY`; `b:jira` holds their state (`kind`, `key`, `jql`, ...).
- List and detail buffers are read-only scratch buffers (`buftype=nofile`,
  `nobuflisted`). Their single-letter mappings (`<CR> e c s r q`) are safe
  only because the buffers are not modifiable; keep it that way.
- The list has a column header on line 3. `o` sorts by the column under
  the cursor by rewriting the JQL `ORDER BY` (`SortJql()`) and searching
  again; sorting is never done locally, so it stays correct with paging.
- The list is a tree built by `Tree()` (a pure function) from the `parent`
  field. Siblings keep Jira's order. Ancestors missing from the search result
  are fetched by `LoadAncestors()`, level by level, and put in front of their
  first child. They do not count towards `g:jira_max_results`.
- An ancestor that is not in the response (deleted, no permission) is shown
  in the short form of the `parent` field, which has no assignee (shown as
  `?`) and no parent of its own. Only an error such as a timeout gives a
  warning; the list is shown anyway.
- The detail view needs two requests: the issue, then its children with the
  JQL `parent = KEY` (the `subtasks` field lacks the stories of an epic).
  `<CR>` jumps only from lines above `## Description`; below is free text.
- The code says "issue" (as the REST API and JQL do), not "work item", the
  newer name in the Jira web UI. Do not rename unless the owner asks.
- Edit and comment buffers use `buftype=acwrite` with a `BufWriteCmd` that
  calls `SaveEditor()`. The edit buffer is laid out like a git commit
  message: summary on line 1, description from line 3.
- `SaveEditor()` never closes the editor itself: the "q" of `:wq` would then
  close another window or quit Vim. A 0 ms timer (`FinishEditor()`) closes it
  and reloads the views. If saving fails the buffer must stay modified, which
  makes `:wq` fail as well.
- `KeepOtherWindow()` opens a tab page, not a split, which can fail with E36.
- After saving, the text is remembered in `b:jira.sent`, so that it cannot be
  sent twice if the editor could not be closed. Do not lock the buffer.
- Editors use the default `bufhidden`, so `:hide` keeps the text and `:q`
  still warns about it. `GotoEditor()` shows a hidden editor again.
- With 'autowrite' or 'autowriteall' the user is asked before sending
  (`AskBeforeSending()`). In `-es` mode `confirm()` returns the default, "No".
- `BufWriteCmd` also runs for `:w file` and `:saveas file`; only a write to
  the editor's own name (`EditorName()`) may be sent to Jira.
- Find editors by exact name (`GotoEditor()`): `bufnr(name)` and
  `bufwinid(name)` also match a part of a name (ABC-1 in ABC-12).
- Searches use `POST /rest/api/3/search/jql` and follow `nextPageToken`
  (100 per page) up to `g:jira_max_results` (default 1000, 0 = no limit).
- The tree is folded with `foldexpr` (`FoldLevel()`, based on the
  indentation). The fold options are window-local: set them only with
  `setlocal` / `&l:` in `SetFoldOptions()`. Do not set 'fillchars' there: Vim
  9.0.0000 changes it for other windows too.
- A reload fills the buffer again, so `ShowList()` remembers the closed folds
  and the cursor of each window by issue key (`TakeView()`, `RestoreView()`).
  Never restore only the line number: the order can change, and the next `s`,
  `e` or `c` would act on another issue. Only sorting keeps the line.
- Ancestors are fetched with `POST /rest/api/3/issue/bulkfetch`, at most 100
  keys per request. It leaves out unknown and hidden issues, returns them in
  id order, and returns a moved issue with its new key.
- Other endpoints: `GET /rest/api/3/myself`, `GET|PUT /rest/api/3/issue/KEY`,
  `POST /rest/api/3/issue/KEY/comment`,
  `GET|POST /rest/api/3/issue/KEY/transitions`.
- Issue keys are validated with `issue.NormalizeKey()` before they are put
  in a URL.
- Network calls are synchronous (`system()`), which keeps the code simple.

## Coding conventions

- Vim9 script (`vim9script`) everywhere except the legacy guard at the top
  of `plugin/jira.vim`. 2-space indent, LF line endings (`.editorconfig`,
  `.gitattributes`).
- Vim 9.0.0000 needs some care inside `def` functions. No `throw` at the end
  of a function with a return type (E1027), no comment on the same line after
  a bare `return` (E1096), and no `if !has(...) && !has(...)`, which it
  evaluates wrongly. Later versions accept all of these, so only CI finds them.
- Do not change a list taken from a `const` dict (e.g. with `+=`): some Vim
  versions fail with E741. Build a new list instead.
- `plugin/` only defines commands; logic lives in `autoload/` and is
  loaded with `import autoload`.
- Errors are thrown as strings starting with `jira:`, e.g.
  `throw 'jira: invalid issue key: ...'`. Command entry points catch
  `/^jira:/` and show the message with `ErrorMsg` highlighting. Do not let
  raw exceptions reach the user.
- Keep formatting and parsing in **exported pure functions** (e.g.
  `ListLines()`, `DetailLines()`, `ParseEditLines()`, `ChangedFields()`,
  `Conflicts()`) so they can be unit tested without a network.
- Use `strdisplaywidth()` for column alignment; Japanese text must line up.
- User options are read with `jira.Option(name, default)` (`g:jira_{name}`).

## Testing

Run from the repository root (works in Git-Bash, PowerShell and Unix shells):

```sh
vim -Nu NONE -i NONE -es -S test/run.vim
```

Prints `PASS`, `FAIL` or `SKIP` per test and a line with the totals. Exits
with status 1 if a test fails or if there are no tests; skipped tests do not
fail. Always run it after a change and report the result.

GitHub Actions (`.github/workflows/test.yml`) runs the tests for pull requests
and pushes to `main` with Vim 9.0.0000 and the latest Vim on Linux, and with
the Vim bundled with Git for Windows in Git-Bash. There a skipped test fails
the job too. Vim 9.0 behaves differently from later versions, so do not merge
before all jobs pass.

- In Claude Code a `Stop` hook (`.claude/hooks/run-tests.sh`) also runs the tests
  when Claude finishes, but only if the `.vim` files differ from the last run. It
  is not run after each edit, because the suite takes minutes in Git-Bash. `sh`
  must be in `PATH`.
- Tests are `def g:Test_*()` functions in `test/test_*.vim`, using Vim's
  `assert_*()` functions. `test/run.vim` sources every `test_*.vim` file.
- Import helpers with `import './helper.vim' as h`.
- **Never call a real Jira site from tests.** `h.SetupFakeCurl()` installs a
  shell-script fake curl as `g:jira_curl` with dummy credentials.
  `h.Respond(body, status)` sets the response for all requests;
  `h.RespondSequence([...])` sets the responses of the next requests in
  order, `h.RespondStatus(n, status)` the status of request n, `h.RespondExit(code, message)` makes curl fail; `h.LastConfig(dir, n)` returns the curl config of request n
  (method, URL, body); `h.RequestCount(dir)` counts requests. Start such
  tests with `h.RequireShell()`, which skips them on native Windows Vim, and
  finish with `h.TeardownFakeCurl(dir)`.
- Use `h.AssertThrows()` instead of `assert_fails()`: in `-es` mode
  `assert_fails()` makes Vim exit with status 1 even when it passes.
- In `-es` mode messages are not kept in `:messages`, and `inputlist()` /
  `input()` cannot be answered (`feedkeys()` does not work). Test the
  effects (buffers, requests sent) or a pure function instead.
- Tests that open buffers should start and end with `only!` and `enew!`.
- Call `h.RunTimers()` after `:w` in an editor buffer; it is closed by a timer.
- `Test_help_tags` checks that help tags exist; add new tags to its list.
- `Test_no_japanese_outside_tests` checks all files except those in `test/`
  (see Language).

## Checklist for a change

1. Implement it in `autoload/`; add the command to `plugin/jira.vim` if needed.
2. Add or update tests; run the test suite.
3. Update `doc/jira.txt` (contents, commands, options, mappings,
   troubleshooting) and add the new tags to `Test_help_tags`.
4. Update `README.md` if users see the change.
5. If a command was added, add it to the vim-plug `'on'` example in both
   `README.md` and `doc/jira.txt` (`:help jira-install-vim-plug`).
6. Keep this file up to date when requirements or design decisions change.

## Commits

- Never commit directly to `main`. Make every change on a new branch and open a
  pull request. Merge it only when the owner asks for it.
- AI agents end every commit message they write with a `Co-Authored-By:`
  trailer naming the model used, after a blank line, e.g.
  `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.

## Security

- Never commit API tokens, emails of real accounts or site URLs other than
  examples (`example.atlassian.net`, `you@example.com`).
- Keep personal setup scripts with credentials outside the repository.
- Check `git status` for unexpected files before committing.
