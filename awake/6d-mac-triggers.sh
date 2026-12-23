#!/bin/bash
# Proof for the triggers about the Mac itself. First every reading beside what macOS's own
# tools say, then the real app (no window, a throwaway home) with one trigger at a time,
# against `pmset -g assertions`. About a minute and a quarter, for the schedule to end.
#   6d-mac-triggers.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d); app=.build/debug/AgentIsland
readings() { echo "# What the app reads, beside macOS's own tools"
  $app --sensors 6 > "$out/r" & top -l 2 -s 5 -n 0 | grep "CPU usage" | tail -1 | sed -E 's/.* ([0-9.]+)% idle.*/\1/' > "$out/idle"; wait $!
  r() { sed -n "s/^$1: //p" "$out/r"; }; row() { printf '  %-22s %-14s %s\n' "$1" "$2" "$3"; }
  row "" "the app" "macOS"
  row "On battery" "$(r power | grep -o 'onBattery: [a-z]*' | cut -d' ' -f2)" "$(pmset -g batt | head -1 | sed "s/Now drawing from //")   (pmset -g batt)"
  row "Battery level" "$(r power | grep -oE 'Optional\([0-9]+' | tr -dc 0-9)%" "$(pmset -g batt | grep -oE '[0-9]+%' | head -1)   (pmset -g batt)"
  row "Low Power Mode" "$(r power | grep -o 'lowPowerMode: [a-z]*' | cut -d' ' -f2)" "$(pmset -g | awk '/lowpowermode/{print $2}')   (pmset -g)"
  row "Displays" "$(r displays)" "$(system_profiler SPDisplaysDataType | grep -c 'Online: Yes')   (system_profiler)"
  row "CPU load" "$(r cpu | cut -c1-4)%" "$(echo "100 - $(cat "$out/idle")" | bc)%   (top, over about the same seconds)"
  row "Seconds idle" "$(r idle | cut -d. -f1)" "$(ioreg -c IOHIDSystem -d 4 | awk '/"HIDIdleTime" =/{printf "%d", $NF/1000000000; exit}')   (ioreg, a moment later)"
  row "Sound playing" "$(r isPlayingSound)" "$(pmset -g assertions | grep coreaudiod | grep -q 'Speaker\|Headphone\|Output' && echo "speaker in use" || echo "speaker not in use")   (pmset -g assertions)"
  row "Meeting on" "$(r isInMeeting)" "not asked for: it needs the user's permission"; }
trigger() { printf '[{"id":"%s","name":"%s","isOn":true,"rule":{"id":"%s","match":"%s","conditions":[%s],"groups":[]}}]' "$(uuidgen)" "$1" "$(uuidgen)" "$2" "$3" | xxd -p | tr -d '\n'; }
is() { printf '{"id":"%s","kind":%s,"isNot":%s}' "$(uuidgen)" "$1" "${2:-false}"; }
begin() { h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"; start=$(date +%s)
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex $app --probe "$1" -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' -awakeTriggers "<$2>" > "$h/app.log" 2>&1 & pid=$!; }
look() { while (($(date +%s) - start < $1)); do sleep 0.2; done
  printf '  %3d s  app: %-42s macOS: %s\n' "$1" "$(grep -E '^  (Awake|Letting|Not)' "$h/app.log" | tail -1 | sed 's/^ *//')" "$(pmset -g assertions | grep "pid $pid(" | grep -q PreventUserIdle && echo "held awake" || echo "free to sleep")"; }
scene() { echo "# $1"; begin 20 "$(trigger "$2" "$3" "$4")"; look 14; }
schedule() { now=$((10#$(date +%H) * 60 + 10#$(date +%M))); left=$((60 - 10#$(date +%S))); end=$((now + 1))
  # With little of this minute left, the app would hardly have started: take the next too.
  ((left < 25)) && { left=$((left + 60)); end=$((now + 2)); }
  echo "# A schedule that ends in $left s, on a full minute"; json="{\"schedule\":{\"days\":[1,2,3,4,5,6,7],\"from\":$now,\"to\":$end}}"
  begin 110 "$(trigger "This minute" all "$(is "$json")")"; look 14; look $((left + 14)); }
readings > "$out/0" 2>/dev/null
battery='{"onBattery":{}}'; one='{"displays":{"_0":"atLeast","_1":1}}'; five='{"displays":{"_0":"atLeast","_1":5}}'
scene "On battery" "On battery" all "$(is "$battery")" > "$out/1" & scene "Plugged in: the same one, turned around" "Plugged in" all "$(is "$battery" true)" > "$out/2" &
scene "All of: at least 1 display, at least 5 displays" "Displays" all "$(is "$one"),$(is "$five")" > "$out/3" & scene "Any of: at least 1 display, at least 5 displays" "Displays" any "$(is "$one"),$(is "$five")" > "$out/4" &
scene "A meeting, with no permission to see the calendars" "Meeting" all "$(is '{"meeting":{}}')" > "$out/5" & scene "No meeting: not known either, so not held" "No meeting" all "$(is '{"meeting":{}}' true)" > "$out/6" &
schedule > "$out/7" & wait
for i in 0 1 2 3 4 5 6 7; do cat "$out/$i"; echo; done
