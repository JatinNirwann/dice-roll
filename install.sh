#!/usr/bin/env bash
#
# USB Wi-Fi Print Server - single-file installer for Raspberry Pi OS / Debian / Ubuntu.
#
#   sudo bash install.sh [--office] [--port 9080] [--reset-printer]
#
# This one file is everything, including the web app (see write_app at the bottom).
# Copy it to the Raspberry Pi, run it, and it:
#   1. installs CUPS, printer drivers and the Python web stack
#   2. finds the USB printer and creates a CUPS queue for it
#   3. shares that printer on your local network, so any PC / phone on the same Wi-Fi can
#      print to it directly (IPP / AirPrint)
#   4. installs a web page as a service that starts on boot: upload a file to print it, or
#      scan pages (if the printer is also a scanner) and save them as JPG or PDF
#
# Safe to re-run: it updates the app and only creates the printer queue if missing.

set -euo pipefail

APP=usb-wifi-print
VERSION=2026-10-22
INSTALL_DIR=/opt/$APP
STATE_DIR=/var/lib/$APP
SERVICE_USER=usbprint
SCANNER_RULE=/etc/udev/rules.d/70-$APP-scanner.rules
QUEUE=USB_Printer
PORT=9080
OFFICE=0
RESET_PRINTER=0

