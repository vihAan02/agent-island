#!/bin/bash
# Proof for keeping a drive from sleeping: the real app (no window, a throwaway home), with a
# small disk image of its own standing in for a drive. Every write shows as a new change date
# on the drive. It does not lock the screen or move the mouse. Under a minute.
#   6j-while-away.sh <repo>      after: swift build
cd "$1"; work=$(mktemp -d); app=.build/debug/AgentIsland; name="Awake Test $RANDOM"
hdiutil create -quiet -size 2m -fs HFS+ -volname "$name" "$work/a.dmg"; hdiutil attach -quiet "$work/a.dmg"; trap 'hdiutil detach -quiet "/Volumes/$name"' EXIT
id=$(diskutil info "/Volumes/$name" | sed -n 's/ *Volume UUID: *//p')
h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"
CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex $app --probe 100 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' -awakeDrives "{\"$id\"=\"Backup\";}" > "$h/app.log" 2>&1 & pid=$!
until grep -q '^  Not' "$h/app.log"; do sleep 0.2; done
link() { printf '{"url":"agentisland://%s"}' "$1" | AGENT_ISLAND_SOCKET="$h/Library/Application Support/AgentIsland/island.sock" .build/debug/agent-island-hook link; echo "  $(($(date +%s) - from)) s: $1"; }
changed() { stat -f %Fm "/Volumes/$name"; }
# Counts the writes for so many seconds.
watch() { until=$(($(date +%s) + $1)); n=0; while (($(date +%s) < until)); do now=$(changed); if [[ $now != "$last" ]]; then n=$((n + 1)); last=$now; echo "  $(($(date +%s) - from)) s: the drive is written to"; sleep 1; last=$(changed); fi; sleep 0.2; done; ((n)) || echo "  $(($(date +%s) - from)) s: nothing written in $1 s"; }
from=$(date +%s); last=$(changed)
echo "# Nothing is keeping the Mac awake"; watch 5
echo; echo "# Kept awake, with the drive chosen"; link start; watch 34
echo; echo "# Ended"; link end; sleep 0.5; last=$(changed); watch 5
echo; echo "  left on the drive: $(ls -A "/Volumes/$name" | grep -c agent-island) files of Agent Island's"; kill $pid
