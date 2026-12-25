#!/bin/bash
# An agent that waits for an answer when the icon is right-clicked. Real clicks, a test copy, and the choice "Sleep right away".
cd $(git rev-parse --show-toplevel); T=.build/tools; H=$(mktemp -d /tmp/ai.XXXX)
export AGENT_ISLAND_SOCKET="$H/Library/Application Support/AgentIsland/island.sock"
CFFIXED_USER_HOME=$H CODEX_HOME=$H/codex .build/debug/AgentIsland -awakeSessions none -awakeWhenNeeded sleep -awakeBatteryFloor '<integer>1</integer>' >/dev/null 2>&1 & P=$!
sleep 4
send(){ echo "{\"session_id\":\"$1\",\"hook_event_name\":\"$2\",\"cwd\":\"/tmp\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"make\"}}" | .build/debug/agent-island-hook claude >/dev/null & sleep 1; }
held(){ pmset -g assertions | grep -q "pid $P(" && echo "held awake" || echo "may sleep"; }
t0=$(date +%s); say(){ printf '%4ss  %-46s %s\n' $(( $(date +%s) - t0 )) "$1" "$(held)"; }
click(){ $T/click $P right >/dev/null; sleep 1; }
send one UserPromptSubmit; send one PermissionRequest; say "the agent waits for an answer, nothing is on"
click; say "right-click"
click; say "right-click again"
click; say "and once more"
send one PostToolUse; say "answered, the agent works"
send one PermissionRequest; say "it asks again: sleep right away"
click; say "right-click while the icon is hollow"
send one PostToolUse; say "answered, the agent works"
click; say "right-click"
kill $P
