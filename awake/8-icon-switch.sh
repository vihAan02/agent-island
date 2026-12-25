#!/bin/bash
# A real right-click on the icon of a test copy, then two fake agents through the real hook helper.
cd $(git rev-parse --show-toplevel); T=.build/tools; P=$(cat $T/pid); H=$(cat $T/home)
export AGENT_ISLAND_SOCKET="$H/Library/Application Support/AgentIsland/island.sock"
send(){ echo "{\"session_id\":\"$1\",\"hook_event_name\":\"$2\",\"cwd\":\"/tmp\"}" | .build/debug/agent-island-hook claude; }
held(){ pmset -g assertions | grep -q "pid $P(" && echo "held awake" || echo "may sleep"; }
t0=$(date +%s); say(){ printf '%4ss  %-42s %s\n' $(( $(date +%s) - t0 )) "$1" "$(held)"; }
send one UserPromptSubmit; sleep 1; say "agent one works, nothing switched on"
$T/click $P right >/dev/null; sleep 1; say "right-click on the icon"
send two UserPromptSubmit; sleep 1; say "agent two starts later"
send one Stop; sleep 1; say "agent one finishes"
sleep 20; send two Stop; e=$(date +%s); sleep 1; say "agent two finishes"
sleep 110; say "just before two minutes are over"
while [ "$(held)" = "held awake" ] && [ $(( $(date +%s) - e )) -lt 150 ]; do sleep 1; done
say "$(( $(date +%s) - e ))s after the last one finished"
$T/click $P right >/dev/null; sleep 1; say "right-click again, nobody at work"
$T/click $P right >/dev/null; sleep 1; say "and once more"
