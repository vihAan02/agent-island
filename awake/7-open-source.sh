#!/bin/bash
# Proof for the licence and the README: a fresh copy of the branch from GitHub, built the way
# the README says, with every link in it followed and its keep-awake claims held against the
# source. Nothing is installed, and the copy is deleted at the end.
#   7-open-source.sh <branch>
branch="$1"; repo=vihAan02/agent-island; work=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$work"' EXIT
git clone -q --depth 1 --branch "$branch" "https://github.com/$repo.git" "$work/agent-island"; cd "$work/agent-island"
echo "# The licence"
# GitHub's own copy of the MIT text, with the year and name filled in.
gh api licenses/mit --jq .body | sed 's/\[year\]/2026/; s/\[fullname\]/vihAan02/' > "$work/mit"
echo "  LICENSE is $(diff -qBb "$work/mit" LICENSE > /dev/null && echo "word for word GitHub's MIT license" || echo "NOT the MIT license"), for: $(grep Copyright LICENSE)"
echo; echo "# Following the README's Install section, in a fresh copy from GitHub"
start=$(date +%s); SIGN_AS=- ./scripts/bundle.sh release > "$work/log" 2>&1; echo "  ./scripts/bundle.sh release: $([[ $? == 0 ]] && echo "worked" || { echo FAILED; tail -5 "$work/log"; }), $(($(date +%s) - start)) s"
echo "  programs in the app: $(ls build/AgentIsland.app/Contents/MacOS | tr '\n' ' ')"
echo "  signature: $(codesign --verify --deep --strict build/AgentIsland.app 2>&1 && echo whole)"
echo "  scripts/power-helper.sh status: $(./scripts/power-helper.sh status 2>&1 | head -1)"
echo; echo "# Every link in the README and in docs"
python3 - <<'PY'
import re, os, subprocess
def anchor(h): return re.sub(r"[^\w\- ]", "", h.strip().lower()).replace(" ", "-")
good = bad = 0
for f in ["README.md", "docs/automation.md", "docs/parity.md"]:
    text = re.sub(r"```.*?```", "", open(f).read(), flags=re.S)
    for target in re.findall(r"\]\(([^)\s]+)\)", text):
        path, _, part = target.partition("#")
        if target.startswith("http"): ok = subprocess.run(["curl", "-sfLo", "/dev/null", "-m", "20", target]).returncode == 0
        else:
            file = os.path.join(os.path.dirname(f), path) if path else f
            ok = os.path.exists(file) and (not part or part in [anchor(h) for h in re.findall(r"^#+ (.+)$", open(file).read(), flags=re.M)])
        good += ok; bad += not ok
        if not ok: print("  BROKEN:", f, target)
print(f"  {good} work, {bad} do not")
PY
echo; echo "# What the README says about keeping the Mac awake, and the source"
A=Sources/AgentIsland
row() { printf '  %-58s %s\n' "$1" "$(grep -hE "$2" $3 | head -1 | sed 's/^ *//' | cut -c1-90)"; }
row "over for two minutes" 'static let settle: TimeInterval = 120' $A/Awake/AwakePolicy.swift
row "a dev server stops counting after 30 minutes" 'shellPatience' $A/Awake/AwakePolicy.swift
row "a silent subagent after an hour" 'taskPatience' $A/Awake/AwakePolicy.swift
row "wakes three minutes before the reset" 'static let limitHeadStart' $A/Awake/AwakePolicy.swift
row "waits 30 minutes when Claude needs you" 'awakeWait = defaults' $A/Model/IslandSettings.swift
row "stops at 15% battery" 'awakeBatteryFloor = defaults' $A/Model/IslandSettings.swift
printf '  %-58s %s\n' "the window has seven pages" "$(grep -E 'case agents, awake' $A/Window/MainWindowController.swift | sed 's/^ *case //')"
