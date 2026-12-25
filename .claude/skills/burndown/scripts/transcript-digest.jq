# Condense a Claude Code session transcript for the burndown sidecar: one line per message, owner
# answer, tool error and dispatch, each cut to 400 characters.
#   jq -r --arg since 2026-11-25T03:10 -f transcript-digest.jq <session>.jsonl
# OWNER, QUEUED and ANSWERED lines are the owner's words; EVENT lines come from the harness.
def clip: gsub("\\s+"; " ") | .[0:400];
def body: if type == "string" then . else [.[]? | select(.type == "text") | .text] | join(" ") end;
select((.timestamp // "") > $since) | .timestamp[0:19] as $t |
if .type == "assistant" then .message.content[]? |
  if .type == "text" then "\($t) SAID \(.text | clip)"
  elif .type == "tool_use" and (.name | test("^(Agent|AskUserQuestion|TaskStop|SendMessage)$")) then "\($t) \(.name) \(.input | tostring | clip)"
  else empty end
elif .type == "user" and (.isMeta | not) then
  (.message.content | arrays | .[] | select(.type == "tool_result" and .is_error == true) | "\($t) ERROR \(.content | tostring | clip)"),
  (.toolUseResult | objects | .answers | objects | "\($t) ANSWERED \([.[] | tostring] | join("; ") | clip)"),
  (.message.content | body | select(length > 0) | "\($t) \(if test("^\\s*(<task-notification|<system-reminder|\\[SYSTEM)") then "EVENT" else "OWNER" end) \(clip)")
elif .type == "queue-operation" and .operation == "enqueue" then
  (.content // "" | tostring | select(test("^\\s*<task-notification") | not) | "\($t) QUEUED \(clip)")
else empty end
