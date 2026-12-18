#!/bin/zsh
# Tests hotspot-rejoin.sh, unmodified, against fake ipconfig/ioreg/curl/security/networksetup/sleep/swiftc
# (the fake swiftc builds a fake hotspot-wake).
# /usr/sbin (the real networksetup, ipconfig, ioreg) is left off PATH, so nothing touches the network.
SCRIPT=${0:A:h}/hotspot-rejoin.sh
T=$(mktemp -d); trap 'rm -rf $T' EXIT
mkdir -p $T/bin
fake() { print -r -- "#!/bin/zsh"$'\n'"$2" > $T/bin/$1; chmod +x $T/bin/$1 }
# ipconfig gives the addresses in $FAKE/ips one per call (the last repeats); "-" is no address.
fake ipconfig 'n=$(( $(cat $FAKE/n 2>/dev/null || echo 0) + 1 )); print $n > $FAKE/n
ip=$(sed -n "${n}p" $FAKE/ips); [[ -z $ip ]] && ip=$(tail -1 $FAKE/ips); [[ $ip == - ]] || print $ip'
fake ioreg 'print "  |   \"AppleClamshellState\" = $(<$FAKE/lid)"'
# curl answers per call from $FAKE/net (e.g. "down up": fails once, then works; the last repeats).
fake curl 'n=$(( $(cat $FAKE/cn 2>/dev/null || echo 0) + 1 )); print $n > $FAKE/cn
r=$(sed -n "${n}p" $FAKE/net); [[ -z $r ]] && r=$(tail -1 $FAKE/net); [[ $r == up ]] && print "<HTML><BODY>Success</BODY></HTML>"'
fake security 'print fakepw'
fake networksetup '[[ $1 == -getairportpower ]] && { print "Wi-Fi Power (en0): ${$(cat $FAKE/power 2>/dev/null):-On}"; exit }
print -r -- "networksetup $*" >> $FAKE/calls; [[ $1 == -setairportnetwork ]] && cat $FAKE/joinout 2>/dev/null'
fake sleep 'print -r -- "sleep $1" >> $FAKE/calls'
# Macchiato on unless $FAKE/idle exists; hc (under the fake HOME) is written per test when AGENT is set.
fake pmset '[[ -e $FAKE/idle ]] || print "pid 1(Macchiato): PreventUserIdleSystemSleep named: \"Macchiato is keeping your Mac awake\""'
fake hotspot-wake 'print -r -- "wake $1" >> $FAKE/calls; print "hotspot on: $1"'
fake swiftc "cp $T/bin/hotspot-wake \$4"

integer pass=0 fail=0
check() { if eval "$2"; then pass+=1; print "ok   $1"; else fail+=1; print "FAIL $1"; sed 's/^/  out: /' $FAKE/out; fi }
# t <name> <ips> <lid> <net> <expected networksetup/sleep/wake calls, ; separated>
# Optional env: SSID (default Virus, '' = no file), JOINOUT (what a join prints), CYCLED=1 (cycled < 5 min ago),
# POWER=Off (Wi-Fi off), LEFT/TRIED=<minutes> (fell back from Wi-Fi / last retried Wi-Fi that long ago),
# PREV=<status of the last run>, IDLE=1 (Macchiato off, no hc), AGENT=<hc status of one claude-code agent>.
age() { touch -t $(date -v-${2}M +%Y%m%d%H%M.%S) $1 }
t() {
  export FAKE=$T/$1; local st=$FAKE/home/.local/state/hotspot-rejoin
  mkdir -p $st $FAKE/home/.config/hotspot-rejoin; : > $FAKE/calls
  print -l -- ${=2} > $FAKE/ips; print $3 > $FAKE/lid; print -l -- ${=4} > $FAKE/net
  [[ ${SSID-Virus} ]] && print -r -- ${SSID-Virus} > $FAKE/home/.config/hotspot-rejoin/ssid
  [[ $JOINOUT ]] && print -r -- $JOINOUT > $FAKE/joinout
  [[ $CYCLED ]] && touch $st/cycled
  [[ $POWER ]] && print $POWER > $FAKE/power
  [[ $IDLE || $AGENT ]] && touch $FAKE/idle
  [[ $AGENT ]] && { mkdir -p $FAKE/home/.local/bin; print -r -- "#!/bin/zsh
print '{\"terminals\":[{\"agent\":\"claude-code\",\"status\":\"$AGENT\"},{\"status\":\"working\"}]}'" > $FAKE/home/.local/bin/hc
    chmod +x $FAKE/home/.local/bin/hc }
  [[ $LEFT ]] && age $st/left-wifi $LEFT; [[ $TRIED ]] && age $st/tried-wifi $TRIED; [[ $PREV ]] && print -r -- $PREV > $st/status
  HOME=$FAKE/home PATH=$T/bin:/usr/bin:/bin /bin/zsh $SCRIPT > $FAKE/out 2>&1
  local want=$5 got=$(paste -sd";" $FAKE/calls)
  check "$1" '[[ $got == "$want" ]] || { print "  want: $want\n  got:  $got"; false }'
}
D="sleep 3;sleep 3"                                 # 3 failed internet checks
WJ="wake Virus;networksetup -setairportnetwork en0 Virus fakepw"
J="networksetup -setairportnetwork en0 Virus fakepw"
F="$WJ;sleep 3;$J;sleep 3;$J"                       # wake, then 3 failed joins
C="networksetup -setairportpower en0 off;sleep 2;networksetup -setairportpower en0 on"
W=$(repeat 20 print -n "sleep 1;")
NF="Could not find network Virus."

