#!/bin/bash
# Test 2: the app holds, the lid closes, and 100 seconds later the app lets go with it still closed. Writes a line every 2 seconds, so a sleep shows as a gap.
out=$(git rev-parse --show-toplevel)/.build/proof-src/lid2.txt; : > $out
lid(){ ioreg -r -k AppleClamshellState -d 1 | grep -q '"AppleClamshellState" = Yes' && echo closed || echo open; }
open -g "agentisland://start?minutes=60"; sleep 3
begin=$(date +%s); last=$begin; seen=0; opened=0; closedAt=0; let=0
while :; do
  now=$(date +%s); l=$(lid); gap=$((now-last)); last=$now
  p=$(pmset -g batt); src=$(echo "$p" | head -1 | grep -q AC && echo charger || echo battery); lvl=$(echo "$p" | grep -oE '[0-9]+%' | head -1)
  echo "$(date +%H:%M:%S) lid=$l power=$src $lvl sleepDisabled=$(pmset -g | awk '/SleepDisabled/{print $2}') gap=${gap}s$([ $gap -gt 6 ] && echo '  <-- SLEPT?')" >> $out
  [ $l = closed ] && { [ $seen = 0 ] && closedAt=$now; seen=1; opened=0; }
  if [ $l = closed ] && [ $let = 0 ] && [ $((now-closedAt)) -ge 100 ]; then
    let=1; open -g "agentisland://end"; echo "$(date +%H:%M:%S) THE APP LETS GO, lid still closed" >> $out
  fi
  [ $l = open ] && [ $seen = 1 ] && opened=$((opened+1))
  [ $opened -ge 4 ] && break
  [ $seen = 0 ] && [ $((now-begin)) -gt 3300 ] && { echo "the lid was never closed" >> $out; break; }
  [ $((now-begin)) -gt 3480 ] && { echo "time is up" >> $out; break; }
  sleep 2
done
open -g "agentisland://end"; sleep 3
echo "after: sleepDisabled=$(pmset -g | awk '/SleepDisabled/{print $2}')" >> $out
grep -E 'closed' $out | head -1; grep -c closed $out; grep -E 'SLEPT|never|time is' $out; tail -1 $out
