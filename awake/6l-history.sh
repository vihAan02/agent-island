#!/bin/bash
# Proof for the history: the real app (no window, a throwaway home) is kept awake in a few
# ways, while this script asks macOS five times a second whether it is, and writes down
# from when to when. The app's own history is then held against that. Under a minute.
#   6l-history.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d); work=$(cd "$(mktemp -d)" && pwd -P)
# One for each scene, since they run at the same time.
for name in longjob otherjob; do cp /bin/sleep "$work/$name"; codesign --force --sign - "$work/$name" 2>/dev/null; done
launch() { CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex .build/debug/AgentIsland --probe 100 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' "$@" > "$h/app.log" 2>&1 & pid=$!
  for _ in {1..100}; do [[ -S "$AGENT_ISLAND_SOCKET" ]] && break; sleep 0.1; done; }
begin() { h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"; export AGENT_ISLAND_SOCKET="$h/Library/Application Support/AgentIsland/island.sock"; launch "$@"; watch & watcher=$!; }
# When macOS says it starts and ends.
watch() { was=0; while :; do pmset -g assertions | grep "pid $pid(" | grep -q PreventUserIdle && is=1 || is=0
  [[ $is != "$was" ]] && { perl -MTime::HiRes=time -e 'printf "%.1f\n", time' >> "$h/macos"; was=$is; }; sleep 0.2; done; }
link() { printf '{"url":"agentisland://%s"}' "$1" | .build/debug/agent-island-hook link; }
show() { sleep 0.6; kill $watcher; python3 - "$h" "$1" "$2" <<'PY'
import json, sys, os
home, title, whole = sys.argv[1:]
spans = json.load(open(home + "/Library/Application Support/AgentIsland/awake-history.json")); epoch = 978307200
seen = [float(l) for l in open(home + "/macos")] if whole == "yes" else []
print("# " + title)
for i, s in enumerate(spans):
    causes = ", ".join(f"{n} {v:.0f} s" for n, v in sorted(s["causes"].items(), key=lambda c: -c[1]))
    print(f'  history:  awake {s["seconds"]:.0f} s for {causes}'); print(f'            ended because: {s.get("ending", "still going")}')
    if len(seen) > i * 2 + 1:
        a, b = seen[i * 2], seen[i * 2 + 1]; far = max(abs(a - s["startedAt"] - epoch), abs(b - s["endedAt"] - epoch))
        print(f'  macOS:    held awake for {b - a:.0f} s' + (", the start and end within a second of the history's" if far < 1 else f", OFF BY {far:.1f} s"))
print()
PY
}
wait_for() { for _ in {1..150}; do sleep 0.2; [[ $(wc -l < "$h/macos") -ge $1 ]] && break; done; }
two() { "$work/longjob" 8 & begin --until program:longjob; wait_for 2; sleep 1; link start; sleep 4; link end; wait_for 4; show "While a program runs for 8 seconds, then turned on by hand for 4" yes; kill $pid; }
both() { begin -awakeTriggers "<$(printf '%s' "$desk" | xxd -p | tr -d '\n')>"; sleep 1; link "signal?name=desk"; sleep 4; link "start?minutes=60"; sleep 4; link end; wait_for 2; show "A trigger for 8 seconds, with a timer for the last 4" yes; kill $pid; }
crash() { "$work/otherjob" 12 & begin --until program:otherjob; sleep 5; link start; sleep 1; { kill -9 $pid; wait $pid; } 2>/dev/null; rm -f "$AGENT_ISLAND_SOCKET"; launch; sleep 1; show "Killed after 6 seconds, one second after something changed, and started again" no; kill $pid; }
off() { begin -awakeKeepsHistory '<false/>'; link start; sleep 2; link end; wait_for 2; kill $watcher $pid
  printf '# With the history switched off\n  history:  %s\n  macOS:    held awake %s time\n' "$([[ -e "$h/Library/Application Support/AgentIsland/awake-history.json" ]] && echo "THERE IS A FILE" || echo "no file")" "$(($(wc -l < "$h/macos") / 2))"; }
desk='[{"id":"6B1D5E0A-0C5B-4C55-9D0B-1B1A3C1D2E3F","name":"At my desk","isOn":true,"rule":{"id":"6B1D5E0A-0C5B-4C55-9D0B-1B1A3C1D2E40","match":"all","conditions":[{"id":"6B1D5E0A-0C5B-4C55-9D0B-1B1A3C1D2E41","kind":{"signal":{"name":"desk","minutes":0}},"isNot":false}],"groups":[]}}]'
for s in two both crash off; do $s > "$out/$s" 2>"$out/$s.err" & done; wait
for s in two both crash off; do cat "$out/$s"; done
[[ -z "$SHOW_ERRORS" ]] || cat "$out"/*.err
