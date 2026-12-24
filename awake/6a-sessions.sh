#!/bin/bash
# Proof for timers: the real app (no window, a throwaway home) waiting for five different
# things, checked against `pmset -g assertions`. Half a minute.
#   6a-sessions.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d); work=$(mktemp -d)
begin() { h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"; start=$(date +%s)
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex .build/debug/AgentIsland --probe 34 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' "$@" > "$h/app.log" 2>&1 & app=$!; }
at() { while (($(date +%s) - start < $1)); do sleep 0.2; done; }
say() { printf '  %3d s  %s\n' $(($(date +%s) - start)) "$1"; }
look() { held=$(pmset -g assertions | grep "pid $app(" | grep -c PreventUserIdle)
  say "$1"; printf '         app:    %s\n' "$(grep -E '^  (Awake|Letting|Not)' "$h/app.log" | tail -1 | sed 's/^ *//')"
  printf '         macOS:  %s\n' "$([[ $held -gt 0 ]] && echo "held awake" || echo "free to sleep")"; }

timer() { echo "# For a while: a timer of 15 s"; begin --until 15; at 3; look "started"; at 19; look "4 s after its time"; }
launch() { echo "# Starting a timer when the app opens"; begin -awakeAtLaunch hour; at 3; look "opened, set to keep awake for an hour"; }
app() { echo "# While an app is open"; mkdir -p "$work/Waiter.app/Contents/MacOS"
  printf 'import AppKit\nNSApplication.shared.setActivationPolicy(.prohibited)\nNSApp.run()\n' > "$work/w.swift"
  swiftc -o "$work/Waiter.app/Contents/MacOS/Waiter" "$work/w.swift"
  plutil -create xml1 "$work/Waiter.app/Contents/Info.plist"
  for kv in CFBundleIdentifier=test.agentisland.waiter CFBundleExecutable=Waiter CFBundlePackageType=APPL; do plutil -insert ${kv%=*} -string ${kv#*=} "$work/Waiter.app/Contents/Info.plist"; done
  plutil -insert LSBackgroundOnly -bool true "$work/Waiter.app/Contents/Info.plist"
  open -g "$work/Waiter.app"; sleep 1; begin --until app:test.agentisland.waiter
  at 5; look "Waiter.app is open"; pkill -f "$work/Waiter.app"; say "Waiter.app quits"; at 12; look "7 s later: it may only be relaunching"; at 24; look "19 s later"; }
program() { echo "# While a program runs"; cp /bin/sleep "$work/longjob"; "$work/longjob" 8 & begin --until program:longjob
  at 5; look "longjob is running"; at 12; say "(it ended at 8 s)"; at 26; look "18 s after it ended"; }
file() { echo "# While a file downloads"; f="$work/film.mkv"; touch "$f.crdownload"; begin --until "file:$f.crdownload"
  for i in 1 2 3 4 5; do echo x >> "$f.crdownload"; sleep 1; done; look "film.mkv.crdownload is growing"
  mv "$f.crdownload" "$f"; say "the browser renames it to film.mkv"; at 26; look "about 20 s later"; }
for s in timer launch app program file; do $s > "$out/$s" 2>/dev/null & done; wait
for s in timer launch app program file; do cat "$out/$s"; echo; done
