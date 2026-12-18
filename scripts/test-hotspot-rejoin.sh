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
fake curl '[[ $(<$FAKE/net) == up ]] && print "<HTML><BODY>Success</BODY></HTML>"'
fake security 'print fakepw'
fake networksetup '[[ $1 == -getairportpower ]] && { print "Wi-Fi Power (en0): ${$(cat $FAKE/power 2>/dev/null):-On}"; exit }
print -r -- "networksetup $*" >> $FAKE/calls; [[ $1 == -setairportnetwork ]] && cat $FAKE/joinout 2>/dev/null'
fake sleep 'print -r -- "sleep $1" >> $FAKE/calls'
fake hotspot-wake 'print -r -- "wake $1" >> $FAKE/calls; print "hotspot on: $1"'
fake swiftc "cp $T/bin/hotspot-wake \$4"

integer pass=0 fail=0
check() { if eval "$2"; then pass+=1; print "ok   $1"; else fail+=1; print "FAIL $1"; sed 's/^/  out: /' $FAKE/out; fi }
# t <name> <ips> <lid> <net> <on-hotspot: new|old|none> <expected networksetup/sleep calls, ; separated>
# Optional env: SSID (default Virus, '' = no file), JOINOUT (what a join prints), CYCLED=1 (cycled < 5 min ago),
# POWER=Off (Wi-Fi off).
t() {
  export FAKE=$T/$1; local st=$FAKE/home/.local/state/hotspot-rejoin
  mkdir -p $st $FAKE/home/.config/hotspot-rejoin; : > $FAKE/calls
  print -l -- ${=2} > $FAKE/ips; print $3 > $FAKE/lid; print $4 > $FAKE/net
  case $5 in new) touch $st/on-hotspot;; old) touch -t $(date -v-4H +%Y%m%d%H%M) $st/on-hotspot;; esac
  [[ ${SSID-Virus} ]] && print -r -- ${SSID-Virus} > $FAKE/home/.config/hotspot-rejoin/ssid
  [[ $JOINOUT ]] && print -r -- $JOINOUT > $FAKE/joinout
  [[ $CYCLED ]] && touch $st/cycled
  [[ $POWER ]] && print $POWER > $FAKE/power
  HOME=$FAKE/home PATH=$T/bin:/usr/bin:/bin /bin/zsh $SCRIPT > $FAKE/out 2>&1
  local want=$6 got=$(paste -sd";" $FAKE/calls)
  check "$1" '[[ $got == "$want" ]] || { print "  want: $want\n  got:  $got"; false }'
}
J="wake Virus;networksetup -setairportnetwork en0 Virus fakepw"
C="networksetup -setairportpower en0 off;sleep 2;networksetup -setairportpower en0 on"
W=$(repeat 20 print -n "sleep 1;")

t on-hotspot         172.20.10.6 Yes down old  ''
check "on-hotspot marks the time" '[[ -n $(find $FAKE/home/.local/state/hotspot-rejoin/on-hotspot -mmin -1) ]]'
t lid-open           10.0.0.5    No  down new  ''
t not-on-hotspot-3h  10.0.0.5    Yes down old  ''
t never-on-hotspot   -           Yes down none ''
t internet-ok        10.0.0.5    Yes up   new  ''
t join-works         "- - 172.20.10.6" Yes down new "$J;sleep 1"
check "join-works logs it" 'grep -q "back on the hotspot after 2 s" $FAKE/out'
t captive-portal     "192.168.1.9 172.20.10.6" Yes down new "$J"
JOINOUT="Could not find network Virus." t not-advertising - Yes down new "$J;$C"
check "not-advertising logs why" 'grep -q "joining Virus: Could not find network Virus." $FAKE/out && grep -q "waking Virus: hotspot on: Virus" $FAKE/out'
t joined-no-address  -           Yes down new  "$J;${W}$C"
JOINOUT="Could not find network Virus." CYCLED=1 t cycled-recently - Yes down new "$J"
SSID= t no-ssid-file -           Yes down new  "$C"
# The status line is logged once per change, not every run.
HOME=$FAKE/home PATH=$T/bin:/usr/bin:/bin /bin/zsh $SCRIPT > $FAKE/out2 2>&1
check "status logged once" '[[ $(grep -c "no network, lid closed: Yes" $FAKE/out) == 1 && ! -s $FAKE/out2 ]]'
POWER=Off t wifi-off -           Yes down new  "networksetup -setairportpower en0 on"
print "$pass passed, $fail failed"; (( fail == 0 ))
