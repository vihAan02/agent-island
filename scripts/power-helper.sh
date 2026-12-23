#!/bin/bash
# Installs, removes, and checks the power helper: the small root-owned program that lets
# Agent Island keep the Mac awake with the lid closed, and wake it at a set time.
#
#   scripts/power-helper.sh install      builds and installs it (asks for an admin password)
#   scripts/power-helper.sh uninstall    removes it and puts sleep back to normal
#   scripts/power-helper.sh status       what it is doing, and what macOS says
#
# To try it out by hand:
#   scripts/power-helper.sh hold [seconds]    keeps the Mac awake until then, or Control-C
#   scripts/power-helper.sh wake <seconds>    wakes the Mac that many seconds from now
#   scripts/power-helper.sh cancel            forgets the wake
#
# It installs two files and nothing else:
#   /Library/PrivilegedHelperTools/com.agentisland.power
#   /Library/LaunchDaemons/com.agentisland.power.plist
set -euo pipefail

label="com.agentisland.power"
binary="/Library/PrivilegedHelperTools/$label"
plist="/Library/LaunchDaemons/$label.plist"
marker="/var/db/$label.holding"
script="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

# Runs one of the root steps below: in a terminal through sudo, and otherwise through
# the macOS password dialog.
as_root() {
    if [[ $EUID == 0 ]]; then
        "$script" "$@"
    elif [[ -t 0 ]]; then
        sudo "$script" "$@"
    else
        osascript - "$script" "$@" <<'APPLESCRIPT'
on run arguments
    set command to ""
    repeat with argument in arguments
        set command to command & quoted form of argument & " "
    end repeat
    do shell script command with prompt "Agent Island wants to change its power helper, which keeps this Mac awake with the lid closed." with administrator privileges
end run
APPLESCRIPT
    fi
}

# Stops the helper, which puts sleep back, and waits for it to be gone.
stop_helper() {
    launchctl bootout "system/$label" 2>/dev/null || true
    for _ in {1..50}; do
        launchctl print "system/$label" >/dev/null 2>&1 || return 0
        sleep 0.1
    done
}

need_root() { [[ $EUID == 0 ]] || { echo "This step runs as root, from install or uninstall." >&2; exit 1; }; }

case "${1:-status}" in
install)
    cd "$(dirname "$script")/.."
    source="${POWER_HELPER:-}"
    if [[ -z "$source" ]]; then
        echo "Building..."
        swift build -c release --product agent-island-power
        source="$(swift build -c release --show-bin-path)/agent-island-power"
    fi
    as_root root-install "$source" "$(id -u)"
    "$binary" status
    ;;

uninstall)
    as_root root-uninstall
    ;;

root-install)
    need_root
    source="$2" user="$3"
    [[ -f "$source" && "$user" =~ ^[0-9]+$ ]] || { echo "Nothing to install." >&2; exit 1; }
    stop_helper
    mkdir -p "$(dirname "$binary")"
    install -o root -g wheel -m 755 "$source" "$binary"
    cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$label</string>
    <key>ProgramArguments</key>
    <array>
        <string>$binary</string>
        <string>serve</string>
        <string>--user</string>
        <string>$user</string>
    </array>
    <!-- Started when the app connects. Only this user can. -->
    <key>Sockets</key>
    <dict>
        <key>Listener</key>
        <dict>
            <key>SockPathName</key>
            <string>/var/run/$label.sock</string>
            <key>SockPathOwner</key>
            <integer>$user</integer>
            <key>SockPathMode</key>
            <integer>384</integer>
        </dict>
    </dict>
    <!-- Also at startup, and again after a crash, to put sleep back if need be. -->
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
</dict>
</plist>
PLIST
    chown root:wheel "$plist"
    chmod 644 "$plist"
    launchctl bootstrap system "$plist"
    echo "Installed."
    ;;

root-uninstall)
    need_root
    [[ -x "$binary" ]] && "$binary" cancel >/dev/null 2>&1 || true
    # The marker is still there if the helper could not put sleep back.
    stop_helper
    if [[ -e "$marker" ]]; then
        pmset -a disablesleep 0
        rm -f "$marker"
    fi
    rm -f "$plist" "$binary" "/var/run/$label.sock"
    echo "Removed."
    ;;

status)
    if [[ -x "$binary" ]]; then "$binary" status; else echo "Not installed."; fi
    pmset -g | grep -i SleepDisabled || echo " SleepDisabled		0"
    pmset -g sched | grep "$label" || echo " No wake scheduled by Agent Island."
    ;;

hold | wake | cancel)
    [[ -x "$binary" ]] || { echo "Not installed. Run: scripts/power-helper.sh install" >&2; exit 1; }
    exec "$binary" "$@"
    ;;

*)
    sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'
    exit 2
    ;;
esac