# Canon's own Linux driver (UFR II / UFRII LT), for Canon lasers no open-source driver supports,
# such as the i-SENSYS / imageCLASS MF3010. Downloaded from Canon only when such a printer is
# found, and pinned by checksum so a changed or tampered file is never installed.
CANON_UFR2_URL=https://gdlp01.c-wss.com/gds/0/0100009240/42/linux-UFRII-drv-v640-m17n-06.tar.gz
CANON_UFR2_SHA256=edaf67d18c98f7e6e06defa33d7f35bd80c7312be64dd21a7a676a65d769f964
CANON_UFR2_PAGE=https://asia.canon/en/support/0100924010

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[33m    ! %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[31mError: %s\033[0m\n' "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: sudo bash install.sh [options]

  --office          also install LibreOffice so Word/Excel/PowerPoint files can be
                    printed (large download, slow on a Raspberry Pi)
  --port N          port for the web page (default $PORT)
  --reset-printer   delete the existing '$QUEUE' queue and detect the printer again
  -h, --help        show this help
EOF
}

# ---------------------------------------------------------------- 1. packages
install_packages() {
  say "Installing packages (CUPS, printer drivers, web server)  [installer $VERSION]"
  export DEBIAN_FRONTEND=noninteractive
  # An earlier install that was cut off (closed SSH session, power loss, Ctrl-C) blocks every
  # new one with "dpkg was interrupted". Finish it first; this does nothing if nothing is pending.
  dpkg --force-confdef --force-confold --configure -a ||
    die "could not finish an earlier, interrupted package install. Run 'sudo dpkg --configure -a' and check its errors."
  # A broken third-party repository (paywalled, expired key, offline) makes `apt-get update`
  # fail even when the distribution's own lists, which have everything this needs, updated fine.
  if ! apt-get update; then
    warn "apt-get update reported errors (see above), usually from a third-party repository."
    warn "Continuing: everything this installs comes from your distribution's own repositories."
  fi

  # Required: the install stops if any of these cannot be installed.
  apt_install cups cups-filters ghostscript curl python3 python3-flask python3-waitress ||
    die "could not install the required packages (see the apt errors above)"

  # Nice to have:
  #   printer-driver-all  - drivers for HP, Epson, Brother, Samsung, Canon (Gutenprint), ...
  #   ipp-usb             - driverless printing for modern USB printers
  #   cups-ipp-utils      - IPP tools used by CUPS' driverless support
  #   avahi-daemon        - announces the shared printer so phones/PCs find it, and http://<hostname>.local
  local failed=0
  install_optional printer-driver-all ipp-usb cups-ipp-utils avahi-daemon || failed=1

  # Scanning, also optional:
  #   sane-utils    - scanimage and the SANE drivers for most USB scanners (Canon, Epson, ...)
  #   sane-airscan  - driverless scanning for modern scanners (including most HP all-in-ones)
  #   python3-pil   - turns scans into JPG / PDF
  if ! install_optional --no-install-recommends sane-utils sane-airscan python3-pil; then
    failed=1
    warn "Scanning may not work without the packages above."
  fi
  if (( failed )); then missing_updates_hint; fi

  if (( OFFICE )); then
    say "Installing LibreOffice (this takes a while)"
    apt_install --no-install-recommends libreoffice-writer libreoffice-calc libreoffice-impress
    apt_install fonts-liberation || true
  fi
}

# apt-get install that never stops to ask a question: when an updated package ships a new
# version of a config file you (or this script) changed, keep yours.
apt_install() {
  apt-get install -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
}

# Ubuntu and Debian expect their "<release>-updates" package section. If it is missing from the
# package sources while the installed system already has libraries from it, apt cannot install
# packages that need those libraries ("unmet dependencies ... but ... is to be installed").
missing_updates_hint() {
  local codename
  codename=$( (. /etc/os-release && echo "${VERSION_CODENAME:-}") 2>/dev/null )
  [[ -n $codename ]] || return 0
  apt-cache policy 2>/dev/null | grep -q " $codename-updates/" && return 0
  warn "Your package sources do not include '$codename-updates', which this system's installed"
  warn "libraries come from, so apt cannot install the packages above. Add '$codename-updates' to"
  warn "your sources, run 'sudo apt update', then run this script again (see README.md, Troubleshooting)."
}

# Installs optional packages one at a time, so one that cannot be installed (for example a
# version mismatch in your package sources) does not take the others down with it. Packages
# this distribution does not have are skipped. Returns 1 if any failed.
install_optional() {  # install_optional [--no-install-recommends] pkg...
  local opts=() pkg failed=()
  if [[ ${1:-} == --no-install-recommends ]]; then opts=("$1"); shift; fi
  for pkg in "$@"; do
    if ! apt-cache show "$pkg" >/dev/null 2>&1; then
      warn "package $pkg is not available here, skipping"
    elif ! apt_install ${opts[@]+"${opts[@]}"} "$pkg"; then
      failed+=("$pkg")
    fi
  done
  (( ${#failed[@]} == 0 )) || { warn "Could not install: ${failed[*]} (see the apt errors above)"; return 1; }
}

# ------------------------------------------------------------------ 2. CUPS
start_cups() {
  say "Starting CUPS"
  systemctl enable --now cups
  # cups-browsed auto-discovers network printers and listens on the network; this
  # box only needs its own USB printer, so keep it off.
  systemctl disable --now cups-browsed 2>/dev/null || true
  wait_for_cups
}

wait_for_cups() {
  local _
  # check the text: `lpstat -r` exits 0 even when it says "scheduler is not running"
  for _ in $(seq 1 20); do LC_ALL=C lpstat -r 2>/dev/null | grep -qx "scheduler is running" && return 0; sleep 1; done
  die "CUPS did not start - check: systemctl status cups"
}

# Prints "uri US device-id US make-and-model" (US = \x1f) for each USB printer CUPS can see.
# Not tabs: `read` merges repeated tabs, which would shift an empty device-id.
usb_devices() {
  lpinfo -l -v --include-schemes usb 2>/dev/null | awk '
    function flush() { if (uri ~ /^usb:\/\//) printf "%s\037%s\037%s\n", uri, did, mm; uri = did = mm = "" }
    /^Device:/                  { flush(); sub(/^Device: uri = /, ""); uri = $0 }
    /^[ \t]+make-and-model = /  { sub(/^[ \t]+make-and-model = /, ""); mm = $0 }
    /^[ \t]+device-id = /       { sub(/^[ \t]+device-id = /, ""); did = $0 }
    END { flush() }'
}

# ipp-usb exposes IPP-over-USB printers on loopback ports starting at 60000.
ippusb_uris() {
  local port
  for port in $(seq 60000 60009); do
    if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
      printf 'ipp://127.0.0.1:%s/ipp/print\n' "$port"
    fi
  done
}

# Find the driver (PPD) for a printer by matching its manufacturer/model against the
# full driver list (`lpinfo -m` cannot filter reliably). Exact matches only: a wrong
# driver prints garbage, so printing nothing and saying so is better than guessing.
# Prints the PPD name, or nothing. Among matches, prefers ones that need no proprietary plugin.
pick_driver() {  # pick_driver <device-id> <make-and-model>
  # shellcheck disable=SC2016  # awk program, not shell
  lpinfo -l -m 2>/dev/null | awk -v did="$1" -v mm="$2" '
    function norm(s) {  # lowercase, alphanumerics only, no trailing "series"
      s = tolower(s); gsub(/hewlett-packard/, "hp", s); gsub(/[^a-z0-9]/, "", s); sub(/series$/, "", s); return s
    }
    function field(id, key,   n, parts, i) {
      n = split(id, parts, ";")
      for (i = 1; i <= n; i++) if (index(parts[i], key ":") == 1) return substr(parts[i], length(key) + 2)
      return ""
    }
    function model(id, mfg,   m) {  # normalized MDL without a leading manufacturer name
      m = norm(field(id, "MDL")); if (m == "") m = norm(field(id, "MODEL"))
      if (mfg != "" && substr(m, 1, length(mfg)) == mfg) m = substr(m, length(mfg) + 1)
      return m
    }
    function mfgname(id,   m) { m = norm(field(id, "MFG")); return m != "" ? m : norm(field(id, "MANUFACTURER")) }
    function flush(   rm, rd, name, text, tier, score) {
      if (rname == "") return
      rm = mfgname(rdid); rd = model(rdid, rm)
      tier = 0
      if (pd != "" && rd == pd && (pm == "" || rm == "" || rm == pm)) tier = 2
      else {
        text = rmm; sub(/,.*/, "", text); sub(/ Foomatic\/.*/, "", text); sub(/ - .*/, "", text); sub(/ \(recommended\)/, "", text)
        if (pmm != "" && norm(text) == pmm) tier = 1
      }
      if (tier) {
        score = tier * 100 + (rmm ~ /proprietary/ ? 0 : 10) + (rmm ~ /recommended/ ? 5 : 0)
        if (score > best) { best = score; bestname = rname }
      }
      rname = rmm = rdid = ""
    }
    BEGIN { pm = mfgname(did); pd = model(did, pm); pmm = norm(mm); best = 0 }
    /^Model:/                   { flush(); sub(/^Model:[ \t]+name = /, ""); rname = $0 }
    /^[ \t]+make-and-model = /  { sub(/^[ \t]+make-and-model = /, ""); rmm = $0 }
    /^[ \t]+device-id = /       { sub(/^[ \t]+device-id = /, ""); rdid = $0 }
    END { flush(); if (bestname != "") print bestname }'
}

is_canon() {  # is_canon <device-id> <make-and-model>
  [[ ${1,,} == *mfg:canon* || ${2,,} == canon* ]]
}

canon_driver_installed() {
  dpkg-query -W -f='${Status}\n' 'cnrdrvcups-ufr2-*' 2>/dev/null | grep -q "install ok installed"
}

# Downloads Canon's UFR II driver from Canon and installs the package for this machine.
# Returns non-zero, after saying why, if it cannot.
install_canon_driver() {
  local arch dir tmp ok=0
  arch=$(dpkg --print-architecture)
  case $arch in
    arm64) dir=ARM64 ;;
    amd64) dir=x64 ;;
    *) warn "Canon's Linux driver only exists for 64-bit systems (arm64, amd64); this one is $arch."
       warn "On a Raspberry Pi, install the 64-bit version of Raspberry Pi OS."
       return 1 ;;
  esac
  info "Canon printers need Canon's own driver. Downloading it from Canon (about 50 MB)..."
  tmp=$(mktemp -d)
  chmod 755 "$tmp"   # apt reads the .deb as its unprivileged _apt user
  if ! curl -fsSL --retry 3 --connect-timeout 20 -o "$tmp/ufr2.tar.gz" "$CANON_UFR2_URL"; then
    warn "Could not download Canon's driver from $CANON_UFR2_URL"
  elif ! sha256sum -c --quiet <<<"$CANON_UFR2_SHA256  $tmp/ufr2.tar.gz" >/dev/null 2>&1; then
    warn "Canon's download does not match the expected checksum, so it was not installed."
  elif ! tar -xzf "$tmp/ufr2.tar.gz" -C "$tmp" --wildcards "*/$dir/Debian/*.deb"; then
    warn "Could not unpack Canon's driver."
  elif ! apt_install "$(find "$tmp" -path "*/$dir/Debian/*.deb" -print -quit)"; then
    warn "Could not install Canon's driver (see the apt errors above)."
  else
    ok=1
  fi
  rm -rf "$tmp"
  if (( ! ok )); then
    info "You can download it yourself from $CANON_UFR2_PAGE, install it, then re-run this script."
    return 1
  fi
  wait_for_cups   # the driver package restarts CUPS
  info "Installed Canon's driver."
}

# Prints what the printer reported and which installed drivers mention it, so a failed run's
# output is enough to see why. explain_no_driver <device-id> <make-and-model>
explain_no_driver() {
  local model line hits
  model=$(sed -n 's/.*MDL:\([^;]*\).*/\1/p' <<<"$1"); model=${model:-${2##* }}
  info "  Printer reports: ${1:-<no device id>}  /  ${2:-<no name>}"
  info "  System:          $(dpkg --print-architecture)"
  if is_canon "$1" "$2"; then
    line=$(dpkg-query -W -f='${Status} ${Package} ${Version}\n' 'cnrdrvcups-ufr2-*' 2>/dev/null |
           awk '/^install ok installed/ { print $4, $5; exit }')
    info "  Canon driver:    ${line:-not installed}"
  fi
  hits=$(lpinfo -m 2>/dev/null | grep -iF -- "$model" | head -n 5 || true)
  info "  Installed drivers mentioning '$model':"
  while IFS= read -r line; do info "    $line"; done <<<"${hits:-(none)}"
}

add_queue() {  # add_queue <uri> <lpadmin driver args...>
  local uri=$1 err; shift
  # retry-job: keep jobs and retry when the printer is off/unplugged instead of stopping the queue.
  if err=$(lpadmin -p "$QUEUE" -E -v "$uri" "$@" \
             -o printer-is-shared=true -o printer-error-policy=retry-job 2>&1); then
    lpadmin -d "$QUEUE"
    return 0
  fi
  info "  $(grep -vi deprecated <<<"$err" | tail -n 1)"
  lpadmin -x "$QUEUE" 2>/dev/null || true  # a failed lpadmin can leave a half-made queue behind
  return 1
}

setup_printer() {
  say "Setting up the USB printer"
  if lpstat -p "$QUEUE" >/dev/null 2>&1; then
    if (( RESET_PRINTER )); then
      lpadmin -x "$QUEUE"
    else
      info "Queue '$QUEUE' already exists (re-run with --reset-printer to detect it again)."
      return 0
    fi
  fi

  # Printer was already plugged in before ipp-usb existed: replay the "add" event of USB printers
  # (class 07/01) so ipp-usb's udev rule fires. Other USB devices are left alone.
  command -v udevadm >/dev/null && {
    udevadm control --reload-rules 2>/dev/null || true
    udevadm trigger --action=add --subsystem-match=usb --property-match='ID_USB_INTERFACES=*:0701*' 2>/dev/null || true
  }

  info "Looking for a USB printer (make sure it is plugged in and switched on)..."
  local _ uris devices
  for _ in $(seq 1 15); do
    uris=$(ippusb_uris); devices=$(usb_devices)
    [[ -n $uris || -n $devices ]] && break
    sleep 1
  done

  local uri
  while IFS= read -r uri; do
    [[ -n $uri ]] || continue
    if add_queue "$uri" -m everywhere; then
      info "Added '$QUEUE' using driverless printing ($uri)"
      return 0
    fi
  done <<<"$uris"

  local did mm ppd
  while IFS=$'\x1f' read -r uri did mm; do
    [[ -n $uri ]] || continue
    info "Found: ${mm:-$uri}"
    ppd=$(pick_driver "$did" "$mm")
    if [[ -z $ppd ]] && is_canon "$did" "$mm" && ! canon_driver_installed && install_canon_driver; then
      for _ in 1 2 3; do  # CUPS has just been restarted by the driver package
        ppd=$(pick_driver "$did" "$mm")
        [[ -n $ppd ]] && break
        sleep 2
      done
    fi
    if [[ -z $ppd ]]; then
      warn "No driver found for '${mm:-$uri}'. See 'Troubleshooting' in README.md."
      explain_no_driver "$did" "$mm"
      continue
    fi
    if add_queue "$uri" -m "$ppd"; then
      info "Added '$QUEUE' using driver $ppd"
      return 0
    fi
    warn "Could not create the queue with driver $ppd"
  done <<<"$devices"

  warn "No USB printer was set up. Plug it in, switch it on, then run: sudo bash install.sh"
  return 1
}

# ------------------------------------------------------------------ 3. LAN sharing
# Makes CUPS listen on the network and advertise the printer over mDNS/DNS-SD (this is what
# iPhones, Android, macOS, Windows 10+ and Linux look for). CUPS only accepts connections from
# the local subnet ("@LOCAL"), only allows printing, and keeps administration local to this machine.
share_printer() {
  say "Sharing the printer on your network"
  systemctl enable --now avahi-daemon 2>/dev/null ||
    warn "avahi-daemon is not running: devices will not find the printer by themselves (they can still add it by address)"
  local have_queue=0 shared=0 _
  lpstat -p "$QUEUE" >/dev/null 2>&1 && have_queue=1   # check now: CUPS restarts below
  cupsctl --share-printers
  # CUPS restarts itself to apply that, a moment after cupsctl returns. Let it go down first,
  # then retry: a command sent mid-restart fails.
  sleep 2
  wait_for_cups
  if (( have_queue )); then
    for _ in $(seq 1 10); do
      if lpadmin -p "$QUEUE" -o printer-is-shared=true 2>/dev/null; then shared=1; break; fi
      sleep 1
    done
    if (( shared )); then
      info "'$QUEUE' is shared: anyone on your local network can print to it"
    else
      warn "Could not mark '$QUEUE' as shared. Run: sudo lpadmin -p $QUEUE -o printer-is-shared=true"
    fi
  else
    info "Sharing is on; '$QUEUE' will be shared as soon as the printer is set up"
  fi
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow 631/tcp >/dev/null && ufw allow 5353/udp >/dev/null && info "Opened ports 631/tcp and 5353/udp in ufw"
  fi
}

# True if something is already listening on the port (an exclusive bind attempt fails).
port_in_use() {  # port_in_use <port>
  command -v python3 >/dev/null || return 1
  python3 - "$1" <<'PY'
import socket, sys
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)  # a closed connection in TIME_WAIT is not "in use"
try:
    s.bind(("0.0.0.0", int(sys.argv[1])))
except OSError:
    sys.exit(0)
sys.exit(1)
PY
}

# ------------------------------------------------------------------ 4. web app
install_app() {
  say "Installing the web app"
  id -u "$SERVICE_USER" >/dev/null 2>&1 ||
    useradd --system --user-group --home-dir "$STATE_DIR" --create-home --shell /usr/sbin/nologin "$SERVICE_USER"
  # SANE lets the "scanner" group open supported USB scanners
  getent group scanner >/dev/null || groupadd --system scanner
  usermod -aG scanner "$SERVICE_USER"

  write_app

  cat >"/etc/systemd/system/$APP.service" <<EOF
[Unit]
Description=USB Wi-Fi print server
After=network.target cups.service
Wants=cups.service

[Service]
User=$SERVICE_USER
Environment=PORT=$PORT PRINTER_NAME=$QUEUE
ExecStart=/usr/bin/python3 $INSTALL_DIR/app.py
Restart=on-failure
RestartSec=3
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable "$APP" >/dev/null 2>&1
  systemctl restart "$APP"

  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow "$PORT/tcp" >/dev/null && info "Opened port $PORT in ufw"
  fi
}

# The address other devices should use: the source address of the default route.
# (`hostname -I` may list a Docker, Tailscale or VPN address first.)
lan_ip() {
  local ip=""
  command -v ip >/dev/null &&
    ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit }}')
  [[ -n $ip ]] || ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  printf '%s' "$ip"
}

wait_for_web() {
  local _
  for _ in $(seq 1 20); do
    python3 -c 'import sys, urllib.request; urllib.request.urlopen("http://127.0.0.1:%s/api/status" % sys.argv[1], timeout=3)' \
      "$PORT" 2>/dev/null && return 0
    sleep 1
  done
  return 1
}

# ------------------------------------------------------------------ run it
main() {
  local args=("$@")  # kept for the sudo re-exec below; the parser consumes $@
  while [[ $# -gt 0 ]]; do
    case $1 in
      --office) OFFICE=1 ;;
      --reset-printer) RESET_PRINTER=1 ;;
      --port) [[ $# -ge 2 ]] || die "--port needs a value"; PORT=$2; shift ;;
      -h|--help) usage; exit 0 ;;
      *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
  done

  if ! [[ $PORT =~ ^[0-9]+$ ]] || (( PORT < 1 || PORT > 65535 )); then die "invalid port: $PORT"; fi
  if [[ $EUID -ne 0 ]]; then
    if [[ ! -f $0 ]] || ! command -v sudo >/dev/null; then die "run this as root: sudo bash install.sh"; fi
    exec sudo bash "$0" ${args[@]+"${args[@]}"}
  fi
  command -v apt-get >/dev/null || die "this installer needs a Debian-based system (Raspberry Pi OS, Debian, Ubuntu)"

  # Fail early (before the long downloads) if the web port is taken. Our own service from an
  # earlier run is stopped first so a re-run does not trip over itself.
  systemctl stop "$APP" 2>/dev/null || true
  if port_in_use "$PORT"; then
    die "port $PORT is already used by another program. Pick a free one: sudo bash install.sh --port 9100"
  fi

  install_packages
  start_cups
  printer_ok=1; setup_printer || printer_ok=0
  share_printer
  install_app
  setup_scanner

  say "Done"
  local ip host
  ip=$(lan_ip); host="$(hostname).local"
  if wait_for_web; then
    info "Upload & print page - open from any PC or phone on your network:"
    [[ -n $ip ]] && info "    http://$ip:$PORT"
    info "    http://$host:$PORT"
  else
    warn "The web app did not respond. Check: journalctl -u $APP -n 50"
  fi
  info ""
  info "Or add it as a normal network printer on your devices (phones usually find it by themselves):"
  info "    Mac / Linux / Android:  ipp://${ip:-$host}:631/printers/$QUEUE"
  info "    Windows:                http://${ip:-$host}:631/printers/$QUEUE"
  (( printer_ok )) || warn "No printer is set up yet, so printing will not work until it is (see above)."
}

# ------------------------------------------------------------------ 5. scanning
# Lets the "scanner" group open supported USB scanners when they are plugged in, re-announces
# the USB devices already plugged in so that happens now without replugging, then checks the
# scanner as the web app's user sees it.
setup_scanner() {
  say "Setting up scanning"
  if ! command -v scanimage >/dev/null; then
    warn "Scanning is not installed, so the web page will not offer it."
    return 0
  fi
  # SANE's own rule grants the access with setfacl, which needs the "acl" package; this rule
  # does the same with plain group ownership, so it works without it.
  cat >"$SCANNER_RULE" <<'EOF'
# Written by usb-wifi-print's install.sh: the "scanner" group (the web app) may open USB scanners
# that SANE supports. Remove this file to undo.
ACTION!="remove", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ENV{libsane_matched}=="yes", GROUP="scanner", MODE="0664"
EOF
  if command -v udevadm >/dev/null; then
    udevadm control --reload-rules 2>/dev/null || true
    udevadm trigger --action=change --subsystem-match=usb --property-match=DEVTYPE=usb_device 2>/dev/null || true
    udevadm settle --timeout=15 2>/dev/null || true
  fi
  info "Looking for scanners (takes a few seconds)..."
  local found line
  found=$(timeout 120 runuser -u "$SERVICE_USER" -- scanimage -f '%v %m  (%d)%n' 2>/dev/null || true)
  if [[ -n $found ]]; then
    while IFS= read -r line; do info "Found scanner: $line"; done <<<"$found"
  elif [[ -n $(timeout 120 scanimage -f '%d%n' 2>/dev/null || true) ]]; then
    warn "A scanner is connected, but the web app is not allowed to use it."
    warn "Unplug the printer's USB cable, plug it back in, and re-run this script."
  else
    info "No scanner found. That is fine if your printer cannot scan; otherwise check it is switched on."
  fi
}

# ------------------------------------------------------------------ the web app itself
# Written to $INSTALL_DIR on every run. To change the app, edit the text between the markers.
write_app() {
  install -d -m 755 "$INSTALL_DIR"
  cat >"$INSTALL_DIR/app.py" <<'__APP_PY__'
#!/usr/bin/env python3
"""USB Wi-Fi print server.

Open the page from any device on the LAN, pick a file, and it is printed on the
USB printer attached to this machine. Printing itself is done by CUPS (`lp`);
this app is only the upload form and a status view. If the machine has a scanner
(SANE's `scanimage`), the page can also scan pages and save them as JPG or PDF.
"""
import io
import os
import re
import secrets
import shutil
import subprocess
import tempfile
import threading
import time
from collections import deque

from flask import Flask, jsonify, request, send_file, send_from_directory
from werkzeug.utils import secure_filename

try:
    from PIL import Image
except ImportError:  # scanning needs Pillow; printing does not
    Image = None

HERE = os.path.dirname(os.path.abspath(__file__))
PORT = int(os.environ.get("PORT", "9080"))
PRINTER_NAME = os.environ.get("PRINTER_NAME", "USB_Printer")
MAX_UPLOAD_MB = int(os.environ.get("MAX_UPLOAD_MB", "100"))

# Formats CUPS can print on its own (pdf, postscript, plain text, common images).
DIRECT_TYPES = {"pdf", "ps", "txt", "png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff"}
# Formats converted to PDF with LibreOffice first (only if it is installed).
OFFICE_TYPES = {"doc", "docx", "odt", "rtf", "xls", "xlsx", "ods", "ppt", "pptx", "odp"}
SOFFICE = shutil.which("soffice") or shutil.which("libreoffice")
ALLOWED_TYPES = DIRECT_TYPES | (OFFICE_TYPES if SOFFICE else set())

PAGES_RE = re.compile(r"^\d+(-\d+)?(,\d+(-\d+)?)*$")
SIDES = {
    "one": "one-sided",
    "long": "two-sided-long-edge",
    "short": "two-sided-short-edge",
}

# Plain-English versions of the CUPS printer-state-reasons worth telling people about.
ALERTS = {
    "offline": "Printer is offline or switched off",
    "media-empty": "Out of paper",
    "media-needed": "Out of paper",
    "media-jam": "Paper jam",
    "toner-empty": "Out of toner",
    "marker-supply-empty": "Out of ink/toner",
    "cover-open": "Cover is open",
    "door-open": "Door is open",
}

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = (MAX_UPLOAD_MB + 1) * 1024 * 1024

recent_jobs = deque(maxlen=15)  # newest first: {id, name, copies, time}
office_lock = threading.Lock()  # LibreOffice does not like concurrent runs


def run(cmd, timeout=30, **kwargs):
    env = {**os.environ, "LC_ALL": "C"}  # CUPS tools print English only with LC_ALL=C
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env, **kwargs)


def get_printers():
    """Return {name: {state, detail}} for every CUPS queue, or {} if CUPS is unavailable."""
    try:
        out = run(["lpstat", "-l", "-p"]).stdout
    except (OSError, subprocess.SubprocessError):
        return {}
    printers, current, expect_reason = {}, None, False
    for line in out.splitlines():
        m = re.match(r"printer (\S+) (.*)", line)
        if m:
            name, rest = m.groups()
            state = "printing" if rest.startswith("now printing") else \
                    "idle" if rest.startswith("is idle") else "stopped"
            current = printers[name] = {"state": state, "detail": ""}
            expect_reason = True
        elif current is None:
            continue
        elif expect_reason:
            expect_reason = False  # CUPS puts the printer's last message right after the header line
            message = line.strip()
            if line.startswith("\t") and message != "Form mounted:":
                current["detail"] = message if current["state"] == "stopped" else "Last message: " + message
        elif line.strip().startswith("Alerts:") and not current["detail"]:
            reasons = [r.strip() for r in line.split(":", 1)[1].split(",")]
            current["detail"] = describe_alerts(reasons)
    return printers


def describe_alerts(reasons):
    messages = []
    for reason in reasons:
        key = re.sub(r"-(report|warning|error)$", "", reason)
        if key in ("none", ""):
            continue
        text = ALERTS.get(key, key.replace("-", " ").capitalize())
        if text not in messages:
            messages.append(text)
    return ", ".join(messages)


def pick_printer(printers):
    if not printers:
        return None
    if PRINTER_NAME in printers:
        return PRINTER_NAME
    try:
        out = run(["lpstat", "-d"]).stdout
    except (OSError, subprocess.SubprocessError):
        out = ""
    m = re.search(r"destination: (\S+)", out)
    if m and m.group(1) in printers:
        return m.group(1)
    return next(iter(printers))


def active_job_ids(printer):
    try:
        out = run(["lpstat", "-W", "not-completed", "-o", printer]).stdout
    except (OSError, subprocess.SubprocessError):
        return set()
    return {int(m.group(1)) for m in re.finditer(r"^\S+-(\d+)\s", out, re.M)}


def to_pdf(src, outdir):
    """Convert an office document to PDF with LibreOffice; returns the PDF path."""
    env = {**os.environ, "HOME": os.environ.get("HOME") or tempfile.gettempdir()}
    with office_lock:
        r = subprocess.run(
            [SOFFICE, "--headless", "--norestore", "--convert-to", "pdf", "--outdir", outdir, src],
            capture_output=True, text=True, timeout=180, env=env,
        )
    pdf = os.path.join(outdir, os.path.splitext(os.path.basename(src))[0] + ".pdf")
    if not os.path.exists(pdf):
        raise RuntimeError("Could not convert this document to PDF: " + (r.stderr or r.stdout).strip()[:200])
    return pdf


def submit(printer, path, title, copies, pages, sides):
    cmd = ["lp", "-d", printer, "-n", str(copies), "-t", title]
    if pages:
        cmd += ["-P", pages]
    if sides:
        cmd += ["-o", "sides=" + sides]
    r = run(cmd + [path])
    m = re.search(r"request id is \S+-(\d+)", r.stdout)
    if r.returncode != 0 or not m:
        raise RuntimeError((r.stderr or r.stdout).strip() or "lp failed")
    return int(m.group(1))


# ------------------------------------------------------------------ scanning
SCANIMAGE = shutil.which("scanimage")
SCAN_ENABLED = bool(SCANIMAGE and Image)
SCAN_DIR = tempfile.mkdtemp(prefix="scans-")  # the service has a private /tmp
SCAN_TTL = 2 * 3600                           # seconds a scanned page is kept
SCAN_ID_RE = re.compile(r"^[A-Za-z0-9_-]{12}$")
MODE_LABELS = {"Color": "Color", "Gray": "Grayscale", "Lineart": "Black & white"}
DPI_CHOICES = (75, 150, 200, 300, 600)

scan_lock = threading.Lock()  # the scanner is one device: one scan or search at a time
search_lock = threading.Lock()
scanners = {"list": [], "checked": 0.0, "searching": False, "scanning": False}
pages = {}                    # page id -> {path, thumb, w, h, dpi, gray, time}
pages_lock = threading.Lock()


def scanner_options(device):
    """Modes and resolutions the scanner offers (from `scanimage -A`), or None if unknown."""
    try:
        r = run([SCANIMAGE, "-d", device, "-A"], timeout=60)
    except (OSError, subprocess.SubprocessError):
        return None
    if r.returncode != 0:
        return None
    modes, dpis = [], []
    m = re.search(r"^\s+--mode\s+(\S+)", r.stdout, re.M)
    if m:
        modes = [x for x in m.group(1).split("|") if x in MODE_LABELS]
    m = re.search(r"^\s+--resolution\s+(\S+?)dpi", r.stdout, re.M)
    if m:
        spec = m.group(1)
        if ".." in spec:  # a range such as 50..1200
            lo, hi = (float(x) for x in spec.split("..", 1))
            dpis = [d for d in DPI_CHOICES if lo <= d <= hi]
        else:             # a list such as auto||75|150|300|600
            dpis = sorted({int(x) for x in spec.split("|") if x.isdigit()})
    return {"modes": modes, "dpis": dpis}


def search_scanners():
    """Refresh the scanner list in the background: `scanimage -L` takes several seconds."""
    try:
        if not scan_lock.acquire(blocking=False):
            return  # a scan is running; keep the current list
        try:
            out = run([SCANIMAGE, "-f", "%d\t%v %m%n"], timeout=90).stdout
            known = {s["device"]: s for s in scanners["list"]}
            found = []
            for line in out.splitlines():
                device, _, name = line.partition("\t")
                if not device:
                    continue
                options = (known.get(device) or {}).get("options") or scanner_options(device)
                found.append({"device": device, "name": name.strip() or device, "options": options})
        finally:
            scan_lock.release()
        # scanners attached to this machine first, network scanners after
        found.sort(key=lambda s: s["device"].startswith(("airscan:", "escl:")))
        scanners["list"] = found
    except (OSError, subprocess.SubprocessError):
        pass
    finally:
        scanners["checked"] = time.time()
        scanners["searching"] = False


def maybe_search_scanners():
    age = time.time() - scanners["checked"]
    if not SCAN_ENABLED or age < (60 if scanners["list"] else 15):
        return
    with search_lock:
        if scanners["searching"]:
            return
        scanners["searching"] = True
    threading.Thread(target=search_scanners, daemon=True).start()


def forget_old_pages():
    now = time.time()
    with pages_lock:
        for page_id, page in list(pages.items()):
            if now - page["time"] > SCAN_TTL:
                del pages[page_id]
                for path in (page["path"], page["thumb"]):
                    try:
                        os.remove(path)
                    except OSError:
                        pass


def get_page(page_id):
    if not SCAN_ID_RE.match(page_id):
        return None
    with pages_lock:
        return pages.get(page_id)


def jpegs_to_pdf(page_list):
    """A PDF with one scanned page per sheet. The JPEGs are embedded as they are (no re-encoding)."""
    out = io.BytesIO()
    offsets = {}

    def obj(num, body):
        offsets[num] = out.tell()
        out.write(b"%d 0 obj\n" % num + body + b"\nendobj\n")

    out.write(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    kids = " ".join("%d 0 R" % (3 + 3 * i) for i in range(len(page_list)))
    obj(1, b"<< /Type /Catalog /Pages 2 0 R >>")
    obj(2, ("<< /Type /Pages /Kids [%s] /Count %d >>" % (kids, len(page_list))).encode())
    for i, page in enumerate(page_list):
        with open(page["path"], "rb") as f:
            data = f.read()
        num = 3 + 3 * i
        width, height = page["w"] * 72 / page["dpi"], page["h"] * 72 / page["dpi"]
        obj(num, ("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.2f %.2f] /Contents %d 0 R "
                  "/Resources << /XObject << /Im0 %d 0 R >> >> >>" % (width, height, num + 1, num + 2)).encode())
        draw = ("q %.2f 0 0 %.2f 0 0 cm /Im0 Do Q" % (width, height)).encode()
        obj(num + 1, b"<< /Length %d >>\nstream\n" % len(draw) + draw + b"\nendstream")
        obj(num + 2, ("<< /Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /%s "
                      "/BitsPerComponent 8 /Filter /DCTDecode /Length %d >>\nstream\n"
                      % (page["w"], page["h"], "DeviceGray" if page["gray"] else "DeviceRGB", len(data))).encode()
                     + data + b"\nendstream")
    xref = out.tell()
    count = 3 + 3 * len(page_list)
    out.write(b"xref\n0 %d\n0000000000 65535 f \n" % count)
    for num in range(1, count):
        out.write(b"%010d 00000 n \n" % offsets[num])
    out.write(b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (count, xref))
    out.seek(0)
    return out


def attachment(resp, filename):
    resp.headers["Content-Disposition"] = 'attachment; filename="%s"' % filename
    return resp


@app.route("/")
def index():
    resp = send_from_directory(HERE, "index.html")
    resp.headers["Cache-Control"] = "no-store"
    return resp


@app.route("/api/status")
def api_status():
    printers = get_printers()
    name = pick_printer(printers)
    if name is None:
        printer = {"name": None, "state": "missing",
                   "detail": "No printer set up yet. Plug it in, switch it on and re-run install.sh."}
    else:
        printer = {"name": name, **printers[name]}
    active = active_job_ids(name) if name else set()
    jobs = [{**j, "status": "printing" if j["id"] in active else "sent"} for j in recent_jobs]
    maybe_search_scanners()
    scan = {
        "enabled": SCAN_ENABLED,
        "searching": scanners["searching"] and not scanners["list"],
        "busy": scanners["scanning"],
        "scanners": [{"device": s["device"], "name": s["name"],
                      "modes": [[m, MODE_LABELS[m]] for m in ((s["options"] or {}).get("modes") or [])],
                      "dpis": (s["options"] or {}).get("dpis") or []} for s in scanners["list"]],
    }
    return jsonify(printer=printer, jobs=jobs, types=sorted(ALLOWED_TYPES), office=bool(SOFFICE),
                   max_mb=MAX_UPLOAD_MB, scan=scan)


@app.route("/api/print", methods=["POST"])
def api_print():
    name = pick_printer(get_printers())
    if name is None:
        return jsonify(error="No printer is set up on this machine."), 503

    uploads = [f for f in request.files.getlist("files") if f.filename]
    if not uploads:
        return jsonify(error="Choose a file first."), 400

    try:
        copies = max(1, min(99, int(request.form.get("copies", "1"))))
    except ValueError:
        return jsonify(error="Copies must be a number."), 400
    pages = request.form.get("pages", "").replace(" ", "")
    if pages and not PAGES_RE.match(pages):
        return jsonify(error="Pages must look like 1-3,5."), 400
    sides = SIDES.get(request.form.get("sides", "one"))

    results = []
    for upload in uploads:
        original = os.path.basename(upload.filename)
        ext = os.path.splitext(original)[1].lower().lstrip(".")
        if ext not in ALLOWED_TYPES:
            hint = " (install LibreOffice with `sudo ./install.sh --office` for Word/Excel/PowerPoint)" \
                if ext in OFFICE_TYPES else ""
            results.append({"name": original, "ok": False, "error": f"Unsupported file type .{ext}{hint}"})
            continue
        with tempfile.TemporaryDirectory(prefix="print-") as tmp:
            path = os.path.join(tmp, "upload." + ext)
            upload.save(path)
            try:
                if ext in OFFICE_TYPES:
                    path = to_pdf(path, tmp)
                job_id = submit(name, path, secure_filename(original) or "upload", copies, pages, sides)
            except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
                results.append({"name": original, "ok": False, "error": str(exc)})
                continue
        recent_jobs.appendleft({"id": job_id, "name": original, "copies": copies,
                                "time": time.strftime("%H:%M:%S")})
        results.append({"name": original, "ok": True, "job": job_id})
    return jsonify(results=results)


@app.route("/api/cancel/<int:job_id>", methods=["POST"])
def api_cancel(job_id):
    name = pick_printer(get_printers())
    if name is None or job_id not in {j["id"] for j in recent_jobs}:
        return jsonify(error="Unknown job."), 404
    r = run(["cancel", f"{name}-{job_id}"])
    if r.returncode != 0:
        return jsonify(error=(r.stderr or "Could not cancel the job.").strip()), 500
    return jsonify(ok=True)


@app.route("/api/scan", methods=["POST"])
def api_scan():
    if not SCAN_ENABLED:
        return jsonify(error="Scanning is not installed on this machine. Re-run install.sh."), 503
    device = request.form.get("device", "")
    scanner = next((s for s in scanners["list"] if s["device"] == device), None)
    if scanner is None:
        return jsonify(error="That scanner is not available any more. Reload the page."), 400
    options = scanner["options"] or {}
    cmd = [SCANIMAGE, "-d", device, "--format=png"]
    dpi = request.form.get("dpi", "")
    if dpi:
        if not dpi.isdigit() or int(dpi) not in (options.get("dpis") or DPI_CHOICES):
            return jsonify(error="Unsupported resolution."), 400
        cmd += ["--resolution", dpi]
    mode = request.form.get("mode", "")
    if mode:
        if mode not in (options.get("modes") or MODE_LABELS):
            return jsonify(error="Unsupported color mode."), 400
        cmd += ["--mode", mode]

    # wait out a background scanner search (a few seconds), but not another person's scan
    if scanners["scanning"] or not scan_lock.acquire(timeout=20):
        return jsonify(error="The scanner is busy. Try again in a moment."), 409
    scanners["scanning"] = True
    page_id = secrets.token_urlsafe(9)
    path = os.path.join(SCAN_DIR, page_id + ".jpg")
    raw = os.path.join(SCAN_DIR, page_id + ".png")
    try:
        forget_old_pages()
        with open(raw, "wb") as f:
            r = subprocess.run(cmd, stdout=f, stderr=subprocess.PIPE, timeout=300,
                               env={**os.environ, "LC_ALL": "C"})
        if r.returncode != 0 or os.path.getsize(raw) == 0:
            reason = r.stderr.decode(errors="replace").strip().splitlines()
            return jsonify(error="Scan failed: " + (reason[-1] if reason else "no image from the scanner")), 500
        with Image.open(raw) as im:
            # the resolution actually used: as asked, else what the scanner wrote into the image
            page_dpi = int(dpi) if dpi else int(round(im.info.get("dpi", (300, 300))[0])) or 300
            gray = im.mode in ("1", "L", "LA", "I", "I;16")
            im = im.convert("L" if gray else "RGB")
            im.save(path, "JPEG", quality=90, dpi=(page_dpi, page_dpi))
            width, height = im.size
            im.thumbnail((400, 400))
            im.save(path[:-4] + "-thumb.jpg", "JPEG", quality=80)
    except (OSError, subprocess.SubprocessError) as exc:
        return jsonify(error="Scan failed: %s" % exc), 500
    finally:
        scanners["scanning"] = False
        scan_lock.release()
        try:
            os.remove(raw)
        except OSError:
            pass
    with pages_lock:
        pages[page_id] = {"path": path, "thumb": path[:-4] + "-thumb.jpg", "w": width, "h": height,
                          "dpi": page_dpi, "gray": gray, "time": time.time()}
    return jsonify(id=page_id, width=width, height=height)


@app.route("/api/scan/<page_id>.jpg")
def api_scan_page(page_id):
    page = get_page(page_id)
    if page is None:
        return jsonify(error="This scan has expired."), 404
    if request.args.get("thumb"):
        return send_file(page["thumb"], mimetype="image/jpeg")
    resp = send_file(page["path"], mimetype="image/jpeg")
    if request.args.get("download"):
        attachment(resp, "scan-%s.jpg" % time.strftime("%Y%m%d-%H%M%S", time.localtime(page["time"])))
    return resp


@app.route("/api/scan/pdf", methods=["POST"])
def api_scan_pdf():
    ids = [i for i in request.form.get("ids", "").split(",") if i]
    page_list = [get_page(i) for i in ids]
    if not page_list or None in page_list:
        return jsonify(error="Some scanned pages have expired. Scan them again."), 404
    resp = send_file(jpegs_to_pdf(page_list), mimetype="application/pdf")
    return attachment(resp, "scan-%s.pdf" % time.strftime("%Y%m%d-%H%M%S"))


@app.errorhandler(413)
def too_large(_):
    return jsonify(error=f"File is too large (limit {MAX_UPLOAD_MB} MB)."), 413


if __name__ == "__main__":
    from waitress import serve

    print(f"Print server listening on http://0.0.0.0:{PORT}  (printer queue: {PRINTER_NAME})", flush=True)
    serve(app, host="0.0.0.0", port=PORT, threads=8, max_request_body_size=(MAX_UPLOAD_MB + 2) * 1024 * 1024)
__APP_PY__
  cat >"$INSTALL_DIR/index.html" <<'__INDEX_HTML__'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Print Server</title>
<link rel="icon" href="data:,">
<style>
  :root {
    --bg: #f4f5f7; --card: #fff; --text: #1d2330; --muted: #667085; --line: #d9dde5;
    --accent: #2563eb; --accent-text: #fff; --ok: #16a34a; --warn: #d97706; --bad: #dc2626;
  }
  @media (prefers-color-scheme: dark) {
    :root { --bg: #11141b; --card: #1a1f2a; --text: #e8ebf2; --muted: #98a2b3; --line: #2d3443; --accent: #3b82f6; }
  }
  * { box-sizing: border-box; }
  [hidden] { display: none !important; }  /* also for elements styled display:flex */
  body { margin: 0; background: var(--bg); color: var(--text); font: 16px/1.45 system-ui, sans-serif; }
  main { max-width: 640px; margin: 0 auto; padding: 20px 16px 48px; }
  header { display: flex; align-items: center; justify-content: space-between; gap: 12px; margin-bottom: 16px; }
  h1 { font-size: 1.35rem; margin: 0; }
  h2 { font-size: 1rem; margin: 0 0 10px; }
  .card { background: var(--card); border: 1px solid var(--line); border-radius: 12px; padding: 16px; margin-bottom: 16px; }
  .pill { display: inline-flex; align-items: center; gap: 8px; font-size: .9rem; padding: 4px 12px;
          border-radius: 999px; border: 1px solid var(--line); background: var(--card); white-space: nowrap; }
  .dot { width: 10px; height: 10px; border-radius: 50%; background: var(--muted); }
  .idle .dot { background: var(--ok); } .printing .dot { background: var(--warn); }
  .stopped .dot, .missing .dot { background: var(--bad); }
  #printer-detail { color: var(--bad); font-size: .9rem; margin: -8px 0 12px; }
  #drop { border: 2px dashed var(--line); border-radius: 12px; padding: 28px 12px; text-align: center;
          cursor: pointer; color: var(--muted); transition: border-color .15s, background .15s; }
  #drop.over, #drop:hover { border-color: var(--accent); background: color-mix(in srgb, var(--accent) 8%, transparent); }
  #drop strong { color: var(--text); }
  #drop small { display: block; margin-top: 4px; }
  ul { list-style: none; margin: 0; padding: 0; }
  #files li, #jobs li { display: flex; align-items: center; gap: 10px; padding: 8px 0; border-top: 1px solid var(--line); }
  #files li:first-child, #jobs li:first-child { border-top: 0; }
  .name { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .meta { color: var(--muted); font-size: .85rem; white-space: nowrap; }
  .options { display: flex; flex-wrap: wrap; gap: 12px; margin: 14px 0; }
  label { display: flex; flex-direction: column; gap: 4px; font-size: .85rem; color: var(--muted); }
  input, select { font: inherit; color: var(--text); background: var(--bg); border: 1px solid var(--line);
                  border-radius: 8px; padding: 8px 10px; }
  input[type=number] { width: 5.5em; } input[type=text] { width: 11em; }
  button { font: inherit; border: 0; border-radius: 8px; padding: 10px 18px; cursor: pointer;
           background: var(--accent); color: var(--accent-text); }
  button:disabled { opacity: .5; cursor: not-allowed; }
  button.link { background: none; color: var(--bad); padding: 4px 8px; }
  progress { width: 100%; height: 8px; margin-top: 12px; display: none; }
  #msg { margin-top: 12px; font-size: .95rem; min-height: 1.4em; }
  .ok { color: var(--ok); } .err { color: var(--bad); }
  .empty { color: var(--muted); }
  .hint { color: var(--muted); font-size: .9rem; margin: 0 0 10px; }
  .addr { display: flex; align-items: center; gap: 8px; margin: 8px 0; }
  .addr .label { width: 6.5em; color: var(--muted); font-size: .85rem; flex: none; }
  code { flex: 1; min-width: 0; overflow-wrap: anywhere; background: var(--bg); border: 1px solid var(--line);
         border-radius: 8px; padding: 6px 10px; font-size: .85rem; }
  button.small { padding: 6px 12px; font-size: .85rem; background: var(--bg); color: var(--text); border: 1px solid var(--line); }
  #scan-msg { margin-top: 12px; font-size: .95rem; min-height: 1.4em; }
  #scan-pages { display: grid; grid-template-columns: repeat(auto-fill, minmax(110px, 1fr)); gap: 10px; }
  #scan-pages:not(:empty) { margin-top: 14px; }
  #scan-pages li { border: 1px solid var(--line); border-radius: 8px; overflow: hidden; background: var(--bg); }
  #scan-pages img { display: block; width: 100%; aspect-ratio: 210 / 297; object-fit: contain; background: #fff; }
  #scan-pages .bar { display: flex; align-items: center; gap: 6px; padding: 2px 4px 2px 8px; font-size: .8rem; color: var(--muted); }
  #scan-pages .bar span { flex: 1; }
  #scan-pages a { color: var(--accent); text-decoration: none; }
  .row { display: flex; flex-wrap: wrap; align-items: center; gap: 10px; margin-top: 14px; }
</style>
</head>
<body>
<main>
  <header>
    <h1>Print Server</h1>
    <span id="printer" class="pill missing"><span class="dot"></span><span id="printer-text">Checking…</span></span>
  </header>
  <div id="printer-detail"></div>

  <section class="card">
    <div id="drop" tabindex="0">
      <strong>Tap to choose files</strong> or drop them here
      <small id="types"></small>
    </div>
    <input id="picker" type="file" multiple hidden>
    <ul id="files"></ul>

    <div class="options">
      <label>Copies <input id="copies" type="number" min="1" max="99" value="1"></label>
      <label>Pages <input id="pages" type="text" placeholder="all, or 1-3,5"></label>
      <label>Sides
        <select id="sides">
          <option value="one">One-sided</option>
          <option value="long">Two-sided (long edge)</option>
          <option value="short">Two-sided (short edge)</option>
        </select>
      </label>
    </div>
    <button id="print" disabled>Print</button>
    <progress id="bar" max="100" value="0"></progress>
    <div id="msg"></div>
  </section>

  <section class="card" id="scan-card" hidden>
    <h2>Scan</h2>
    <p class="hint" id="scan-hint"></p>
    <div id="scan-controls" hidden>
      <div class="options">
        <label id="scanner-label" hidden>Scanner <select id="scanner"></select></label>
        <label>Quality <select id="dpi"></select></label>
        <label id="mode-label">Color <select id="mode"></select></label>
      </div>
      <button id="scan">Scan page</button>
      <div id="scan-msg"></div>
      <ul id="scan-pages"></ul>
      <div class="row" id="page-actions" hidden>
        <button id="save-pdf">Save as PDF</button>
        <button class="small" id="clear-pages">Clear</button>
      </div>
    </div>
  </section>

  <section class="card" id="share" hidden>
    <h2>Print from your computer or phone</h2>
    <p class="hint">Phones and tablets on this network usually find the printer by themselves.
      To add it on a computer, use one of these addresses:</p>
    <div class="addr"><span class="label">Mac / Linux</span><code id="url-ipp"></code><button class="small" data-copy="url-ipp">Copy</button></div>
    <div class="addr"><span class="label">Windows</span><code id="url-http"></code><button class="small" data-copy="url-http">Copy</button></div>
  </section>

  <section class="card">
    <h2>Recent jobs</h2>
    <ul id="jobs"><li class="empty">Nothing printed yet.</li></ul>
  </section>
</main>

<script>
const $ = id => document.getElementById(id);
let chosen = [];
let uploading = false;
let maxMb = 100;

const fmtSize = n => n > 1048576 ? (n / 1048576).toFixed(1) + " MB" : Math.max(1, Math.round(n / 1024)) + " KB";
const esc = s => s.replace(/[&<>"']/g, c => ({"&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"}[c]));

function setMsg(text, cls) { $("msg").textContent = text; $("msg").className = cls || ""; }

function renderFiles() {
  $("files").innerHTML = chosen.map((f, i) =>
    `<li><span class="name">${esc(f.name)}</span><span class="meta">${fmtSize(f.size)}</span>` +
    `<button class="link" data-i="${i}" aria-label="Remove">✕</button></li>`).join("");
  $("print").disabled = uploading || chosen.length === 0;
}

function addFiles(list) { chosen.push(...list); setMsg(""); renderFiles(); }

$("drop").onclick = () => $("picker").click();
$("drop").onkeydown = e => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); $("picker").click(); } };
$("picker").onchange = e => { addFiles([...e.target.files]); e.target.value = ""; };
$("files").onclick = e => {
  const i = e.target.dataset && e.target.dataset.i;
  if (i !== undefined) { chosen.splice(+i, 1); renderFiles(); }
};
["dragenter", "dragover"].forEach(ev => $("drop").addEventListener(ev, e => { e.preventDefault(); $("drop").classList.add("over"); }));
["dragleave", "drop"].forEach(ev => $("drop").addEventListener(ev, e => { e.preventDefault(); $("drop").classList.remove("over"); }));
$("drop").addEventListener("drop", e => addFiles([...e.dataTransfer.files]));

$("print").onclick = () => {
  const form = new FormData();
  chosen.forEach(f => form.append("files", f));
  form.append("copies", $("copies").value || "1");
  form.append("pages", $("pages").value);
  form.append("sides", $("sides").value);

  const xhr = new XMLHttpRequest();
  xhr.open("POST", "/api/print");
  xhr.upload.onprogress = e => { if (e.lengthComputable) $("bar").value = (e.loaded / e.total) * 100; };
  xhr.onloadend = () => {
    uploading = false;
    $("bar").style.display = "none";
    let data = {};
    try { data = JSON.parse(xhr.responseText); } catch (_) {}
    if (!data.results) {
      const tooBig = xhr.status === 413 ? `Files are too large (limit ${maxMb} MB per upload).` : "";
      setMsg(data.error || tooBig || "Could not reach the print server.", "err");
    } else {
      const failed = data.results.filter(r => !r.ok);
      const sent = data.results.length - failed.length;
      const parts = [];
      if (sent) parts.push(`Sent ${sent} file${sent > 1 ? "s" : ""} to the printer.`);
      failed.forEach(r => parts.push(`${r.name}: ${r.error}`));
      setMsg(parts.join("\n"), failed.length ? "err" : "ok");
      // keep only the files that failed so they can be retried
      const bad = new Set(failed.map(r => r.name));
      chosen = chosen.filter(f => bad.has(f.name));
    }
    renderFiles();
    refresh();
  };
  uploading = true;
  $("bar").value = 0;
  $("bar").style.display = "block";
  setMsg("Uploading…");
  $("print").disabled = true;
  xhr.send(form);
};

function copyText(id, btn) {
  const text = $(id).textContent;
  const done = () => { btn.textContent = "Copied"; setTimeout(() => btn.textContent = "Copy", 1500); };
  if (navigator.clipboard && window.isSecureContext) { navigator.clipboard.writeText(text).then(done); return; }
  const range = document.createRange();  // plain http on a LAN is not a secure context: select + execCommand
  range.selectNodeContents($(id));
  getSelection().removeAllRanges(); getSelection().addRange(range);
  try { document.execCommand("copy"); done(); } catch (_) {}
}
document.querySelectorAll("[data-copy]").forEach(b => b.onclick = () => copyText(b.dataset.copy, b));

// ---------------------------------------------------------------- scanning
let scanPages = [];   // scanned pages of the current document, in order: [{id}]
let scanners = [];
let scannerSig = "";
let scanning = false;
try { scanPages = JSON.parse(sessionStorage.getItem("scanPages") || "[]"); } catch (_) {}
const savePages = () => { try { sessionStorage.setItem("scanPages", JSON.stringify(scanPages)); } catch (_) {} };

function setScanMsg(text, cls) { $("scan-msg").textContent = text; $("scan-msg").className = cls || ""; }

function fillSelect(sel, items, preferred) {  // items: [[value, label]]; keeps the current choice if still offered
  const keep = sel.value, values = items.map(([v]) => String(v));
  sel.innerHTML = items.map(([v, l]) => `<option value="${esc(String(v))}">${esc(String(l))}</option>`).join("");
  sel.value = values.includes(keep) ? keep : values.includes(String(preferred)) ? String(preferred) : (values[0] || "");
}

function updateScanOptions() {
  const s = scanners.find(x => x.device === $("scanner").value) || scanners[0];
  if (!s) return;
  const dpis = s.dpis.length ? s.dpis : [150, 300, 600];
  fillSelect($("dpi"), dpis.map(d => [d, d + " dpi" + (d <= 150 ? " (fast)" : d >= 600 ? " (slow)" : "")]),
             dpis.includes(300) ? 300 : dpis[Math.floor(dpis.length / 2)]);
  $("mode-label").hidden = !s.modes.length;  // unknown: let the scanner use its default
  fillSelect($("mode"), s.modes, "Color");
}
$("scanner").onchange = updateScanOptions;

function renderScan(scan) {
  $("scan-card").hidden = !scan.enabled;
  if (!scan.enabled) return;
  scanners = scan.scanners;
  $("scan-controls").hidden = !scanners.length;
  $("scan-hint").textContent = !scanners.length
    ? (scan.searching ? "Looking for scanners…" : "No scanner found. Check it is plugged in and switched on.")
    : scan.busy && !scanning ? "The scanner is busy: someone else is scanning."
    : "Put the page face down on the glass, then press Scan.";
  const sig = JSON.stringify(scanners);
  if (sig === scannerSig) return;  // rebuild the menus only when the scanners change
  scannerSig = sig;
  fillSelect($("scanner"), scanners.map(s => [s.device, s.name]));
  $("scanner-label").hidden = scanners.length < 2;
  updateScanOptions();
}

function renderPages() {
  $("scan-pages").innerHTML = scanPages.map((p, i) =>
    `<li><img src="/api/scan/${p.id}.jpg?thumb=1" alt="Page ${i + 1}" data-id="${p.id}">` +
    `<div class="bar"><span>Page ${i + 1}</span><a href="/api/scan/${p.id}.jpg?download=1" download>JPG</a>` +
    `<button class="link" data-remove="${i}" aria-label="Remove page ${i + 1}">✕</button></div></li>`).join("");
  $("page-actions").hidden = !scanPages.length;
  $("scan").textContent = scanning ? "Scanning…" : scanPages.length ? "Scan another page" : "Scan page";
  $("scan").disabled = scanning;
}

$("scan-pages").onclick = e => {
  const i = e.target.dataset && e.target.dataset.remove;
  if (i !== undefined) { scanPages.splice(+i, 1); savePages(); renderPages(); }
};
// pages are kept on the server for 2 hours; drop ones that have expired
$("scan-pages").addEventListener("error", e => {
  if (e.target.dataset && e.target.dataset.id) {
    scanPages = scanPages.filter(p => p.id !== e.target.dataset.id); savePages(); renderPages();
  }
}, true);

$("scan").onclick = async () => {
  scanning = true;
  renderPages();
  setScanMsg("Scanning… at high quality this can take a minute.");
  const form = new FormData();
  form.append("device", $("scanner").value);
  form.append("dpi", $("dpi").value);
  if (!$("mode-label").hidden) form.append("mode", $("mode").value);
  let data;
  try { data = await (await fetch("/api/scan", {method: "POST", body: form})).json(); }
  catch (_) { data = {error: "Could not reach the server."}; }
  scanning = false;
  if (data.id) {
    scanPages.push({id: data.id});
    savePages();
    setScanMsg(`Page ${scanPages.length} scanned.`, "ok");
  } else {
    setScanMsg(data.error || "Scan failed.", "err");
  }
  renderPages();
};

$("save-pdf").onclick = async () => {
  $("save-pdf").disabled = true;
  setScanMsg("Making the PDF…");
  const form = new FormData();
  form.append("ids", scanPages.map(p => p.id).join(","));
  try {
    const r = await fetch("/api/scan/pdf", {method: "POST", body: form});
    if (!r.ok) throw new Error((await r.json().catch(() => ({}))).error || "Could not make the PDF.");
    const name = (/filename="([^"]+)"/.exec(r.headers.get("Content-Disposition") || "") || [])[1] || "scan.pdf";
    const a = document.createElement("a");
    a.href = URL.createObjectURL(await r.blob());
    a.download = name;
    document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(a.href), 60000);
    setScanMsg(`Saved ${name} (${scanPages.length} page${scanPages.length > 1 ? "s" : ""}).`, "ok");
  } catch (e) {
    setScanMsg(e.message, "err");
  }
  $("save-pdf").disabled = false;
};