t on-hotspot          172.20.10.6 Yes down   ''
t internet-ok         10.0.0.5    Yes up     ''
t internet-ok-lid-open 10.0.0.5   No  up     ''
t one-slow-check      10.0.0.5    Yes "down up" "sleep 3"
t join-works          "- - 172.20.10.6" Yes down "$D;$WJ;sleep 1"
check "join-works logs it" 'grep -q "on the hotspot after 2 s" $FAKE/out && grep -q "waking Virus: hotspot on: Virus" $FAKE/out'
t captive-portal      "192.168.1.9 172.20.10.6" Yes down "$D;$WJ"
t lid-open-falls-back "10.0.0.5 172.20.10.6" No down "$D;$WJ"
JOINOUT=$NF t not-advertising - Yes down "$D;$F;$C"
check "not-advertising logs every try" '[[ $(grep -c "joining Virus (try [123]): $NF" $FAKE/out) == 3 ]]'
JOINOUT=$NF t lid-open-no-cycle - No down "$D;$F"
t joined-no-address   -           Yes down   "$D;$WJ;${W}$C"
JOINOUT=$NF CYCLED=1 t cycled-recently - Yes down "$D;$F"
POWER=Off t wifi-off-lid-closed - Yes down "$D;networksetup -setairportpower en0 on"
POWER=Off t wifi-off-lid-open   - No  down "$D"
SSID= t no-ssid-file  -           Yes down   "$D;$C"
left() { [[ -e $FAKE/home/.local/state/hotspot-rejoin/left-wifi ]] }
# Going back to Wi-Fi.
LEFT=15 t retry-wifi              172.20.10.6 No down "$C"
check "retry-wifi logs it" 'grep -q "trying Wi-Fi again" $FAKE/out'
LEFT=5 t retry-wifi-too-soon      172.20.10.6 No down ''
LEFT=200 t retry-wifi-expired     172.20.10.6 No down ''
LEFT=30 TRIED=5 t retried-recently 172.20.10.6 No down ''
LEFT=30 TRIED=0 t retry-picked-hotspot 172.20.10.6 No down ''
check "retry-picked-hotspot stops retries" '! left'
t fallback-from-wifi              "10.0.0.5 172.20.10.6" No down "$D;$WJ"
check "fallback-from-wifi marks it" 'left'
PREV="other network, lid closed: Yes" t wifi-vanished - Yes down "$D;$WJ;$W$C"
check "wifi-vanished marks it" 'left'
LEFT=30 TRIED=0 t retry-found-no-wifi - Yes down "$D;$WJ;$W$C"
check "retry-found-no-wifi stops retries" '! left && grep -q "no Wi-Fi in range" $FAKE/out'
PREV="hotspot, lid closed: Yes" t dropped-off-hotspot - Yes down "$D;$WJ;$W$C"
check "dropped-off-hotspot does not mark Wi-Fi" '! left'
# Only while something needs the connection.
IDLE=1 t idle-no-fallback          10.0.0.5 Yes down "$D"
AGENT=working t agent-working      "10.0.0.5 172.20.10.6" Yes down "$D;$WJ"
AGENT=blocked t agent-waiting      "10.0.0.5 172.20.10.6" Yes down "$D;$WJ"
AGENT=done t agent-done            10.0.0.5 Yes down "$D"
IDLE=1 LEFT=15 t idle-still-goes-back-to-wifi 172.20.10.6 No down "$C"
# The status line is logged once per change, not every run.
t status-once         10.0.0.5    No  up     ''
HOME=$FAKE/home PATH=$T/bin:/usr/bin:/bin /bin/zsh $SCRIPT > $FAKE/out2 2>&1
check "status logged once" '[[ $(grep -c "other network, lid closed: No" $FAKE/out) == 1 && ! -s $FAKE/out2 ]]'
print "$pass passed, $fail failed"; (( fail == 0 ))
