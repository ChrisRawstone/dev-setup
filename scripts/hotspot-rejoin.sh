#!/bin/zsh
# Gets a closed Mac (agent running in a backpack, Macchiato on) back onto the iPhone Personal Hotspot after
# it falls off. macOS doesn't rejoin by itself, and the iPhone stops advertising the hotspot a few minutes
# after the last device leaves (seen here: gone 2.5 min after the Mac left), so a join by name then fails.
#
# Run every 30 s by launchd (launchd/jobs.json, under com.rawstone.mac-jobs). Does nothing unless the lid
# is closed, the Mac was on the hotspot (172.20.10.x, the iPhone's fixed subnet) in the last 3 h, and the
# internet is gone. Then wakes the hotspot over Bluetooth (hotspot-wake.swift, the Wi-Fi menu's Instant
# Hotspot request) and joins it by name. If that fails it turns Wi-Fi off and on (at most every 5 min).
# Logs each change of network or lid, and every attempt, to ~/Library/Logs/hotspot-rejoin.log.
#
# The name and password are kept off this public repo (both in 1Password "dev-setup – iPhone Personal
# Hotspot Wi-Fi password"):
#   mkdir -p ~/.config/hotspot-rejoin && print -r -- "<iPhone name>" > ~/.config/hotspot-rejoin/ssid
#   security add-generic-password -U -a "$USER" -s hotspot-rejoin -T /usr/bin/security -w   # asks for it
# Without them it only cycles Wi-Fi. Tests: test-hotspot-rejoin.sh.

S=~/.local/state/hotspot-rejoin; mkdir -p $S
WAKE=$S/hotspot-wake SRC=${0:A:h}/hotspot-wake.swift
[[ $WAKE -nt $SRC ]] || swiftc -O $SRC -o $WAKE  # built ahead of need, again whenever the source changes
log() { print -r -- "$(date '+%F %T') $*" }
online() { curl -s -m 5 http://captive.apple.com/hotspot-detect.html | grep -q Success }
hotspot() { [[ $(ipconfig getifaddr en0) == 172.20.10.* ]] }

ip=$(ipconfig getifaddr en0)
lid=$(ioreg -r -k AppleClamshellState -d 1 | grep -o '"AppleClamshellState" = [A-Za-z]*' | awk '{print $3}')
case $ip in 172.20.10.*) net=hotspot;; '') net="no network";; *) net="other network";; esac
now="$net, lid closed: $lid"
[[ $(cat $S/status 2>/dev/null) == $now ]] || { log "$now"; print -r -- $now > $S/status }

if [[ $net == hotspot ]]; then
  touch $S/on-hotspot
  # Apple: "When you're not using the hotspot, your devices automatically disconnect"; keep some traffic going.
  [[ $lid == Yes ]] && online
  exit 0
fi
[[ $lid == Yes && -n $(find $S/on-hotspot -mmin -180 2>/dev/null) ]] || exit 0
online && exit 0

networksetup -getairportpower en0 | grep -q ': On' || { log "Wi-Fi was off, turning it on"; networksetup -setairportpower en0 on; exit 0 }
ssid=$(cat ~/.config/hotspot-rejoin/ssid 2>/dev/null)
pw=$(security find-generic-password -s hotspot-rejoin -w 2>/dev/null)
if [[ -n $ssid && -n $pw ]]; then
  log "waking $ssid: $($WAKE $ssid 2>&1 | tail -1)"
  out=$(networksetup -setairportnetwork en0 "$ssid" "$pw" 2>&1)  # exits 0 even when it fails; prints only then
  log "joining $ssid: ${out:-ok}"
  # DHCP can take several seconds; cutting it short with a Wi-Fi cycle would undo a good join.
  [[ -z $out ]] && for i in {1..20}; do hotspot && { log "back on the hotspot after ${i} s"; exit 0 }; sleep 1; done
fi
# A Wi-Fi cycle restarts macOS's own auto-join; doing it more often would cut that short.
[[ -n $(find $S/cycled -mmin -5 2>/dev/null) ]] && exit 0
touch $S/cycled; log "cycling Wi-Fi"
networksetup -setairportpower en0 off; sleep 2; networksetup -setairportpower en0 on