$("clear-pages").onclick = () => { scanPages = []; savePages(); setScanMsg(""); renderPages(); };

$("jobs").onclick = async e => {
  const id = e.target.dataset && e.target.dataset.cancel;
  if (!id) return;
  e.target.disabled = true;
  await fetch("/api/cancel/" + id, {method: "POST"});
  refresh();
};

async function refresh() {
  let s;
  try { s = await (await fetch("/api/status")).json(); }
  catch (_) {
    $("printer").className = "pill missing";
    $("printer-text").textContent = "Server unreachable";
    return;
  }
  const p = s.printer;
  maxMb = s.max_mb;
  const labels = {idle: "Ready", printing: "Printing…", stopped: "Needs attention", missing: "No printer"};
  $("printer").className = "pill " + p.state;
  $("printer-text").textContent = (p.name ? p.name.replace(/_/g, " ") + " · " : "") + labels[p.state];
  $("printer-detail").textContent = p.detail || "";
  $("share").hidden = !p.name;
  if (p.name) {
    const path = `${location.hostname}:631/printers/${p.name}`;
    $("url-ipp").textContent = "ipp://" + path;
    $("url-http").textContent = "http://" + path;
  }
  $("types").textContent = "PDF, images, text" + (s.office ? ", Word / Excel / PowerPoint" : "") +
                            " · up to " + s.max_mb + " MB";
  $("picker").accept = s.types.map(t => "." + t).join(",");
  if (s.scan) renderScan(s.scan);

  $("jobs").innerHTML = s.jobs.length ? s.jobs.map(j =>
    `<li><span class="name">${esc(j.name)}${j.copies > 1 ? " ×" + j.copies : ""}</span>` +
    `<span class="meta">${j.time} · ${j.status === "printing" ? "in queue" : "sent"}</span>` +
    (j.status === "printing" ? `<button class="link" data-cancel="${j.id}">Cancel</button>` : "") +
    `</li>`).join("") : '<li class="empty">Nothing printed yet.</li>';
}

renderFiles();
renderPages();
refresh();
setInterval(refresh, 3000);
</script>
</body>
</html>
__INDEX_HTML__
  chmod 644 "$INSTALL_DIR/app.py" "$INSTALL_DIR/index.html"
}

# Run main when executed (or piped into bash); do nothing when sourced, which the tests do.
if [[ -z ${BASH_SOURCE[0]:-} || ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
