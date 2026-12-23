#!/bin/bash
# Proof for the triggers about devices: the readings beside macOS's own tools, then the real
# app (no window, a throwaway home) with a disk image that comes and goes, and with the
# sound output. It switches nothing of the user's. About 40 seconds.
#   6f-device-triggers.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d); work=$(mktemp -d); app=.build/debug/AgentIsland; name="Awake Test $RANDOM"
hdiutil create -quiet -size 2m -fs HFS+ -volname "$name" "$work/a.dmg"; plug() { hdiutil attach -quiet "$work/a.dmg"; }; unplug() { hdiutil detach -quiet "/Volumes/$name"; }
trap 'unplug 2>/dev/null' EXIT
trigger() { printf '[{"id":"%s","name":"%s","isOn":true,"rule":{"id":"%s","match":"all","conditions":[{"id":"%s","kind":%s,"isNot":%s}],"groups":[]}}]' "$(uuidgen)" "$1" "$(uuidgen)" "$(uuidgen)" "$2" "${3:-false}" | xxd -p | tr -d '\n'; }
summary() { grep -E '^  (Awake|Letting|Not)' "$h/app.log" | tail -1 | sed 's/^ *//'; }
isheld() { pmset -g assertions | grep "pid $pid(" | grep -q PreventUserIdle; }
begin() { h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex $app --probe 170 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' -awakeTriggers "<$(trigger "$1" "$2" "$3")>" > "$h/app.log" 2>&1 & pid=$!
  until [[ -n "$(summary)" ]]; do sleep 0.2; done; sleep 2
  printf '  %-34s app: %-32s macOS: %s\n' "${4:-at first}" "$(summary)" "$(isheld && echo "held awake" || echo "free to sleep")"; }
until_is() { from=$(date +%s); while :; do now=$(isheld && echo held || echo free); [[ $now == "$1" ]] && break; (($(date +%s) - from > 60)) && break; sleep 0.3; done
  took=$(($(date +%s) - from)); sleep 0.5; printf '  %-34s app: %-32s macOS: %s, after %d s\n' "$2" "$(summary)" "$([[ $now == held ]] && echo "held awake" || echo "free to sleep")" $took; }

plug; $app --sensors 1 > "$out/r"; r() { sed -n "s/^$1: //p" "$out/r"; }; count() { r "$1" | tr ',' '\n' | grep -c '"'; }
output() { system_profiler SPAudioDataType -json | python3 -c 'import json,sys
for d in json.load(sys.stdin)["SPAudioDataType"][0]["_items"]:
    if d.get("coreaudio_default_audio_output_device"): print(d["_name"])'; }
echo "# What the app reads, beside macOS's own tools"
row() { printf '  %-22s %-26s %s\n' "$1" "$2" "$3"; }
row "" "the app" "macOS"
row "USB devices" "$(count usb)" "$(ioreg -p IOUSB -w0 -r -c IOUSBHostDevice -d 1 | grep -c '"idProduct"')   (ioreg)"
row "Mounted drives" "$(count drives)" "$(mount | grep ' on /Volumes/' | grep -vc nobrowse)   (mount, without the ones macOS hides)"
row "Sound comes out of" "$(r audioOutputName)" "$(output)   (system_profiler)"
row "Bluetooth" "$(r bluetooth)" "not asked for: it needs the user's permission"
uuid=$(diskutil info "/Volumes/$name" | sed -n 's/ *Volume UUID: *//p'); unplug; echo
drive() { echo "# A drive is connected (a disk image)"; json="{\"drive\":{\"_0\":{\"id\":\"$uuid\",\"name\":\"$name\"}}}"; begin "Backup drive" "$json"; plug; until_is held "the drive is mounted"; unplug; until_is free "the drive is ejected"; }
sound() { echo "# Sound comes out of a chosen output"; json="{\"audioOutput\":{\"_0\":{\"id\":$(r audioOutput | sed 's/.*/"&"/'),\"name\":\"This one\"}}}"; begin "This output" "$json" false "the one in use now"; kill $pid; begin "Not this output" "$json" true "the same one, turned around"; }
for s in drive sound; do ($s; kill $pid) > "$out/$s" 2>/dev/null & done; wait
cat "$out/drive"; echo; cat "$out/sound"
