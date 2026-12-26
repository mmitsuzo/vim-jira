#!/bin/sh
# Stop hook of Claude Code: runs the tests if the .vim files have changed since
# the last run. Silent if they pass; exit code 2 reports failures to Claude.
# The same content is never tested twice, so a failure cannot cause a loop.
cd "$CLAUDE_PROJECT_DIR" || exit 1

list() { git ls-files --cached --others --exclude-standard "$@" -- '*.vim'; }
state=$({ list; list -z | xargs -0 cat 2>/dev/null; } | git hash-object --stdin)
last=.vim-test/last-run  # ignored by git

if [ -f "$last" ]; then
  [ "$state" = "$(cat "$last")" ] && exit 0
elif [ -z "$(git status --porcelain -- '*.vim')" ]; then
  # First use in a clean working copy: nothing has changed yet.
  mkdir -p .vim-test && echo "$state" > "$last"
  exit 0
fi

# stdin is the input of the hook; Vim must not read it as commands.
output=$(vim -Nu NONE -i NONE -es -S test/run.vim < /dev/null 2>&1)
status=$?
mkdir -p .vim-test && echo "$state" > "$last"
[ $status -eq 0 ] && exit 0

# Claude Code ignores exit code 2 if stdout is empty and stderr contains
# "No such file", which a failing test may print.
echo 'Tests failed'
{
  echo "The tests fail (exit code $status):"
  echo "$output" | grep -v '^PASS ' | head -n 60
} >&2
exit 2
