#!/bin/bash
# Proof for the triggers about the network: the readings beside macOS's own tools, then the
# real app (no window, a throwaway home) with one trigger each, against `pmset -g assertions`.
# It prints no address of this Mac's, and sends nothing anywhere. About 40 seconds.
#   6g-network-triggers.sh <repo>      after: swift build
cd "$1"; out=$(mktemp -d); app=.build/debug/AgentIsland; port=$((20000 + RANDOM % 20000))
trigger() { printf '[{"id":"%s","name":"%s","isOn":true,"rule":{"id":"%s","match":"all","conditions":[{"id":"%s","kind":%s,"isNot":%s}],"groups":[]}}]' "$(uuidgen)" "$1" "$(uuidgen)" "$(uuidgen)" "$2" "${3:-false}" | xxd -p | tr -d '\n'; }
summary() { grep -E '^  (Awake|Letting|Not)' "$h/app.log" | tail -1 | sed 's/^ *//'; }
isheld() { pmset -g assertions | grep "pid $pid(" | grep -q PreventUserIdle; }
begin() { h=$(mktemp -d /tmp/ai.XXXX); mkdir -p "$h/.claude/sessions" "$h/.codex"
  CFFIXED_USER_HOME=$h CODEX_HOME=$h/.codex $app --probe 170 -awakeSessions none -awakeBatteryFloor '<integer>1</integer>' -awakeTriggers "<$(trigger "$1" "$2" "$3")>" > "$h/app.log" 2>&1 & pid=$!
  until [[ -n "$(summary)" ]]; do sleep 0.2; done; sleep 2
  printf '  %-34s app: %-32s macOS: %s\n' "${4:-at first}" "$(summary)" "$(isheld && echo "held awake" || echo "free to sleep")"; }
until_is() { from=$(date +%s); while :; do now=$(isheld && echo held || echo free); [[ $now == "$1" ]] && break; (($(date +%s) - from > 60)) && break; sleep 0.3; done
  took=$(($(date +%s) - from)); sleep 0.5; printf '  %-34s app: %-32s macOS: %s, after %d s\n' "$2" "$(summary)" "$([[ $now == held ]] && echo "held awake" || echo "free to sleep")" $took; }

total() { netstat -ibn | awk '/<Link#/ && $1 ~ /^(en|bridge|ap|awdl|llw|anpi)[0-9]/ {i += $(NF-4); o += $(NF-1)} END {print i + o}'; }
list() { sed -n "s/^$1: //p" "$out/r" | grep -oE '"[^"]+"' | tr -d '"' | sort -u; }; r() { sed -n "s/^$1: //p" "$out/r"; }
a=$(total); t=$(python3 -c 'import time;print(time.time())'); $app --sensors 8 > "$out/r"; b=$(total); rate=$(python3 -c "import time;print(round(($b-$a)/1000/(time.time()-$t),1))")
row() { printf '  %-30s %-20s %s\n' "$1" "$2" "$3"; }
same() { [[ "$1" == "$2" ]] && echo "the same ones" || echo "DIFFERENT"; }
mine=$(list addresses); theirs=$(ifconfig | awk '/inet6? /{print $2}' | sed 's/%.*//' | grep -vE '^(127\.|::1$|fe80:)' | sort -u)
dns=$(list nameServers); dnsmac=$(printf 'show State:/Network/Global/DNS\n' | scutil | sed -n '/ServerAddresses/,/}/s/.* : \([0-9a-f.:]*\)$/\1/p' | sort -u)
echo "# What the app reads, beside macOS's own tools"
row "" "the app" "macOS"
row "Addresses" "$(grep -c . <<<"$mine")" "$(grep -c . <<<"$theirs"), $(same "$mine" "$theirs")   (ifconfig)"
row "DNS servers" "$(grep -c . <<<"$dns")" "$(grep -c . <<<"$dnsmac"), $(same "$dns" "$dnsmac")   (scutil)"
row "VPN connected" "$(r hasVPN)" "$(ifconfig | awk '/^[a-z]/{i=$1} /inet /{print i}' | grep -qE '^(utun|ppp|ipsec)' && echo true || echo false)   (ifconfig: a tunnel with an address)"
row "Traffic, KB/s over 8 s" "$(r traffic | awk '{printf "%.1f", $1}')" "$rate   (netstat -ib)"
row "Open connections" "$(r connections | grep -o localPort | grep -c .)" "$(lsof -nP -iTCP -sTCP:ESTABLISHED 2>/dev/null | awk 'NR>1{print $9}' | sort -u | grep -c .)   (lsof, for this user's programs)"
row "Someone logged in over SSH" "$(r hasRemoteLogin)" "$(who | grep -q '(' && echo true || echo false)   (who)"
row "Wi-Fi name" "$(r wifi)" "not asked for: it needs the user's permission"; echo

port() { echo "# A connection to a port"; python3 -c "import socket,time
s=socket.create_server(('127.0.0.1',$port)); c,_=s.accept(); c.recv(1)" & json="{\"port\":{\"_0\":$port,\"isLocal\":false}}"; begin "Database" "$json" false "only listening"
  python3 -c "import socket,time; c=socket.create_connection(('127.0.0.1',$port)); time.sleep(300)" & client=$!; until_is held "a program connects to it"; kill $client; until_is free "it hangs up"; }
address() { echo "# An address in a range"; any=$(grep -E '^[0-9.]+$' <<<"$mine" | head -1); json="{\"address\":{\"_0\":\"${any%.*}.0/24\"}}"; begin "Office" "$json" false "the range this Mac is in"; kill $pid; begin "Not the office" "$json" true "the same range, turned around"; }
dns() { echo "# A DNS server"; one=$(head -1 <<<"$dns"); begin "Usual DNS" "{\"nameServer\":{\"_0\":\"$one\"}}" false "the one in use"; kill $pid; begin "Other DNS" '{"nameServer":{"_0":"203.0.113.9"}}' false "one that is not"; }
for s in port address dns; do ($s; kill $pid) > "$out/$s" 2>/dev/null & done; wait
cat "$out/port"; echo; cat "$out/address"; echo; cat "$out/dns"
