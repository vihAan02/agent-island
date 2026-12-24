#!/bin/bash
# Proof for automation: AppleScript, agentisland:// links, scripts at the start and end, and
# what Shortcuts finds in the bundle. The real app, with no window and a throwaway home,
# against `pmset -g assertions`. AppleScript runs in a copy with an id of its own, which
# scripts itself, so nothing needs permission. About 45 seconds after the build.
#   6i-automation.sh <repo>
cd "$1"; out=$(mktemp -d); work=$(cd "$(mktemp -d)" && pwd -P); T=$work/Test.app
APP=$T ./scripts/bundle.sh debug >/dev/null 2>&1; plutil -replace CFBundleIdentifier -string test.agentisland.island "$T/Contents/Info.plist"; plutil -remove CFBundleURLTypes "$T/Contents/Info.plist"; codesign --force --sign - "$T" 2>/dev/null
condition() { printf '{"id":"%s","kind":{"signal":{"name":"%s","minutes":0}},"isNot":false}' "$(uuidgen)" "$1"; }
trigger() { printf '[{"id":"%s","name":"%s","isOn":true,"rule":{"id":"%s","match":"all","conditions":[%s],"groups":[]}}]' "$(uuidgen)" "$1" "$(uuidgen)" "$2" | xxd -p | tr -d '\n'; }
summary() { grep -E '^  (Awake|Letting|Not)' "$h/app.log" | tail -1 | sed 's/^ *//'; }
state() { pmset -g assertions | grep "pid $pid(" | grep -q PreventUserIdle && echo "awake" || echo "free to sleep"; }
begin() { h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex "$T/Contents/MacOS/AgentIsland" --probe 100 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' "$@" > "$h/app.log" 2>&1 & pid=$!
  until [[ -n "$(summary)" ]]; do sleep 0.2; done; sleep 1; }
show() { printf '  %-42s app: %-32s macOS: %s\n' "$1" "$(summary)" "$(state)"; }
link() { printf '{"url":"agentisland://%s"}' "$1" | AGENT_ISLAND_SOCKET="$h/Library/Application Support/AgentIsland/island.sock" .build/debug/agent-island-hook link; sleep 1.5; show "$1"; }

apple() { echo "# AppleScript: tell application \"Agent Island\" to ..."
  printf '%s\n' 'awake is on' 'keep awake for 45' 'awake is on' 'extend awake by 15' 'awake time left' 'switch signal "build" to true' 'pause triggers' 'resume triggers' 'keep awake for 0' 'keep awake until session "nobody"' 'let sleep' 'awake is on' > "$work/lines"
  begin --script "$work/lines"; until (($(grep -c '^script' "$h/app.log") >= 12)); do sleep 0.3; done; sed -n 's/^script: /  /p' "$h/app.log" | awk -F' -> ' '{printf "%-38s %s\n", $1, $2}'; }
links() { echo "# Links, sent through the hook helper"; begin; show "at first"; link "start?minutes=60"; link "extend?minutes=30"; link "end"; link "start"; link "start?minutes=soon"; link "end"; }
restart() { echo "# A trigger ended by hand, set to start again after 15 s"; begin -awakeTriggers "<$(trigger Build "$(condition build)")>" -awakeRestartAfter '<real>15</real>'; link "signal?name=build"; link "end"; from=$(date +%s)
  while [[ $(state) != awake ]] && (($(date +%s) - from < 40)); do sleep 0.3; done; sleep 0.5; show "$(($(date +%s) - from)) s later"; link "triggers?state=off"; }
scripts() { echo "# The user's own scripts, at the start and end"; printf 'echo "$AGENT_ISLAND_AWAKE: $AGENT_ISLAND_WHY" >> "%s/said"\n' "$work" > "$work/say.sh"
  begin -awakeStartScript "$work/say.sh" -awakeEndScript "$work/say.sh"; link "start"; link "extend?minutes=5"; link "end"; sleep 0.5; echo "  the scripts said:"; sed 's/^/    /' "$work/said"; }
# Settings outlive a throwaway home, and the last scene leaves the triggers paused.
forget() { defaults delete test.agentisland.island >/dev/null 2>&1; }; forget; trap forget EXIT
for s in apple links restart scripts; do ($s; kill $pid) > "$out/$s" 2>/dev/null & done; wait
for s in apple links restart scripts; do cat "$out/$s"; echo; done
echo "# What Shortcuts, Spotlight, and Siri find in the bundle"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); [print("  "+a["title"]["key"]) for a in d["actions"].values()]' "$T/Contents/Resources/Metadata.appintents/extract.actionsdata" | sort
