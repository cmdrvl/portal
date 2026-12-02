Output docs/demo.gif
Set Shell "bash"
Set Width 1040
Set Height 460
Set FontSize 18
Set TypingSpeed 35ms
Set Theme "GitHub Dark"
Hide
Type "export PS1='$ '; ir=$(mktemp)"
Enter
Show
Type "cat examples/mcp-egress.json | jq -c '.rules[]'"
Enter
Sleep 2s
Type 'portal-compiler compile examples/mcp-egress.json > "$ir"'
Enter
Type 'portal-gate check --ir "$ir" examples/request.json | jq .'
Enter
Sleep 4s
Type "jq 'del(.facts.classification)' examples/request.json |"
Enter
Type '  portal-gate check --ir "$ir" - | jq .'
Enter
Sleep 5s
