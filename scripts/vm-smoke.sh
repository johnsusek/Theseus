#!/bin/zsh
# Installs a Theseus DMG in a throwaway macOS VM cloned from the theseus-base Tart image, the way a new user would, and drives it.
#   scripts/vm-smoke.sh start [DMG]   clone, boot headless, install DMG (default: the latest GitHub release) and launch it
#   scripts/vm-smoke.sh shot NAME     save the VM screen to build/vm-smoke/NAME.png
#   scripts/vm-smoke.sh vnc CMD...    run vncdo commands (move X Y, click 1, type WORD, key enter) against the VM screen
#   scripts/vm-smoke.sh ax ARGS...    run scripts/vmax in the VM: apps, tree, press, action, set, focus, select
#   scripts/vm-smoke.sh ssh CMD...    run a shell command in the VM as admin
#   scripts/vm-smoke.sh stop          stop and delete the VM
# Needs tart, vncdo (uv tool install vncdotool), and a base image with the ~/.ssh/theseus-vm key, Gatekeeper set to
# App Store & Known Developers (the Cirrus Labs vanilla image ships with Gatekeeper off) and Accessibility granted to
# /usr/libexec/sshd-keygen-wrapper, so vmax run over SSH can read and press elements.
set -euo pipefail

root="${0:A:h:h}"
base=theseus-base
vm=theseus-smoke
state="$root/build/vm-smoke"
key="$HOME/.ssh/theseus-vm"

fail() { echo "$1" >&2; exit 1; }

ssh_options=(-i "$key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)

guest() {
  ssh $ssh_options -o BatchMode=yes -o ConnectTimeout=5 "admin@$(tart ip $vm)" "$@"
}

vnc() {
  [[ -f $state/vnc ]] || fail "no VM running; run start first"
  local url=$(<$state/vnc)
  # vnc://:PASSWORD@HOST:PORT
  local password=${${url#vnc://:}%@*}
  local address=${url##*@}
  vncdo --force-caps -s "${address%:*}::${address##*:}" -p "$password" "$@"
}

stop() {
  tart stop $vm >/dev/null 2>&1 || true
  tart delete $vm >/dev/null 2>&1 || true
  rm -f "$state/vnc"
}

start() {
  local dmg=${1:-}
  local downloads="$state/dmg"

  mkdir -p "$state" "$downloads"

  if [[ -z $dmg ]]; then
    rm -f "$downloads"/*.dmg(N)
    gh release download -R johnsusek/Theseus -p 'Theseus-*.dmg' -D "$downloads"
    dmg=("$downloads"/*.dmg)
  else
    cp "$dmg" "$downloads/"
    dmg="$downloads/${dmg:t}"
  fi

  swift build -c release --package-path "$root/scripts/vmax" >/dev/null
  stop
  tart clone $base $vm
  nohup tart run $vm --no-graphics --vnc-experimental > "$state/run.log" 2>&1 &

  for attempt in {1..60}; do
    grep -o 'vnc://[^ ]*' "$state/run.log" > "$state/vnc" 2>/dev/null && break
    sleep 2
  done

  [[ -s $state/vnc ]] || fail "the VM did not start a VNC server; see $state/run.log"

  for attempt in {1..60}; do
    guest true 2>/dev/null && break
    sleep 3
  done

  scp -q $ssh_options "$dmg" "admin@$(tart ip $vm):Downloads/"
  scp -q $ssh_options "$root/scripts/vmax/.build/release/vmax" "admin@$(tart ip $vm):/tmp/vmax"

  # A browser download carries a quarantine flag, so Gatekeeper checks the app on first launch as it would for a real user.
  guest "xattr -w com.apple.quarantine \"0081;\$(printf %x \$(date +%s));Safari;\" ~/Downloads/${dmg:t} \
    && hdiutil attach -quiet -nobrowse -mountpoint /tmp/theseus-dmg ~/Downloads/${dmg:t} \
    && ditto /tmp/theseus-dmg/Theseus.app /Applications/Theseus.app \
    && hdiutil detach -quiet /tmp/theseus-dmg \
    && open /Applications/Theseus.app"

  sleep 8
  vnc capture "$state/launch.png"
  echo "VNC: $(<$state/vnc)"
  echo "screen: $state/launch.png"
}

case ${1:-} in
  start) shift; start "$@" ;;
  shot) [[ -n ${2:-} ]] || fail "usage: vm-smoke.sh shot NAME"; vnc capture "$state/$2.png"; echo "$state/$2.png" ;;
  vnc) shift; vnc "$@" ;;
  # ssh joins its arguments into one command line, so each is quoted to keep names like "System Settings" whole.
  ax) shift; guest /tmp/vmax ${(q)@} ;;
  ssh) shift; guest "$@" ;;
  stop) stop ;;
  *) fail "usage: vm-smoke.sh start [DMG] | shot NAME | vnc CMD... | ax ARGS... | ssh CMD... | stop" ;;
esac
