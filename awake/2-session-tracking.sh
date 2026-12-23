#!/bin/bash
# Proof for session tracking: the same hidden session through main and through this branch,
# then this branch's tests.      2-session-tracking.sh <checkout of main> <checkout of the branch>
here="$(cd "$(dirname "$0")" && pwd)"
trace() { cp "$here/2-trace.swift" "$1/Tests/AgentIslandTests/Trace.swift"; (cd "$1" && swift test --filter trace 2>&1 | sed -n 's/^TRACE/ /p'); rm "$1/Tests/AgentIslandTests/Trace.swift"; }
trace "$1" > /tmp/before.$$ & trace "$2" > /tmp/after.$$ & wait
echo "# Before (main): once hidden, its status is frozen out"; cat /tmp/before.$$; echo
echo "# After: it is kept up, and the circle still stays hidden until the next prompt"; cat /tmp/after.$$; echo
echo "# swift test"
(cd "$2" && swift test 2>&1 | grep -E "^✘|^✔ Test (\"(Working, need|Codex works|What a turn|A hidden session|Stop says|Cron)|run)" | sed 's/ after [0-9.]* seconds//')
