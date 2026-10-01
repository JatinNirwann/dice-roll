#!/usr/bin/env bash
#
# USB Wi-Fi Print Server - one-shot installer for Raspberry Pi OS / Debian / Ubuntu.
#
#   sudo bash install.sh [--office] [--port 8080] [--reset-printer]
#
# What it does:
#   1. installs CUPS, printer drivers and the Python web stack
#   2. finds the USB printer and creates a CUPS queue for it
#   3. installs the web app as a systemd service that starts on boot
#
# Safe to re-run: it updates the app and only creates the printer queue if missing.

set -euo pipefail

APP=usb-wifi-print
INSTALL_DIR=/opt/$APP
STATE_DIR=/var/lib/$APP
SERVICE_USER=usbprint
QUEUE=USB_Printer
PORT=8080
OFFICE=0
RESET_PRINTER=0
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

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
  say "Installing packages (CUPS, printer drivers, web server)"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update

  # Required: the install fails if any of these cannot be installed.
  apt-get install -y cups cups-filters ghostscript python3 python3-flask python3-waitress

  # Nice to have: skipped quietly if this distro does not ship them.
  #   printer-driver-all  - drivers for HP, Epson, Brother, Samsung, Canon (Gutenprint), ...
  #   ipp-usb             - driverless printing for modern USB printers
  #   cups-ipp-utils      - IPP tools used by CUPS' driverless support
  #   avahi-daemon        - lets other PCs open http://<hostname>.local:PORT
  local pkg optional=()
  for pkg in printer-driver-all ipp-usb cups-ipp-utils avahi-daemon; do
    if apt-cache show "$pkg" >/dev/null 2>&1; then optional+=("$pkg"); else warn "package $pkg not available, skipping"; fi
  done
  if (( ${#optional[@]} )); then apt-get install -y "${optional[@]}"; fi

  if (( OFFICE )); then
    say "Installing LibreOffice (this takes a while)"
    apt-get install -y --no-install-recommends libreoffice-writer libreoffice-calc libreoffice-impress
    apt-get install -y fonts-liberation || true
  fi
}

# ------------------------------------------------------------------ 2. CUPS
start_cups() {
  say "Starting CUPS"
  systemctl enable --now cups
  # cups-browsed auto-discovers network printers and listens on the network; this
  # box only needs its own USB printer, so keep it off.
  systemctl disable --now cups-browsed 2>/dev/null || true
  local _
  for _ in $(seq 1 20); do lpstat -r >/dev/null 2>&1 && return 0; sleep 1; done
  die "CUPS did not start - check: systemctl status cups"
}

# Prints "uri<TAB>device-id<TAB>make-and-model" for each USB printer CUPS can see.
usb_devices() {
  lpinfo -l -v --include-schemes usb 2>/dev/null | awk '
    function flush() { if (uri ~ /^usb:\/\//) printf "%s\t%s\t%s\n", uri, did, mm; uri = did = mm = "" }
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

add_queue() {  # add_queue <uri> <lpadmin driver args...>
  local uri=$1 err; shift
  # retry-job: keep jobs and retry when the printer is off/unplugged instead of stopping the queue.
  if err=$(lpadmin -p "$QUEUE" -E -v "$uri" "$@" \
             -o printer-is-shared=false -o printer-error-policy=retry-job 2>&1); then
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
  while IFS=$'\t' read -r uri did mm; do
    [[ -n $uri ]] || continue
    info "Found: ${mm:-$uri}"
    ppd=$(pick_driver "$did" "$mm")
    if [[ -z $ppd ]]; then
      warn "No driver found for '${mm:-$uri}'. See 'Troubleshooting' in README.md."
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

# ------------------------------------------------------------------ 3. web app
install_app() {
  say "Installing the web app"
  id -u "$SERVICE_USER" >/dev/null 2>&1 ||
    useradd --system --user-group --home-dir "$STATE_DIR" --create-home --shell /usr/sbin/nologin "$SERVICE_USER"

  install -d -m 755 "$INSTALL_DIR"
  install -m 644 "$SRC/server/app.py" "$SRC/server/index.html" "$INSTALL_DIR/"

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
  [[ $EUID -eq 0 ]] || { command -v sudo >/dev/null || die "run this as root"; exec sudo bash "$0" ${args[@]+"${args[@]}"}; }
  command -v apt-get >/dev/null || die "this installer needs a Debian-based system (Raspberry Pi OS, Debian, Ubuntu)"
  [[ -f $SRC/server/app.py && -f $SRC/server/index.html ]] || die "run install.sh from the repository folder (server/ is missing)"

  install_packages
  start_cups
  printer_ok=1; setup_printer || printer_ok=0
  install_app

  say "Done"
  if wait_for_web; then
    ip=$(hostname -I 2>/dev/null | awk '{print $1}')
    info "Open this from any PC or phone on your network:"
    [[ -n $ip ]] && info "    http://$ip:$PORT"
    info "    http://$(hostname).local:$PORT"
  else
    warn "The web app did not respond. Check: journalctl -u $APP -n 50"
  fi
  (( printer_ok )) || warn "The page will say 'No printer' until a printer is set up (see above)."
}

# Only run when executed, not when sourced (the tests source this file).
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
