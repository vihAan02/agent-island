#!/bin/bash
# Proof for "Put This Mac to Sleep": the real app and the real lid helper, on a pretend Mac.
# Takes a minute.     r4-sleep.sh <repo>
cd "$1"; h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex" "$h/mac"
# The helper leaves when there is nothing to do, and launchd starts it again. This loop is launchd.
( trap 'kill $p; exit' TERM; while :; do .build/debug/agent-island-power serve --dry-run "$h/mac" >> "$h/helper.log" 2>&1 & p=$!; wait $p; done ) & helper=$!
for _ in {1..50}; do [[ -S "$h/mac/sock" ]] && break; sleep 0.1; done
AGENT_ISLAND_POWER_SOCKET="$h/mac/sock" CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex .build/debug/AgentIsland --probe 52 --keep-awake --sleep-now 5 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' > "$h/app.log" 2>&1 & app=$!
sock="$h/Library/Application Support/AgentIsland/island.sock"; for _ in {1..50}; do [[ -S "$sock" ]] && break; sleep 0.1; done; sleep 0.5; SECONDS=0
look() { printf '  %3d s  %-44s %-26s %s\n' $SECONDS "$1" "never sleep: $([[ -e "$h/mac/sleep-disabled" ]] && echo on || echo off)" "macOS sees: $(pmset -g assertions | grep -q "pid $app(.*PreventUserIdle" && echo "a hold" || echo "no hold")"; }
printf '{"hook_event_name":"UserPromptSubmit","session_id":"live","cwd":"/tmp/demo"}' | AGENT_ISLAND_SOCKET="$sock" .build/debug/agent-island-hook claude; sleep 2
echo "# Claude works, and the lid helper holds"; look "working"; sleep 3.5
echo "# The user picks Put This Mac to Sleep"; look "a moment later"
grep -h "would" "$h/app.log" | sed 's/^/       the app: /'
sleep $((33 - SECONDS)); until [[ -e "$h/mac/sleep-disabled" ]] || ((SECONDS > 48)); do sleep 0.2; done; echo "# On this pretend Mac nothing sleeps, so half a minute later it goes on as before"; look "as soon as the helper holds again"
wait $app; sleep 0.5; echo "# The app quits"; echo "       the helper was told, in order: $(grep -E '^(disablesleep|sleepnow)' "$h/helper.log" | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
kill $helper; rm -rf "$h"
