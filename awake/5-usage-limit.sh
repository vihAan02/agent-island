#!/bin/bash
# Proof for usage limits: the real app (no window, throwaway home) with the real lid helper
# in its dry run, and a limit written the way Claude Code writes it. Two minutes.
#   5-usage-limit.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d)
scene() { # length, auto-continue, helper?
  h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex" "$h/mac"; touch "$h/mac/on-battery" "$h/mac/lid-closed"
  printf '{"autoContinueAtUsageLimit":%s}' "$2" > "$h/.claude/settings.json"; start=$(date +%s); helper=""
  if [[ "$3" == yes ]]; then
    .build/debug/agent-island-power serve --dry-run "$h/mac" > >(while read -r l; do printf '  %3d s  lid helper:   %s\n' $(($(date +%s) - start)) "$l"; done >> "$h/story") & helper=$!
    export AGENT_ISLAND_POWER_SOCKET="$h/mac/sock"; sleep 0.3
  else unset AGENT_ISLAND_POWER_SOCKET; fi
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex .build/debug/AgentIsland --probe "$1" --keep-awake -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' > "$h/app.log" 2>&1 & app=$!
  export AGENT_ISLAND_SOCKET="$h/Library/Application Support/AgentIsland/island.sock" AGENT_ISLAND_HOOK=.build/debug/agent-island-hook
  for _ in {1..50}; do [[ -S "$AGENT_ISLAND_SOCKET" ]] && break; sleep 0.1; done; sleep 0.3; }
at() { while (($(date +%s) - start < $1)); do sleep 0.2; done; }
look() { held=$(pmset -g assertions | grep "pid $app(" | grep -c PreventUserIdle)
  { printf '  %3d s  %s\n' $(($(date +%s) - start)) "$1"; printf '         app:          %s\n' "$(grep -E '^  (Awake|Letting|Not)' "$h/app.log" | tail -1 | sed 's/^ *//')"
    printf '         macOS:        %s\n' "$([[ $held -gt 0 ]] && echo "held awake" || echo "free to sleep")"; } >> "$h/story"; }
hook() { printf '%s' "{\"hook_event_name\":\"$1\",\"session_id\":\"$id\",\"cwd\":\"/tmp\"}" | env -u CLAUDE_EFFORT $AGENT_ISLAND_HOOK claude; }
limit() { scripts/simulate.sh limit "$1" > "$h/sim.log"; id=$(grep -oE 'sim-claude-[0-9]+' "$h/sim.log" | head -1); sleep 1.5; }
full() { echo "# Auto-continue on, limit resets in 270 s: sleep, then wake 180 s before the reset, then carry on (lid closed, on battery)"
  scene 116 true yes; limit 270; look "limit hit"; at 28
  say() { printf '  %3d s  %s\n' $(($(date +%s) - start)) "$1" >> "$h/story"; }
  kill -STOP $app; say "(app frozen, as it would be in a Mac that is asleep)"; at 97; kill -CONT $app; say "(app thawed, as on waking)"; sleep 1.5; look "after the wake"
  hook UserPromptSubmit; sleep 1; look "Claude carries on"; cat "$h/story"; kill $helper; }
off() { echo "# Auto-continue off: free to sleep, and no wake is asked for"; scene 9 false yes; limit 270; look "limit hit"; cat "$h/story"; kill $helper; }
none() { echo "# Auto-continue on but no lid helper to wake the Mac: stays up"; scene 9 true no; limit 270; look "limit hit"; cat "$h/story"; }
for s in full off none; do $s > "$out/$s" 2>/dev/null & done; wait
for s in full off none; do cat "$out/$s"; echo; done
