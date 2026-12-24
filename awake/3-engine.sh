#!/bin/bash
# Proof for the awake engine: the real app (with no window) in throwaway homes, fed real
# hooks, with `pmset -g assertions` saying what macOS sees. Takes two and a half minutes.
#   3-engine.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d)
scene() { # name, length, app settings...
  name="$1" length="$2"; shift 2; h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex .build/debug/AgentIsland --probe "$length" --keep-awake -awakeSessions none "$@" > "$h/app.log" 2>&1 & app=$!
  sock="$h/Library/Application Support/AgentIsland/island.sock"; for _ in {1..50}; do [[ -S "$sock" ]] && break; sleep 0.1; done; sleep 0.5; SECONDS=0; }
hook() { printf '%s' "{\"hook_event_name\":\"$1\",\"session_id\":\"live\",\"cwd\":\"/tmp/demo\"${2:+,$2}}" | env -u CLAUDE_EFFORT AGENT_ISLAND_SOCKET="$sock" .build/debug/agent-island-hook claude; sleep 1; }
look() { held=$(pmset -g assertions | grep "pid $app(" | sed -n 's/.*\(PreventUserIdle[A-Za-z]*\) named: \(".*"\).*/\1 \2/p' | head -1)
  printf '  %3d s  %-32s macOS: %s\n' $SECONDS "$1" "${held:-no hold}"; }
ls='"tool_name":"Bash","tool_input":{"command":"ls"}'
finish() { echo "# It holds while Claude works or asks, and lets go two minutes after it finishes"; scene finish 135 -awakeBatteryFloor '<integer>1</integer>'
  look "before"; hook UserPromptSubmit; look "prompt sent"; hook PermissionRequest "$ls"; look "asks for permission"; hook PostToolUse "$ls"; look "allowed, works on"
  hook Stop; look "finished"; sleep $((110 - SECONDS)); look "nearly two minutes later"; sleep 20; look "after two minutes"; }
asks() { echo "# Set to sleep right away when Claude needs you"; scene asks 12 -awakeWhenNeeded sleep -awakeBatteryFloor '<integer>1</integer>'
  hook UserPromptSubmit; look "prompt sent"; hook PermissionRequest "$ls"; look "asks for permission"; hook PostToolUse "$ls"; look "allowed, works on"; }
again() { echo "# A new prompt within the two minutes carries on"; scene again 135 -awakeBatteryFloor '<integer>1</integer>'
  hook UserPromptSubmit; hook Stop; look "finished"; sleep 60; hook UserPromptSubmit; look "new prompt"; sleep $((128 - SECONDS)); look "two minutes after the first end"; }
battery() { echo "# The battery limit, set to 100% for this run ($(pmset -g batt | grep -o "'.*'"), $(pmset -g batt | grep -o '[0-9]*%'))"; scene battery 8 -awakeBatteryFloor '<integer>100</integer>'
  hook UserPromptSubmit; look "prompt sent"; echo "         the app says: $(grep -o 'Letting.*' "$h/app.log" | tail -1)"; }
for s in finish asks again battery; do $s > "$out/$s" 2>/dev/null & done; wait
for s in finish asks again battery; do cat "$out/$s"; echo; done
