#!/bin/bash
# Proof for the installer: the real power-helper.sh, with only its paths pointed at a scratch
# folder and the few commands that need root replaced by stand-ins. Nothing is installed.
#   r1-installer.sh <repo>
repo=$(cd "$1" && pwd); w=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$w"' EXIT; mkdir -p "$w/bin" "$w/user"
sed -e "s|/Library/PrivilegedHelperTools|$w/tools|; s|/Library/LaunchDaemons|$w/daemons|; s|/var/db|$w/db|; s|/var/run|$w/run|g" "$repo/scripts/power-helper.sh" > "$w/user/power-helper.sh"
mkdir -p "$w/tools" "$w/daemons"; cp /usr/bin/true "$w/user/helper"; chmod +x "$w/user/power-helper.sh"
# launchctl, chown and install do nothing or only copy; osascript stands in for the password
# dialog, and does whatever $w/meanwhile says while "the question is on screen".
printf '#!/bin/bash\necho "launchctl $1" >> %s/log\n[[ $1 != print ]]\n' "$w" > "$w/bin/launchctl"; printf '#!/bin/bash\n' > "$w/bin/chown"; cp "$w/bin/chown" "$w/bin/pmset"
printf '#!/bin/bash\ncp "${@: -2:1}" "${@: -1}"\n' > "$w/bin/install"
printf '#!/bin/bash\n[[ -f %s/meanwhile ]] && . %s/meanwhile\nshift; AS_ROOT=1 exec "$@"\n' "$w" "$w" > "$w/bin/osascript"
sed -i '' 's/^need_root() {.*/need_root() { [[ -n "$AS_ROOT" ]] || { echo "This step runs as root." >\&2; exit 1; }; }/' "$w/user/power-helper.sh"; cp "$w/user/power-helper.sh" "$w/clean.sh"
# Under sudo, macOS says the user is 0.
mkdir "$w/sudo"; printf '#!/bin/bash\necho 0\n' > "$w/sudo/id"; chmod +x "$w/sudo/id"
chmod +x "$w"/bin/*; export PATH="$w/bin:$PATH" POWER_HELPER="$w/user/helper"
run() { rm -f "$w/tools"/* "$w/log" "$w/ran-as-root"; cp /usr/bin/true "$w/user/helper"; cp "$w/clean.sh" "$w/user/power-helper.sh"; echo "# $1"; "${@:2}" < /dev/null 2>&1 | grep -vE "^ ?(SleepDisabled|No wake)|^$" | sed -E "s|$w/||g; s/^/  says: /; s/line [0-9]+: +[0-9]+ Killed.*/the swapped-in program was run too/"
  echo "  installed: $(ls "$w/tools" | tr '\n' ' ' | sed 's/^$/nothing/')$([[ -e "$w/ran-as-root" ]] && echo " AND ANOTHER PROGRAM'S LINES RAN AS ROOT")"; echo; }
rm -f "$w/meanwhile"; run "Installing it, with nothing in the way" "$w/user/power-helper.sh" install
echo "cp /bin/ls $w/user/helper" > "$w/meanwhile"; run "Another program swaps the helper while the password is asked for" "$w/user/power-helper.sh" install
echo "printf 'touch $w/ran-as-root\n' > $w/user/power-helper.sh" > "$w/meanwhile"; run "Another program changes the script while the password is asked for" "$w/user/power-helper.sh" install
rm -f "$w/meanwhile"; run "Run with sudo, by user 501: it is for user 501" env PATH="$w/sudo:$PATH" SUDO_UID=501 "$w/user/power-helper.sh" install; echo "  the socket belongs to user: $(grep -A1 SockPathOwner "$w/daemons"/*.plist | grep -oE '[0-9]+')"
run "Run by root itself" env PATH="$w/sudo:$PATH" SUDO_UID=0 "$w/user/power-helper.sh" install
