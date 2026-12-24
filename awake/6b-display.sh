#!/bin/bash
# Proof for the display settings: the real app (no window, a throwaway home) against
# `pmset -g assertions` and the hardware's own word on the lid. Ten seconds.
#   6b-display.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d)
scene() { h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"; echo "# $1"
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex .build/debug/AgentIsland --probe 9 --until 30 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' -awakeWithDisplayOn "$2" > "$h/app.log" 2>&1 & app=$!; sleep 4
  for kind in PreventUserIdleSystemSleep PreventUserIdleDisplaySleep; do
    printf '  %-28s %s\n' $kind "$(pmset -g assertions | grep "pid $app(" | grep -q $kind && echo held || echo "not held")"; done; }
{ scene "Keep the display on too: off" '<false/>'; } > "$out/1" & { scene "Keep the display on too: on" '<true/>'; } > "$out/2" & wait
cat "$out/1"; echo; cat "$out/2"; echo
echo "# The lid and the displays"
printf '  the app says       %s\n' "$(grep -h '^lid ' /tmp/ai.*/app.log | tail -1)"
printf '  the hardware says  AppleClamshellState = %s\n' "$(ioreg -r -k AppleClamshellState -d 1 | sed -n 's/.*"AppleClamshellState" = //p' | head -1)"
printf '  displays online    %s\n' "$(system_profiler SPDisplaysDataType 2>/dev/null | grep -c 'Online: Yes')"
