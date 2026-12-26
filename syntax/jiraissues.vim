" Syntax for the :JiraIssues list buffer.
if exists('b:current_syntax')
  finish
endif

syntax match jiraIssuesHeader /^JQL: .*/
syntax match jiraIssuesColumns /^\%3lKEY\s.*/
syntax match jiraIssuesKey    /^\s*\zs\a[A-Za-z0-9_]*-\d\+\ze\s/
syntax match jiraIssuesNote   /^\%((no issues)\|-- .* --\)$/

highlight default link jiraIssuesHeader Comment
highlight default link jiraIssuesColumns Title
highlight default link jiraIssuesKey    Identifier
highlight default link jiraIssuesNote   Comment

let b:current_syntax = 'jiraissues'
