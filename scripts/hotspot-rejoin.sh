#!/bin/zsh
# Falls back to the iPhone Personal Hotspot whenever Wi-Fi has no internet, e.g. a closed Mac running an
# agent in a backpack (Macchiato on) that drops off the hotspot. macOS doesn't do this by itself, and the
# iPhone stops advertising the hotspot a few minutes after the last device leaves (seen here: gone 2.5 min
# after the Mac left), so a plain join by name then fails. macOS doesn't reliably move back to a saved Wi-Fi
# network either (once after 40 s, once not within 3 min), so this script does that too.
#
# Run every 30 s by launchd (launchd/jobs.json, under com.rawstone.mac-jobs). Only acts while something needs
# the connection: an agent working or waiting for you in Herdr (hc ls), or Macchiato's Keep Awake on. Then,
# when captive.apple.com fails 3 times in a row, it wakes the hotspot over Bluetooth (hotspot-wake.swift, the Wi-Fi menu's Instant Hotspot
# request) and joins it by name, up to 3 tries. With the lid closed it also turns Wi-Fi back on if it is off,
# and turns Wi-Fi off and on (at most every 5 min) when the join fails; with the lid open it leaves both to
# the user. After falling back from a Wi-Fi network that had no internet or vanished (a router restart), it
# tries Wi-Fi again every 10 min for 3 h: a Wi-Fi cycle, so macOS picks its saved network. If that still has no
# internet the next run falls back again; if macOS finds no Wi-Fi at all (you walked off), the retries stop.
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
busy() {
  pmset -g assertions | grep -q 'Macchiato is keeping your Mac awake' ||
    ~/.local/bin/hc ls --json 2>/dev/null | /usr/bin/python3 -c 'import json,sys; sys.exit(not any(
      t.get("agent") and t.get("status") in ("working", "blocked") for t in json.load(sys.stdin)["terminals"]))'
}

ip=$(ipconfig getifaddr en0)
lid=$(ioreg -r -k AppleClamshellState -d 1 | grep -o '"AppleClamshellState" = [A-Za-z]*' | awk '{print $3}')
case $ip in 172.20.10.*) net=hotspot;; '') net="no network";; *) net="other network";; esac
now="$net, lid closed: $lid" prev=$(cat $S/status 2>/dev/null)
retried=$(find $S/tried-wifi -mmin -1 2>/dev/null)  # a Wi-Fi retry in the last minute
[[ $prev == $now ]] || { log "$now"; print -r -- $now > $S/status }

if [[ $net == hotspot ]]; then
  # Apple: "When you're not using the hotspot, your devices automatically disconnect"; keep some traffic going.
  busy && online
  [[ -n $retried && -e $S/left-wifi ]] && { rm $S/left-wifi; log "macOS picked the hotspot: no Wi-Fi to go back to" }
  if [[ -n $(find $S/left-wifi -mmin +10 -mmin -180 2>/dev/null) && -z $(find $S/tried-wifi -mmin -10 2>/dev/null) ]]; then
    touch $S/tried-wifi; log "trying Wi-Fi again"
    networksetup -setairportpower en0 off; sleep 2; networksetup -setairportpower en0 on
  fi
  exit 0
fi
for i in 1 2 3; do online && exit 0; (( i < 3 )) && sleep 3; done  # one slow answer is no reason to switch
busy || exit 0  # nothing needs the connection: leave the network alone

if ! networksetup -getairportpower en0 | grep -q ': On'; then
  [[ $lid == Yes ]] && { log "Wi-Fi was off, turning it on"; networksetup -setairportpower en0 on }
  exit 0  # with the lid open, Wi-Fi off is the user's choice
fi
ssid=$(cat ~/.config/hotspot-rejoin/ssid 2>/dev/null)
pw=$(security find-generic-password -s hotspot-rejoin -w 2>/dev/null)
if [[ $net == "other network" || $prev == "other network"* ]]; then touch $S/left-wifi  # try it again later
elif [[ -n $retried && -e $S/left-wifi ]]; then rm $S/left-wifi; log "no Wi-Fi in range: staying on the hotspot"; fi
if [[ -n $ssid && -n $pw ]]; then
  log "no internet on $net; waking $ssid: $($WAKE $ssid 2>&1 | tail -1)"
  for try in 1 2 3; do  # the iPhone can take a few seconds to advertise after the wake
    out=$(networksetup -setairportnetwork en0 "$ssid" "$pw" 2>&1)  # exits 0 even when it fails; prints only then
    log "joining $ssid (try $try): ${out:-ok}"
    [[ -z $out ]] && break
    (( try < 3 )) && sleep 3
  done
  # DHCP can take several seconds; cutting it short with a Wi-Fi cycle would undo a good join.
  [[ -z $out ]] && for i in {1..20}; do hotspot && { log "on the hotspot after ${i} s"; exit 0 }; sleep 1; done
fi
# A Wi-Fi cycle restarts macOS's own auto-join; doing it more often would cut that short. With the lid open the
# user may be busy on that Wi-Fi (a login page, say), so it is left to them.
[[ $lid == Yes ]] || exit 0
[[ -n $(find $S/cycled -mmin -5 2>/dev/null) ]] && exit 0
touch $S/cycled; log "cycling Wi-Fi"
networksetup -setairportpower en0 off; sleep 2; networksetup -setairportpower en0 on
