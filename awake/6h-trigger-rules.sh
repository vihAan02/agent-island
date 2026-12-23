#!/bin/bash
# Proof for the rules around triggers: groups, a display choice for each trigger, and pausing.
# The real app (no window, a throwaway home), against `pmset -g assertions`. Signals switched
# through the hook helper stand in for the conditions. About 40 seconds.
#   6h-trigger-rules.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d); app=.build/debug/AgentIsland
condition() { printf '{"id":"%s","kind":{"signal":{"name":"%s","minutes":0}},"isNot":false}' "$(uuidgen)" "$1"; }
rule() { printf '{"id":"%s","match":"%s","conditions":[%s],"groups":[%s]}' "$(uuidgen)" "$1" "$2" "$3"; }
trigger() { printf '{"id":"%s","name":"%s","isOn":true,"rule":%s%s}' "$(uuidgen)" "$1" "$2" "$3"; }
summary() { grep -E '^  (Awake|Letting|Not)' "$h/app.log" | tail -1 | sed 's/^ *//'; }
state() { a=$(pmset -g assertions | grep "pid $pid("); if grep -q PreventUserIdleDisplaySleep <<<"$a"; then echo "awake, display on"; elif grep -q PreventUserIdleSystemSleep <<<"$a"; then echo "awake"; else echo "free to sleep"; fi; }
begin() { h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"; list="[$1]"; shift
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex $app --probe 170 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' -awakeTriggers "<$(printf '%s' "$list" | xxd -p | tr -d '\n')>" "$@" > "$h/app.log" 2>&1 & pid=$!
  until [[ -n "$(summary)" ]]; do sleep 0.2; done; sleep 1; show "at first"; }
show() { printf '  %-36s app: %-42s macOS: %s\n' "$1" "$(summary)" "$(state)"; }
link() { printf '{"url":"agentisland://signal?name=%s&state=%s"}' $1 $2 | AGENT_ISLAND_SOCKET="$h/Library/Application Support/AgentIsland/island.sock" .build/debug/agent-island-hook link; }
# What it should come to, waited for up to 25 s; and nothing at all should change for "still".
until_is() { from=$(date +%s); while [[ "$(state)" != "$1" ]] && (($(date +%s) - from < 25)); do sleep 0.3; done; sleep 0.5; show "$2"; }
still() { sleep 3; show "$1"; }

groups() { echo "# All of: Desk, and any of (Build, Render)"
  begin "$(trigger "Work" "$(rule all "$(condition desk)" "$(rule any "$(condition build),$(condition render)")")")"
  link render on; still "Render goes on, without Desk"; link desk on; until_is "awake" "Desk goes on too"; link render off; until_is "free to sleep" "Render goes off, and none is left"; link build on; until_is "awake" "Build goes on instead"; }
display() { echo "# Two triggers: Film keeps the display on, Backup lets it turn off"
  begin "$(trigger "Film" "$(rule all "$(condition film)")" ',"display":true'),$(trigger "Backup" "$(rule all "$(condition backup)")" ',"display":false')"
  link backup on; until_is "awake" "Backup goes on"; link film on; until_is "awake, display on" "Film goes on as well"; link film off; until_is "awake" "Film goes off"; }
paused() { echo "# Triggers are paused"; begin "$(trigger "Desk" "$(rule all "$(condition desk)")")" -awakeTriggersPaused '<true/>'; link desk on; still "Desk goes on"; }
for s in groups display paused; do ($s; kill $pid) > "$out/$s" 2>/dev/null & done; wait
cat "$out/groups"; echo; cat "$out/display"; echo; cat "$out/paused"
