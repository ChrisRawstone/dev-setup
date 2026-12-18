#!/bin/zsh
# Gets a closed Mac (agent running in a backpack, Macchiato on) back onto the iPhone Personal Hotspot after
# it falls off: macOS often doesn't rejoin a hotspot by itself, or sticks to a captive public Wi-Fi.
#
# Run every 60 s by launchd (launchd/jobs.json, under com.rawstone.mac-jobs). Does nothing unless the lid
# is closed, the Mac was on the hotspot (172.20.10.x, the iPhone's fixed subnet) in the last 3 h, and the
# internet is gone. Then joins the hotspot by name, and if that fails turns Wi-Fi off and on so macOS
# auto-joins (Instant Hotspot is set to join automatically).
#
# The name and password are kept off this public repo (both in 1Password "dev-setup – iPhone Personal
# Hotspot Wi-Fi password"):
#   mkdir -p ~/.config/hotspot-rejoin && print -r -- "<iPhone name>" > ~/.config/hotspot-rejoin/ssid
#   security add-generic-password -U -a "$USER" -s hotspot-rejoin -T /usr/bin/security -w   # asks for it
# Without them it only cycles Wi-Fi.
#
#   hotspot-rejoin.sh --dry-run   # print what it sees and would do, change nothing

STATE=~/.local/state/hotspot-rejoin.last
log() { print -r -- "$(date '+%F %T') $*" }

ip=$(ipconfig getifaddr en0)
lid=$(ioreg -r -k AppleClamshellState -d 1 | grep -o '"AppleClamshellState" = [A-Za-z]*' | awk '{print $3}')
recent=$(find $STATE -mmin -180 2>/dev/null)
if [[ $1 == --dry-run ]]; then
  print "ip=${ip:-none} lid_closed=$lid on_hotspot_last_3h=${recent:+yes} ssid_set=$([[ -s ~/.config/hotspot-rejoin/ssid ]] && echo yes)"
fi

if [[ $ip == 172.20.10.* ]]; then
  [[ $1 == --dry-run ]] || { mkdir -p ${STATE:h}; touch $STATE }
  exit 0
fi
[[ $lid == Yes && -n $recent ]] || exit 0
curl -s -m 5 http://captive.apple.com/hotspot-detect.html | grep -q Success && exit 0
[[ $1 == --dry-run ]] && { print "would rejoin the hotspot"; exit 0 }

ssid=$(cat ~/.config/hotspot-rejoin/ssid 2>/dev/null)
pw=$(security find-generic-password -s hotspot-rejoin -w 2>/dev/null)
if [[ -n $ssid && -n $pw ]]; then
  log "off the hotspot (ip ${ip:-none}), joining $ssid"
  networksetup -setairportnetwork en0 "$ssid" "$pw"  # exits 0 even when it fails, so check the address
  sleep 8
  [[ $(ipconfig getifaddr en0) == 172.20.10.* ]] && { log "back on the hotspot"; exit 0 }
fi
log "cycling Wi-Fi"
networksetup -setairportpower en0 off; sleep 2; networksetup -setairportpower en0 on
