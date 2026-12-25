#!/bin/bash
# Test 1: the app holds, the lid closes. Writes a line every 2 seconds, so a sleep shows as a gap.
out=$(git rev-parse --show-toplevel)/.build/proof-src/lid1.txt; : > $out
lid(){ ioreg -r -k AppleClamshellState -d 1 | grep -q '"AppleClamshellState" = Yes' && echo closed || echo open; }
open -g "agentisland://start?minutes=20"; sleep 3
begin=$(date +%s); last=$begin; seen=0; opened=0
while :; do
  now=$(date +%s); l=$(lid); gap=$((now-last)); last=$now
  p=$(pmset -g batt); src=$(echo "$p" | head -1 | grep -q AC && echo charger || echo battery); lvl=$(echo "$p" | grep -oE '[0-9]+%' | head -1)
  echo "$(date +%H:%M:%S) lid=$l power=$src $lvl sleepDisabled=$(pmset -g | awk '/SleepDisabled/{print $2}') gap=${gap}s$([ $gap -gt 6 ] && echo '  <-- SLEPT?')" >> $out
  [ $l = closed ] && { seen=1; opened=0; }
  [ $l = open ] && [ $seen = 1 ] && opened=$((opened+1))
  [ $opened -ge 4 ] && break
  [ $seen = 0 ] && [ $((now-begin)) -gt 1080 ] && { echo "the lid was never closed" >> $out; break; }
  [ $((now-begin)) -gt 1140 ] && { echo "time is up" >> $out; break; }
  sleep 2
done
open -g "agentisland://end"; sleep 3
echo "after: sleepDisabled=$(pmset -g | awk '/SleepDisabled/{print $2}')" >> $out
grep -E 'closed' $out | head -1; grep -c closed $out; grep -E 'SLEPT|never|time is' $out; tail -1 $out
