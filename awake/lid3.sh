#!/bin/bash
# Test 3: a usage limit with the lid closed. The Mac should sleep, wake itself 3 minutes before the reset, and stay up.
#   lid3.sh [rehearse]    rehearse: lid open, and only up to the wake being set
cd $(git rev-parse --show-toplevel); root=$PWD; out=$root/.build/proof-src/lid3$1.txt; : > $out; reset=390
lid(){ ioreg -r -k AppleClamshellState -d 1 | grep -q '"AppleClamshellState" = Yes' && echo closed || echo open; }
say(){ echo "$(date +%H:%M:%S) $*" >> $out; }
app(){ grep -E '^  (Awake|Letting|Not)' $h/app.log | tail -1 | xargs; }
h=$(mktemp -d /tmp/ai.XXXX); mkdir -p $h/.claude/sessions $h/.codex; echo '{"autoContinueAtUsageLimit":true}' > $h/.claude/settings.json
CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex .build/debug/AgentIsland --probe 4000 --keep-awake -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' > $h/app.log 2>&1 & app=$!
export AGENT_ISLAND_SOCKET="$h/Library/Application Support/AgentIsland/island.sock" AGENT_ISLAND_HOOK=$root/.build/debug/agent-island-hook
trap 'kill $app 2>/dev/null; open -g "agentisland://end"; /Library/PrivilegedHelperTools/com.agentisland.power cancel >/dev/null' EXIT
# Until the limit, a timer in the installed app keeps the closed Mac up.
open -g "agentisland://start?minutes=60"; sleep 3
limit(){ (env -u CLAUDE_EFFORT scripts/simulate.sh limit $reset > $h/sim.log 2>&1); sleep 2; say "LIMIT HIT, resets in ${reset}s. App: $(app)"; say "wake set: $(pmset -g sched | grep com.agentisland | xargs)"; open -g "agentisland://end"; sleep 2; say "timer ended, sleepDisabled=$(pmset -g | awk '/SleepDisabled/{print $2}')"; }
if [ "$1" = rehearse ]; then limit; cat $out; exit; fi
begin=$(date +%s); last=$begin; closedAt=0; opened=0; done=0; woke=0
while :; do
  now=$(date +%s); l=$(lid); gap=$((now-last)); last=$now
  say "lid=$l sleepDisabled=$(pmset -g | awk '/SleepDisabled/{print $2}') $(pmset -g batt | grep -oE '[0-9]+%' | head -1) gap=${gap}s$([ $gap -gt 6 ] && echo '  <-- SLEPT')"
  if [ $l = closed ]; then opened=0; [ $closedAt = 0 ] && { closedAt=$now; limit; last=$(date +%s); }
  elif [ $closedAt != 0 ]; then opened=$((opened+1)); fi
  [ $done = 1 ] && [ $gap -gt 60 ] && [ $woke = 0 ] && { woke=$now; say "AWAKE AGAIN, lid $l. App: $(app)"; }
  [ $closedAt != 0 ] && done=1
  [ $woke != 0 ] && [ $((now-woke)) -ge 90 ] && [ -z "$ended" ] && { ended=1; say "App before the end: $(app)"; kill $app; say "TEST COPY QUIT, so the Mac may sleep again"; }
  [ $opened -ge 4 ] && break
  [ $closedAt = 0 ] && [ $((now-begin)) -gt 3300 ] && { say "the lid was never closed"; break; }
  sleep 2
done
grep -nE 'LIMIT|wake set|SLEPT|AWAKE|App|QUIT|never' $out
