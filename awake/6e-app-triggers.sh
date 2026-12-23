#!/bin/bash
# Proof for the triggers about apps, programs, folders, signals, and scripts: the real app
# (no window, a throwaway home) with one trigger each, against `pmset -g assertions`.
# After each change it waits for macOS to agree, and says how long that took. A trigger
# looks every 10 s, and ends 10 s after its rule does. Under a minute on an idle Mac.
#   6e-app-triggers.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d); work=$(cd "$(mktemp -d)" && pwd -P); app=.build/debug/AgentIsland
cp /bin/sleep "$work/longjob"; codesign --force --sign - "$work/longjob" 2>/dev/null; mkdir -p "$work/Waiter.app/Contents/MacOS"
printf 'import AppKit\nNSApplication.shared.setActivationPolicy(.prohibited)\nNSApp.run()\n' > "$work/w.swift"; swiftc -o "$work/Waiter.app/Contents/MacOS/Waiter" "$work/w.swift"
plutil -create xml1 "$work/Waiter.app/Contents/Info.plist"
for kv in CFBundleIdentifier=test.agentisland.waiter CFBundleExecutable=Waiter CFBundlePackageType=APPL; do plutil -insert ${kv%=*} -string ${kv#*=} "$work/Waiter.app/Contents/Info.plist"; done
trigger() { printf '[{"id":"%s","name":"%s","isOn":true,"rule":{"id":"%s","match":"all","conditions":[{"id":"%s","kind":%s,"isNot":false}],"groups":[]}}]' "$(uuidgen)" "$1" "$(uuidgen)" "$(uuidgen)" "$2" | xxd -p | tr -d '\n'; }
summary() { grep -E '^  (Awake|Letting|Not)' "$h/app.log" | tail -1 | sed 's/^ *//'; }
isheld() { pmset -g assertions | grep "pid $pid(" | grep -q PreventUserIdle; }
begin() { h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex $app --probe 170 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' -awakeTriggers "<$(trigger "$1" "$2")>" > "$h/app.log" 2>&1 & pid=$!
  until [[ -n "$(summary)" ]]; do sleep 0.2; done; sleep 2
  printf '  %-34s app: %-32s macOS: %s\n' "at first" "$(summary)" "$(isheld && echo "held awake" || echo "free to sleep")"; }
until_is() { from=$(date +%s); while :; do now=$(isheld && echo held || echo free); [[ $now == "$1" ]] && break; (($(date +%s) - from > 60)) && break; sleep 0.3; done
  took=$(($(date +%s) - from)); sleep 0.5; printf '  %-34s app: %-32s macOS: %s, after %d s\n' "$2" "$(summary)" "$([[ $now == held ]] && echo "held awake" || echo "free to sleep")" $took; }
link() { printf '{"url":"%s"}' "$1" | AGENT_ISLAND_SOCKET="$h/Library/Application Support/AgentIsland/island.sock" .build/debug/agent-island-hook link; }

app() { echo "# An app is open"; json='{"app":{"id":"test.agentisland.waiter","name":"Waiter"}}'; begin "Waiter" "$json"
  open -g "$work/Waiter.app"; until_is held "Waiter.app opens"; pkill -f "$work/Waiter.app"; until_is free "Waiter.app quits"; }
program() { echo "# A program runs"; json='{"program":{"name":"longjob"}}'; begin "longjob" "$json"
  "$work/longjob" 300 & job=$!; until_is held "longjob starts"; kill $job; until_is free "longjob ends"; }
folder() { echo "# A folder changed in the last minute"; mkdir -p "$work/renders/a"; touch -t 202601010000 "$work/renders"; json="{\"folder\":{\"path\":\"$work/renders\",\"minutes\":1}}"; begin "Renders" "$json"
  echo x > "$work/renders/a/frame1"; until_is held "a file appears two folders down"; }
signal() { echo "# A signal, sent through the hook helper"; json='{"signal":{"name":"build","minutes":5}}'; begin "Build" "$json"
  link "agentisland://signal?name=build&state=on"; until_is held "signal?name=build&state=on"; link "agentisland://signal?name=build&state=off"; until_is free "signal?name=build&state=off"; }
script() { echo "# A script prints on or off, run every 10 s"; echo off > "$work/state"; printf '#!/bin/sh\ncat "%s/state"\n' "$work" > "$work/check.sh"; chmod +x "$work/check.sh"
  json="{\"script\":{\"path\":\"$work/check.sh\",\"seconds\":10}}"; begin "Check" "$json"
  echo on > "$work/state"; until_is held "it starts printing on"; echo off > "$work/state"; until_is free "it goes back to off"; }
for s in app program folder signal script; do ($s; kill $pid) > "$out/$s" 2>/dev/null & done; wait
for s in app program folder signal script; do cat "$out/$s"; echo; done
