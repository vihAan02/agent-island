#!/bin/bash
# Proof for what Agent Island says when the Mac starts and stops being kept awake: the real
# app (no window, a throwaway home), ending in different ways. A script it runs at the start
# and end writes down the reason it is given, which is the same text a notification shows.
# No notification is put up. Under a minute.
#   6k-notices.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d); work=$(cd "$(mktemp -d)" && pwd -P)
cp /bin/sleep "$work/longjob"; codesign --force --sign - "$work/longjob" 2>/dev/null
begin() { h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex" "$h/mac"; touch "$h/mac/on-battery" "$h/mac/lid-closed"
  printf 'echo "$AGENT_ISLAND_AWAKE|$AGENT_ISLAND_WHY" >> "%s/said"\n' "$h" > "$h/say.sh"; printf '{"autoContinueAtUsageLimit":%s}' "${auto:-false}" > "$h/.claude/settings.json"
  if [[ -n "$auto" ]]; then .build/debug/agent-island-power serve --dry-run "$h/mac" >/dev/null 2>&1 & helper=$!; export AGENT_ISLAND_POWER_SOCKET="$h/mac/sock"; sleep 0.3; fi
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex .build/debug/AgentIsland --probe 100 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' -awakeStartScript "$h/say.sh" -awakeEndScript "$h/say.sh" "$@" > "$h/app.log" 2>&1 & pid=$!
  export AGENT_ISLAND_SOCKET="$h/Library/Application Support/AgentIsland/island.sock" AGENT_ISLAND_HOOK=.build/debug/agent-island-hook
  for _ in {1..100}; do [[ -S "$AGENT_ISLAND_SOCKET" ]] && break; sleep 0.1; done; sleep 0.5; }
link() { printf '{"url":"agentisland://%s"}' "$1" | .build/debug/agent-island-hook link; }
finish() { for _ in {1..150}; do grep -q '^off' "$h/said" 2>/dev/null && break; sleep 0.2; done; sleep 0.3; state=$(pmset -g assertions | grep "pid $pid(" | grep -q PreventUserIdle && echo "held awake" || echo "free to sleep"); kill $pid $helper
  echo "# $1"; sed 's/^on|/  starts: /; s/^off|/  ends:   /' "$h/said"; echo "  macOS:  $state"; echo; }
timer() { begin --until 6; finish "A timer of 6 seconds"; }
program() { "$work/longjob" 7 & begin --until program:longjob; finish "While a program runs, for 7 seconds"; }
hand() { begin; link start; sleep 1; link end; finish "Started and ended by a link"; }
wakes() { auto=true; begin --keep-awake; scripts/simulate.sh limit 3600 >/dev/null; finish "A usage limit that resets in an hour, and Claude carries on by itself"; }
stays() { auto=false; begin --keep-awake; scripts/simulate.sh limit 3600 >/dev/null; finish "The same, and Claude does not"; }
for s in timer program hand wakes stays; do $s > "$out/$s" 2>/dev/null & done; wait
for s in timer program hand wakes stays; do cat "$out/$s"; done
