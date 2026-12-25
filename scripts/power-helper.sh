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
# What runs as root is this text, read before the password is asked for. The file belongs
# to the user, so another program could change it while the question is on screen.
text="$(cat "$script")"

# Runs one of the root steps below: in a terminal through sudo, and otherwise through
# the macOS password dialog.
as_root() {
    if [[ $EUID == 0 ]]; then
        /bin/bash -c "$text" "$script" "$@"
    elif [[ -t 0 ]]; then
        sudo /bin/bash -c "$text" "$script" "$@"
    else
        osascript - /bin/bash -c "$text" "$script" "$@" <<'APPLESCRIPT'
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

checksum() { shasum -a 256 "$1" | cut -d ' ' -f 1; }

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
    # Under sudo, it is for whoever ran that, and not for root.
    user="${SUDO_UID:-$(id -u)}"
    [[ "$user" != 0 ]] || { echo "Run this as the user the helper is for, not as root." >&2; exit 1; }
    as_root root-install "$source" "$user" "$(checksum "$source")"
    # launchd has it listening a moment after it was told to.
    for _ in {1..50}; do
        "$binary" status >/dev/null 2>&1 && break
        sleep 0.1
    done
    "$binary" status
    ;;

uninstall)
    as_root root-uninstall
    ;;

root-install)
    need_root
    source="$2" user="$3" sum="$4"
    [[ -f "$source" && "$user" =~ ^[1-9][0-9]*$ ]] || { echo "Nothing to install." >&2; exit 1; }
    mkdir -p "$(dirname "$binary")"
    # The copy is checked, not the original, which could still change after that.
    install -o root -g wheel -m 700 "$source" "$binary.new"
    if [[ "$(checksum "$binary.new")" != "$sum" ]]; then
        rm -f "$binary.new"
        echo "The helper changed while the password was asked for, so it was not installed." >&2
        exit 1
    fi
    stop_helper
    chmod 755 "$binary.new"
    mv -f "$binary.new" "$binary"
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
