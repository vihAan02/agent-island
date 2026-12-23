#!/bin/bash
# Proof for the lid helper: runs the built helper with --dry-run (a debug build prints the
# macOS calls instead of making them) through every way a hold can end.
#   1-lid-helper.sh <repo>      after: swift build
cd "$1"; bin=.build/debug/agent-island-power; out=$(mktemp -d)
ms() { perl -MTime::HiRes=time -e 'printf "%.1f", time'; }
begin() { d=$(mktemp -d); mkdir -p "$d"; touch "$d/on-battery" "$@"; }
stamp() { perl -MTime::HiRes=time -ne 'BEGIN{$|=1;$s=shift} printf "  %5.1f s  macOS: %s", time-$s, $_' "$1"; }
serve() { "$bin" serve --dry-run "$1" > >(stamp "$2") 2>&1 & helper=$!; sleep 0.4; }
note() { printf '  %5.1f s  %s\n' "$(perl -MTime::HiRes=time -e 'print time-shift' "$t")" "$1"; }
ask() { "$bin" "${@:2}" --socket "$1/sock" | sed 's/^[^ ]*  *\([AP]M  \)\{0,1\}//'; }

released() { echo "# Released with the lid closed, on battery: normal sleep is back, and 20 s later the Mac is put to sleep"
  begin; t=$(ms); serve "$d" "$t"; touch "$d/lid-closed"; note "app holds for 3 s"; ask "$d" hold 3 >/dev/null; note "app lets go"; sleep 28; kill $helper; }
display() { echo "# The same on power with an external display: left awake"
  begin; rm "$d/on-battery"; touch "$d/external-display" "$d/lid-closed"; t=$(ms); serve "$d" "$t"; note "app holds for 3 s"; ask "$d" hold 3 >/dev/null; note "app lets go"; sleep 23; note "23 s later: nothing more was done"; kill $helper; }
killed() { echo "# The app is killed: normal sleep is back at once"
  begin; t=$(ms); serve "$d" "$t"; "$bin" hold --socket "$d/sock" >/dev/null & c=$!; sleep 3; kill -9 $c; note "app killed"; sleep 2; kill $helper; }
frozen() { echo "# The app hangs: normal sleep is back after 15 s of silence"
  begin; t=$(ms); serve "$d" "$t"; "$bin" hold --socket "$d/sock" >/dev/null & c=$!; sleep 1; kill -STOP $c; note "app frozen"; sleep 18; kill -9 $c; kill $helper; }
crashed() { echo "# The helper itself is killed: started again, it cleans up after itself"
  begin; t=$(ms); serve "$d" "$t"; "$bin" hold --socket "$d/sock" >/dev/null & c=$!; sleep 2; kill -9 $helper; note "helper killed, sleep still off: $(ls "$d" | grep -c sleep-disabled)"; sleep 1; serve "$d" "$t"; note "helper started again, sleep still off: $(ls "$d" | grep -c sleep-disabled)"; kill $helper; }
wake() { echo "# A scheduled wake: at the time, the helper wakes the screen and holds until the app takes over"
  begin; touch "$d/lid-closed"; t=$(ms); serve "$d" "$t"; note "app asks for a wake in 11 s: $(ask "$d" wake 11)"; sleep 13; note "status: $(ask "$d" status)"; note "app cancels: $(ask "$d" cancel)"; sleep 1; kill $helper; }
refused() { echo "# Anything else is refused"
  begin; t=$(ms); serve "$d" "$t"; for r in "wake 5" "wake 100000" "run ls" "hold on" ""; do printf '  %-14s -> %s\n' "\"$r\"" "$(printf '%s\n' "$r" | nc -U -w 1 "$d/sock" | head -1)"; done; kill $helper; }
for s in released display killed frozen crashed wake refused; do ( $s ) > "$out/$s" 2>/dev/null & done; wait
for s in released display killed frozen crashed wake refused; do cat "$out/$s"; echo; done
