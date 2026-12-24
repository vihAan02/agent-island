#!/bin/bash
# Proof for the safety limits: the real app (no window, a throwaway home) with a timer on,
# against `pmset -g assertions`. A Mac cannot be made hot on demand, so the heat limit is
# lowered to Normal instead, which no menu offers. Ten seconds.
#   6c-safety.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d)
scene() { h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"; echo "# $1"; shift
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex .build/debug/AgentIsland --probe 8 --until 30 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' "$@" > "$h/app.log" 2>&1 & app=$!; sleep 4
  printf '  app:    %s\n' "$(grep -E '^  (Awake|Letting|Not)' "$h/app.log" | tail -1 | sed 's/^ *//')"
  printf '  macOS:  %s\n' "$(pmset -g assertions | grep "pid $app(" | grep -q PreventUserIdle && echo "held awake" || echo "free to sleep")"; }
scene "As it comes: stop when hot" > "$out/1" & scene "Heat limit at Normal, so this Mac counts as too hot" -awakeHeatLimit '<integer>0</integer>' > "$out/2" &
scene "Heat limit at Critically hot" -awakeHeatLimit '<integer>3</integer>' > "$out/3" & scene "Stop in Low Power Mode, with that mode off" -awakeStopsInLowPower '<true/>' > "$out/4" & wait
for i in 1 2 3 4; do cat "$out/$i"; echo; done
echo "# Unit test"; swift test --skip-build --filter "Heat always lets go|heat" 2>&1 | grep -E "✔ Test|✘" | sed 's/ after.*//'
