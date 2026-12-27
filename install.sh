#!/usr/bin/env bash
#
# USB Wi-Fi Print Server - single-file installer for Raspberry Pi OS / Debian / Ubuntu.
#
#   sudo bash install.sh [--office] [--port 9080] [--reset-printer] [--label-printer tspl|zpl|epl]
#                        [--no-auto-detect] [--yes]
#   sudo bash install.sh --diagnose        (changes nothing: shows what this machine sees of its printers)
#
# or straight from GitHub (it asks before changing anything):
#
#   curl -fsSL https://raw.githubusercontent.com/JatinNirwann/dice-roll/main/install.sh | sudo bash
#
# This one file is everything, including the web app (see write_app at the bottom).
# Copy it to the Raspberry Pi, run it, and it:
#   1. installs CUPS, printer drivers and the Python web stack
#   2. finds every USB printer plugged in and creates a CUPS queue for each (label printers such
#      as TSC and Zebra get a raw queue: the web page prints PDFs and images on them in their own
#      command language)
#   3. shares the printers on your local network, so any PC / phone on the same Wi-Fi can
#      print to them directly (IPP / AirPrint)
#   4. installs a web page as a service that starts on boot: pick a printer and upload a file
#      to print it, or scan pages (from a printer that can scan) and save them as JPG or PDF
#   5. turns on auto detect: a USB printer that is plugged in or switched on later is set up by itself,
#      and one that stops answering is reconnected
#
# Safe to re-run: it updates the app and only sets up printers that are not set up yet.

set -euo pipefail

# Piped in (curl ... | sudo bash), bash reads this script from the pipe while it runs. Put the rest of it in a
# file and run that instead: then a download that was cut off changes nothing, and there is a file to start again
# with sudo and to keep for auto detect.
if [[ $- == *s* && $- != *i* ]] && piped=$(mktemp "${TMPDIR:-/tmp}/usb-wifi-print-installer.XXXXXXXX" 2>/dev/null); then
  { printf '%s\n' '#!/usr/bin/env bash' \
      '# USB Wi-Fi Print Server - installer, from https://github.com/JatinNirwann/dice-roll' 'set -euo pipefail'; cat; } >"$piped"
  if [[ $(tail -n 1 "$piped") != *'main "$@"; fi' ]]; then
    rm -f "$piped"
    printf 'Error: the download was cut off, so nothing was changed. Please run the command again.\n' >&2
    exit 1
  fi
  exec bash "$piped" "$@"
fi

APP=usb-wifi-print
VERSION=2026-12-27.1
SCRIPT_URL=https://raw.githubusercontent.com/JatinNirwann/dice-roll/main/install.sh
INSTALL_DIR=/opt/$APP
INSTALLER_COPY=$INSTALL_DIR/install.sh  # this script, kept for auto detect
STATE_DIR=/var/lib/$APP
SERVICE_USER=usbprint
SCANNER_RULE=/etc/udev/rules.d/70-$APP-scanner.rules
HOTPLUG_RULE=/etc/udev/rules.d/71-$APP-hotplug.rules    # auto detect: udev starts the service below when a printer is plugged in
HOTPLUG_UNIT=/etc/systemd/system/$APP-hotplug@.service
WATCH_UNIT=/etc/systemd/system/$APP-watch.service       # reconnects a USB printer that stops answering
LOCK_FILE=/run/$APP.lock
SETUP_STATUS=/run/$APP/setup.json  # printers being set up, or that could not be; read by the web app
LABELS_FILE=$STATE_DIR/labels.json  # the label printers (queue -> language, resolution); read by the web app
LABEL_SUPPORT_CHECKED=0
LABEL_BACKEND=/usr/lib/cups/backend/usb-label     # what CUPS sends the jobs for label printers with, see write_label_backend
LABEL_BACKEND_READY=0
LABEL_JOBS=/var/lib/$APP-labels                   # its notes about each job; read by the web app
LABEL_QUIRKS=/usr/share/cups/usb/$APP.usb-quirks  # keeps CUPS' own USB backend away from label printers
PRINTERS_CONF=/etc/cups/printers.conf
PORT=9080
OFFICE=0
RESET_PRINTER=0
LABEL_LANGUAGE=""  # --label-printer: the language of a label printer this script cannot recognise by itself
ASSUME_YES=0
DIAGNOSE=0
AUTO_DETECT=1
HOTPLUG=0         # --hotplug: started by auto detect
WATCH=0           # --watch: kept running by auto detect, see watch_printers
PACKAGES_READY=0  # with --hotplug: looked for an interrupted package install / refreshed the package lists
PACKAGE_LISTS_NEW=0
FOUND_PRINTERS="" # the USB printers connect_printers found (the lines of usb_printers), and how many there are
CONNECTED=0
SETUP_REASON=""   # why the last printer could not be set up, for the web page
DRIVER_LIST=""    # see load_drivers
# Where the kernel lists the USB devices, and the files to talk to them (variables so tests can fake them)
USB_SYSFS=${USB_SYSFS:-/sys/bus/usb/devices}
USB_DEVFS=${USB_DEVFS:-/dev/bus/usb}

# Canon's own Linux driver (UFR II / UFRII LT), for Canon lasers no open-source driver supports,
# such as the i-SENSYS / imageCLASS MF3010. Downloaded from Canon only when such a printer is
# found, and pinned by checksum so a changed or tampered file is never installed.
CANON_UFR2_URL=https://gdlp01.c-wss.com/gds/0/0100009240/42/linux-UFRII-drv-v640-m17n-06.tar.gz
CANON_UFR2_SHA256=edaf67d18c98f7e6e06defa33d7f35bd80c7312be64dd21a7a676a65d769f964
CANON_UFR2_PAGE=https://asia.canon/en/support/0100924010

BOLD="" YELLOW="" RED="" OFF="" OFF_ERR=""  # colours only on a terminal, not in the system log
if [[ -t 1 ]]; then BOLD=$'\033[1m' OFF=$'\033[0m'; fi
if [[ -t 2 ]]; then YELLOW=$'\033[33m' RED=$'\033[31m' OFF_ERR=$'\033[0m'; fi
say()  { printf '\n%s==> %s%s\n' "$BOLD" "$*" "$OFF"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '%s    ! %s%s\n' "$YELLOW" "$*" "$OFF_ERR" >&2; }
die()  { printf '%sError: %s%s\n' "$RED" "$*" "$OFF_ERR" >&2; exit 1; }

# How to run this script again with the given options, for messages: the file it was started from, else the copy
# the installer keeps, else straight from GitHub.
rerun() {  # rerun [option...]
  local src=${BASH_SOURCE[0]:-}
  if [[ -f $src && $src != */usb-wifi-print-installer.* ]]; then printf 'sudo bash %s' "$src${*:+ $*}"
  elif [[ -f $INSTALLER_COPY ]]; then printf 'sudo bash %s' "$INSTALLER_COPY${*:+ $*}"
  else printf 'curl -fsSL %s | sudo bash%s' "$SCRIPT_URL" "${*:+ -s -- $*}"; fi
}

usage() {
  cat <<EOF
Usage: sudo bash install.sh [options]

  --office          also install LibreOffice so Word/Excel/PowerPoint files can be
                    printed (large download, slow on a Raspberry Pi)
  --port N          port for the web page (default $PORT)
  --reset-printer   remove the setup of every USB printer and set up the ones that are
                    connected now again (e.g. after replacing a printer)
  --label-printer L treat a USB printer that nothing else could set up as a label printer
                    that understands language L: tspl (TSC and most others), zpl (Zebra)
                    or epl (old Zebra / Eltron). TSC, Zebra and printers that report their
                    language are recognised without this.
  --no-auto-detect  do not set up a USB printer by itself when it is plugged in later, nor
                    reconnect one that stops answering (or turn that off again)
  -y, --yes         do not ask for confirmation before installing
  --diagnose        change nothing: show what this machine sees of its USB printers and
                    scanners (for when one is not found); the text has no passwords
  -h, --help        show this help

From GitHub, options go after "bash -s --":  curl -fsSL <url> | sudo bash -s -- --yes
EOF
}

# ---------------------------------------------------------------- 1. packages
install_packages() {
  say "Installing packages (CUPS, printer drivers, web server)  [installer $VERSION]"
  export DEBIAN_FRONTEND=noninteractive
  finish_interrupted_install ||
    die "could not finish an earlier, interrupted package install. Run 'sudo dpkg --configure -a' and check its errors."
  local added_updates=0
  if add_updates_suite; then added_updates=1; fi
  # A broken third-party repository (paywalled, expired key, offline) makes `apt-get update`
  # fail even when the distribution's own lists, which have everything this needs, updated fine.
  if ! apt-get update; then
    warn "apt-get update reported errors (see above), usually from a third-party repository."
    warn "Continuing: everything this installs comes from your distribution's own repositories."
  fi
  if (( added_updates )) && ! apt_has_suite "$(os_release_field VERSION_CODENAME)-updates"; then
    rm -f "$UPDATES_SOURCES"
    warn "Ubuntu's updates package source could not be loaded (see the apt errors above), so it was removed again."
  fi
  repair_damaged_packages

  # Required: the install stops if any of these cannot be installed.
  apt_install cups cups-filters ghostscript curl python3 python3-flask python3-waitress ||
    die "could not install the required packages (see the apt errors above)"

  # Nice to have:
  #   printer-driver-all  - drivers for HP, Epson, Brother, Samsung, Canon (Gutenprint), ...
  #   ipp-usb             - driverless printing for modern USB printers
  #   cups-ipp-utils      - IPP tools used by CUPS' driverless support
  #   avahi-daemon        - announces the shared printer so phones/PCs find it, and http://<hostname>.local
  #   fonts-dejavu-core, fonts-liberation - the text on test labels and air cargo labels of a label printer
  local failed=0
  install_optional printer-driver-all ipp-usb cups-ipp-utils avahi-daemon fonts-dejavu-core fonts-liberation || failed=1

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

# An earlier install that was cut off (closed SSH session, power loss, Ctrl-C) blocks every
# new one with "dpkg was interrupted". Finish it first; this does nothing if nothing is pending.
finish_interrupted_install() {
  wait_for_package_manager
  dpkg --force-confdef --force-confold --configure -a && return 0
  wait_for_package_manager  # the automatic updates may have started again just now
  dpkg --force-confdef --force-confold --configure -a
}

# apt-get install that never stops to ask a question: when an updated package ships a new
# version of a config file you (or this script) changed, keep yours.
apt_install() {
  if (( HOTPLUG && ! PACKAGES_READY )); then  # the installer has done this already
    PACKAGES_READY=1
    wait_for_network || warn "There is no network connection, so nothing can be downloaded."
    finish_interrupted_install || true
  fi
  # DPkg::Lock::Timeout: if the automatic updates start meanwhile, wait for them instead of failing
  local cmd=(apt-get install -y -o DPkg::Lock::Timeout=3600
             -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
  "${cmd[@]}" "$@" && return 0
  (( HOTPLUG && ! PACKAGE_LISTS_NEW )) || return 1
  PACKAGE_LISTS_NEW=1  # months after the installation the package lists can be too old to find the files
  apt-get update || true
  "${cmd[@]}" "$@"
}

wait_for_network() {  # when the Pi starts, its printers are found before the Wi-Fi is connected
  local _
  command -v ip >/dev/null || return 0
  for _ in $(seq 1 60); do
    [[ -n $(ip route show default 2>/dev/null; ip -6 route show default 2>/dev/null) ]] && return 0
    sleep 2
  done
  return 1
}

# Ubuntu installs updates by itself in the background ("unattended-upgrades"), often soon after
# the Pi is switched on, and that can take a long time on a Pi. Meanwhile apt and dpkg are
# locked ("dpkg frontend lock was locked by another process"), so wait for it to finish.
lock_holder() {  # lock_holder <file>: prints the PID holding a lock on <file>, if there is one
  local dev ino want
  read -r dev ino < <(stat -L -c '%d %i' "$1" 2>/dev/null) || return 0
  # /proc/locks has the file's device as hex major:minor, e.g. "1: POSIX ADVISORY WRITE 4933 b3:02:262147 0 EOF"
  want=$(printf '%02x:%02x:%s' $(( (dev >> 8) & 0xfff )) $(( (dev & 0xff) | ((dev >> 12) & 0xfff00) )) "$ino")
  awk -v want="$want" '$2 != "->" && $6 == want { print $5; exit }' /proc/locks 2>/dev/null || true
}
wait_for_package_manager() {
  local lock pid waited=0
  while :; do
    pid=""
    for lock in /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock; do
      pid=$(lock_holder "$lock")
      [[ -n $pid ]] && break
    done
    [[ -n $pid ]] || break
    if (( waited == 0 )); then
      warn "Another program is installing packages right now (usually Ubuntu's automatic updates):"
      warn "  $(ps -o args= -p "$pid" 2>/dev/null || echo "process $pid")"
      info "Waiting for it to finish; on a Pi that can take a while. Do not switch the Pi off meanwhile."
    elif (( waited % 60 == 0 )); then
      info "Still waiting ($(( waited / 60 )) min)..."
    fi
    (( waited < 3600 )) || die "packages are still being installed (process $pid) after an hour. Run this again later."
    sleep 5
    waited=$(( waited + 5 ))
  done
  if (( waited )); then info "It has finished. Continuing."; fi
}

# One setup at a time: the installer and auto detect would get in each other's way. The lock file says which process
# is at work; one that has ended does not count. (flock only guards the moment of reading and writing it: held for
# longer, it would pass to every program that is started meanwhile.)
take_lock() {
  local other waited=0
  command -v flock >/dev/null || return 0
  while :; do
    other=$( (
      flock 9
      read -r other <"$LOCK_FILE" || true
      if [[ -n $other && $(process_id "${other%% *}") == "$other" ]]; then echo "$other"
      else process_id "$$" >"$LOCK_FILE"; fi
    ) 9>>"$LOCK_FILE") || return 0
    if [[ -z $other ]]; then return 0; fi
    if (( waited == 0 )); then info "A printer is being set up right now (process ${other%% *}). Waiting for that to finish..."; fi
    (( waited < 7200 )) || die "another setup (process ${other%% *}) has been running for two hours"
    sleep 1
    waited=$(( waited + 1 ))
  done
}

process_id() {  # process_id <pid>: its number and start time, which no later process has; nothing if it has ended
  local stat pid=$1
  { stat=$(<"/proc/$pid/stat"); } 2>/dev/null || return 0
  read -r -a stat <<<"${stat##*) }"  # without "<number> (<name>) "; the start time is field 22 of the whole line
  printf '%s %s\n' "$pid" "${stat[19]}"
}

os_release_field() {  # os_release_field <NAME>: e.g. ID -> ubuntu, VERSION_CODENAME -> noble
  # read just that line: sourcing the file would also define VERSION, which this script uses
  sed -n "s/^$1=\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" /etc/os-release 2>/dev/null || true
}
apt_has_suite() {  # apt_has_suite <suite>: were package lists loaded from it (by apt-get update)?
  local policy
  policy=$(apt-cache policy 2>/dev/null || true)  # not piped into grep -q: that can fail with pipefail
  grep -q " $1/" <<<"$policy"
}

# Ubuntu ships fixes in "<release>-updates". Some images (seen with Ubuntu Server 24.04 for the
# Raspberry Pi) have no such package source, although their own libraries already come from it,
# so apt cannot install packages that need those libraries (scanning needs `acl`):
#   acl : Depends: libacl1 (= 2.3.2-1build1) but 2.3.2-1build1.1 is to be installed
# Every normal Ubuntu install has it; add it, in a file of its own, when it is missing.
UPDATES_SOURCES=/etc/apt/sources.list.d/$APP-ubuntu-updates.sources
updates_suite_missing() {  # prints the release codename if this is Ubuntu without <codename>-updates
  local codename suites
  [[ $(os_release_field ID) == ubuntu ]] || return 1
  codename=$(os_release_field VERSION_CODENAME)
  [[ -n $codename ]] || return 1
  # apt's own reading of the configured sources: both file formats, disabled entries left out
  # shellcheck disable=SC2016  # $(RELEASE) is apt's placeholder, not a shell expansion
  suites=$(apt-get indextargets --format '$(RELEASE)' 2>/dev/null) || return 1
  grep -qx "$codename-updates" <<<"$suites" && return 1
  printf '%s\n' "$codename"
}
add_updates_suite() {  # returns 0 if it added the source
  local codename components uri keyring=/usr/share/keyrings/ubuntu-archive-keyring.gpg
  codename=$(updates_suite_missing) || return 1
  # same sections (main, universe, ...) as the release itself
  # shellcheck disable=SC2016  # apt placeholders
  components=$(apt-get indextargets --format '$(RELEASE) $(COMPONENT)' 2>/dev/null |
    awk -v r="$codename" '$1 == r && $2 ~ /^(main|restricted|universe|multiverse)$/ && !seen[$2]++ { printf "%s%s", (n++ ? " " : ""), $2 }')
  [[ -n $components ]] || components="main restricted universe multiverse"
  case $(dpkg --print-architecture) in
    amd64|i386) uri=http://archive.ubuntu.com/ubuntu/ ;;
    *)          uri=http://ports.ubuntu.com/ubuntu-ports/ ;;  # arm64 (Raspberry Pi), armhf, ...
  esac
  info "Adding Ubuntu's '$codename-updates' package source, which this system is missing ($UPDATES_SOURCES)"
  {
    printf '# Added by the %s installer: Ubuntu updates for %s, which were missing from the sources.\n' "$APP" "$codename"
    printf 'Types: deb\nURIs: %s\nSuites: %s-updates\nComponents: %s\n' "$uri" "$codename" "$components"
    if [[ -f $keyring ]]; then printf 'Signed-By: %s\n' "$keyring"; fi
  } >"$UPDATES_SOURCES"
}
# Ubuntu and Debian expect their "<release>-updates" package section. If it is still missing
# (not Ubuntu, or it could not be added) while the installed system already has libraries from
# it, apt cannot install packages that need them ("unmet dependencies ... but ... is to be
# installed"): say how to fix that.
missing_updates_hint() {
  local codename
  codename=$(os_release_field VERSION_CODENAME)
  [[ -n $codename ]] || return 0
  apt_has_suite "$codename-updates" && return 0
  warn "Your package sources do not include '$codename-updates', which this system's installed"
  warn "libraries come from, so apt cannot install the packages above. Add '$codename-updates' to"
  warn "your sources, run 'sudo apt update', then run this script again (see README.md, Troubleshooting)."
}

# A file that is empty although its package says it has content is what switching the Pi off
# without shutting it down (or a worn-out SD card) leaves behind. An empty library stops every
# program that needs it; CUPS then fails to start with
#   error while loading shared libraries: libavahi-common.so.3: file too short
# The same power cut usually damages dpkg's own records of those packages as well, so the damage
# is looked for in three ways. Reinstalling the packages that own the files puts everything back.
damaged_dpkg_records() {  # prints installed packages whose dpkg records are missing or empty
  local info=/var/lib/dpkg/info pkg f
  # shellcheck disable=SC2016  # dpkg-query placeholders, not shell expansions
  while read -r pkg; do
    # the list of a package's files is never empty (not even for packages with no files)
    if [[ ! -s $info/$pkg.list ]]; then
      echo "$pkg"
    elif [[ -e $info/$pkg.md5sums && ! -s $info/$pkg.md5sums ]]; then
      # an empty checksum list is normal for a package that only holds symlinks
      while read -r f; do
        if [[ -f $f && ! -L $f ]]; then echo "$pkg"; break; fi
      done <"$info/$pkg.list"
    fi
  done < <(dpkg-query -W -f='${db:Status-Status} ${binary:Package}\n' 2>/dev/null | awk '$1 == "installed" { print $2 }')
  return 0
}
damaged_files_owners() {  # prints the packages that own files which are empty although they should not be
  local diverted
  # A diverted file was replaced on purpose, by another package or the admin, so it is left
  # alone (the "usr-is-merged" diversions only move files and do not count).
  diverted=$(dpkg-divert --list 2>/dev/null | grep -v '\.usr-is-merged by ' |
    sed -n 's/^\(local \)\{0,1\}diversion of \(.*\) to .*$/\2/p') || true
  # dpkg's md5sums list every packaged file except config files, with its checksum; an empty
  # file's checksum is d41d8cd9..., so files that are meant to be empty are not reported.
  { find /usr /bin /sbin /lib /lib64 /opt -xdev -type f -size 0 2>/dev/null || true; } |
    DIVERTED=$diverted awk '
      function norm(p) { sub(/^\//, "", p); sub(/^usr\//, "", p); return p }  # /lib = /usr/lib
      BEGIN { k = split(ENVIRON["DIVERTED"], d, "\n"); for (i = 1; i <= k; i++) diverted[norm(d[i])] = 1 }
      FILENAME == "-" { p = norm($0); if (!(p in diverted)) { empty[p] = 1; n++ }; next }
      !n { exit }  # nothing is empty: skip reading the md5sums
      {
        p = $0; sub(/^[0-9a-f]+ +/, "", p); p = norm(p)
        if (!(p in empty)) next
        if ($1 == "d41d8cd98f00b204e9800998ecf8427e") { meant_empty[p] = 1; next }
        pkg = FILENAME; sub(/^.*\//, "", pkg); sub(/\.md5sums$/, "", pkg)
        owners[p] = owners[p] " " pkg
      }
      END { for (p in owners) if (!(p in meant_empty)) print substr(owners[p], 2) }
    ' - /var/lib/dpkg/info/*.md5sums | tr ' ' '\n'
}
damaged_packages() {  # prints every package that needs reinstalling, one per line
  { damaged_dpkg_records || true; damaged_files_owners || true; } | sort -u
}

# Reinstalls the packages damaged_packages finds; checks again afterwards. Never stops the install.
repair_damaged_packages() {
  local pkgs=() pkg failed=()
  mapfile -t pkgs < <(damaged_packages || true)
  (( ${#pkgs[@]} )) || return 0
  warn "Some system files, or the records of them, are empty or missing. That happens when the Pi"
  warn "loses power while writing (unplugged without shutting down) or when its SD card is wearing out."
  info "Reinstalling the packages they belong to: ${pkgs[*]}"
  if ! apt_install --reinstall "${pkgs[@]}"; then
    # one that cannot be fetched again (a package from outside the sources) must not stop the rest
    for pkg in "${pkgs[@]}"; do apt_install --reinstall "$pkg" || apt_install "$pkg" || failed+=("$pkg"); done
  fi
  mapfile -t pkgs < <(damaged_packages || true)
  if (( ${#pkgs[@]} )); then
    warn "Still damaged after reinstalling: ${pkgs[*]}"
    warn "Try: sudo apt-get install --reinstall ${pkgs[*]}   (if that fails, flash the SD card again)"
  elif (( ${#failed[@]} )); then
    warn "Could not reinstall ${failed[*]} (see the apt errors above), but nothing is damaged now."
  else
    info "Repaired."
  fi
  if dmesg 2>/dev/null | grep -i 'under-\{0,1\}voltage detected' >/dev/null; then
    warn "The Pi has reported under-voltage: its power supply is too weak, which damages the SD card."
    warn "Use a proper power supply (the official one for your Pi model)."
  fi
  warn "To keep this from happening, shut the Pi down with 'sudo poweroff' and wait until its green"
  warn "light stops blinking before you unplug it."
}

# Last line of defence, from the symptom: when a program cannot load one of its libraries the
# loader names it, for example
#   /usr/sbin/cupsd: error while loading shared libraries: /lib/aarch64-linux-gnu/libavahi-common.so.3: file too short
# Reinstall the package that owns that library and look again. Returns 1 if one stays broken.
repair_unloadable_libraries() {  # repair_unloadable_libraries <program>...
  local prog bin out lib owner _ last=""
  for _ in 1 2 3 4 5 6 7 8; do
    lib=""
    for prog in "$@"; do
      bin=$(command -v "$prog" 2>/dev/null) || continue
      out=$(ldd "$bin" 2>&1 || true)
      lib=$(sed -n 's/^.*error while loading shared libraries: \(\/[^:]*\): \(file too short\|invalid ELF header\)$/\1/p' <<<"$out")
      lib=${lib%%$'\n'*}
      [[ -z $lib ]] || break
    done
    [[ -n $lib ]] && lib=$(readlink -f "$lib" 2>/dev/null || echo "$lib")  # the file behind the library's name
    [[ -n $lib ]] || return 0
    if [[ $lib == "$last" ]]; then
      warn "$lib is still unusable after reinstalling its package. Flash the SD card again if this keeps happening."
      return 1
    fi
    last=$lib
    owner=$(dpkg -S "$lib" 2>/dev/null) || owner=""
    owner=${owner%%: *}
    if [[ -z $owner || $owner == *", "* ]]; then
      warn "$lib is unusable and no package is known to own it. Find it with: dpkg -S ${lib##*/}"
      return 1
    fi
    warn "$lib cannot be loaded (empty or damaged); reinstalling $owner"
    apt_install --reinstall "$owner" || { warn "Could not reinstall $owner (see the apt errors above)."; return 1; }
  done
  return 1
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
  repair_unloadable_libraries cupsd || true  # if one stays broken, wait_for_cups shows the error
  # A start that failed earlier (for example on a library that was empty) is remembered, and
  # after a few failures systemd refuses new starts for a while: forget it.
  systemctl reset-failed cups.service cups.socket cups.path 2>/dev/null || true
  systemctl enable --now cups || true  # if it fails, wait_for_cups shows why
  # cups-browsed auto-discovers network printers and listens on the network; this
  # box only needs its own USB printer, so keep it off.
  systemctl disable --now cups-browsed 2>/dev/null || true
  wait_for_cups
}

wait_for_cups() {
  local _
  # check the text: `lpstat -r` exits 0 even when it says "scheduler is not running"
  for _ in $(seq 1 20); do LC_ALL=C lpstat -r 2>/dev/null | grep -qx "scheduler is running" && return 0; sleep 1; done
  warn "CUPS did not start. Its last messages:"
  { journalctl -u cups -n 15 --no-pager -o cat 2>/dev/null || true; } | sed 's/^/      /' >&2
  die "CUPS did not start (see its messages above; more with: systemctl status cups)"
}

# Which USB printers there are. CUPS can search for them too (see cups_usb_devices), but it opens them one after the
# other and stops after 15 seconds, so one printer that hangs hides all that come after it. This asks the kernel what
# is plugged in, and then all printers at the same time who they are; that works at any moment, also while one prints.
# The address it gives a printer is the one CUPS' own USB backend uses for it.
#
# Prints one line per printer that is connected, fields separated by US (\x1f; not tabs, which `read` merges):
#   bus path, USB id, "usb", "ipp" (IPP over USB) or "usb+ipp", whether it answered ("yes", "no", "?" if it could not be
#   asked, or "label" for a label printer that is set up: those are left in peace), its CUPS queue if it has one, its
#   address (empty: not known), its IEEE-1284 device id, its make and model, and a name for messages.
usb_printers() {
  command -v python3 >/dev/null || return 0
  timeout 40 python3 -I - "$USB_SYSFS" "$USB_DEVFS" /usr/share/cups/usb \
    "$(LC_ALL=C timeout 20 lpstat -v 2>/dev/null || true)" \
    "$(LC_ALL=C timeout 20 lpstat -l -p 2>/dev/null || true)" <<'__USB_PRINTERS_PY__' || true
import ctypes, errno, fcntl, glob, os, re, sys, threading

SYSFS, DEVFS, QUIRKS, LPSTAT_V, LPSTAT_P = sys.argv[1:6]
ASK_MS = 3000  # a printer that works answers within a few milliseconds
SPACE = " \f\n\r\t\v"


class Control(ctypes.Structure):  # struct usbdevfs_ctrltransfer
    _fields_ = [("bRequestType", ctypes.c_uint8), ("bRequest", ctypes.c_uint8), ("wValue", ctypes.c_uint16),
                ("wIndex", ctypes.c_uint16), ("wLength", ctypes.c_uint16), ("timeout", ctypes.c_uint32),
                ("data", ctypes.c_void_p)]


USBDEVFS_CONTROL = (3 << 30) | (ctypes.sizeof(Control) << 16) | (ord("U") << 8)


def raw(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError:
        return b""


def usb_string(path):  # a USB string as CUPS reads it (through libusb): other than ASCII becomes "?"
    data = raw(path)
    units = data[:-1] if data.endswith(b"\n") else data
    units = units.decode("utf-8", "replace").encode("utf-16-le")
    return "".join(chr(lo) if lo < 128 and not hi else "?" for lo, hi in zip(units[::2], units[1::2]))


def special_cases():  # printers CUPS leaves alone ("blacklist") or prints to although they do not say they are printers
    cases = {}
    for path in glob.glob(QUIRKS + "/*"):
        if os.path.basename(path) == "usb-wifi-print.usb-quirks":  # this script's own: see label_quirks
            continue
        for line in raw(path).decode("ascii", "replace").splitlines():
            m = re.match(r"0x([0-9a-fA-F]{4})\s+(?:0x([0-9a-fA-F]{4})\s+)?(.*)", line)
            if m and re.search(r"\b(blacklist|vendor-class)\b", m.group(3)):
                cases[m.group(1).lower(), (m.group(2) or "0000").lower()] = m.group(3)
    return cases


def interfaces(dev, vendor_class):
    """The classic printer interface (index, alternate setting), or None, and how many interfaces speak IPP over USB."""
    data, want = raw(dev + "/descriptors"), raw(dev + "/bConfigurationValue").strip()
    order, found, ipp, alts, cur, active = [], {}, set(), {}, None, False
    if data:
        i = 18  # after the device descriptor
        while i + 2 <= len(data) and data[i] >= 2:
            d = data[i:i + data[i]]
            if d[1] == 2 and len(d) >= 6:  # a configuration
                active = not want.isdigit() or d[5] == int(want)
                cur = None
            elif d[1] == 4 and len(d) >= 8 and active:  # an interface, or an alternate setting of it
                if d[2] not in order:
                    order.append(d[2])
                alts[d[2]] = alts.get(d[2], -1) + 1
                cur = (order.index(d[2]), alts[d[2]], d[5], d[6], d[7])
                if cur[2:] == (7, 1, 4):
                    ipp.add(d[2])
            elif d[1] == 5 and len(d) >= 4 and cur and d[3] & 3 == 2 and not d[2] & 0x80:  # it takes data
                index, alt, cls, sub, proto = cur
                if proto in (1, 2) and ((cls, sub) == (7, 1) or vendor_class) and proto >= found.get(index, (0, 0))[1]:
                    found[index] = (alt, proto)
            i += data[i]
    else:  # no descriptors file: what the interface folders say
        for index, path in enumerate(sorted(glob.glob(glob.escape(dev) + ":*"))):
            cls, sub, proto = (raw(path + "/bInterface" + n).strip() for n in ("Class", "SubClass", "Protocol"))
            if (cls, sub) == (b"07", b"01"):
                if proto in (b"01", b"02"):
                    found[index] = (0, int(proto))
                elif proto == b"04":
                    ipp.add(index)
    best = max(found, key=lambda n: (found[n][1], -n)) if found else None
    return (None if best is None else (best, found[best][0])), len(ipp)


def ask_identity(dev, index, alt):
    """Asks the printer itself who it is (its IEEE-1284 device id). Linux allows this at any time: it does not take the
    printer away from a print job, and a printer that hangs only costs its own time limit."""
    try:
        node = "%s/%03d/%03d" % (DEVFS, int(raw(dev + "/busnum")), int(raw(dev + "/devnum")))
        fd = os.open(node, os.O_RDWR | os.O_CLOEXEC)
    except (OSError, ValueError):
        return "?", ""
    buf = ctypes.create_string_buffer(1026)
    try:
        fcntl.ioctl(fd, USBDEVFS_CONTROL, Control(0xA1, 0, 0, index << 8 | alt, 1024, ASK_MS, ctypes.addressof(buf)))
    except OSError as e:
        if e.errno in (errno.EPIPE, errno.EINVAL):
            return "yes", ""  # it answers, but has no such id
        return ("?" if e.errno in (errno.EACCES, errno.EPERM, errno.ENOTTY, errno.EBUSY) else "no"), ""
    finally:
        os.close(fd)
    data = buf.raw
    length = data[0] << 8 | data[1]
    if not 14 <= length <= 1024:
        length = min(data[1] << 8 | data[0], 1024)  # some makers store it the wrong way round
    return "yes", (data[2:length].split(b"\0")[0].decode("latin-1") if length >= 14 else "")


def id_values(did):  # the fields of a device id; the rules are those of CUPS' _cupsGet1284Values
    values, rest = {}, did
    while True:
        key, colon, rest = rest.lstrip(SPACE).partition(":")
        rest = rest.lstrip(SPACE)
        if not colon or not rest:
            return values
        value, _, rest = rest.partition(";")
        if key.rstrip(SPACE):
            values[key.rstrip(SPACE)[:255].lower()] = value[:255].rstrip(SPACE)


def first(values, *names):
    return next((values[n] for n in names if n in values), None)


def normalize(name):  # as CUPS' _ppdNormalizeMakeAndModel
    s = name.lstrip(SPACE)
    low = s.lower()
    if s.startswith("("):
        s = s[1:].rpartition(")")[0] or s[1:]
    elif low.startswith("xprint "):
        s = "Xerox " + s
    elif low.startswith("eastman"):
        s = "Kodak " + s[7:]
    elif low.startswith("laserwriter"):
        s = "Apple LaserWriter" + s[11:]
    elif low.startswith("colorpoint"):
        s = "Seiko " + s
    elif low.startswith("fiery"):
        s = "EFI " + s
    elif low.startswith(("ps ", "colorpass")):
        s = "Canon " + s
    elif low.startswith(("designjet", "deskjet")):
        s = "HP " + s
    for old, new in (("agfa", "AGFA"), ("hewlett-packard hp ", "HP "), ("hewlett-packard ", "HP "),
                     ("lexmark international", "Lexmark "), ("herk", "LHAG"), ("linotype", "LHAG")):
        if s.lower().startswith(old):
            s = new + s[len(old):]
            break
    return s.rstrip(SPACE)


def make_and_model(values):  # as CUPS' backendGetMakeModel
    model, maker = first(values, "model", "mdl"), first(values, "manufacturer", "mfg")
    if model is not None:
        if maker is None or model.lower().startswith(maker.lower()):
            return normalize(model)
        return normalize(maker + " " + model)
    text = first(values, "description", "des") or ""
    if len(text) >= 8 and re.search(r"\s", text) and re.search("[A-Za-z]", text):
        return normalize(text)
    return ""


def encode(text, reserved=""):
    return "".join("%%%02X" % ord(c) if c == "%" or c <= " " or ord(c) > 127 or c in reserved else c for c in text)


def device_uri(values, maker, product, serial, index):  # the address CUPS' USB backend gives the printer (make_device_uri)
    mfg, mdl, des = first(values, "manufacturer", "mfg"), first(values, "model", "mdl"), None
    mfg = maker if mfg is None and maker else mfg
    mdl = product if mdl is None and product else mdl
    if mfg is None:
        des = first(values, "description", "des") if mdl is None else None
        mfg = (normalize(mdl if mdl is not None else des) if mdl is not None or des is not None else "Unknown").split(" ")[0]
    else:
        mfg = {"hewlett-packard": "HP", "lexmark international": "Lexmark"}.get(mfg.lower(), mfg)
    if mdl is None:
        mdl = des if des is not None else "Printer" if mfg.lower().startswith("unknown") else "Unknown Model"
    if mdl.lower().startswith(mfg.lower()) and mdl[len(mfg):len(mfg) + 1] in tuple(SPACE):
        mdl = mdl[len(mfg):].lstrip(SPACE)
    options = (["serial=" + serial] if serial else []) + (["interface=%d" % index] if index else [])
    path, mark, query = ("/" + mdl + ("?" + "&".join(options) if options else "")).partition("?")
    return "usb://" + encode(mfg, "\"#/:<>?@[\\]^`{|}") + encode(path) + encode(mark + query)


def decode(text):
    return re.sub("%([0-9A-Fa-f]{2})", lambda m: chr(int(m.group(1), 16)), text)


def norm(name):  # for comparing names: letters and digits only, "Hewlett-Packard" as "hp", no "series" at the end
    return re.sub("series$", "", re.sub("[^a-z0-9]", "", name.lower().replace("hewlett-packard", "hp")))


def queues():
    described, name, found = {}, "", []
    for line in LPSTAT_P.splitlines():
        m = re.match(r"printer (\S+) ", line)
        if m:
            name = m.group(1)
        elif line.strip().startswith("Description:"):
            described[name] = line.split(":", 1)[1].strip()
    for line in LPSTAT_V.splitlines():
        m = re.match(r"device for (\S+): (.+)", line)
        if m:
            found.append((m.group(1), m.group(2), described.get(m.group(1), "")))
    return found


def label_queue(printer, found, only_one):
    """The queue of a label printer, by the rules of the backend that prints on it (Printer.find in usb-label)."""
    for name, uri, _ in found:
        if uri.startswith("usb-label://"):
            options = dict(o.partition("=")[::2] for o in uri.partition("?")[2].split("&"))
            serial = decode(options.get("serial", ""))
            if options.get("id") == printer["ids"] and (serial == printer["serial"] or
                                                        only_one and not (serial and printer["serial"])):
                printer["uri"] = uri
                return name
    return ""


def queue_for(printer, found, taken):
    """The queue that prints on this printer: by its address, else by its serial number, else by its model."""
    names = {norm(n) for n in (printer["mm"], printer["name"], printer["product"]) if norm(n)}
    known = bool(printer["did"] or printer["product"])
    best = (0, "")
    for name, uri, described in found:
        score = 0
        if uri.startswith(("usb://", "hp:/usb/")):
            path, _, query = uri[6 if uri.startswith("usb:") else 8:].partition("?")
            models = {norm(decode(path)), norm(decode(path.partition("/")[2]))}  # with and without the maker
            serial = decode(dict(o.partition("=")[::2] for o in query.split("&")).get("serial", ""))
            same = bool(names & models - {""})
            if printer["uri"] and uri == printer["uri"]:
                score = 4
            elif serial and serial == printer["serial"]:
                score = 3 if same or not known else 0
            elif same and not (serial and serial != "?" and printer["serial"]):
                score = 2
        elif printer["ipp"] and name not in taken and re.match(r"ipps?://(127\.0\.0\.1|localhost|\[::1\]):6\d{4}/", uri):
            score = 1 if norm(described) in names or norm(name) in names else 0
        best = max(best, (score, name), key=lambda b: b[0])
    if best[0] == 1:
        taken.add(best[1])
    return best[1]


def vendor_name(dev):  # the maker by its USB number, from udev's database, for a printer that gives no name
    m = re.search(r"^E:ID_VENDOR_FROM_DATABASE=(.+)$",
                  raw("/run/udev/data/c" + raw(dev + "/dev").decode("ascii", "replace").strip()).decode("utf-8", "replace"), re.M)
    return m.group(1) if m else ""


def main():
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    printers, cases = [], special_cases()
    for path in sorted(glob.glob(glob.escape(SYSFS) + "/*")):
        base = os.path.basename(path)
        if ":" in base or not os.path.exists(path + "/idVendor"):
            continue
        vid, pid = (raw(path + "/id" + n).decode("ascii", "replace").strip().lower() for n in ("Vendor", "Product"))
        case = cases.get((vid, pid), cases.get((vid, "0000"), ""))
        classic, ipp = interfaces(path, "vendor-class" in case)
        if "blacklist" in case or (classic is None and ipp < 2):
            continue
        printers.append(dict(dev=path, path=base, ids=vid + ":" + pid, classic=classic, ipp=ipp >= 2, answers="?", did="",
                             maker=usb_string(path + "/manufacturer"), product=usb_string(path + "/product"),
                             serial=usb_string(path + "/serial")))

    found, taken = queues(), set()
    for p in printers:
        p["queue"] = label_queue(p, found, sum(q["ids"] == p["ids"] for q in printers) == 1)

    def identify(p):
        if p["queue"]:
            p["answers"] = "label"  # it is not asked: it may be printing, and not all of them take that well
        elif p["classic"]:
            p["answers"], p["did"] = ask_identity(p["dev"], *p["classic"])
        if not p["did"]:  # what it told the kernel when it was plugged in
            for f in sorted(glob.glob(glob.escape(p["dev"]) + ":*/ieee1284_id")):
                p["did"] = p["did"] or raw(f).split(b"\0")[0].decode("latin-1")

    threads = [threading.Thread(target=identify, args=(p,), daemon=True) for p in printers]
    for t in threads:
        t.start()
    for t in threads:
        t.join(ASK_MS / 1000 + 5)
    for p in printers:
        values = id_values(p["did"])
        maker, product = p["maker"], p["product"]
        p["mm"] = make_and_model(values)
        if not p["mm"] and product:
            p["mm"] = normalize(product if not maker or product.lower().startswith(maker.lower()) else maker + " " + product)
        # Without an answer and without an id, its address is not known: CUPS makes it from the id.
        if not p["queue"]:
            p["uri"] = device_uri(values, maker, product, p["serial"], p["classic"][0]) \
                if p["classic"] and (p["did"] or p["answers"] == "yes") else ""
        p["name"] = p["mm"] or "%s printer (USB id %s)" % (vendor_name(p["dev"]) or "USB", p["ids"])
        kind = "+".join(["usb"] * bool(p["classic"]) + ["ipp"] * p["ipp"])
        line = (p["path"], p["ids"], kind, p["answers"], p["queue"] or queue_for(p, found, taken), p["uri"],
                p["did"].encode("latin-1", "replace").decode("utf-8", "replace"), p["mm"], p["name"])
        print("\x1f".join(re.sub(r"[\x00-\x1f\x7f]", " ", str(field)) for field in line))
    sys.stdout.flush()
    os._exit(0)  # do not wait for a printer that still hangs


main()
__USB_PRINTERS_PY__
}

# Prints "uri US device-id US make-and-model" (US = \x1f) for each USB printer CUPS itself finds within 28 seconds
# (its limit for a request is 30). The options have to come before -v: lpinfo starts its search as soon as it reads that.
cups_usb_devices() {
  { timeout 45 lpinfo --timeout 28 -l --include-schemes usb -v 2>/dev/null || true; } | awk '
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

# The kernel's own list of USB devices, printers or not: for --diagnose, and to tell HP printers, which scan with
# HP's own driver.

sysfs_text() {  # the text in a sysfs file on one line; nothing if there is no such file
  [[ -r $1 ]] || return 0
  tr -d '\000-\037' <"$1" 2>/dev/null || true
}

# One line per USB device: "bus-path US vendor:product US maker US model US interfaces", where the
# interfaces are class, subclass and protocol as 6 digits (070102 is a printer; 070104 one with IPP).
usb_sysfs_list() {
  local iface name dev
  local -A ifaces=()
  for iface in "$USB_SYSFS"/*:*; do
    [[ -r $iface/bInterfaceClass ]] || continue
    name=${iface##*/}; dev=${name%%:*}
    ifaces[$dev]+="${ifaces[$dev]:+ }$(sysfs_text "$iface/bInterfaceClass")$(sysfs_text "$iface/bInterfaceSubClass")$(sysfs_text "$iface/bInterfaceProtocol")"
  done
  for dev in "${!ifaces[@]}"; do
    [[ -r $USB_SYSFS/$dev/idVendor ]] || continue
    printf '%s\037%s:%s\037%s\037%s\037%s\n' "$dev" \
      "$(sysfs_text "$USB_SYSFS/$dev/idVendor")" "$(sysfs_text "$USB_SYSFS/$dev/idProduct")" \
      "$(sysfs_text "$USB_SYSFS/$dev/manufacturer")" "$(sysfs_text "$USB_SYSFS/$dev/product")" "${ifaces[$dev]}"
  done | LC_ALL=C sort
}

usb_printers_seen() {  # the devices of usb_sysfs_list that have a printer interface (class 07)
  usb_sysfs_list | awk -F '\037' '$5 ~ /(^| )07[0-9a-f][0-9a-f][0-9a-f][0-9a-f]( |$)/'
}

hp_printer_connected() {  # is a USB printer of HP's (USB vendor 03f0) plugged in and switched on?
  usb_printers_seen | awk -F '\037' '$2 ~ /^03f0:/ { found = 1 } END { exit !found }'
}

package_installed() {
  dpkg-query -W -f='${Status}\n' "$1" 2>/dev/null | grep -q "install ok installed"
}

# HP's scanner driver is two packages: libsane-hpaio, and hplip-data, which holds the table of HP models
# (models.dat) that the driver looks every printer up in. Without the table it does not know the printer
# is a scanner at all, and the scan finds nothing; libsane-hpaio does not depend on it.
hpaio_installed() { package_installed libsane-hpaio && package_installed hplip-data; }

# Fills DRIVER_LIST with all the drivers CUPS has (lpinfo -l -m), unless it has them already. The first time after
# drivers were installed, CUPS reads through thousands of files for that, and since a security update of 2026 it ends
# every request that takes longer than 30 seconds. So ask again if nothing comes: by then the files are in memory.
load_drivers() {
  local n
  for n in 1 2 3 4 5 6 7 8; do
    [[ -z $DRIVER_LIST ]] || return 0
    if (( n == 2 )); then info "CUPS is reading through its drivers. The first time, that can take a few minutes..."; fi
    if (( n > 1 )); then sleep 1; fi
    DRIVER_LIST=$(LC_ALL=C lpinfo -l -m 2>/dev/null) || DRIVER_LIST=""
  done
  [[ -n $DRIVER_LIST ]]
}

# Find the driver (PPD) for a printer by matching its manufacturer/model against the
# list of all drivers (`lpinfo -m` cannot filter reliably). Exact matches only: a wrong
# driver prints garbage, so printing nothing and saying so is better than guessing.
# Prints the PPD name, or nothing. Among matches, prefers ones that need no proprietary plugin,
# then the printer maker's own driver (HP's, from HPLIP, for HP printers), then recommended ones.
pick_driver() {  # pick_driver <device-id> <make-and-model>
  # shellcheck disable=SC2016  # awk program, not shell
  printf '%s\n' "$DRIVER_LIST" | awk -v did="$1" -v mm="$2" '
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
    function flush(   rm, rd, name, text, tier, score, own) {
      if (rname == "") return
      rm = mfgname(rdid); rd = model(rdid, rm)
      tier = 0
      if (pd != "" && rd == pd && (pm == "" || rm == "" || rm == pm)) tier = 2
      else {
        text = rmm; sub(/,.*/, "", text); sub(/ Foomatic\/.*/, "", text); sub(/ - .*/, "", text); sub(/ \(recommended\)/, "", text)
        if (pmm != "" && norm(text) == pmm) tier = 1
      }
      if (tier) {
        own = (rmm ~ /hpcups/ || rname ~ /hpcups|hplip|postscript-hp/)  # HPs drivers: hpcups and its PostScript PPDs
        score = tier * 100 + (rmm ~ /proprietary/ ? 0 : 10) + (own ? 7 : 0) + (rmm ~ /recommended/ ? 5 : 0)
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

is_hp() {  # is_hp <device-id> <make-and-model>
  [[ ${1,,} =~ (^|;)(mfg|manufacturer):(hp|hewlett-packard)\; || ${2,,} == "hp "* || ${2,,} == hewlett-packard* ]]
}

hp_driver_installed() {
  dpkg-query -W -f='${Status}\n' printer-driver-hpcups 2>/dev/null | grep -q "install ok installed"
}

# HP's own Linux driver is HPLIP (its printing part is "hpcups"). HP publishes it as open source
# and the distribution ships it, so unlike Canon's it comes from apt rather than a download from
# the maker. It normally arrives with printer-driver-all; this makes sure an HP printer gets it.
install_hp_driver() {
  info "HP printers use HP's own Linux driver (HPLIP). Installing it..."
  if apt_install printer-driver-hpcups; then
    wait_for_cups
    info "Installed HP's driver."
    return 0
  fi
  warn "Could not install HP's driver (see the apt errors above)."
  missing_updates_hint
  return 1
}

# How to describe a driver in messages: the printer maker's own, or just its name.
driver_label() {  # driver_label <ppd>
  case $1 in
    *hpcups*|hplip:*) printf "HP's own driver (HPLIP): %s" "$1" ;;
    CNRCUPS*|*/CNRCUPS*) printf "Canon's own driver (UFR II): %s" "$1" ;;
    *) printf 'driver %s' "$1" ;;
  esac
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
  if is_hp "$1" "$2"; then
    info "  HP driver:       $(hp_driver_installed && echo 'installed (HPLIP hpcups)' || echo 'not installed')"
  fi
  hits=$(printf '%s\n' "$DRIVER_LIST" | awk '
    /^Model:/                  { sub(/^Model:[ \t]+name = /, ""); name = $0 }
    /^[ \t]+make-and-model = / { sub(/^[ \t]+make-and-model = /, ""); print name " " $0 }' |
    grep -iF -- "$model" | head -n 5 || true)
  info "  Installed drivers mentioning '$model':"
  while IFS= read -r line; do info "    $line"; done <<<"${hits:-(none)}"
}

# Normalized make and model, for comparing names: lowercase letters and digits only,
# "Hewlett-Packard" as "hp", no trailing "series".
norm_model() {  # norm_model <make-and-model>
  local s=${1,,}
  s=${s//hewlett-packard/hp}; s=${s//[^a-z0-9]/}; s=${s%series}
  printf '%s' "$s"
}

# Prints "queue US device-uri" (US = \x1f) for each printer on this machine that is connected by
# USB: directly, or through ipp-usb, which serves USB printers on local ports from 60000 up.
usb_queues() {
  { LC_ALL=C lpstat -v 2>/dev/null || true; } | awk '
    /^device for / {
      name = $3; sub(/:$/, "", name); uri = $4
      if (uri ~ /^usb(-label)?:\/\// || uri ~ /^ipps?:\/\/(127\.0\.0\.1|localhost):6[0-9][0-9][0-9][0-9]\//)
        printf "%s\037%s\n", name, uri
    }'
}

queue_at() {  # queue_at <uri>: the queue that prints to this address, if there is one
  usb_queues | uri=$1 awk -F '\037' '$2 == ENVIRON["uri"] && name == "" { name = $1 } END { print name }'
}

queue_address() {  # queue_address <queue>
  usb_queues | awk -F '\037' -v queue="$1" '$1 == queue { print $2 }'
}

queue_description() {  # queue_description <queue>: the name people see, e.g. "Canon MF3010"
  { LC_ALL=C lpstat -l -p "$1" 2>/dev/null || true; } |
    sed -n '/^[[:space:]]*Description: /{s/^[[:space:]]*Description: //p;q}'
}

# A free queue name made from the make and model, e.g. "HP_Ink_Tank_310". The name ends up in
# the printer's network address, so it is kept to letters, digits and "_".
queue_name_for() {  # queue_name_for <make-and-model>
  local ascii base name n=2
  ascii=$(LC_ALL=C.UTF-8 iconv -f UTF-8 -t ASCII//TRANSLIT <<<"$1" 2>/dev/null) || ascii=$1  # "É" -> "E"
  base=$(LC_ALL=C sed -E -e 's/[[:space:]]+series[[:space:]]*$//I' -e 's/[^A-Za-z0-9]+/_/g' -e 's/^_+|_+$//g' <<<"$ascii")
  base=${base:0:60}; base=${base:-Printer}
  name=$base
  while lpstat -p "$name" >/dev/null 2>&1; do name=${base}_$n; n=$((n + 1)); done
  printf '%s' "$name"
}

# The make and model an ipp-usb printer reports over IPP (needs ipptool, from cups-ipp-utils).
ippusb_model() {  # ippusb_model <uri>
  command -v ipptool >/dev/null || return 0
  { timeout 20 ipptool -T 10 -tv "$1" get-printer-attributes.test 2>/dev/null || true; } |
    sed -n '/^[[:space:]]*printer-make-and-model (/{s/^[^=]*= //p;q}'
}

add_queue() {  # add_queue <queue> <uri> <description> <lpadmin driver args...>
  local name=$1 uri=$2 desc=$3 err; shift 3
  # retry-job: keep jobs and retry when the printer is off/unplugged instead of stopping the queue. (For a label printer
  # it is another one: see setup_label_printer.)
  if err=$(lpadmin -p "$name" -E -v "$uri" -D "$desc" -o printer-is-shared=true -o printer-error-policy=retry-job \
             "$@" 2>&1); then
    return 0
  fi
  info "  $(grep -vi deprecated <<<"$err" | tail -n 1)"
  lpadmin -x "$name" 2>/dev/null || true  # a failed lpadmin can leave a half-made queue behind
  return 1
}

# For a printer that already has a queue: leave it as it is (devices already use its address),
# but give a queue from an older version of this script, named "USB_Printer" and described by
# that same name, the printer's real name to show on the web page and on phones.
already_set_up() {  # already_set_up <queue> <make-and-model>
  local desc
  desc=$(queue_description "$1")
  if [[ ( -z $desc || $desc == "$1" ) && -n $2 && $2 != *://* ]] && lpadmin -p "$1" -D "$2" 2>/dev/null; then
    desc=$2
  fi
  info "Already set up: ${desc:-$1} (queue '$1')"
}

# ------------------------------------------------------------ label printers
# Label printers (TSC, Zebra, ...) understand their own command language, not PDF or PostScript, and
# CUPS has no driver for most of them. Each one gets a "raw" queue (CUPS hands the data to the
# printer untouched); the web app turns PDFs and images into the printer's language. labels.json
# tells the app which queues those are and what it needs to know about them.

# The value of a field of an IEEE-1284 device id such as "MFG:TSC;CMD:TSPL;MDL:TE244;": the first of
# the given keys that is there.
did_field() {  # did_field <device-id> <key>...
  local -a parts=(); local part key id=$1; shift
  IFS=';' read -ra parts <<<"$id" || true
  for key in "$@"; do
    for part in ${parts[@]+"${parts[@]}"}; do
      part=${part#"${part%%[![:space:]]*}"}  # some printers put a space after the ";"
      if [[ ${part^^} == "${key^^}:"* ]]; then printf '%s' "${part#*:}"; return 0; fi
    done
  done
  return 1
}

is_tsc() {  # is_tsc <lower-case maker>: "tsc" or "tsc auto id technology", not just anything that starts with those letters
  [[ $1 == tsc || $1 == "tsc "* || $1 == tsc-* ]]
}

# The command language of a label printer, from what it reports about itself (its "CMD:" field) or, if
# that says nothing, from the maker: tspl (TSC and many others), zpl or epl (Zebra and copies of it).
# "unknown" for a label printer whose own language is none of those; nothing, and a non-zero exit
# status, for a printer that is not a label printer.
label_language() {  # label_language <device-id> <make-and-model>
  local cmds make model compact tok tspl=0 zpl=0 epl=0
  local -a toks=()
  cmds=$(did_field "$1" CMD "COMMAND SET" COMMANDSET || true)
  cmds=${cmds^^}; cmds=${cmds//[,;\/]/ }
  read -ra toks <<<"$cmds" || true
  for tok in ${toks[@]+"${toks[@]}"}; do  # whole words: Godex's "EZPL" is not ZPL
    case $tok in
      TSPL|TSPL2|TSPL-EZ|TSPL_EZ|TSPLEZ) tspl=1 ;;
      ZPL|ZPL2|ZPLII|ZPL-II|ZPL_II) zpl=1 ;;
      EPL|EPL2|EPL-2|EPL_2) epl=1 ;;
    esac
  done
  if (( tspl )); then echo tspl; return 0; fi
  if (( zpl )); then echo zpl; return 0; fi
  if (( epl )); then echo epl; return 0; fi
  make=$(did_field "$1" MFG MANUFACTURER || true); make=${make:-${2%% *}}; make=${make,,}
  model=$(did_field "$1" MDL MODEL || true); model=${model:-$2}; model=${model,,}
  compact=${model//[^a-z0-9]/}
  case $make in
    tsc|"tsc "*|tsc-*) echo tspl ;;
    zebra*|eltron*|ztc*)  # the old Eltron models (LP / TLP 28xx) speak EPL; their "-Z" versions and all newer ones ZPL
      if [[ $compact =~ (tlp|lp)2[0-9]{3}z$ ]]; then echo zpl
      elif [[ $compact =~ (tlp|lp)(2[0-9]{3}|3742) ]]; then echo epl
      else echo zpl; fi ;;
    godex*|argox*|sato*|datamax*|intermec*|honeywell*|postek*) echo unknown ;;
    *) return 1 ;;
  esac
}

# "dpi head_mm": the resolution and the printable width of a label printer, guessed from its model
# name. The guess can be changed in labels.json, or on the web page (Advanced).
label_defaults() {  # label_defaults <device-id> <make-and-model>
  local make model dpi=203 head=104
  make=$(did_field "$1" MFG MANUFACTURER || true); make=${make:-${2%% *}}; make=${make,,}
  model=$(did_field "$1" MDL MODEL || true); model=${model:-$2}; model=${model,,}
  if [[ $model =~ ([0-9]{3})[[:space:]-]*dpi ]]; then  # "ZTC ZD420-203dpi ZPL"
    dpi=${BASH_REMATCH[1]}
  elif is_tsc "$make" && [[ $model =~ [a-z]{2,3}-?([0-9])[0-9]{2} ]]; then  # TSC: TE244 is 203 dpi, TE344 300, TX600 600
    case ${BASH_REMATCH[1]} in 3) dpi=300 ;; 6) dpi=600 ;; esac
  fi
  if is_tsc "$make" && [[ $model =~ (te|ta|da|tc|tx)[0-9] ]]; then head=108; fi  # 4.25 inch print head
  printf '%s %s' "$dpi" "$head"
}

# Records, for the web app, that a queue is a label printer. An entry that is there already is kept,
# so a value changed by hand survives running this script again (only a language still "unknown" is filled in).
labels_remember() {  # labels_remember <queue> <language> <dpi> <head_mm> <make-and-model>
  install -d -m 755 "$STATE_DIR"
  python3 -I - "$LABELS_FILE" "$@" <<'PY'
import json, os, sys, tempfile
path, queue, language, dpi, head, model = sys.argv[1:7]
try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
except (OSError, ValueError):
    data = {}
if not isinstance(data, dict):
    data = {}
entry = data.get(queue)
if not isinstance(entry, dict):
    entry = {}
if entry.get("language") in (None, "", "unknown"):  # "unknown" is only a placeholder; a value set by hand stays
    entry["language"] = language
entry.setdefault("dpi", int(dpi))
entry.setdefault("head_mm", int(head))
entry["model"] = model
data[queue] = entry
# A new file with a name of its own: the folder belongs to the web app, so never write through a file that is there
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".labels-")
with open(fd, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
    os.fchmod(f.fileno(), 0o644)
os.replace(tmp, path)
PY
}

# Forgets the label printers whose queue no longer exists, and notes the addresses of the others: with those, the web
# app can see which of them are switched on.
labels_sync() {
  local queues
  [[ -f $LABELS_FILE ]] || return 0
  queues=$({ LC_ALL=C lpstat -v 2>/dev/null || true; } | sed -n 's/^device for \([^ ]*\): \(.*\)$/\1 \2/p')
  [[ -n $queues ]] || return 0  # none at all: CUPS may be restarting, so nothing is forgotten
  python3 -I - "$LABELS_FILE" "$queues" <<'PY'
import json, os, sys, tempfile
path, queues = sys.argv[1], dict(line.split(" ", 1) for line in sys.argv[2].splitlines())
try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
except (OSError, ValueError):
    sys.exit(0)
if not isinstance(data, dict):
    sys.exit(0)
new = {k: dict(v, address=queues[k]) if isinstance(v, dict) else v for k, v in data.items() if k in queues}
if new != data:
    data = new
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".labels-")
    with open(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
        os.fchmod(f.fileno(), 0o644)
    os.replace(tmp, path)
PY
}

is_label_queue() {  # is_label_queue <queue>
  [[ -f $LABELS_FILE ]] &&
    python3 -I -c 'import json, sys; sys.exit(0 if sys.argv[2] in json.load(open(sys.argv[1])) else 1)' "$LABELS_FILE" "$1" 2>/dev/null
}

# The web app needs Pillow (to draw the label) and Ghostscript (to read PDFs) for label printers.
ensure_label_support() {
  (( LABEL_SUPPORT_CHECKED )) && return 0
  LABEL_SUPPORT_CHECKED=1
  command -v gs >/dev/null || apt_install ghostscript || warn "Ghostscript is missing: PDFs cannot be printed on label printers."
  if ! python3 -c 'import PIL' 2>/dev/null; then
    if apt_install python3-pil; then
      systemctl try-restart "$APP" 2>/dev/null || true  # the web app looks for it when it starts
    else
      warn "python3-pil is missing: images and PDFs cannot be printed on label printers."
    fi
  fi
  return 0
}

# Label printers are printed on through a CUPS backend of this script (see write_label_backend for the reasons). It is
# installed, or brought up to date, once in a run of this script.
install_label_backend() {
  local user
  if (( LABEL_BACKEND_READY )); then return 0; fi
  [[ -d ${LABEL_BACKEND%/*} ]] || return 1
  user=$(cups_user)
  install -d -m 755 -o "$user" "$LABEL_JOBS" || return 1
  # a new file, then a rename: a print job may be using the old one at this moment
  write_label_backend "${LABEL_BACKEND%/*}/.usb-label.new" && chmod 755 "${LABEL_BACKEND%/*}/.usb-label.new" &&
    mv -f "${LABEL_BACKEND%/*}/.usb-label.new" "$LABEL_BACKEND" || return 1
  LABEL_BACKEND_READY=1
}

# The backend may be from an earlier version of this script. Or it is missing although a queue needs it, because the files
# were removed and the queue was not. CUPS stops such a queue, and starts it again only when it is told to. What was
# printed of its unfinished jobs is not known any more, so they must not be sent.
refresh_label_backend() {
  local name uri
  if [[ -e $LABEL_BACKEND ]]; then install_label_backend || true; fi
  while IFS=$'\x1f' read -r name uri; do
    [[ $uri == usb-label://* ]] || continue
    install_label_backend || return 0
    if { LC_ALL=C lpstat -l -p "$name" 2>/dev/null || true; } | grep -q "Backend $LABEL_BACKEND does not exist"; then
      end_label_jobs "$name" "" && cupsenable "$name" 2>/dev/null || true
    fi
  done < <(usb_queues)
}

cups_user() {  # the user CUPS runs its backends as
  local user
  user=$(sed -n 's/^[[:space:]]*User[[:space:]]\{1,\}\([^[:space:]]*\).*/\1/p' /etc/cups/cups-files.conf 2>/dev/null | tail -n 1)
  printf '%s' "${user:-lp}"
}

# The address of a label printer for that backend, made from the one for CUPS' own USB backend: with the USB id, by which
# it can be found without asking it. Nothing if the backend does not find the printer by it, for example because the
# kernel does not list the USB devices (some containers).
label_address() {  # label_address <bus path> <USB id> <usb://...>
  local name=${3#usb} serial address
  [[ -n $1 && -n $2 && $3 == usb://* ]] || return 0
  serial=$(sed -n 's/.*[?&]\(serial=[^&]*\).*/\1\&/p' <<<"$3")
  name=${name%%\?*}
  for address in "usb-label$name?${serial}id=$2" "usb-label$name?id=$2"; do
    if [[ $(runuser -u "$(cups_user)" -- "$LABEL_BACKEND" --find "$address" 2>/dev/null </dev/null) == "$1" ]]; then
      printf '%s' "$address"
      return 0
    fi
  done
}

# Where the backend cannot be used, CUPS' own one has to do. It listens to a printer while it sends a job and for 7
# seconds after it, and then gives the printer back to the kernel's driver, which talks to it once more. A label printer
# has nothing to say, and many do not take all that well: CUPS itself leaves it out for Zebra, Godex, Intermec and
# others (see /usr/share/cups/usb), but it does not know TSC.
LABEL_USB_OPTIONS=(-o usb-unidir-default=true -o usb-no-reattach-default=true)
# A job that was cut off is not sent again from the start: some of its labels may be printed already.
LABEL_POLICY=(-o printer-error-policy=abort-job)

# CUPS' own USB backend opens every printer to see which one it is, before each job for any of the printers and in every
# search for printers. This tells it to leave alone the label printers that do not need it.
label_quirks() {
  local queues lines
  [[ -d ${LABEL_QUIRKS%/*} ]] || return 0
  queues=$(LC_ALL=C lpstat -v 2>/dev/null || true)
  [[ $queues == *"device for "* ]] || return 0  # none at all: CUPS may be restarting
  lines=$(awk '
    /^device for / {
      name = $4; sub(/^[^:]*:/, "", name); sub(/\?.*/, "", name)
      if ($4 ~ /^usb:/) other[name] = 1  # one of the same model that does need it
      if ($4 ~ /^usb-label:/ && split($4, part, /[?&]id=/) == 2) id[substr(part[2], 1, 9)] = name
    }
    END { for (i in id) if (!(id[i] in other)) printf "0x%s 0x%s blacklist\n", substr(i, 1, 4), substr(i, 6, 4) }
    ' <<<"$queues" | sort)
  if [[ -z $lines ]]; then rm -f "$LABEL_QUIRKS"; return 0; fi
  lines="# Written by $APP's install.sh: CUPS prints on these label printers through its backend \"usb-label\"."$'\n'"$lines"
  [[ $(cat "$LABEL_QUIRKS" 2>/dev/null || true) == "$lines" ]] || printf '%s\n' "$lines" >"$LABEL_QUIRKS"
}

# The queue of a label printer that an earlier version of this script made goes through CUPS' own USB backend: it gets
# the address for the other one. If that is not possible (yet, because the printer is switched off), it gets at least
# the settings above.
update_label_queue() {  # update_label_queue <queue> [<bus path> <USB id>]
  local old new policy done_before=${SETUP_STATUS%/*}/updated-$1
  old=$(queue_address "$1")
  if [[ $old != usb://* ]] || ! is_label_queue "$1"; then return 0; fi
  install_label_backend || true
  new=$(label_address "${2:-}" "${3:-}" "$old")
  # CUPS writes its file up to half a minute after a change, so this script makes a note of its own
  if [[ -e $done_before ]]; then policy=abort-job
  else policy=$(awk -v queue="$1>" '/^</ { here = $2 == queue } here && $1 == "ErrorPolicy" { print $2 }' "$PRINTERS_CONF" 2>/dev/null || true); fi
  if [[ -z $new && $policy == abort-job ]]; then return 0; fi
  end_label_jobs "$1" "$policy" || return 0
  if [[ -n $new ]] && lpadmin -p "$1" -v "$new" "${LABEL_POLICY[@]}" 2>/dev/null; then
    info "$(queue_description "$1"): from now on, printed labels are not printed again after it was switched off."
  elif lpadmin -p "$1" "${LABEL_POLICY[@]}" "${LABEL_USB_OPTIONS[@]}" 2>/dev/null; then
    install -d -m 755 "${done_before%/*}" && : >"$done_before" || true
  fi
}

# Changing a queue starts the job that it is printing again, from the first label. So there must be none.
end_label_jobs() {  # end_label_jobs <queue> <its error policy>
  local jobs waited=0
  jobs=$({ LC_ALL=C lpstat -o "$1" 2>/dev/null || true; } | awk '{ print $1 }')
  [[ -n $jobs ]] || return 0
  if [[ $2 != abort-job ]]; then  # there may be some that were cut off and wait to be sent again
    warn "$(queue_description "$1"): cancelled $(wc -l <<<"$jobs") unfinished job(s), which could have printed labels a second time."
    info "  If labels are missing, print them again from the web page: it can also print only some of them."
    # shellcheck disable=SC2086  # one argument for each job
    cancel $jobs 2>/dev/null || true
  fi
  while [[ -n $({ LC_ALL=C lpstat -o "$1" 2>/dev/null || true; }) ]]; do
    (( waited < 60 )) || return 1  # a long job: the next time that the printer is switched on
    sleep 1
    waited=$(( waited + 1 ))
  done
}

# A label printer: a raw queue, and its entry in labels.json.
setup_label_printer() {  # setup_label_printer <uri> <device-id> <make-and-model> <language> [<bus path> <USB id>]
  local uri=$1 did=$2 mm=$3 lang=$4 name dpi head how address
  info "This is a label printer; it is set up so that the web page can print PDFs and images on it."
  ensure_label_support
  read -r dpi head < <(label_defaults "$did" "$mm")
  name=$(queue_name_for "${mm:-Label printer}")
  install_label_backend || true
  address=$(label_address "${5:-}" "${6:-}" "$uri")
  if ! { [[ -n $address ]] && add_queue "$name" "$address" "${mm:-$name}" -m raw "${LABEL_POLICY[@]}"; } &&
     ! add_queue "$name" "$uri" "${mm:-$name}" -m raw "${LABEL_POLICY[@]}" "${LABEL_USB_OPTIONS[@]}"; then
    warn "Could not set up the label printer '${mm:-$uri}'"
    SETUP_REASON="CUPS did not accept it."
    return 1
  fi
  labels_remember "$name" "$lang" "$dpi" "$head" "${mm:-$name}"
  case $lang in
    tspl) how="TSPL" ;; zpl) how="ZPL" ;; epl) how="EPL" ;;
    *) how="" ;;
  esac
  if [[ -n $how ]]; then
    info "Added '$name' as a label printer ($how, $dpi dpi)"
  else
    info "Added '$name' as a label printer. Its command language is not known: on the web page, under"
    info "Advanced, choose TSPL, ZPL or EPL if it understands one; files that hold printer commands print as they are."
  fi
}

# A label printer's queue from an earlier run: make sure labels.json still lists it (for example
# after that file was deleted). Ordinary queues, which have a driver file, are not touched.
refresh_label_entry() {  # refresh_label_entry <queue> <device-id> <make-and-model>
  local lang dpi head
  lang=$(label_language "$2" "$3" || true)
  [[ -z $lang || $lang == unknown ]] && lang=${LABEL_LANGUAGE:-$lang}
  [[ -n $lang && ! -e /etc/cups/ppd/$1.ppd ]] || return 0
  read -r dpi head < <(label_defaults "$2" "$3")
  labels_remember "$1" "$lang" "$dpi" "$head" "${3:-$1}"
}

# Picks a driver for one USB printer and creates its queue. Returns non-zero if it cannot.
setup_usb_printer() {  # setup_usb_printer <uri> <device-id> <make-and-model> [<bus path> <USB id>]
  local uri=$1 did=$2 mm=$3 ppd name lang _
  info "Found: ${mm:-$uri}"
  lang=$(label_language "$did" "$mm" || true)
  [[ $lang == unknown && -n $LABEL_LANGUAGE ]] && lang=$LABEL_LANGUAGE
  if [[ -n $lang ]]; then  # a label printer has no driver to look for
    setup_label_printer "$uri" "$did" "$mm" "$lang" "${4:-}" "${5:-}"
    return
  fi
  # The printer maker's own driver: HP's comes with the distribution, Canon's from Canon.
  if is_hp "$did" "$mm" && ! hp_driver_installed && install_hp_driver; then
    DRIVER_LIST=""  # there are new ones
  fi
  if ! load_drivers; then
    warn "CUPS did not list its drivers, so '${mm:-$uri}' could not be set up. Please run this again: $(rerun)"
    SETUP_REASON="The Pi was too busy to list its drivers. Switch the printer off and on again to retry."
    return 1
  fi
  ppd=$(pick_driver "$did" "$mm")
  if [[ -z $ppd ]] && is_canon "$did" "$mm" && ! canon_driver_installed && install_canon_driver; then
    for _ in 1 2 3; do  # CUPS has just been restarted by the driver package
      DRIVER_LIST=""
      if load_drivers; then ppd=$(pick_driver "$did" "$mm"); fi
      [[ -n $ppd ]] && break
      sleep 2
    done
  fi
  if [[ -z $ppd && -n $LABEL_LANGUAGE ]]; then  # --label-printer: what no driver fits is a label printer
    setup_label_printer "$uri" "$did" "$mm" "$LABEL_LANGUAGE" "${4:-}" "${5:-}"
    return
  fi
  if [[ -z $ppd ]]; then
    warn "No driver found for '${mm:-$uri}'. See 'Troubleshooting' in README.md."
    explain_no_driver "$did" "$mm"
    SETUP_REASON="No driver was found for it."
    if ! is_hp "$did" "$mm" && ! is_canon "$did" "$mm"; then
      info "  A label or barcode printer? Run this again as: $(rerun --label-printer tspl)"
      info "  (tspl for TSC and most others, zpl for Zebra, epl for old Zebra / Eltron models)"
      SETUP_REASON+=" If it is a label printer, run on the Pi: $(rerun --label-printer tspl)"
    fi
    return 1
  fi
  name=$(queue_name_for "${mm:-USB printer}")
  if add_queue "$name" "$uri" "${mm:-$name}" -m "$ppd"; then
    info "Added '$name' using $(driver_label "$ppd")"
    return 0
  fi
  warn "Could not set up '${mm:-$uri}' with driver $ppd"
  SETUP_REASON="CUPS did not accept its driver."
  return 1
}

# Tells the web page about a printer that is being set up or could not be: "working", "ready", "failed" (with the
# reason), "silent" (set up, but it does not answer), or "forget" (nothing to say any more).
setup_status() {  # setup_status <bus path> <state> [<name>] [<reason>]
  [[ $2 != forget || -f $SETUP_STATUS ]] || return 0
  install -d -m 755 "${SETUP_STATUS%/*}" 2>/dev/null || return 0
  python3 -I - "$SETUP_STATUS" "$USB_SYSFS" "$$" "$1" "$2" "${3:-}" "${4:-}" 2>/dev/null <<'PY' || true
import fcntl, json, os, sys, tempfile, time
path, sysfs, pid, usb, state, name, reason = sys.argv[1:8]
lock = os.open(os.path.dirname(path), os.O_RDONLY)
fcntl.flock(lock, fcntl.LOCK_EX)  # the installer, auto detect and --watch may write it at the same time

def devnum(dev):  # the kernel gives a device a new number every time it is plugged in or switched on
    try:
        with open("%s/%s/devnum" % (sysfs, dev)) as f:
            return f.read().strip()
    except OSError:
        return ""

try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
except (OSError, ValueError):
    data = {}
data = {k: v for k, v in data.items() if devnum(k) and v.get("devnum") == devnum(k)}
if state != "forget":
    now = time.clock_gettime(time.CLOCK_BOOTTIME)  # the Pi has no battery-backed clock: its time of day may still jump
    data[usb] = {"name": name, "state": state, "reason": reason, "devnum": devnum(usb), "time": now, "pid": int(pid)}
elif data.get(usb, {}).get("state") != "ready":  # "it is ready" stays on the page for a moment
    data.pop(usb, None)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
with open(fd, "w", encoding="utf-8") as f:
    json.dump(data, f)
    os.fchmod(f.fileno(), 0o644)
os.replace(tmp, path)
PY
}

# Sets up every connected USB printer that has no queue yet, and leaves the others as they are. Used by the installer
# and by auto detect. A printer that was switched on a moment ago may say who it is only after its own start-up, which
# can take a minute: it gets time for that, without holding up the others.
connect_printers() {
  local path ids kind answers queue uri did mm name key waiting announced="|" told="|"
  local start=$SECONDS patience=60 ports=0 all_ipp=0 ipp_failed=0 ask_cups=0
  local -A result=() driverless=()  # result: "known" (it had a queue), "ready" (it has one now), or why it has none
  if (( HOTPLUG )); then patience=180; fi  # nobody is watching it wait
  while :; do
    waiting=0
    FOUND_PRINTERS=$(usb_printers)
    while IFS=$'\x1f' read -r path ids kind answers queue uri did mm name; do  # the web page says so at once
      if [[ -n $path && -z $queue && -z ${result[$path]:-} && $announced != *"|$path $name|"* ]]; then
        setup_status "$path" working "$name"
        announced+="$path $name|"
      fi
    done <<<"$FOUND_PRINTERS"
    connect_ipp_printers
    all_ipp=$(awk -F '\037' '$3 ~ /ipp/ { n++ } END { print n + 0 }' <<<"$FOUND_PRINTERS")

    while IFS=$'\x1f' read -r path ids kind answers queue uri did mm name; do
      [[ -n $path && -z ${result[$path]:-} ]] || continue
      key=$(norm_model "$mm")
      if [[ -z $queue && -n $uri ]]; then queue=$(queue_at "$uri"); fi  # in case CUPS was restarting a moment ago
      if [[ $kind == *ipp* ]] &&
         { (( ports >= all_ipp && ! ipp_failed )) || [[ -n $key && -n ${driverless[$key]:-} ]]; }; then
        result[$path]=ready  # done by connect_ipp_printers
      elif [[ -n $queue ]]; then
        already_set_up "$queue" "$mm"
        if [[ $answers != label ]] || ! is_label_queue "$queue"; then refresh_label_entry "$queue" "$did" "$mm"; fi
        update_label_queue "$queue" "$path" "$ids"
        result[$path]=known
      elif [[ $kind == *ipp* ]] && (( ! ipp_failed && SECONDS - start < 30 )) && command -v ipp-usb >/dev/null; then
        waiting=1  # ipp-usb needs a moment to find it
      elif [[ -n $uri ]]; then
        SETUP_REASON=""
        if setup_usb_printer "$uri" "$did" "$mm" "$path" "$ids" </dev/null; then result[$path]=ready
        else result[$path]=${SETUP_REASON:-CUPS did not accept it.}; fi
      elif [[ $kind == ipp ]]; then
        warn "$name only speaks IPP over USB, and ipp-usb does not serve it."
        info "  See: systemctl status ipp-usb"
        result[$path]="It needs the ipp-usb service, which does not serve it."
      elif [[ $answers == "?" ]]; then
        ask_cups=1  # this system does not let this script talk to the printer: maybe it lets CUPS
        result[$path]="The Pi could not find out what printer this is."
      elif (( SECONDS - start < patience )); then
        waiting=1
        if [[ $told != *"|$path|"* ]]; then
          info "$name is plugged in but does not answer yet. Giving it time (printers need a while after switching on)..."
          told+="$path|"
        fi
      else
        warn "$name is plugged in, but it does not answer."
        info "  Some printers need a few minutes after they are switched on. If it still is not found then, switch it off,"
        info "  wait 10 seconds and switch it on again, and plug it straight into the Pi with a short cable (not into a hub),"
        info "  or try another port. To see what this machine sees:  $(rerun --diagnose)"
        result[$path]="It does not answer. Switch it off, wait 10 seconds and switch it on again."
      fi
      case ${result[$path]:-} in
        ""|known) ;;
        ready) if [[ -z $queue ]]; then setup_status "$path" ready "$name"; fi ;;
        *) setup_status "$path" failed "$name" "${result[$path]}" ;;
      esac
    done <<<"$FOUND_PRINTERS"

    if [[ -z $FOUND_PRINTERS ]] && (( ! HOTPLUG && SECONDS - start < 8 )) && [[ -n $(usb_sysfs_list) ]]; then waiting=1; fi
    (( waiting )) || break
    sleep 1
  done
  CONNECTED=$(grep -c . <<<"$FOUND_PRINTERS" || true)
  if (( ports > CONNECTED )); then CONNECTED=$ports; fi

  # Where the kernel does not list the USB devices (some containers), all there is is what CUPS finds.
  if [[ -z $FOUND_PRINTERS && -z $(usb_sysfs_list) ]]; then ask_cups=2; fi
  if (( ask_cups )); then connect_printers_cups_finds; fi
  label_quirks
  labels_sync
  check_answers "$start"
}

# The part of connect_printers (whose variables it uses) for printers that speak IPP over USB. They need no driver:
# ipp-usb serves each of them on a port of this machine.
connect_ipp_printers() {
  local uri mm key name queue
  ports=0
  while IFS= read -r uri; do
    [[ -n $uri ]] || continue
    ports=$((ports + 1))
    [[ -z ${result[$uri]:-} ]] || continue
    mm=$(ippusb_model "$uri")
    key=$(norm_model "$mm")
    queue=$(queue_at "$uri")
    if [[ -n $queue ]]; then
      already_set_up "$queue" "$mm"
    else
      name=$(queue_name_for "${mm:-USB printer}")
      if ! add_queue "$name" "$uri" "${mm:-$name}" -m everywhere; then
        warn "Could not set up the driverless printer at $uri"
        result[$uri]=failed
        ipp_failed=1
        continue
      fi
      info "Added '$name'${mm:+ ($mm)} using driverless printing"
    fi
    result[$uri]=ready
    if [[ -n $key ]]; then driverless[$key]=1; fi  # (an empty key is an error for bash)
  done < <(ippusb_uris)
}

# The part of connect_printers for printers that this script cannot ask itself: what does CUPS find?
connect_printers_cups_finds() {
  local uri did mm key queue devices="" _
  for _ in 1 2 3 4 5 6 7 8; do
    devices=$(cups_usb_devices)
    [[ -n $devices ]] || (( ask_cups < 2 )) && break
    sleep 2
  done
  while IFS=$'\x1f' read -r uri did mm; do
    [[ -n $uri ]] || continue
    key=$(norm_model "$mm")
    [[ -n $key && -n ${driverless[$key]:-} ]] && continue
    queue=$(queue_at "$uri")
    if [[ -n $queue ]]; then
      (( ask_cups == 2 )) || continue
      already_set_up "$queue" "$mm"
      refresh_label_entry "$queue" "$did" "$mm"
    else
      setup_usb_printer "$uri" "$did" "$mm" </dev/null || true
    fi
    if (( ask_cups == 2 )); then CONNECTED=$((CONNECTED + 1)); fi
  done <<<"$devices"
}

# Says which of the printers that have a queue do not answer, so cannot print. One that was switched on a moment ago
# gets a minute, counted from <start>, to finish its own start-up.
check_answers() {  # check_answers <start>
  local path ids kind answers queue uri did mm name told=0 silent
  while :; do
    silent=$(awk -F '\037' '$4 == "no" && $5 != "" && $3 ~ /usb/ { n++ } END { print n + 0 }' <<<"$FOUND_PRINTERS")
    (( silent && SECONDS - $1 < 60 )) || break
    if (( ! told )); then
      info "A printer that is set up does not answer; waiting up to a minute in case it is still starting..."
      told=1
    fi
    sleep 2
    FOUND_PRINTERS=$(usb_printers)
  done
  while IFS=$'\x1f' read -r path ids kind answers queue uri did mm name; do
    [[ -n $path && -n $queue && $kind == *usb* ]] || continue
    if [[ $answers == no ]]; then
      name=$(queue_description "$queue")
      warn "'${name:-$queue}' does not answer, so it cannot print. Switch it off, wait 10 seconds and switch it on again."
      info "  If that does not help or it happens again, try another USB cable or port. (While it hangs, every job on the"
      info "  other USB printers starts up to half a minute late.)"
      setup_status "$path" silent "${name:-$queue}"
    else
      setup_status "$path" forget
    fi
  done <<<"$FOUND_PRINTERS"
}

# The default printer is used for jobs that do not name one.
ensure_default_printer() {
  local first
  first=$(usb_queues | awk -F '\037' 'NR == 1 { print $1 }')
  [[ -n $first ]] || return 1
  LC_ALL=C lpstat -d 2>/dev/null | grep -q "system default destination:" || lpadmin -d "$first"
}

setup_printers() {
  say "Setting up the USB printers"
  local name uri
  if (( RESET_PRINTER )); then
    while IFS=$'\x1f' read -r name uri; do
      [[ -n $name ]] || continue
      lpadmin -x "$name" && info "Removed '$name'; it is set up again below if it is connected."
    done < <(usb_queues)
  fi

  # Printer was already plugged in before ipp-usb existed: replay the "add" event of printers that speak
  # IPP over USB (interface 07/01/04) so ipp-usb's udev rule fires. Other USB devices are left alone.
  command -v udevadm >/dev/null && {
    udevadm control --reload-rules 2>/dev/null || true
    udevadm trigger --action=add --subsystem-match=usb --property-match='ID_USB_INTERFACES=*:070104:*' 2>/dev/null || true
  }

  refresh_label_backend
  info "Looking for USB printers (make sure they are plugged in and switched on)..."
  connect_printers
  while IFS=$'\x1f' read -r name uri; do  # those that are switched off now
    if [[ -n $name ]]; then update_label_queue "$name"; fi
  done < <(usb_queues)

  if ! ensure_default_printer; then
    if [[ -f $HOTPLUG_RULE ]]; then warn "No USB printer was set up. Plug it in and switch it on: it is then set up by itself."
    else warn "No USB printer was set up. Plug it in, switch it on, then run: $(rerun)"; fi
    return 1
  fi
  (( CONNECTED )) || warn "No USB printer is connected right now; the printers set up earlier are kept."
}

# ------------------------------------------------------------------ 3. LAN sharing
# Makes CUPS listen on the network and advertise the printers over mDNS/DNS-SD (this is what
# iPhones, Android, macOS, Windows 10+ and Linux look for). CUPS only accepts connections from
# the local subnet ("@LOCAL"), only allows printing, and keeps administration local to this machine.
share_printers() {
  say "Sharing the printers on your network"
  repair_unloadable_libraries avahi-daemon || true
  systemctl reset-failed avahi-daemon.service avahi-daemon.socket 2>/dev/null || true
  systemctl enable --now avahi-daemon 2>/dev/null ||
    warn "avahi-daemon is not running: devices will not find the printers by themselves (they can still add them by address)"
  local name uri queue ok _ queues=() shared=()
  while IFS=$'\x1f' read -r name uri; do  # read now: CUPS restarts below
    [[ -n $name ]] && queues+=("$name")
  done < <(usb_queues)
  cupsctl --share-printers
  # CUPS restarts itself to apply that, a moment after cupsctl returns. Let it go down first,
  # then retry: a command sent mid-restart fails.
  sleep 2
  wait_for_cups
  for queue in ${queues[@]+"${queues[@]}"}; do
    ok=0
    for _ in $(seq 1 10); do
      if lpadmin -p "$queue" -o printer-is-shared=true 2>/dev/null; then ok=1; break; fi
      sleep 1
    done
    if (( ok )); then
      shared+=("$(queue_description "$queue")")
    else
      warn "Could not share '$queue'. Run: sudo lpadmin -p $queue -o printer-is-shared=true"
    fi
  done
  if (( ${#shared[@]} )); then
    info "Shared on your local network (anyone on it can print to these):"
    for name in "${shared[@]}"; do info "    $name"; done
  else
    info "Sharing is on; printers are shared as soon as they are set up"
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
    useradd --system --user-group --home-dir "$STATE_DIR" --no-create-home --shell /usr/sbin/nologin "$SERVICE_USER"
  # SANE lets the "scanner" group open supported USB scanners
  getent group scanner >/dev/null || groupadd --system scanner
  usermod -aG scanner "$SERVICE_USER"
  # the folder may exist already (label printers are listed in it before this runs): the app saves its settings there
  install -d -o "$SERVICE_USER" -g "$SERVICE_USER" -m 755 "$STATE_DIR"

  write_app

  cat >"/etc/systemd/system/$APP.service" <<EOF
[Unit]
Description=USB Wi-Fi print server
After=network.target cups.service
Wants=cups.service

[Service]
User=$SERVICE_USER
Environment=PORT=$PORT
Environment=STATE_DIR=$STATE_DIR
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

# ------------------------------------------------------------------ 5. auto detect
# From now on a USB printer is set up by itself when it is plugged in or switched on: udev notices it and has
# systemd run this script (the copy kept in $INSTALL_DIR) with --hotplug. That also happens at every start of the
# Pi for each printer that is connected, and takes a second or two when there is nothing to do.
setup_auto_detect() {
  if (( ! AUTO_DETECT )); then
    keep_installer_copy || true  # to run again later: see rerun
    if [[ -e $HOTPLUG_RULE || -e $HOTPLUG_UNIT || -e $WATCH_UNIT ]]; then
      systemctl disable --now "${WATCH_UNIT##*/}" >/dev/null 2>&1 || true
      rm -f "$HOTPLUG_RULE" "$HOTPLUG_UNIT" "$WATCH_UNIT"
      systemctl daemon-reload
      udevadm control --reload-rules 2>/dev/null || true
    fi
    say "Auto detect is off"
    info "To set up a printer later, plug it in, switch it on and run: $(rerun)"
    return 0
  fi
  say "Turning on auto detect"
  if ! command -v udevadm >/dev/null || ! keep_installer_copy; then
    warn "Not possible here. To set up a printer later, plug it in, switch it on and run this again."
    return 0
  fi
  cat >"$HOTPLUG_UNIT" <<EOF
[Unit]
Description=Set up the USB printer at %i
After=cups.service
Wants=cups.service

[Service]
Type=oneshot
ExecStart=/bin/bash $INSTALLER_COPY --hotplug
# Usually seconds; a new printer's driver may have to be downloaded first
TimeoutStartSec=2h
Nice=10
EOF
  cat >"$HOTPLUG_RULE" <<EOF
# Written by usb-wifi-print's install.sh: sets up a USB printer when it is plugged in or switched on.
# To turn that off, run install.sh --no-auto-detect or remove this file.
ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ENV{ID_USB_INTERFACES}=="*:0701??:*", TAG+="systemd", ENV{SYSTEMD_WANTS}+="$APP-hotplug@%k.service"
EOF
  cat >"$WATCH_UNIT" <<EOF
[Unit]
Description=Reconnect USB printers that stop answering
After=cups.service

[Service]
ExecStart=/bin/bash $INSTALLER_COPY --watch
Restart=on-failure
RestartSec=30
Nice=10
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  udevadm control --reload-rules 2>/dev/null || true
  systemctl enable "${WATCH_UNIT##*/}" >/dev/null 2>&1 || true
  info "A USB printer that you plug in or switch on from now on is set up by itself."
  if systemctl restart "${WATCH_UNIT##*/}" 2>/dev/null; then
    info "One that stops answering while a job waits for it is reconnected by itself."
  else
    warn "Could not start ${WATCH_UNIT##*/}, so a printer that stops answering has to be switched off and on by hand."
  fi
}

# Keeps this script, for auto detect and to run it again. Fails if it does not run from a file that could be copied.
keep_installer_copy() {
  local src=${BASH_SOURCE[0]:-}
  [[ -f $src ]] || return 1
  install -d -m 755 "$INSTALL_DIR"
  [[ $src -ef $INSTALLER_COPY ]] && return 0
  # a new file, then a rename: auto detect may be running the old one at this moment
  install -m 755 "$src" "$INSTALLER_COPY.new" && mv -f "$INSTALLER_COPY.new" "$INSTALLER_COPY"
}

# What systemd runs (install.sh --hotplug) when a USB printer was plugged in or switched on. Its messages are in the
# system log: journalctl -u "usb-wifi-print-hotplug@*"
hotplug() {
  local before
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1  # no questions, and no restarts of other services
  take_lock
  wait_for_cups
  for _ in 1 2 3; do
    before=$(usb_connections)
    # "|| true": as in the installer, a step that fails does not end the others
    connect_printers || true
    ensure_default_printer || true
    add_hp_scanner_driver || true
    # systemd does not start this a second time while it runs. So was a printer switched on meanwhile?
    [[ -n $(usb_connections | grep -vxF -f <(printf '%s\n' "$before") || true) ]] || break
  done
}

# The connected USB printers, each with its device number: a new one every time that it is switched on.
usb_connections() {
  local path _
  while IFS=$'\037' read -r path _; do
    printf '%s %s\n' "$path" "$(sysfs_text "$USB_SYSFS/$path/devnum")"
  done < <(usb_printers_seen)
}

# The queues with a job that CUPS cannot send because it does not find the printer. (CUPS says so in the language of
# whoever sent the job; the web page's jobs are in English. An idle queue may still show it from a cancelled job.)
waiting_queues() {
  { LC_ALL=C timeout 20 lpstat -l -p 2>/dev/null || true; } |
    awk '/^printer / { queue = $3 == "now" ? $2 : "" }
         /^\tWaiting for printer to become available/ && queue != "" { print queue }'
}

# Resets the USB connection of one device, which to the printer is like being unplugged and plugged in again. If it
# does not come back, the kernel keeps trying for a minute or two.
reset_usb() {  # reset_usb <bus path>
  python3 -I - "$USB_SYSFS/$1" "$USB_DEVFS" 2>/dev/null <<'PY'
import fcntl, os, sys
dev, devfs = sys.argv[1:3]
bus, num = (int(open("%s/%s" % (dev, name)).read()) for name in ("busnum", "devnum"))
fcntl.ioctl(os.open("%s/%03d/%03d" % (devfs, bus, num), os.O_WRONLY), ord("U") << 8 | 20)  # USBDEVFS_RESET
PY
}

# What systemd keeps running (install.sh --watch). A USB printer can stop answering although it looks fine, and a job
# for it then waits for ever. Often it helps to unplug it and plug it in again, and that can be done from here. It
# happens only while CUPS says that a job is waiting, when the printer is connected and did not answer twice in a row,
# and at most twice: if that does not help, somebody has to use the power switch, and the web page says so.
# Its messages are in the system log: journalctl -u usb-wifi-print-watch
watch_printers() {
  local queues path ids kind answers queue uri did mm name num n busy pause=10
  local -A silent=() resets=() hopeless=()  # by bus path: times without an answer, resets, device number when given up
  while sleep "$pause"; do
    pause=10 busy=0
    queues=$(waiting_queues)
    if [[ -z $queues && ${#resets[@]} -eq 0 ]]; then silent=(); continue; fi
    while IFS=$'\x1f' read -r path ids kind answers queue uri did mm name; do
      [[ -n $path && $kind == *usb* && $answers != label ]] || continue  # a label printer may be printing: never reset one
      if [[ -n $queue ]]; then name=$(queue_description "$queue"); name=${name:-$queue}; fi
      if [[ -z $queues ]] || { [[ -n $queue ]] && ! grep -qxF -- "$queue" <<<"$queues"; }; then
        # no job waits for this one, or not any more
        if [[ -n ${resets[$path]:-} && $answers == yes ]]; then
          info "$name answers again."
          if [[ -n ${hopeless[$path]:-} ]]; then setup_status "$path" forget; fi  # what the page said of it
        fi
        unset "silent[$path]" "resets[$path]" "hopeless[$path]"
        continue
      fi
      if [[ $answers != no ]]; then unset "silent[$path]"; continue; fi
      # The job is for this printer, or this one is too far gone to tell which one it is.
      num=$(cat "$USB_SYSFS/$path/devnum" 2>/dev/null || true)
      if [[ -n ${hopeless[$path]:-} ]]; then
        [[ ${hopeless[$path]} != "$num" ]] || continue
        unset "silent[$path]" "resets[$path]" "hopeless[$path]"  # it was switched off and on: a new start
      fi
      busy=1
      n=$(( ${silent[$path]:-0} + 1 ))
      silent[$path]=$n
      (( n >= 2 )) || continue
      silent[$path]=0
      n=${resets[$path]:-0}
      if (( n < 2 )); then
        info "$name does not answer and a job is waiting for it: resetting its USB connection."
        resets[$path]=$(( n + 1 ))
        reset_usb "$path" || info "It did not come back at once."
      else
        warn "$name still does not answer. Switch it off, wait 10 seconds and switch it on again."
        setup_status "$path" silent "$name"
        hopeless[$path]=$num
      fi
    done < <(usb_printers)
    if [[ -z $queues ]]; then silent=() resets=() hopeless=()
    elif (( ! busy )); then pause=60; fi  # nothing to do, for example because the printer is switched off
  done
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

# Says what is about to happen and asks first. The answer is read from the terminal, which also
# works when this script is piped into bash from curl (bash's input is then the script itself).
confirm() {
  (( ASSUME_YES )) && return 0
  if ! (exec </dev/tty) 2>/dev/null; then
    die "there is no terminal to ask for confirmation on. To install without asking, add --yes (from curl: ... | sudo bash -s -- --yes)"
  fi
  local codename updates_line="" reset_line="" auto_line=""
  if codename=$(updates_suite_missing); then
    updates_line=$'\n'"  - adds Ubuntu's '$codename-updates' package source, which this system is missing"
  fi
  if (( AUTO_DETECT )); then
    auto_line=$'\n'"  - turns on auto detect: a USB printer that you plug in later is set up by itself, with its driver,
    and one that stops answering is reconnected (not wanted? add --no-auto-detect)"
  fi
  if (( RESET_PRINTER )); then
    reset_line=$'\n'"  --reset-printer: every USB printer setup is removed and set up again."
  fi
  if [[ -n $LABEL_LANGUAGE ]]; then
    reset_line+=$'\n'"  --label-printer $LABEL_LANGUAGE: a USB printer no driver fits is set up as a ${LABEL_LANGUAGE^^} label printer."
  fi
  cat <<EOF

USB Wi-Fi Print Server, installer $VERSION, on $(hostname):
  - installs CUPS, printer drivers (the printer maker's own where one is needed) and a web app
  - sets up every USB printer that is plugged in and switched on, and shares it on your network
    (label printers such as TSC and Zebra print PDFs and images through the web page)
  - starts a web page on port $PORT to print and scan from any device, also after every reboot$auto_line
  - repairs what would stop the install, if it finds any: an unfinished package install, or
    system files a power cut left empty or damaged (by reinstalling their packages)$updates_line
  Printers that are already set up are left as they are.$reset_line

EOF
  local answer=""
  read -r -p "Continue? [y/N] " answer </dev/tty || true
  case ${answer,,} in
    y|yes) ;;
    *) printf 'Cancelled. Nothing was changed.\n'; exit 1 ;;
  esac
}

# ------------------------------------------------------------------ run it
# ------------------------------------------------------------------ --diagnose
# What this machine sees of its USB printers and scanners, for when one is not found. It changes
# nothing, and what it prints has no passwords; the printers' USB serial numbers are hidden.
hide_serials() {
  sed -E -e 's/(serial=)[^ &]+/\1(hidden)/g' -e 's/(SerialNumber: ).*/\1(hidden)/I' \
         -e 's/((^|[;" ])(SN|SERN|SERIALNUMBER) ?: ?)[^;"]*/\1(hidden)/Ig'
}

# The programs that use a USB printer at this moment, and since when: "3 min  usb (process 1234), printer 1-1.2".
# Only the program names: a print job's command line has the name of the document in it.
printer_programs() {
  local fd node pid dev where exe secs
  while IFS=' ' read -r fd node; do  # programs that have a USB device open
    pid=${fd#/proc/}; pid=${pid%%/*}
    [[ $pid != "$$" ]] || continue
    where=""
    for dev in "$USB_SYSFS"/*-*; do
      [[ $dev != *:* && -r $dev/devnum ]] || continue
      if [[ $node == "$(printf '%s/%03d/%03d' "$USB_DEVFS" "$(<"$dev/busnum")" "$(<"$dev/devnum")")" ]]; then where=${dev##*/}; fi
    done
    exe=$(readlink "/proc/$pid/exe" 2>/dev/null || true)
    secs=$(ps -o etimes= -p "$pid" 2>/dev/null || true)
    printf '%s (process %s) uses %s, running for %s s\n' "${exe##*/}" "$pid" "${where:-$node}" "${secs// /}"
  done < <(find /proc/[0-9]*/fd -maxdepth 1 -lname "$USB_DEVFS/*" -printf '%p %l\n' 2>/dev/null | sort -u -k2,2 -k1,1)
  for pid in /proc/[0-9]*; do  # CUPS' searches and print jobs, whether they have reached the printer or not
    exe=$(readlink "$pid/exe" 2>/dev/null || true)
    case $exe in
      */cups/backend/*|*/cups/daemon/cups-deviced|*/lpinfo)
        secs=$(ps -o etimes= -p "${pid#/proc/}" 2>/dev/null || true)
        printf '%s (process %s) is running for %s s\n' "${exe##*/}" "${pid#/proc/}" "${secs// /}" ;;
    esac
  done
}

diagnose() {
  local path ids maker model ifs mark out line pkg svc who=() seen=0 hung=0 re=' 07[0-9a-f]{4} ' start found
  local kind answers queue uri did mm name
  say "What this machine sees  [installer $VERSION]"
  info "System:   $(os_release_field PRETTY_NAME), $(uname -m), kernel $(uname -r), $(uptime -p 2>/dev/null || true)"
  if [[ -r /proc/device-tree/model ]]; then info "Computer: $(tr -d '\000' </proc/device-tree/model)"; fi

  say "USB devices the kernel sees  (a printer has an interface starting with 07)"
  while IFS=$'\x1f' read -r path ids maker model ifs; do
    [[ -n $path ]] || continue
    mark=""; [[ " $ifs " =~ $re ]] && mark="   <- printer"
    info "$path  $ids  ${maker:+$maker }${model:-(no name)}  [$ifs]$mark"
  done < <(usb_sysfs_list)
  [[ -n $(usb_sysfs_list) ]] || info "(none: this system does not list its USB devices)"

  say "Programs that use a printer right now"
  out=$(printer_programs)
  if [[ -n $out ]]; then sed 's/^/    /' <<<"$out"; else info "(none)"; fi

  say "USB printers, asked one by one"
  found=$(usb_printers)
  while IFS=$'\x1f' read -r path ids kind answers queue uri did mm name; do
    [[ -n $path ]] || continue
    case $answers in
      yes) line="answers" ;;
      no) line="DOES NOT ANSWER"; hung=1 ;;
      label) line="connected (a label printer: not asked, because it may be printing)" ;;
      *) line="could not be asked" ;;
    esac
    if [[ $kind == *ipp* ]]; then line+=", speaks IPP over USB"; fi
    info "$path  $name: $line, $([[ -n $queue ]] && echo "set up as $queue" || echo "not set up")"
    if [[ -n $uri ]]; then info "    address: $(hide_serials <<<"$uri")"; fi
    if [[ -n $did ]]; then info "    says:    $(hide_serials <<<"$did")"; fi
  done <<<"$found"
  [[ -n $found ]] || info "(none)"

  say "USB printers CUPS finds by itself  (lpinfo -v)"
  if command -v lpinfo >/dev/null && LC_ALL=C lpstat -r 2>/dev/null | grep -qx "scheduler is running"; then
    start=$SECONDS
    out=$(cups_usb_devices | cut -d $'\x1f' -f 1)
    if [[ -n $out ]]; then hide_serials <<<"$out" | sed 's/^/    /'; else info "(none)"; fi
    info "The search took $((SECONDS - start)) seconds."
    if [[ -e $LABEL_QUIRKS ]]; then info "(It leaves out the label printers on purpose: they have their own way to print.)"; fi
  else
    info "(CUPS is not running or not installed)"
  fi

  say "Printers set up  (lpstat)"
  { LC_ALL=C lpstat -v 2>&1 || true; } | hide_serials | sed 's/^/    /'
  { LC_ALL=C lpstat -p -d 2>&1 || true; } | sed 's/^/    /'
  { LC_ALL=C lpstat -o 2>/dev/null || true; } |
    awk '{ sub(/-[0-9]+$/, "", $1); n[$1]++ } END { for (q in n) printf "    jobs waiting for %s: %d\n", q, n[q] }'

  if [[ -d $LABEL_JOBS ]]; then
    say "The last jobs for label printers  (how many of their labels the printer was given)"
    out=$(python3 -I - "$LABEL_JOBS" <<'PY' 2>/dev/null || true
import glob, json, os, sys, time
files = sorted(glob.glob(sys.argv[1] + "/[0-9]*.json"), key=os.path.getmtime)[-10:]
for path in files:
    with open(path, encoding="utf-8") as f:
        job = json.load(f)
    print("job %s: %s, %s of %s labels, %s" % (job["job"], job["state"], job["sent"], job["labels"] or "?",
                                              time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(job["time"]))))
PY
)
    sed 's/^/    /' <<<"${out:-(none)}"
  fi

  say "Drivers and services"
  for pkg in cups printer-driver-all printer-driver-hpcups ipp-usb sane-utils sane-airscan libsane-hpaio hplip-data; do
    line=$(dpkg-query -W -f='${db:Status-Abbrev}|${Version}' "$pkg" 2>/dev/null || true)
    if [[ $line == ii* ]]; then info "$pkg: ${line#*|}"; else info "$pkg: not installed"; fi
  done
  for svc in cups ipp-usb avahi-daemon "$APP" "$APP-watch"; do
    line=$(systemctl is-active "$svc" 2>/dev/null || true)
    info "service $svc: ${line:-unknown}"
  done

  say "Auto detect"
  if [[ -f $HOTPLUG_RULE && -f $HOTPLUG_UNIT && -f $INSTALLER_COPY ]]; then
    info "On, with installer $(sed -n 's/^VERSION=//p' "$INSTALLER_COPY" | head -n 1). Its last messages:"
    out=$(journalctl -u "$APP-hotplug@*" -u "$APP-watch" -n 25 --no-pager -o cat 2>/dev/null || true)
    hide_serials <<<"${out:-(none)}" | sed -e '/^$/d' -e 's/^/    /'
  else
    info "Off"
  fi

  say "Scanners  (scanimage -L, as the web app's user)"
  if command -v scanimage >/dev/null; then
    if id "$SERVICE_USER" >/dev/null 2>&1; then who=(runuser -u "$SERVICE_USER" --); fi
    out=$(timeout 120 ${who[@]+"${who[@]}"} scanimage -L 2>&1 || true)
    hide_serials <<<"${out:-(no output)}" | sed 's/^/    /'
    if [[ $out == *dbus_connection* || $out == *D-Bus* ]]; then
      info "That is HP's scanner driver failing because the D-Bus system service is not running here. Start it"
      info "(sudo systemctl enable --now dbus) or, to go on without HP scanning: sudo apt-get purge libsane-hpaio"
    fi
  else
    info "scanimage is not installed"
  fi

  say "Recent USB messages from the kernel  (dmesg)"
  out=$({ dmesg 2>/dev/null | grep -i -E 'usb|printer' | tail -n 20 || true; } | hide_serials)
  if [[ -n $out ]]; then sed 's/^/    /' <<<"$out"; else info "(nothing, or this system does not let this script read them)"; fi

  say "In short"
  while IFS=$'\x1f' read -r path ids kind answers queue uri did mm name; do
    [[ -n $path ]] || continue
    seen=1
    if [[ -n $queue ]]; then
      line=$(queue_description "$queue")
      if [[ $answers == no ]]; then
        info "${line:-$name}: set up, but it does not answer. Switch it off, wait 10 seconds and switch it on again."
        info "    If that does not help or it happens again, try another USB cable or port."
      else
        info "${line:-$name}: connected and set up."
      fi
    elif [[ $answers == no && -z $uri ]]; then
      info "$name: plugged in, but it does not answer. Switch it off, wait 10 seconds, switch it on, wait until its lights"
      info "    stop blinking and run this again; plug it straight into the Pi with a short cable, or try another USB port."
    else
      info "$name: connected, but not set up yet. Run: $(rerun)"
    fi
  done <<<"$found"
  if (( hung )); then
    info "While a printer does not answer, CUPS' own search may find no printer at all, and every job on the other USB"
    info "printers starts up to half a minute late. Setting up printers with this script works all the same."
  fi
  (( seen )) || info "The kernel sees no USB printer. Check that it is switched on and its USB cable is plugged into the Pi."
  if [[ $(systemctl is-active "$APP" 2>/dev/null || true) != active && -f /etc/systemd/system/$APP.service ]]; then
    info "The web page is not running. Start it: sudo systemctl start $APP"
  fi
  info ""
  info "Nothing was changed. If you ask someone for help, send them this text: it has no passwords."
}

# Is the port taken by our own web page, from an earlier run?
own_port() {  # own_port <port>
  systemctl is-active --quiet "$APP" 2>/dev/null &&
    [[ " $(systemctl show -p Environment --value "$APP" 2>/dev/null) " == *" PORT=$1 "* ]]
}

main() {
  local args=("$@")  # kept for the sudo re-exec below; the parser consumes $@
  if [[ ${0##*/} == usb-wifi-print-installer.* && -f $0 ]]; then trap 'rm -f -- "$0"' EXIT; fi  # see the top of this file
  while [[ $# -gt 0 ]]; do
    case $1 in
      --office) OFFICE=1 ;;
      --reset-printer|--reset-printers) RESET_PRINTER=1 ;;
      --label-printer|--label-printer=*)
        if [[ $1 == *=* ]]; then LABEL_LANGUAGE=${1#*=}
        else [[ $# -ge 2 ]] || die "--label-printer needs a language: tspl, zpl or epl"; LABEL_LANGUAGE=$2; shift; fi
        LABEL_LANGUAGE=${LABEL_LANGUAGE,,}
        [[ $LABEL_LANGUAGE == tspl || $LABEL_LANGUAGE == zpl || $LABEL_LANGUAGE == epl ]] ||
          die "--label-printer needs tspl, zpl or epl (not '$LABEL_LANGUAGE')" ;;
      -y|--yes) ASSUME_YES=1 ;;
      --diagnose) DIAGNOSE=1 ;;
      --no-auto-detect) AUTO_DETECT=0 ;;
      --hotplug) HOTPLUG=1 ;;  # not for people: auto detect runs this one and the next
      --watch) WATCH=1 ;;
      --port) [[ $# -ge 2 ]] || die "--port needs a value"; PORT=$2; shift ;;
      -h|--help) usage; exit 0 ;;
      *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
  done

  if ! [[ $PORT =~ ^[0-9]+$ ]] || (( PORT < 1 || PORT > 65535 )); then die "invalid port: $PORT"; fi
  if [[ $EUID -ne 0 ]]; then
    if [[ ! -f $0 ]] || ! command -v sudo >/dev/null; then die "run this as root: sudo bash install.sh (from curl: ... | sudo bash)"; fi
    exec sudo bash "$0" ${args[@]+"${args[@]}"}
  fi
  if (( DIAGNOSE )); then diagnose; exit 0; fi
  command -v apt-get >/dev/null || die "this installer needs a Debian-based system (Raspberry Pi OS, Debian, Ubuntu)"
  if (( HOTPLUG )); then hotplug; exit 0; fi
  if (( WATCH )); then watch_printers; exit 0; fi
  confirm
  take_lock

  # Fail early (before the long downloads) if another program has the web port. The web page of an
  # earlier installation keeps running until it is replaced below.
  if port_in_use "$PORT" && ! own_port "$PORT"; then
    die "port $PORT is already used by another program. Pick a free one: $(rerun --port 9100)"
  fi

  install_packages
  start_cups
  install_app        # before the printers: the page is there even if a printer makes trouble
  setup_auto_detect
  local printer_ok=1
  setup_printers || printer_ok=0
  share_printers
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
  local name uri
  while IFS=$'\x1f' read -r name uri; do
    [[ -n $name ]] || continue
    info ""
    if is_label_queue "$name"; then
      info "$(queue_description "$name") - a label printer. Print labels (PDF or image) from the web page above."
      info "First time: choose the label size there and press Print test label; after loading a roll press Calibrate, where the page offers it."
      info "To print from your own software on a PC instead, add it by address and choose the printer maker's own driver"
      info "(the data goes to the printer as it is). Phones cannot print to it."
      info "    Mac / Linux:  ipp://${ip:-$host}:631/printers/$name"
      info "    Windows:      http://${ip:-$host}:631/printers/$name"
    else
      info "$(queue_description "$name") - add it as a network printer on your devices (phones find it by themselves):"
      info "    Mac / Linux / Android:  ipp://${ip:-$host}:631/printers/$name"
      info "    Windows:                http://${ip:-$host}:631/printers/$name"
    fi
  done < <(usb_queues)
  (( printer_ok )) || warn "No printer is set up yet, so printing will not work until it is (see above)."
}

# ------------------------------------------------------------------ 6. scanning
# Lets the "scanner" group open supported USB scanners when they are plugged in, re-announces
# the USB devices already plugged in so that happens now without replugging, then checks the
# scanner as the web app's user sees it.
# HP all-in-ones (Ink Tank, DeskJet, ...) scan with HP's own SANE driver, "hpaio", which sane-utils
# does not include. It is small, so it is only added when an HP printer is plugged in.
add_hp_scanner_driver() {
  local is_new=0 rc=0
  if ! command -v scanimage >/dev/null || ! hp_printer_connected || hpaio_installed; then return 0; fi
  info "An HP printer is connected: installing HP's scanner driver (libsane-hpaio)..."
  package_installed libsane-hpaio || is_new=1
  install_optional --no-install-recommends libsane-hpaio hplip-data ||
    warn "Without it, an HP all-in-one cannot scan."
  (( is_new )) || return 0
  # HP's driver talks to the D-Bus system service; where there is none it makes scanimage abort, and
  # then no scanner works at all. Better no HP scanning than none.
  timeout 120 runuser -u "$SERVICE_USER" -- scanimage -f '%d%n' >/dev/null 2>&1 || rc=$?
  if (( rc >= 124 )); then
    warn "HP's scanner driver made scanning fail on this system (usually the D-Bus system service is missing), so it was removed again."
    apt-get purge -y libsane-hpaio >/dev/null 2>&1 || warn "Could not remove it. Run: sudo apt-get purge libsane-hpaio"
  fi
}

setup_scanner() {
  say "Setting up scanning"
  if ! command -v scanimage >/dev/null; then
    warn "Scanning is not installed, so the web page will not offer it."
    return 0
  fi
  add_hp_scanner_driver
  # SANE's own rule grants the access with setfacl, which needs the "acl" package; this rule
  # does the same with plain group ownership, so it works without it. HP's own rules do the same
  # for its printers, but only at the moment the printer is plugged in, so the last two lines say it
  # here as well: then it works at once, without replugging.
  cat >"$SCANNER_RULE" <<'EOF'
# Written by usb-wifi-print's install.sh: the "scanner" group (the web app) may open USB scanners
# that SANE supports, and HP printers. Remove this file to undo.
ACTION!="remove", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ENV{libsane_matched}=="yes", GROUP="scanner", MODE="0664"
ACTION!="remove", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="03f0", ENV{ID_USB_INTERFACES}=="", IMPORT{builtin}="usb_id"
ACTION!="remove", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="03f0", ENV{ID_USB_INTERFACES}=="*:0701??:*", GROUP="scanner", MODE="0664"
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
  elif hp_printer_connected; then
    info "No scanner found, although an HP printer is connected. That is fine if it cannot scan; if it can,"
    info "check it is switched on, wait a minute and reload the web page, or see what this machine sees with:"
    info "    $(rerun --diagnose)"
  else
    info "No scanner found. That is fine if your printer cannot scan; otherwise check it is switched on."
  fi
}

# ------------------------------------------------------------------ the CUPS backend for label printers
write_label_backend() {  # write_label_backend <file>
  cat >"$1" <<'__USB_LABEL_PY__'
#!/usr/bin/python3 -I
"""CUPS backend for USB label printers, installed by usb-wifi-print's install.sh as "usb-label".

CUPS' own USB backend is made for paper printers. When a label printer is switched off during a job, CUPS sends the
whole job again some minutes later, and the labels that were already printed come out a second time. It also asks the
printer who it is before every job, which not every label printer takes well while it is busy.

This one looks the printer up in /sys, asks it nothing, and only hands over the data. It counts the labels and never
sends one twice:
- While the printer is switched off, a job waits for it.
- When the printer is switched off after the first labels, the job ends there. The printer has forgotten what it had
  not printed yet, so only the labels show how far it got: which ones to print again is for people to say.
- When only CUPS was restarted, the job goes on with the next label. (Ubuntu does that at night.)
A printer that has got half a picture takes whatever comes next for the other half. So a cancelled job ends between two
labels, and if one ended in the middle, because CUPS kills this program without a warning when it is restarted, the
next start begins with something that completes any picture, and does not print it.

What became of each job is kept in RECORDS, for the next start of this program and for the web page.
"""
import bisect
import ctypes
import errno
import glob
import json
import mmap
import os
import re
import select
import signal
import sys
import tempfile
import time
import zlib
from urllib.parse import unquote

SYSFS = "/sys/bus/usb/devices"
DEVFS = "/dev/bus/usb"
RECORDS = "/var/lib/usb-wifi-print-labels"
KEEP_RECORDS = 200
DONE, FAILED, CANCEL = 0, 1, 5  # for CUPS: the job is done, it failed, or it is cancelled and must not be sent again
CHUNK = 16384
START_UP = 5     # seconds a printer gets after it was switched on
STALLED = 20     # after this many seconds without taking data, somebody should look at the printer
LAST_WORDS = 20  # seconds a cancelled job may take to end properly (CUPS kills it after 30)
TRIES = 5        # how often to go on after an error of a connection that is still there

# The commands that print a label, and the one that clears what was not printed
TSPL = re.compile(rb"PRINT[ \t]+\d+(?:[ \t]*,[ \t]*\d+)?[ \t]*(?:\r\n|\r|\n|\Z)"), "CLS"
ZPL = re.compile(rb"\^XZ(?:\r\n|\n)?"), ""  # each label begins anew with ^XA
EPL = re.compile(rb"P\d+(?:,\d+)?[ \t]*(?:\r\n|\r|\n|\Z)"), "N"
# How the files begin that people send to a label printer by mistake: PDF, PostScript, pictures, office files, and
# what drivers for paper printers produce. To a label printer they are megabytes of nonsense.
NOT_FOR_LABELS = (b"%PDF", b"%!", b"\xff\xd8\xff", b"\x89PNG", b"PK\x03\x04", b"RaS", b"UNIRAST", b"\x1b%-12345X", b"\x1bE")

# The web page knows how these begin (see get_printers in app.py)
SWITCHED_OFF = "The label printer is switched off or not connected."
TAKES_NOTHING = "The label printer takes no data."

cancelled = None  # when CUPS told this program to stop
last_said = None


class Lost(Exception):
    """The connection to the printer broke."""


def stop(*_):
    global cancelled
    cancelled = cancelled or time.monotonic()


def tell(kind, text):
    try:
        sys.stderr.write("%s: %s\n" % (kind, text))
        sys.stderr.flush()
    except OSError:  # CUPS itself is gone
        pass


def say(text, kind="INFO"):  # what CUPS shows as the printer's message; after the job, too, if it is an ERROR
    global last_said
    if text != last_said:
        last_said = text
        tell(kind, text)


# ---------------------------------------------------------------- the job
def find_labels(data):
    """Where the command begins and ends that prints each label, and the command of that language that clears one."""
    for language in (TSPL, ZPL, EPL):
        command, clear = language
        found = [m.span() for m in command.finditer(data)
                 if language is ZPL or m.start() == 0 or data[m.start() - 1] in b"\r\n"]
        if found:
            return found, clear
    return [], ""


class Job:
    """A print job: its data, where each label in it ends, and how much of it the printer already has."""

    def __init__(self, number, copies, path):
        if path:
            f = open(path, "rb")
        else:  # through a pipe: a compressed file, or several
            f, copies = tempfile.TemporaryFile(), 1
            while not cancelled:
                data = os.read(0, 1 << 20)
                if not data:
                    break
                f.write(data)
            f.flush()
        info = os.fstat(f.fileno())
        self.data = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) if info.st_size else b""
        found, self.clear = find_labels(self.data)
        self.size = len(self.data) * copies
        self.orders, self.ends = ([n * len(self.data) + span[i] for n in range(copies) for span in found] for i in (0, 1))
        self.largest = max((end - start for start, end in zip([0] + self.ends, self.ends)), default=0)  # label, in bytes
        self.path = os.path.join(records_folder(), "%d.json" % number)
        self.synced = 0.0
        # The same number can come up again for another job (when CUPS is installed anew), but not with the same "file".
        # "begun": something may have been printed, so the job is never sent from the start again. "at": where to go on.
        self.state = {"job": number, "file": [info.st_size, info.st_mtime_ns if path else zlib.crc32(self.data)],
                      "state": "waiting", "labels": len(self.ends), "sent": 0, "at": 0, "begun": False, "connection": ""}

    def load(self):
        """What another start of this program has done with this job, if that is more than this one knows."""
        found = read_json(self.path)
        if found.get("file") == self.state["file"] and found.keys() >= self.state.keys():
            if (found["at"], found["begun"]) >= (self.state["at"], self.state["begun"]):
                self.state = {key: found[key] for key in self.state}
        return self.state

    def save(self, important=True, **changes):
        """Makes a note of it. What is not important may get lost in a power cut: that spares the SD card."""
        self.state.update(changes)
        important = important or time.monotonic() - self.synced > 2
        write_json(self.path, dict(self.state, time=int(time.time())), important)
        if important:
            self.synced = time.monotonic()

    def piece(self, pos):
        """The next data to hand over, and the number of the label if this is the command that prints one, or 0. None if
        it does not belong to a label: what comes after the last one, or commands that this program does not know."""
        n, start = bisect.bisect_right(self.ends, pos), pos % len(self.data)
        if n == len(self.ends):
            return self.data[start:start + CHUNK], None
        if pos < self.orders[n]:
            return self.data[start:start + min(CHUNK, self.orders[n] - pos)], 0
        return self.data[start:start + self.ends[n] - pos], n + 1

    def cut_off(self, what="The label printer was switched off"):
        """The printer has some of the labels already, and the job cannot go on."""
        sent, labels = self.state["sent"], self.state["labels"]
        if labels and sent == labels:
            self.save(state="done")
            return DONE
        self.save(state="stopped")
        say(what + (" when it had %d of %d labels. The rest was not printed." % (sent, labels) if sent else
                    " during this job. It is not sent again by itself."), "ERROR")
        return CANCEL


# ---------------------------------------------------------------- the notes on disk
def records_folder():
    for folder in (RECORDS, os.environ.get("CUPS_CACHEDIR", "")):
        if folder and os.access(folder, os.W_OK | os.X_OK):
            return folder
    return tempfile.gettempdir()


def read_json(path):
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def write_json(path, data, important=True):
    """Writes the file; an important one so that it is there, and complete, also after a power cut."""
    try:
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".label-")
        with open(fd, "w", encoding="utf-8") as f:
            json.dump(data, f)
            f.flush()
            os.fchmod(f.fileno(), 0o644)
            if important:
                os.fsync(f.fileno())
        os.replace(tmp, path)
        if important:
            folder = os.open(os.path.dirname(path), os.O_RDONLY)
            os.fsync(folder)
            os.close(folder)
    except OSError as e:
        tell("DEBUG", "cannot write %s: %s" % (path, e))


def forget_old_records():
    try:
        with os.scandir(records_folder()) as entries:
            files = sorted((e.stat().st_mtime, e.path) for e in entries if re.fullmatch(r"\d+\.json|\.label-.*", e.name))
        for _, path in files[:-KEEP_RECORDS]:
            os.unlink(path)
    except OSError:
        pass


# ---------------------------------------------------------------- the printer
class Urb(ctypes.Structure):  # struct usbdevfs_urb
    _fields_ = [("type", ctypes.c_ubyte), ("endpoint", ctypes.c_ubyte), ("status", ctypes.c_int),
                ("flags", ctypes.c_uint), ("buffer", ctypes.c_char_p), ("buffer_length", ctypes.c_int),
                ("actual_length", ctypes.c_int), ("start_frame", ctypes.c_int), ("number_of_packets", ctypes.c_int),
                ("error_count", ctypes.c_int), ("signr", ctypes.c_uint), ("usercontext", ctypes.c_void_p)]


class Claim(ctypes.Structure):  # struct usbdevfs_disconnect_claim
    _fields_ = [("interface", ctypes.c_uint), ("flags", ctypes.c_uint), ("driver", ctypes.c_char * 256)]


def request(direction, number, argument=None):  # the number of an ioctl of linux/usbdevice_fs.h
    return direction << 30 | (ctypes.sizeof(argument) if argument else 0) << 16 | ord("U") << 8 | number


SUBMIT_URB = request(2, 10, Urb)
DISCARD_URB = request(0, 11)
REAP_URB = request(1, 13, ctypes.c_void_p)  # USBDEVFS_REAPURBNDELAY
CLEAR_HALT = request(2, 21, ctypes.c_uint)
DISCONNECT_CLAIM = request(2, 27, Claim)
BULK, EXCEPT_DRIVER = 3, 2

libc = ctypes.CDLL(None, use_errno=True)
libc.ioctl.argtypes = [ctypes.c_int, ctypes.c_ulong, ctypes.c_void_p]


def read(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError:
        return b""


def usb_string(path):  # as CUPS reads it, so as it is in the address of a queue: other than ASCII becomes "?"
    data = read(path)
    units = (data[:-1] if data.endswith(b"\n") else data).decode("utf-8", "replace").encode("utf-16-le")
    return "".join(chr(lo) if lo < 128 and not hi else "?" for lo, hi in zip(units[::2], units[1::2]))


class Printer:
    """The printer that an address such as usb-label://TSC/TE244?serial=1234&id=1203:0272 stands for."""

    def __init__(self, uri):
        options = dict(o.partition("=")[::2] for o in uri.partition("?")[2].split("&"))
        self.ids, self.serial = options.get("id", "").lower(), unquote(options.get("serial", ""))
        self.dev, self.number, self.connection = "", (0, 0), ""  # the connection is another one after every switching on
        self.note = os.path.join(records_folder(), "unfinished-%08x.json" % zlib.crc32(uri.encode()))
        self.fd = self.endpoint = None

    def find(self):
        """Looks for it among the devices that are plugged in and switched on."""
        same_model = []
        for dev in sorted(glob.glob(SYSFS + "/*")):
            if b":".join(read("%s/id%s" % (dev, n)).strip().lower() for n in ("Vendor", "Product")) == self.ids.encode():
                same_model.append((dev, usb_string(dev + "/serial")))
        found = [dev for dev, serial in same_model if serial == self.serial]
        if not found and len(same_model) == 1 and not (self.serial and same_model[0][1]):
            found = [same_model[0][0]]  # there is no serial number to compare, but also no other printer of this model
        self.dev, self.connection = "", ""
        try:
            self.number = tuple(int(read(found[0] + "/" + n)) for n in ("busnum", "devnum"))
        except (IndexError, ValueError):  # not there, or just being switched off
            return False
        self.dev = found[0]
        boot = read("/proc/sys/kernel/random/boot_id").decode("ascii", "replace").strip()
        self.connection = "%s-%d-%d" % (boot, *self.number)
        return True

    def way_in(self):
        """The interface and the endpoint that take the data, or None."""
        for path in sorted(glob.glob(glob.escape(self.dev) + ":*")):
            cls, sub, proto, number = (read(path + "/bInterface" + n).strip()
                                       for n in ("Class", "SubClass", "Protocol", "Number"))
            if (cls, sub) == (b"07", b"01") and proto != b"04":  # a printer; 04 is IPP over USB
                for end in sorted(glob.glob(glob.escape(path) + "/ep_*")):
                    if (read(end + "/type").strip(), read(end + "/direction").strip()) == (b"Bulk", b"out"):
                        return int(number, 16), int(read(end + "/bEndpointAddress"), 16)
        return None

    def age(self):
        """For how many seconds it has been switched on, if the kernel says so."""
        try:
            return int(read(self.dev + "/power/connected_duration")) / 1000
        except ValueError:
            return START_UP

    def node(self):
        return "%s/%03d/%03d" % (DEVFS, *self.number)

    def open(self):
        """Takes the printer over from the kernel's own driver. Not possible while another program is using it."""
        way = self.way_in()
        if not way:
            raise OSError(errno.ENODEV, "it does not take data at the moment")
        self.fd = os.open(self.node(), os.O_RDWR | os.O_CLOEXEC)
        try:
            self.ioctl(DISCONNECT_CLAIM, Claim(way[0], EXCEPT_DRIVER, b"usbfs"))
        except OSError:
            self.close()
            raise
        self.endpoint = way[1]
        self.poll = select.poll()
        self.poll.register(self.fd, select.POLLOUT)

    def close(self):
        if self.fd is not None:
            os.close(self.fd)
            self.fd = None

    def ioctl(self, number, argument):
        if libc.ioctl(self.fd, number, ctypes.byref(argument)) < 0:
            code = ctypes.get_errno()
            raise OSError(code, os.strerror(code))

    def finished(self):  # has the last transfer ended? waits half a second for it
        self.poll.poll(500)
        try:
            self.ioctl(REAP_URB, ctypes.c_void_p())
        except OSError as e:
            if e.errno == errno.EAGAIN:
                return False
            raise
        return True

    def send(self, data):
        """Hands over the data and returns how much of it the printer took. That is all of it, however long it takes,
        unless the job is cancelled and the printer takes nothing."""
        took, halts, since, given_up = 0, 0, time.monotonic(), False
        try:
            while took < len(data) and not given_up:
                rest = data[took:took + CHUNK]
                urb = Urb(type=BULK, endpoint=self.endpoint, buffer=rest, buffer_length=len(rest))
                self.ioctl(SUBMIT_URB, urb)
                while not self.finished():
                    now = time.monotonic()
                    if cancelled and now - cancelled > LAST_WORDS and not given_up:
                        given_up = True
                        self.ioctl(DISCARD_URB, urb)
                    elif now - since > STALLED:
                        say(TAKES_NOTHING + " Is it out of labels or ribbon, open or paused?")
                took += urb.actual_length
                if urb.actual_length:
                    since = time.monotonic()
                if urb.status == -errno.EPIPE and halts < 3:  # it wants to be spoken to anew
                    halts += 1
                    self.ioctl(CLEAR_HALT, ctypes.c_uint(self.endpoint))
                elif urb.status and not given_up:
                    raise Lost(os.strerror(-urb.status))
        except OSError as e:
            raise Lost(e.strerror)
        return took


# ---------------------------------------------------------------- handing over the labels
def hand_over(job, printer):
    """Sends the labels that the printer does not have yet."""
    half = read_json(printer.note)
    if half:  # As a part of a picture these line ends are as good as anything, and as commands they do nothing
        data = b"\r\n" * (int(half.get("size", 0)) // 2 + 1) + str(half.get("clear", "")).encode() + b"\r\n"
        if printer.send(data) < len(data):
            return DONE
    if job.ends:
        write_json(printer.note, {"size": job.largest, "clear": job.clear})
    state, pos = job.state, job.state["at"]
    while pos < job.size and not (cancelled and pos == state["at"]):
        piece, label = job.piece(pos)
        say("Sending label %d of %d." % (state["sent"] + 1, state["labels"]) if label is not None else "Sending.")
        if label:  # Noted first: if this program is killed now, the label may be missing, but it is not printed twice
            job.save(important=not state["begun"], begun=True, state="sending", connection=printer.connection,
                     sent=label, at=pos + len(piece))
        elif label is None and not state["begun"]:
            job.save(begun=True, state="sending", connection=printer.connection)
        took = printer.send(piece)
        pos += took
        if took < len(piece):  # the job is cancelled, and the printer takes nothing
            return DONE
        if label is None:
            job.save(important=False, at=pos)
    if os.path.exists(printer.note):
        os.unlink(printer.note)
    if pos == job.size:
        job.save(state="done")
        say("Print file sent.")
    return DONE


def run(job, printer):
    """Waits for the printer, as often and as long as needed, and sends the job."""
    errors, offline, came_back = 0, False, 0.0
    if job.load()["state"] == "waiting":  # for the web page: this job has come up, but nothing was printed
        job.save(important=False)
    while True:
        here, ready = printer.find(), False
        if not here:
            came_back = time.monotonic()
        elif printer.age() < START_UP or time.monotonic() - came_back < START_UP:
            say("The label printer was just switched on.")
        else:
            try:
                printer.open()
                ready = True
            except OSError as e:  # everything else: it is just being switched on or off
                if e.errno == errno.EBUSY:
                    say("Another program is using the label printer.")
                elif e.errno in (errno.EACCES, errno.EPERM):
                    say("This system does not let CUPS use the label printer.")
        # Only now, because CUPS may have crashed and left another copy of this program at work on the same job
        state = job.load()
        if state["state"] == "done":
            return DONE
        if state["begun"] and printer.connection != state["connection"]:
            return job.cut_off()
        if cancelled:
            return DONE
        if here == offline:
            offline = not here
            tell("STATE", ("+" if offline else "-") + "offline-report")
        if offline:
            say(SWITCHED_OFF + " This job is printed when it is switched on.")
        if ready:
            before = state["sent"], state["at"]
            try:
                return hand_over(job, printer)
            except Lost as e:
                tell("DEBUG", "the connection to the label printer broke: %s" % e)
                errors = errors + 1 if before == (job.state["sent"], job.state["at"]) else 1
                if errors > TRIES:  # try another cable or port
                    return job.cut_off("The USB connection to the label printer broke (%s)" % e)
        printer.close()
        time.sleep(0.5)


def main(args):
    if len(args) == 2 and args[0] == "--find":  # for install.sh: the device that this address stands for
        printer = Printer(args[1])
        if not (printer.find() and printer.way_in() and os.access(printer.node(), os.R_OK | os.W_OK)):
            return 1
        print(os.path.basename(printer.dev))
        return 0
    if len(args) not in (5, 6):  # CUPS asks which printers there are: install.sh sets them up
        return DONE
    signal.signal(signal.SIGTERM, stop)
    try:
        forget_old_records()
        job = Job(int(args[0]), max(int(args[3]), 1), args[5] if len(args) == 6 else "")
        if cancelled or not job.size:
            return DONE
        if not job.ends and job.data[:16].startswith(NOT_FOR_LABELS):
            say("This is a label printer. It cannot print this file as it is: print it from the web page.", "ERROR")
            return CANCEL
        return run(job, Printer(os.environ["DEVICE_URI"]))
    except Exception as e:
        tell("ERROR", "usb-label: %s: %s" % (type(e).__name__, e))
        return FAILED


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
__USB_LABEL_PY__
}

# ------------------------------------------------------------------ the web app itself
# Written to $INSTALL_DIR on every run. To change the app, edit the text between the markers.
write_app() {
  install -d -m 755 "$INSTALL_DIR"
  cat >"$INSTALL_DIR/app.py" <<'__APP_PY__'
#!/usr/bin/env python3
"""USB Wi-Fi print server.

Open the page from any device on the LAN, pick one of the printers attached to this machine
and a file, and it is printed. Printing itself is done by CUPS (`lp`); this app is only the
upload form and a status view. Label printers (TSC, Zebra, ...) do not understand PDF: for them
the app turns the file into a bitmap of one label and sends it in the printer's own language.
If the machine has a scanner (SANE's `scanimage`), the page can also scan pages and save them
as JPG or PDF.
"""
import functools
import glob
import io
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import tempfile
import threading
import time
from collections import deque
from urllib.parse import unquote

from flask import Flask, jsonify, request, send_file, send_from_directory
from werkzeug.utils import secure_filename

try:
    from PIL import Image, ImageDraw, ImageFont, ImageOps
except ImportError:  # scanning and label printing need Pillow; printing on paper does not
    Image = ImageDraw = ImageFont = ImageOps = None

HERE = os.path.dirname(os.path.abspath(__file__))
PORT = int(os.environ.get("PORT", "9080"))
MAX_UPLOAD_MB = int(os.environ.get("MAX_UPLOAD_MB", "100"))

# Formats CUPS can print on its own (pdf, postscript, plain text, common images).
DIRECT_TYPES = {"pdf", "ps", "txt", "png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff"}
# Formats converted to PDF with LibreOffice first (only if it is installed).
OFFICE_TYPES = {"doc", "docx", "odt", "rtf", "xls", "xlsx", "ods", "ppt", "pptx", "odp"}
SOFFICE = shutil.which("soffice") or shutil.which("libreoffice")
ALLOWED_TYPES = DIRECT_TYPES | (OFFICE_TYPES if SOFFICE else set())

PAGES_RE = re.compile(r"[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*\Z")  # 1-3,5
SIDES = {
    "one": "one-sided",
    "long": "two-sided-long-edge",
    "short": "two-sided-short-edge",
}
COLOR_MODES = {"color": "color", "mono": "monochrome"}  # CUPS maps these to the driver's own setting

# Bits of CUPS' printer-type value (CUPS_PRINTER_COLOR and CUPS_PRINTER_DUPLEX in cups.h). CUPS
# sets them from the printer's driver, so they say what the driver offers.
COLOR_BIT, DUPLEX_BIT = 0x8, 0x10
DETAILS_TTL = 60  # seconds a printer's abilities are cached; they only change with its driver

# Progress messages from the print filters. Worth showing while a printer is busy, but not as
# the "last message" of an idle printer (only real problems are, e.g. "universal filter failed").
ROUTINE_MESSAGE = re.compile(r"exited with no errors|^ready to print|^sending|^waiting for|^connected to|"
                             r"^printing page|^rendering|completed|^print file sent|"
                             r"^the label printer (is|takes|was just) |^another program", re.I)

# What CUPS says of a USB printer as long as it cannot find it: it is off or unplugged, or it has stopped answering.
NOT_FOUND_MESSAGE = "Waiting for printer to become available"
# And of a label printer (see usb-label, the CUPS backend in install.sh)
SWITCHED_OFF_MESSAGE = "The label printer is switched off"
TAKES_NOTHING_MESSAGE = "The label printer takes no data"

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

# newest first: {id, printer, name, copies, time[, cancelled]}, and of label jobs {size, numbers, range_field} for label_job_end
recent_jobs = deque(maxlen=20)
office_lock = threading.Lock()  # LibreOffice does not like concurrent runs
details_cache = {}              # queue name -> (time fetched, {"color": bool, "duplex": bool})


def run(cmd, timeout=30, **kwargs):
    env = {**os.environ, "LC_ALL": "C"}  # CUPS tools print English only with LC_ALL=C
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env, **kwargs)


def get_printers():
    """Every CUPS queue as {name: {state, detail, info}}, and the name of the default one.

    "state" is idle, printing, stopped or silent (a job waits for it, but CUPS cannot find it); "info" is the
    printer's description, e.g. "HP Ink Tank 310 series". Returns ({}, None) if CUPS is unavailable.
    """
    try:
        out = run(["lpstat", "-l", "-d", "-p"]).stdout
    except (OSError, subprocess.SubprocessError):
        return {}, None
    printers, current, expect_reason, default = {}, None, False, None
    for line in out.splitlines():
        m = re.match(r"system default destination: (\S+)", line)
        if m:
            default = m.group(1)
            continue
        m = re.match(r"printer (\S+) (.*)", line)
        if m:
            name, rest = m.groups()
            state = "printing" if rest.startswith("now printing") else \
                    "idle" if rest.startswith("is idle") else "stopped"
            current = printers[name] = {"state": state, "detail": "", "info": name}
            expect_reason = True
        elif current is None:
            continue
        elif expect_reason:
            expect_reason = False  # CUPS puts the printer's last message right after the header line
            message = line.strip()
            if not line.startswith("\t") or message == "Form mounted:":
                continue
            if current["state"] == "printing" and message.startswith(NOT_FOUND_MESSAGE):
                current.update(state="silent", detail=not_found_advice())
            elif current["state"] == "printing" and message.startswith(SWITCHED_OFF_MESSAGE):
                current.update(state="off", detail="A job is waiting for it. Switch it on and check its USB cable: then it prints by itself.")
            elif current["state"] == "printing" and message.startswith(TAKES_NOTHING_MESSAGE):
                current.update(state="stuck", detail="Is it out of labels or ribbon, is its cover open, or is it paused? "
                               "If it is none of these, switch it off, wait 10 seconds and switch it on again.")
            elif current["state"] != "idle":
                current["detail"] = message  # why it is stopped, or how far the job has got
            elif not ROUTINE_MESSAGE.search(message):
                current["detail"] = "Last message: " + message
        elif line.strip().startswith("Description:"):
            current["info"] = line.split(":", 1)[1].strip() or current["info"]
        elif line.strip().startswith("Alerts:") and not current["detail"]:
            reasons = [r.strip() for r in line.split(":", 1)[1].split(",")]
            current["detail"] = describe_alerts(reasons)
    return printers, default


def not_found_advice():
    """What to do about a printer that CUPS cannot find. (With auto detect on, install.sh --watch reconnects it.)"""
    first = "the Pi tries to reconnect it by itself. If it still does not answer after two minutes, " \
        if os.path.exists(HOTPLUG_RULE) else ""
    return "Is it switched on and plugged in? If so, %sswitch it off, wait 10 seconds and switch it on again. " \
        "Waiting jobs then print by themselves." % first


def printer_details(name):
    """Whether the printer's driver offers color and two-sided printing (cached)."""
    now = time.time()
    cached = details_cache.get(name)
    if cached and now - cached[0] < DETAILS_TTL:
        return cached[1]
    details = {"color": False, "duplex": False}
    try:
        # Only the number is read: lpoptions does not escape quotes in the other values.
        m = re.search(r"(?:^|\s)printer-type=(\d+)", run(["lpoptions", "-p", name]).stdout)
        if m:
            ptype = int(m.group(1))
            details = {"color": bool(ptype & COLOR_BIT), "duplex": bool(ptype & DUPLEX_BIT)}
    except (OSError, subprocess.SubprocessError):
        pass
    details_cache[name] = (now, details)
    return details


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


def active_job_ids():
    """IDs of the jobs, on any printer, that are not finished yet (CUPS job IDs are unique)."""
    try:
        out = run(["lpstat", "-W", "not-completed", "-o"]).stdout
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


def submit(printer, path, title, copies, pages, sides, color, raw=False):
    cmd = ["lp", "-d", printer, "-n", str(copies), "-t", title]
    if raw:  # printer commands: CUPS passes them to the printer untouched
        cmd += ["-o", "raw"]
    if pages:
        cmd += ["-P", pages]
    if sides:
        cmd += ["-o", "sides=" + sides]
    if color:
        cmd += ["-o", "print-color-mode=" + color]
    r = run(cmd + [path])
    m = re.search(r"request id is \S+-(\d+)", r.stdout)
    if r.returncode != 0 or not m:
        raise RuntimeError((r.stderr or r.stdout).strip() or "lp failed")
    return int(m.group(1))


# ------------------------------------------------------------------ new printers
# install.sh sets up a USB printer, by hand or by itself when one is plugged in, and writes down how that goes.
SETUP_FILE = os.environ.get("SETUP_FILE") or "/run/usb-wifi-print/setup.json"
HOTPLUG_RULE = "/etc/udev/rules.d/71-usb-wifi-print-hotplug.rules"  # there while auto detect is on
USB_DEVICES = "/sys/bus/usb/devices"
SETUP_SHOWN_FOR = {"ready": 120, "silent": 900}  # seconds; the others as long as they are true


def setup_notices():
    """The USB printers the page has something to say about: being set up, just set up, or why that did not work."""
    now, notices = time.clock_gettime(time.CLOCK_BOOTTIME), []
    for usb, entry in read_json(SETUP_FILE).items():
        try:
            # The kernel gives a device a new number every time it is plugged in or switched on
            with open(os.path.join(USB_DEVICES, os.path.basename(usb), "devnum")) as f:
                connected = f.read().strip() == entry["devnum"]
            state, age, running = entry["state"], now - entry["time"], os.path.exists("/proc/%d" % entry["pid"])
            if connected and age < SETUP_SHOWN_FOR.get(state, float("inf")) and (running or state != "working"):
                notices.append((age, {"name": str(entry["name"]), "state": state, "reason": str(entry["reason"])}))
        except (OSError, KeyError, TypeError, ValueError):
            continue
    return [notice for _, notice in sorted(notices, key=lambda n: n[0])]  # the latest first


# ------------------------------------------------------------------ label printers
# A label printer (TSC, Zebra, ...) understands its own command language, not PDF. install.sh
# gives each one a "raw" CUPS queue (CUPS hands the data over untouched) and lists it, with its
# language and resolution, in labels.json. Here an upload becomes a bitmap of exactly one label,
# wrapped in the printer's commands.
STATE_DIR = os.environ.get("STATE_DIR") or "/var/lib/usb-wifi-print"
LABELS_FILE = os.path.join(STATE_DIR, "labels.json")                  # written by install.sh
LABEL_SETTINGS_FILE = os.path.join(STATE_DIR, "label-settings.json")  # remembered from this page
LANGUAGES = {"tspl": "TSPL", "zpl": "ZPL", "epl": "EPL"}
LABEL_IMAGE_TYPES = {"png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "webp"}
LABEL_COMMAND_TYPES = {"zpl", "tspl", "epl", "prn", "raw", "cmd", "bin", "txt"}  # sent as they are
LABEL_TYPES = {"pdf"} | LABEL_IMAGE_TYPES | LABEL_COMMAND_TYPES | (OFFICE_TYPES if SOFFICE else set())
LABEL_MAX_PAGES = 50
LABEL_MAX_PIXELS = 40_000_000  # per label: a mistyped size must not use up the machine's memory
LABEL_MARGIN_MM = 1.0          # kept free around the artwork, since labels shift a little in the printer
GHOSTSCRIPT = shutil.which("gs")
MEDIA = ("gap", "mark", "continuous")
INVERT = bytes(range(255, -1, -1))
LABEL_JOBS = os.environ.get("LABEL_JOBS") or "/var/lib/usb-wifi-print-labels"  # what became of each job, by usb-label

DEFAULT_LABEL = {
    "width_mm": 100.0, "height_mm": 150.0,  # the common 4 x 6 inch shipping label
    "media": "gap",                         # gaps between the labels, a black mark, or a continuous roll
    "gap_mm": 3.0,
    "darkness": None,                       # None: the printer's own setting; otherwise 0-15
    "rotate": "auto",                       # or clockwise degrees: 0, 90, 180, 270
    "trim": True,                           # cut off blank margins so that the artwork fills the label
    "dither": False,                        # dots for photos, instead of sharp black and white
    "language": "",                         # "": as detected; or "tspl", "zpl", "epl"
    "dpi": 0,                               # 0: as detected
    "shift_x_mm": 0.0, "shift_y_mm": 0.0,   # moves everything right / down (negative: left / up), when the printer starts a bit off
}

settings_lock = threading.Lock()


class LabelError(Exception):
    """Something wrong with a file or a setting, worded for the person at the web page."""


def read_json(path):
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def write_json(path, data):
    """Saves atomically; does nothing (the page still works) if the folder is not writable."""
    tmp = "%s.%d.tmp" % (path, os.getpid())
    try:
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2)
        os.replace(tmp, path)
    except OSError:
        try:
            os.remove(tmp)
        except OSError:
            pass


def number_in(low, high, what):
    def parse(value):
        try:
            x = float(value)
        except (TypeError, ValueError):
            raise LabelError("%s must be a number." % what) from None
        if not low <= x <= high:  # false for NaN too
            raise LabelError("%s must be between %g and %g." % (what, low, high))
        return x
    return parse


def one_of(options, what):
    def parse(value):
        value = str(value if value is not None else "").strip().lower()
        if value not in options:
            raise LabelError("Unknown %s." % what)
        return value
    return parse


def parse_flag(value):
    return value if isinstance(value, bool) else str(value).strip().lower() in ("1", "true", "on", "yes")


def parse_darkness(value):
    return None if value in (None, "") else int(number_in(0, 15, "Darkness")(value))


def parse_dpi(value):
    return 0 if value in (None, "", 0, "0") else int(number_in(100, 1200, "Resolution")(value))


def parse_rotate(value):
    value = str(value).strip().lower()
    if value in ("", "auto"):
        return "auto"
    if value in ("0", "90", "180", "270"):
        return int(value)
    raise LabelError("Rotation must be Auto, 0, 90, 180 or 270.")


SETTING_PARSERS = {
    "width_mm": number_in(10, 220, "Label width"),
    "height_mm": number_in(5, 600, "Label height"),
    "media": one_of(MEDIA, "label type"),
    "gap_mm": number_in(0.5, 25, "Gap"),
    "darkness": parse_darkness,
    "rotate": parse_rotate,
    "trim": parse_flag,
    "dither": parse_flag,
    "language": one_of(("",) + tuple(LANGUAGES), "printer language"),
    "dpi": parse_dpi,
    "shift_x_mm": number_in(-10, 10, "Move right"),
    "shift_y_mm": number_in(-10, 10, "Move down"),
}


def label_settings(form=None, saved=None):
    """The settings for one job: the defaults, then what was remembered for this printer (bad
    values in that file are skipped), then what the page sent (bad values are an error)."""
    s = dict(DEFAULT_LABEL)
    for source, strict in ((saved, False), (form, True)):
        for key, parse in SETTING_PARSERS.items():
            if source and key in source and source[key] is not None:
                try:
                    s[key] = parse(source[key])
                except LabelError:
                    if strict:
                        raise
    return s


def as_int(value, default=0):
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


def label_state(meta, s):
    """The printer's command language and resolution: what the settings say, else what was detected."""
    dpi = as_int(s["dpi"]) or as_int(meta.get("dpi")) or 203
    return s["language"] or str(meta.get("language") or ""), max(100, min(1200, dpi))


def label_size_px(s, dpi):
    w = max(8, round(s["width_mm"] * dpi / 25.4))
    h = max(8, round(s["height_mm"] * dpi / 25.4))
    if w * h > LABEL_MAX_PIXELS:
        raise LabelError("A %g x %g mm label is too large to print at %d dpi." % (s["width_mm"], s["height_mm"], dpi))
    return w, h


def label_info(meta, saved):
    """What the web page needs to know about a label printer (None for an ordinary printer)."""
    if not isinstance(meta, dict):
        return None
    s = label_settings(None, saved)
    language, dpi = label_state(meta, s)
    try:
        head = float(meta.get("head_mm") or 0)
    except (TypeError, ValueError):
        head = 0.0
    return {"language": language, "language_name": LANGUAGES.get(language, ""),
            "detected": str(meta.get("language") or ""), "detected_name": LANGUAGES.get(str(meta.get("language") or ""), ""),
            "dpi": dpi, "detected_dpi": as_int(meta.get("dpi")), "head_mm": head, "settings": s,
            "calibrate": language in ("tspl", "zpl"), "ready": bool(Image and GHOSTSCRIPT)}


def remember_settings(name, s):
    with settings_lock:
        data = read_json(LABEL_SETTINGS_FILE)
        data[name] = s
        write_json(LABEL_SETTINGS_FILE, data)


# ---- files -> label bitmaps
def to_gray(im):
    """An 8-bit grayscale copy of an image, with transparency shown as white."""
    if im.mode in ("RGBA", "LA", "PA") or (im.mode == "P" and "transparency" in im.info):
        im = Image.alpha_composite(Image.new("RGBA", im.size, (255, 255, 255, 255)), im.convert("RGBA"))
    elif im.mode.startswith(("I", "F")):  # 16-bit and float images: bring the range down to 0-255
        im = im.point(lambda v: v * (1 / 256))
    return im.convert("L")


def parse_page_ranges(text):
    """"1-3, 5" -> [(1, 3), (5, 5)]: in order, without overlaps. None for no range: every page."""
    text = re.sub(r"\s+", "", str(text or ""))
    if not text:
        return None
    if not PAGES_RE.match(text):
        raise LabelError("Pages must look like 1-3,5.")
    runs = []
    for part in text.split(","):
        first, _, last = part.partition("-")
        first, last = int(first), int(last or first)
        if first < 1 or last < first:
            raise LabelError("Pages must look like 1-3,5.")
        runs.append((first, last))
    runs.sort()
    merged = [runs[0]]
    for first, last in runs[1:]:
        if first <= merged[-1][1] + 1:
            merged[-1] = (merged[-1][0], max(merged[-1][1], last))
        else:
            merged.append((first, last))
    return merged


def too_many_pages():
    return LabelError("This file has more than %d pages to print. Choose up to %d of them with the Pages box, "
                      "for example 1-%d." % (LABEL_MAX_PAGES, LABEL_MAX_PAGES, LABEL_MAX_PAGES))


def image_pages(path, ext, runs=None):
    """The pages of an image file (a TIFF can hold several) that the page range selects, as grayscale images."""
    if Image is None:
        raise LabelError("Printing images on a label printer needs the python3-pil package. Run install.sh again.")
    try:
        with Image.open(path) as im:
            if im.width * im.height > 60_000_000:
                raise LabelError("This image is too large (the limit is 60 megapixels).")
            count = getattr(im, "n_frames", 1) if ext in ("tif", "tiff") else 1
            numbers = [n for first, last in (runs or [(1, count)]) for n in range(first, min(last, count) + 1)]
            if not numbers:
                raise LabelError("This file has %s, so there is nothing to print for the pages you chose."
                                 % ("%d pages" % count if count > 1 else "one page"))
            if len(numbers) > LABEL_MAX_PAGES:
                raise too_many_pages()
            pages = []
            for n in numbers:
                im.seek(n - 1)
                pages.append(to_gray(ImageOps.exif_transpose(im) if n == 1 else im))
        return pages
    except (OSError, ValueError, SyntaxError, EOFError, Image.DecompressionBombError) as exc:
        raise LabelError("Could not read this image: %s" % (str(exc) or type(exc).__name__)) from None


def render_pdf(path, dpi, tmp, tag, first, last):
    """The pages of a PDF as grayscale images, drawn by Ghostscript at the given resolution."""
    if GHOSTSCRIPT is None:
        raise LabelError("Printing PDFs on a label printer needs Ghostscript. Run install.sh again.")
    if Image is None:
        raise LabelError("Printing PDFs on a label printer needs the python3-pil package. Run install.sh again.")
    folder = os.path.join(tmp, "pdf-" + tag)
    os.makedirs(folder)
    cmd = ["sh", "-c", 'ulimit -v 1572864 2>/dev/null; exec "$@"', "sh",  # a runaway page must not take the machine down
           GHOSTSCRIPT, "-q", "-dSAFER", "-dBATCH", "-dNOPAUSE", "-dUseCropBox", "-sDEVICE=pnggray", "-r%d" % dpi,
           "-dTextAlphaBits=4", "-dGraphicsAlphaBits=4", "-dFirstPage=%d" % first, "-dLastPage=%d" % last,
           "-sOutputFile=" + os.path.join(folder, "p%03d.png"), path]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=240)
    except subprocess.TimeoutExpired:
        raise LabelError("Drawing the PDF took too long.") from None
    files = sorted(glob.glob(os.path.join(folder, "p*.png")))
    if not files:
        output = ((r.stdout or "") + "\n" + (r.stderr or "")).strip()
        lines = [x.strip() for x in output.splitlines() if x.strip()]
        count = re.search(r"number of pages in the file: (\d+)", output)
        if r.returncode == 0 and count and int(count.group(1)) > 0 and "Error" not in output:
            return []  # a good PDF, which just has fewer pages than the first one asked for
        error = next((re.sub(r"^\*+\s*Error:\s*", "", x) for x in lines if "Error" in x), None)
        raise LabelError("Could not read this PDF: " + (error or (lines[-1] if lines else "no pages"))[:160])
    pages = []
    for f in files:
        with Image.open(f) as im:
            pages.append(im.convert("L"))
    return pages


def trim_white(im):
    """The artwork without its blank margins (near white counts as blank); unchanged if there is none."""
    box = ImageOps.invert(im).point(lambda v: 255 if v > 24 else 0).getbbox()
    return im.crop(box) if box else im


def turned(im, clockwise):
    t = getattr(Image, "Transpose", Image)
    name = {90: "ROTATE_270", 180: "ROTATE_180", 270: "ROTATE_90"}.get(clockwise)  # PIL turns counter-clockwise
    return im.transpose(getattr(t, name)) if name else im


def label_content(gray, s, w, h):
    """The artwork for the label: turned as asked, and without its blank margins."""
    gray = turned(gray, s["rotate"]) if s["rotate"] in (90, 180, 270) else gray
    if s["trim"]:
        gray = trim_white(gray)
    if s["rotate"] == "auto":  # wide artwork on tall labels (or the reverse): a quarter turn, like CUPS' "landscape"
        cw, ch = gray.size
        if (cw > ch * 1.05 and w < h * 0.95) or (ch > cw * 1.05 and h < w * 0.95):
            gray = turned(gray, 270)
    return gray


def fit_scale(size, w, h, dpi):
    margin = round(LABEL_MARGIN_MM * dpi / 25.4)
    scale = min(max(1, w - 2 * margin) / size[0], max(1, h - 2 * margin) / size[1])
    if abs(scale - 1) <= 0.04 and size[0] <= w and size[1] <= h:
        return 1.0  # already label-sized (a PDF made for this label): keep its pixels, no resampling blur
    return scale


def shift_sheet(sheet, s, w, h, dpi):
    """The label moved by the shift settings (millimetres: right and down, negative for left and up).
    Printers start a millimetre or so off now and then; this puts the label back in place. What moves
    past an edge is cut off, and the padding dots after the label's width stay white."""
    dx = round(s["shift_x_mm"] * dpi / 25.4)
    dy = round(s["shift_y_mm"] * dpi / 25.4)
    if not dx and not dy:
        return sheet
    moved = Image.new("1", sheet.size, 255)
    moved.paste(sheet.crop((0, 0, w, h)), (dx, dy))
    if moved.width > w:
        moved.paste(255, (w, 0, moved.width, h))
    return moved


def canvas_size(s, w, h):
    """The size to draw a label at, so that it fits after the Rotate setting has turned it."""
    return (h, w) if s["rotate"] in (90, 270) else (w, h)


def placed(draw, s, w, h, dpi):
    """A label that code draws itself (the test label, the air cargo label): `draw(width, height)` gives
    a grayscale image of that size. It is drawn the right way round for the Rotate setting, then turned,
    padded to whole bytes, made black and white and moved by the shift settings."""
    turn = s["rotate"] if s["rotate"] in (90, 180, 270) else 0
    art = draw(*canvas_size(s, w, h))
    if turn:
        art = turned(art, turn)
    sheet = Image.new("L", ((w + 7) // 8 * 8, h), 255)
    sheet.paste(art, (0, 0))
    return shift_sheet(sheet.point(lambda v: 255 if v >= 128 else 0, "1"), s, w, h, dpi)


def compose(content, s, w, h, dpi):
    """One label: the artwork scaled to fit and centred on white, as a black-and-white image
    padded on the right to a whole number of bytes (those extra dots stay white)."""
    scale = fit_scale(content.size, w, h, dpi)
    if scale != 1.0:
        resampling = getattr(Image, "Resampling", Image)
        if scale < 1:
            method = resampling.LANCZOS
        elif abs(scale - round(scale)) < 0.02:
            method = resampling.NEAREST  # whole-number enlargement (QR codes, barcodes): keep the edges sharp
        else:
            method = resampling.BICUBIC
        content = content.resize((max(1, round(content.width * scale)), max(1, round(content.height * scale))), method)
    content = content.crop((0, 0, min(content.width, w), min(content.height, h)))
    sheet = Image.new("L", ((w + 7) // 8 * 8, h), 255)
    sheet.paste(content, ((w - content.width) // 2, (h - content.height) // 2))
    if s["dither"]:
        sheet = sheet.convert("1")  # Floyd-Steinberg dots, for photos
    else:
        sheet = sheet.point(lambda v: 255 if v >= 128 else 0, "1")
    return shift_sheet(sheet, s, w, h, dpi)


def pdf_label_pages(path, runs, s, w, h, dpi, tmp):
    pages, room = [], LABEL_MAX_PAGES + 1  # one more than is allowed, to notice a file that has too many
    for i, (first, last) in enumerate(runs or [(1, room)]):
        if room <= 0:
            break
        grays = render_pdf(path, dpi, tmp, "a%d" % i, first, min(last, first + room - 1))
        room -= len(grays)
        for number, gray in enumerate(grays, start=first):
            content = label_content(gray, s, w, h)
            scale = fit_scale(content.size, w, h, dpi)
            if scale > 1.15:  # small artwork on a big page: draw the page again, larger, so that it stays sharp
                dpi2 = min(1200, int(dpi * scale) + 1)
                if gray.width * gray.height * (dpi2 / dpi) ** 2 <= LABEL_MAX_PIXELS:
                    again = render_pdf(path, dpi2, tmp, "b%d" % number, number, number)
                    if again:
                        content = label_content(again[0], s, w, h)
            pages.append(compose(content, s, w, h, dpi))
    if not pages:
        raise LabelError("This PDF has none of the pages you chose.")
    if len(pages) > LABEL_MAX_PAGES:
        raise too_many_pages()
    return pages


def label_pages(path, ext, s, w, h, dpi, tmp, runs=None):
    """One black-and-white image per label for a PDF or image file; `runs` (see parse_page_ranges) chooses the pages."""
    if Image is None:
        raise LabelError("Label printing needs the python3-pil package. Run install.sh again.")
    if ext == "pdf":
        return pdf_label_pages(path, runs, s, w, h, dpi, tmp)
    return [compose(label_content(gray, s, w, h), s, w, h, dpi) for gray in image_pages(path, ext, runs)]


# ---- a label printer that is switched off, and jobs that did not get to their end
def switched_on(address):
    """Whether the label printer with this address is connected and switched on, by the same rules as usb-label, which
    prints on it. None if this cannot be said."""
    if not str(address).startswith("usb-label://") or not os.path.isdir(USB_DEVICES):
        return None
    options = dict(o.partition("=")[::2] for o in address.partition("?")[2].split("&"))
    wanted, serials = unquote(options.get("serial", "")), []
    for dev in os.listdir(USB_DEVICES):
        if ":" not in dev and usb_value(dev, "idVendor") + ":" + usb_value(dev, "idProduct") == options.get("id"):
            serials.append(usb_value(dev, "serial"))
    return wanted in serials or len(serials) == 1 and not (wanted and serials[0])


def usb_value(dev, name):
    try:
        with open(os.path.join(USB_DEVICES, dev, name), encoding="utf-8", errors="replace") as f:
            return re.sub(r"[^\x00-\x7f]", "?", f.read().removesuffix("\n"))
    except OSError:
        return ""


def label_job_end(job):
    """How a label job ended that CUPS is done with: (status, what to say about it). One that was cut off is not sent again
    by itself: the printer forgets what it had not printed yet, so only the labels show where to go on."""
    record = read_json(os.path.join(LABEL_JOBS, "%d.json" % job["id"]))
    state, last = record.get("state"), label_number(job.get("numbers") or [], as_int(record.get("sent")))
    if (record.get("file") or [None])[0] != job["size"] or state not in ("waiting", "sending", "stopped"):
        return "sent", None  # (another size: an old job that had the same number)
    if state == "waiting":
        return "cancelled", "Nothing was printed. A job is also cancelled when the printer stays switched off for 3 hours."
    status, why = ("stopped", "The printer was switched off or unplugged") if state == "stopped" else ("cancelled", "The job was cancelled")
    if last:
        return status, "%s after label %d was sent. Look at the last label that came out, then print the rest with “%s”." % (
            why, last, job.get("range_field", "Pages"))
    return status, why + (" during this job" if state == "stopped" else " while it was printing") + \
        ". Look which labels came out before you print it again."


def label_number(numbers, n):
    """The number of the n-th label in a job that holds these runs of labels, e.g. [(2, 5), (9, 9)]; else None."""
    if n < 1:
        return None
    for first, last in numbers:
        if n <= last - first + 1:
            return first + n - 1
        n -= last - first + 1
    return None


# ---- the printer languages (checked against TSC's TSPL manual and the CUPS label filter)
def mm_text(value):
    return ("%.2f" % value).rstrip("0").rstrip(".")


def no_orders(picture):
    """TSPL printers obey some commands the moment they arrive: ESC ! R resets the printer, ESC ! . cancels everything,
    and there are more with ESC ! and ~ !. A picture may hold these characters by chance: one dot less, and it does not."""
    return picture.replace(b"\x1b!", b"\x1b#").replace(b"~!", b"~#")


def tspl_chunks(pages, w, h, s, copies):
    """TSPL / TSPL2 (TSC and many other label printers). BITMAP data: a 0 bit is a printed dot."""
    wbytes = (w + 7) // 8
    head = ["SIZE %s mm,%s mm" % (mm_text(s["width_mm"]), mm_text(s["height_mm"])),
            {"gap": "GAP %s mm,0 mm" % mm_text(s["gap_mm"]), "mark": "BLINE 2 mm,0 mm", "continuous": "GAP 0,0"}[s["media"]],
            "DIRECTION 1,0",  # kept in the printer's memory, so always said: 1,0 is upright
            "REFERENCE 0,0"]
    if s["darkness"] is not None:
        head.append("DENSITY %d" % s["darkness"])
    yield ("\r\n".join(head) + "\r\n").encode()
    for page in pages:
        yield b"CLS\r\nBITMAP 0,0,%d,%d,0," % (wbytes, h) + no_orders(page.tobytes()) + b"\r\nPRINT 1,%d\r\n" % copies


def zpl_chunks(pages, w, h, s, copies):
    """ZPL II (Zebra and the many printers that copy it). ^GFA data: a 1 bit is a printed dot."""
    wbytes = (w + 7) // 8
    tracking = {"gap": "^MNY", "mark": "^MNM", "continuous": "^LL%d\n^MNN" % h}[s["media"]]
    for page in pages:
        data = page.tobytes().translate(INVERT)
        if s["darkness"] is not None:
            yield ("~SD%02d\n" % (s["darkness"] * 2)).encode()  # ZPL's darkness goes from 0 to 30
        yield ("^XA\n^PON\n^PW%d\n^LH0,0\n%s\n^PQ%d,0,0,N\n^FO0,0^GFA,%d,%d,%d,%s^FS\n^XZ\n"
               % (w, tracking, copies, len(data), len(data), wbytes, data.hex().upper())).encode("ascii")


def epl_chunks(pages, w, h, s, copies):
    """EPL2 (older Zebra / Eltron). GW data: a 0 bit is a printed dot. The label length is
    left to the printer, as CUPS' own driver does."""
    wbytes = (w + 7) // 8
    blank = b"\xff" * wbytes
    for page in pages:
        data = page.tobytes()
        out = bytearray(b"\nN\n")
        if s["darkness"] is not None:
            out += b"D%d\n" % s["darkness"]
        out += b"q%d\n" % (wbytes * 8)
        for y in range(h):
            row = data[y * wbytes:(y + 1) * wbytes]
            if row != blank:
                out += b"GW0,%d,%d,1\n" % (y, wbytes) + row + b"\n"
        out += b"P%d\n" % copies
        yield bytes(out)


def label_chunks(language, pages, w, h, s, copies):
    """The job in pieces (one label at a time, so that hundreds of labels need no memory to speak of).
    `pages` can be any iterable of label images."""
    build = {"tspl": tspl_chunks, "zpl": zpl_chunks, "epl": epl_chunks}.get(language)
    if build is None:
        raise LabelError("The command language of this printer is not known. Choose TSPL, ZPL or EPL under "
                         "Advanced, or send a file that already holds printer commands (.zpl, .tspl, .epl).")
    return build(pages, w, h, s, copies)


def label_job(language, pages, w, h, s, copies):
    return b"".join(label_chunks(language, pages, w, h, s, copies))


def tspl_job(pages, w, h, s, copies):
    return b"".join(tspl_chunks(pages, w, h, s, copies))


def zpl_job(pages, w, h, s, copies):
    return b"".join(zpl_chunks(pages, w, h, s, copies))


def epl_job(pages, w, h, s, copies):
    return b"".join(epl_chunks(pages, w, h, s, copies))


def calibrate_job(language, s):
    """Makes the printer feed labels to measure them (after loading a new roll)."""
    if s["media"] == "continuous":
        raise LabelError("A continuous roll has nothing to calibrate.")
    if language == "tspl":
        head = "SIZE %s mm,%s mm\r\n" % (mm_text(s["width_mm"]), mm_text(s["height_mm"]))
        if s["media"] == "mark":
            return (head + "BLINE 2 mm,0 mm\r\nBLINEDETECT\r\n").encode()
        return (head + "GAP %s mm,0 mm\r\nGAPDETECT\r\n" % mm_text(s["gap_mm"])).encode()
    if language == "zpl":
        return b"~JC\n"
    raise LabelError("This page cannot calibrate this kind of printer. Use the printer's own calibration (see its manual).")


def looks_like_commands(path):
    """True if a file starts like ZPL, TSPL or EPL (a text file is sent to the printer only then)."""
    with open(path, "rb") as f:
        head = f.read(300).lstrip(b"\xef\xbb\xbf \t\r\n")
    return bool(re.match(rb"(\^XA|\^[A-Z]{2}|~[A-Z]{2}|CT~~|SIZE[ \t]|CLS\b|GAP[ \t]|DIRECTION[ \t]|N\r?\n|q\d+\r?\n)", head))


# ---- test label
FONT_FILES = {  # the first one that exists is used
    True: ("/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
           "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
           "/usr/share/fonts/truetype/freefont/FreeSansBold.ttf",
           "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf"),
    False: ("/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
            "/usr/share/fonts/truetype/freefont/FreeSans.ttf",
            "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf"),
}


@functools.lru_cache(maxsize=128)
def label_font(size, bold=True):
    for path in FONT_FILES[bool(bold)]:
        try:
            return ImageFont.truetype(path, size)
        except OSError:
            pass
    try:
        return ImageFont.load_default(size)  # Pillow 10.1 and later have a scalable built-in font
    except TypeError:
        return ImageFont.load_default()


def test_page(printer, s, w, h, dpi, language):
    """A label for checking the printer: its edges, which way is up, the size and the darkness.
    It follows the Rotate and shift settings, so that a change can be checked with it."""
    return placed(lambda cw, ch: draw_test_page(printer, s, cw, ch, dpi, language), s, w, h, dpi)


def draw_test_page(printer, s, w, h, dpi, language):
    px = dpi / 25.4
    h_mm = h / px
    sheet = Image.new("L", (w, h), 255)
    d = ImageDraw.Draw(sheet)
    line = max(2, round(0.3 * px))
    inset = round(1.5 * px)  # the border sits a little inside the edge, so a label that is a millimetre off still shows all four sides
    d.rectangle([inset, inset, w - 1 - inset, h - 1 - inset], outline=0, width=line)
    for i in range(1, int(max(w, h) / px / 10) + 1):          # rulers: a tick every 10 mm, longer every 50 mm
        tick = round((6 if i % 5 == 0 else 3) * px)
        pos = round(i * 10 * px)
        if pos < w - tick:
            d.line([pos, 0, pos, tick], fill=0, width=line)
        if pos < h - tick:
            d.line([0, pos, tick, pos], fill=0, width=line)
    cx = w // 2
    arrow = round(3.5 * px)
    top = round(3.5 * px)
    d.polygon([(cx, top), (cx - arrow, top + round(arrow * 1.4)), (cx + arrow, top + round(arrow * 1.4))], fill=0)
    spec = "%s x %s mm - %d dpi - %s" % (mm_text(s["width_mm"]), mm_text(s["height_mm"]), dpi, LANGUAGES.get(language, "?"))
    if h_mm >= 70:
        lines = [("TOP", 6), ("Label test", 7), (printer, 4.5), (spec, 3.6),
                 ("The border should show on all four sides.", 3.2),
                 ("Over two labels, or cut off? Set the label size.", 3.2),
                 ("Upside down? Set Rotate to 180.", 3.2)]
    elif h_mm >= 35:
        lines = [("TOP", 5), ("Label test", 5), (spec, 3)]
    else:
        lines = [("TOP", 4), (spec, 3)]
    boxes = h_mm >= 70
    box = round(10 * px)
    floor = h - (box + round(6 * px) if boxes else round(4 * px))
    y = top + arrow * 1.4 + 1.5 * px
    height = sum(size * px * 1.45 for _, size in lines)
    factor = min(1.0, (floor - y) / height) if height else 1.0
    for text, size in lines:
        font_px = max(8, round(size * px * factor))
        font = label_font(font_px)
        while font_px > 8 and d.textlength(text, font=font) > w - 6 * px:  # shrink to fit the width
            font_px -= 1
            font = label_font(font_px)
        d.text((cx - d.textlength(text, font=font) / 2, y), text, fill=0, font=font)
        y += size * px * 1.45 * factor
    if boxes:  # a solid square and a fine checkerboard: they show how dark and sharp the printing is
        base = h - round(4 * px) - box
        left = round(4 * px)
        d.rectangle([left, base, left + box, base + box], fill=0)
        cell = max(1, round(0.5 * px))
        left += box + round(3 * px)
        for r in range(box // cell):
            for c in range(box // cell):
                if (r + c) % 2 == 0:
                    d.rectangle([left + c * cell, base + r * cell, left + (c + 1) * cell - 1, base + (r + 1) * cell - 1], fill=0)
        font = label_font(max(8, round(4 * px)))
        d.text((w - round(4 * px) - d.textlength("BOTTOM", font=font), base + box - round(4 * px)), "BOTTOM", fill=0, font=font)
    return sheet


# ---- air cargo label (a waybill label: the airline, the AWB number as a barcode, where the cargo goes)
AIRLINE_FILE = os.path.join(STATE_DIR, "airline.json")  # airlines and companies used before: the page offers them again
AIRLINE_DESIGN_MM = (100.0, 75.0)  # designed for a 4 x 3 inch label; other sizes scale it to fit
AIRLINE_MAX_LABELS = 1000          # in one go
AIRLINE_MAX_TOTAL = 10000          # in one go, copies included
AIRLINE_NAME_MAX, AIRLINE_COMPANY_MAX = 40, 40
AIRLINE_SEED = {"airlines": {"141": "FLY DUBAI"}, "companies": []}
AIRLINE_KEEP = {"airlines": 300, "companies": 200}

# Code 128: the widths of the bars and spaces of each symbol (bar, space, bar, space, bar, space): for the
# digit pairs 00-99 of subset C and for the three other values (100-102) that a check symbol can have;
# then the start symbol of subset C and the stop symbol.
CODE128_WIDTHS = (
    "212222 222122 222221 121223 121322 131222 122213 122312 132212 221213 "
    "221312 231212 112232 122132 122231 113222 123122 123221 223211 221132 "
    "221231 213212 223112 312131 311222 321122 321221 312212 322112 322211 "
    "212123 212321 232121 111323 131123 131321 112313 132113 132311 211313 "
    "231113 231311 112133 112331 132131 113123 113321 133121 313121 211331 "
    "231131 213113 213311 213131 311123 311321 331121 312113 312311 332111 "
    "314111 221411 431111 111224 111422 121124 121421 141122 141221 112214 "
    "112412 122114 122411 142112 142211 241211 221114 413111 241112 134111 "
    "111242 121142 121241 114212 124112 124211 411212 421112 421211 212141 "
    "214121 412121 111143 111341 131141 114113 114311 411113 411311 113141 "
    "114131 311141 411131"
).split()
CODE128_START_C, CODE128_STOP = "211232", "2331112"


def code128c(digits):
    """The modules (1: bar, 0: space) of the Code 128 barcode of a string of digits. Subset C holds two
    digits in each symbol, which makes the barcode short enough to scan easily."""
    if not digits or len(digits) % 2 or not (digits.isascii() and digits.isdigit()):
        raise ValueError("an even number of digits is needed")
    values = [int(digits[i:i + 2]) for i in range(0, len(digits), 2)]
    check = (105 + sum(i * v for i, v in enumerate(values, start=1))) % 103
    symbols = [CODE128_START_C] + [CODE128_WIDTHS[v] for v in values] + [CODE128_WIDTHS[check], CODE128_STOP]
    return "".join(("1" if i % 2 == 0 else "0") * int(width) for symbol in symbols for i, width in enumerate(symbol))


def read_master():
    """The airlines (code -> name) and company names used before, most recent last / first."""
    data = read_json(AIRLINE_FILE) or AIRLINE_SEED
    airlines, companies = {}, []
    if isinstance(data.get("airlines"), dict):
        for code, name in data["airlines"].items():
            if isinstance(code, str) and re.fullmatch(r"[0-9]{3}", code) and isinstance(name, str) and name.strip():
                airlines[code] = name.strip()[:AIRLINE_NAME_MAX]
    if isinstance(data.get("companies"), list):
        for name in data["companies"]:
            if isinstance(name, str) and name.strip() and name.strip()[:AIRLINE_COMPANY_MAX] not in companies:
                companies.append(name.strip()[:AIRLINE_COMPANY_MAX])
    return {"airlines": airlines, "companies": companies}


def remember_master(code, name, company):
    with settings_lock:
        master = read_master()
        if name:
            master["airlines"].pop(code, None)
            master["airlines"][code] = name
            while len(master["airlines"]) > AIRLINE_KEEP["airlines"]:
                master["airlines"].pop(next(iter(master["airlines"])))
        if company:
            master["companies"] = [company] + [c for c in master["companies"] if c.lower() != company.lower()]
            del master["companies"][AIRLINE_KEEP["companies"]:]
        write_json(AIRLINE_FILE, master)


def airline_values(form, printing=True):
    """The fields of the air cargo label from a form, checked and tidied. A LabelError says what to fix.
    `printing` False leaves out how many labels to print (the preview shows just one)."""
    def field(key):
        return re.sub(r"[\x00-\x1f\x7f]", "", str(form.get(key) or "")).strip()

    def short(key, what, limit):
        value = re.sub(r"\s+", " ", field(key))
        if len(value) > limit:
            raise LabelError("%s can have up to %d characters." % (what, limit))
        return value

    def whole(key, default, what):
        raw = field(key)
        if not raw:
            return default
        if not re.fullmatch(r"[0-9]{1,9}", raw):
            raise LabelError("%s must be a whole number." % what)
        return int(raw)

    code = field("code")
    if code and not re.fullmatch(r"[0-9]{3}", code):
        raise LabelError("The airline code is 3 digits, for example 141.")
    digits = re.sub(r"[^0-9]", "", field("awb"))  # "1234 5675", or the whole "141-1234 5675"
    if len(digits) == 11:
        if code and code != digits[:3]:
            raise LabelError("The AWB number starts with %s, but the airline code is %s." % (digits[:3], code))
        code, digits = digits[:3], digits[3:]
    if len(digits) != 8:
        raise LabelError("The AWB number is 8 digits (or 11 with the airline code in front).")
    if not code:
        raise LabelError("Enter the airline code: 3 digits, for example 141.")
    pieces = whole("pieces", 0, "The total number of pieces")
    if not 1 <= pieces <= 99999:
        raise LabelError("The total number of pieces is a whole number from 1 to 99999.")
    weight = field("weight")
    if weight and not re.fullmatch(r"[0-9]{1,9}([.,][0-9]{1,3})?", weight):
        raise LabelError("The gross weight is a number, for example 250 or 12.5.")
    hawb = short("hawb", "The HAWB number", 24)
    if hawb and not re.fullmatch(r"[A-Za-z0-9 ./_-]+", hawb):
        raise LabelError("The HAWB number can have letters, digits and - / . _ only.")
    serialize, box = parse_flag(form.get("serialize")), parse_flag(form.get("boxserial"))
    numbered = serialize or box  # each label is for one box; otherwise all labels are the same
    first = whole("from", 1, "Start at box no.") if numbered else 1
    if not 1 <= first <= pieces:
        raise LabelError("Start at box no. must be between 1 and %d (the total number of pieces)." % pieces)
    count = 0
    if printing:  # how many is always asked: the number of pieces is only what the label says
        if not field("count"):
            raise LabelError("How many labels do you want to print? (If this page does not ask for that, reload it.)")
        count = whole("count", 0, "How many labels to print")
        if count < 1:
            raise LabelError("How many labels to print must be 1 or more.")
        if numbered and count > pieces - first + 1:
            raise LabelError("There are only %d boxes (the total number of pieces), so at most %d can be printed from box no. %d on."
                             % (pieces, pieces - first + 1, first))
        if numbered and count > AIRLINE_MAX_LABELS:  # drawn one by one
            raise LabelError("At most %d numbered labels can be printed at a time. Print these first, then start at box no. %d."
                             % (AIRLINE_MAX_LABELS, first + AIRLINE_MAX_LABELS))
    return {"code": code, "awb": digits, "name": short("name", "The airline name", AIRLINE_NAME_MAX),
            "dest": short("dest", "The destination", 12).upper(), "origin": short("origin", "The origin", 12).upper(),
            "pieces": pieces, "weight": weight, "hawb": hawb,
            "company": short("company", "The company name", AIRLINE_COMPANY_MAX),
            "first": first, "count": count, "serialize": serialize, "box": box, "numbered": numbered}


def airline_barcode(v, number):
    """What the barcode holds: airline code, AWB number and a 5-digit number, which is the number of
    the box when "Serialization" is on and else the total number of pieces."""
    return "%s%s%05d" % (v["code"], v["awb"], number if v["serialize"] else v["pieces"])


class AirlineArt:
    """The air cargo label, laid out in millimetres of a 100 x 75 mm design and scaled to the label.
    What is the same on every label is drawn once; render() adds the barcode and the box number."""
    BORDER = 1.5
    RULES = (32.5, 43.5, 54.5, 65.5)  # the lines between the rows, in mm from the top of the design
    SPLIT = 50.0                      # the line between the two columns of the middle rows

    def __init__(self, v, cw, ch, dpi):
        self.v, self.cw, self.ch = v, cw, ch
        design_w, design_h = AIRLINE_DESIGN_MM
        self.u = min(cw / design_w, ch / design_h)  # dots per millimetre of the design
        self.ox, self.oy = (cw - design_w * self.u) / 2, (ch - design_h * self.u) / 2
        self.base = Image.new("L", (cw, ch), 255)
        self.d = ImageDraw.Draw(self.base)
        self.draw_frame()

    # -- drawing helpers (millimetres of the design)
    def x(self, mm):
        return self.ox + mm * self.u

    def y(self, mm):
        return self.oy + mm * self.u

    def hline(self, y, x0, x1, thickness=0.35):
        """A horizontal line from x0 to x1, centred on y (all in mm of the design)."""
        t = max(1, round(thickness * self.u))
        top = round(self.y(y) - t / 2)
        self.d.rectangle([round(self.x(x0)), top, round(self.x(x1)) - 1, top + t - 1], fill=0)

    def vline(self, x, y0, y1, thickness=0.35):
        t = max(1, round(thickness * self.u))
        left = round(self.x(x) - t / 2)
        self.d.rectangle([left, round(self.y(y0)), left + t - 1, round(self.y(y1)) - 1], fill=0)

    def text(self, d, text, size, x, y, align="l", bold=True, width=None, middle=False):
        """Draws text. `size` is the height of the font in mm, `x` the left, middle or right of the text
        and `y` the top of its letters (or their middle). Too wide for `width` mm: made smaller."""
        px = max(6, round(size * self.u))
        font = label_font(px, bold)
        while width and px > 6 and d.textlength(text, font=font) > width * self.u:
            px -= 1
            font = label_font(px, bold)
        left, top, right, bottom = d.textbbox((0, 0), text, font=font)
        at_x = self.x(x) - {"l": left, "c": (left + right) / 2, "r": right}[align]
        at_y = self.y(y) - top - ((bottom - top) / 2 if middle else 0)
        d.text((at_x, at_y), text, fill=0, font=font)

    def draw_frame(self):
        v, d = self.v, self.d
        b = self.BORDER  # the frame sits the same distance inside every edge of the label
        d.rectangle([round(self.x(b)), round(self.y(b)), round(self.x(100 - b)) - 1, round(self.y(75 - b)) - 1],
                    outline=0, width=max(1, round(0.5 * self.u)))
        for y in self.RULES:
            self.hline(y, b, 100 - b)
        self.vline(self.SPLIT, self.RULES[1], self.RULES[3])
        if v["name"]:
            self.text(d, v["name"], 7.2, 50, 6.4, "c", True, 92, middle=True)
        top, bottom = self.RULES[0], self.RULES[1]
        self.text(d, "Air Waybill No.", 3.0, 3.8, (top + bottom) / 2, "l", False, middle=True)
        awb = "%s-%s %s" % (v["code"], v["awb"][:4], v["awb"][4:])
        self.text(d, awb, 7.6, 96.2, (top + bottom) / 2, "r", True, 66, middle=True)
        for row, (left_caption, left_value, right_caption, right_value) in enumerate((
                ("Destination", v["dest"], "Total No. of Pkts.", str(v["pieces"])),
                ("Origin", v["origin"], "Total Weight (KGS)", v["weight"]))):
            y = self.RULES[1 + row]
            for x, caption, value in ((3.8, left_caption, left_value), (self.SPLIT + 2.8, right_caption, right_value)):
                self.text(d, caption, 2.7, x, y + 1.3, "l", False)
                self.text(d, value, 6.4, x, y + 4.6, "l", True, 43)
        if v["hawb"]:
            self.text(d, "HAWB No : " + v["hawb"], 3.1, 3.8, 66.9, "l", False, 92)
        if v["company"]:
            self.text(d, v["company"], 3.8, 3.8, 70.0, "l", True, 55 if v["box"] else 92)

    def render(self, number):
        """The label for box `number`, as a grayscale image of the whole canvas."""
        v = self.v
        sheet = self.base.copy()
        d = ImageDraw.Draw(sheet)
        data = airline_barcode(v, number)
        modules = code128c(data)
        # whole dots per module (sharp bars), as large as fits with the 10 module wide blank space either side that a barcode needs
        module = max(1, int(96.0 * self.u // (len(modules) + 20)))
        start = round(self.x(50) - len(modules) * module / 2)
        top, bottom = round(self.y(11.8)), round(self.y(28.0))
        i = 0
        while i < len(modules):
            if modules[i] == "1":
                j = i
                while j < len(modules) and modules[j] == "1":
                    j += 1
                d.rectangle([start + i * module, top, start + j * module - 1, bottom], fill=0)
                i = j
            else:
                i += 1
        self.text(d, data, 3.4, 50, 29.2, "c", False, 90)
        if v["box"]:
            self.text(d, "BOX %d / %d" % (number, v["pieces"]), 3.8, 96.2, 70.0, "r", True, 38)
        return sheet


# ---- sending
def label_target(form):
    """The label printer a request is for: (queue, description, settings, language, dpi, width, height in dots)."""
    printers, default = get_printers()
    name = form.get("printer") or default or ""
    meta = read_json(LABELS_FILE).get(name) if name in printers else None
    if not isinstance(meta, dict):
        raise LabelError("That is not a label printer. Reload the page.")
    s = label_settings(form, read_json(LABEL_SETTINGS_FILE).get(name))
    language, dpi = label_state(meta, s)
    w, h = label_size_px(s, dpi)
    return name, printers[name]["info"], s, language, dpi, w, h


def upload_ext(upload):
    name = os.path.basename(upload.filename or "")
    return name, os.path.splitext(name)[1].lower().lstrip(".")


def upright(s):
    """Settings for a Word / Excel / PowerPoint page: "Automatic" does not turn it, since text should
    stay upright (shipping labels are what the automatic quarter turn is for). A turn chosen by hand still applies."""
    return {**s, "rotate": 0} if s["rotate"] == "auto" else s


def label_job_file(path, ext, language, s, w, h, dpi, tmp, copies, runs=None):
    """Writes what to send to the printer: returns (file, copies CUPS should make of it, labels in it).
    A file that already holds printer commands is sent as it is: a page range does not apply to it."""
    if ext in LABEL_COMMAND_TYPES:
        if ext == "txt" and not looks_like_commands(path):
            raise LabelError("A text file is only printed on a label printer if it holds printer commands (ZPL, TSPL or EPL). "
                             "Print the label as a PDF or an image instead.")
        return path, copies, 1
    if ext in OFFICE_TYPES:
        path, ext, s = to_pdf(path, tmp), "pdf", upright(s)
    pages = label_pages(path, ext, s, w, h, dpi, tmp, runs)
    out = os.path.join(tmp, "label.prn")
    with open(out, "wb") as f:
        f.write(label_job(language, pages, w, h, s, copies))
    return out, 1, len(pages)


def print_labels(form, uploads):
    try:
        name, info, s, language, dpi, w, h = label_target(form)
        copies = max(1, min(99, int(form.get("copies", "1"))))
        runs = parse_page_ranges(form.get("pages"))
    except LabelError as exc:
        return jsonify(error=str(exc)), 400
    except ValueError:
        return jsonify(error="Copies must be a number."), 400
    results = []
    for upload in uploads:
        original, ext = upload_ext(upload)
        if ext not in LABEL_TYPES:
            results.append({"name": original, "ok": False, "error": f"Unsupported file type .{ext} for a label printer"})
            continue
        with tempfile.TemporaryDirectory(prefix="label-") as tmp:
            path = os.path.join(tmp, "upload." + ext)
            upload.save(path)
            try:
                path, n, count = label_job_file(path, ext, language, s, w, h, dpi, tmp, copies, runs)
                size = os.path.getsize(path)
                job_id = submit(name, path, secure_filename(original) or "upload", n, "", None, None, raw=True)
            except (LabelError, RuntimeError, OSError, subprocess.SubprocessError) as exc:
                results.append({"name": original, "ok": False, "error": str(exc)})
                continue
        recent_jobs.appendleft({"id": job_id, "printer": name, "name": original, "copies": copies, "size": size,
                                "numbers": None if ext in LABEL_COMMAND_TYPES else runs or [(1, count)],
                                "time": time.strftime("%H:%M:%S")})
        results.append({"name": original, "ok": True, "job": job_id, "labels": count})
    if any(r["ok"] for r in results):
        remember_settings(name, s)
    return jsonify(results=results)


def send_label_chunks(name, chunks, title, **more):
    """Writes a job to a file piece by piece and hands it to CUPS as raw printer data."""
    with tempfile.TemporaryDirectory(prefix="label-") as tmp:
        path = os.path.join(tmp, "job.prn")
        with open(path, "wb") as f:
            for chunk in chunks:
                f.write(chunk)
        size = os.path.getsize(path)
        job_id = submit(name, path, title, 1, "", None, None, raw=True)
    recent_jobs.appendleft({"id": job_id, "printer": name, "name": title, "copies": 1, "size": size, **more,
                            "time": time.strftime("%H:%M:%S")})
    return job_id


def send_label_data(name, data, title):
    return send_label_chunks(name, [data], title)


@app.route("/api/label/preview", methods=["POST"])
def api_label_preview():
    try:
        name, info, s, language, dpi, w, h = label_target(request.form)
        runs = parse_page_ranges(request.form.get("pages"))
        upload = request.files.get("file")
        if upload is None or not upload.filename:
            raise LabelError("Choose a file first.")
        original, ext = upload_ext(upload)
        if ext not in LABEL_TYPES:
            raise LabelError(f"Unsupported file type .{ext} for a label printer")
        with tempfile.TemporaryDirectory(prefix="label-") as tmp:
            path = os.path.join(tmp, "upload." + ext)
            upload.save(path)
            if ext in LABEL_COMMAND_TYPES:
                if ext == "txt" and not looks_like_commands(path):
                    raise LabelError("A text file is only printed on a label printer if it holds printer commands.")
                return jsonify(native=True)
            if ext in OFFICE_TYPES:
                path, ext, s = to_pdf(path, tmp), "pdf", upright(s)
            pages = label_pages(path, ext, s, w, h, dpi, tmp, runs)
        buf = io.BytesIO()
        pages[0].crop((0, 0, w, h)).save(buf, "PNG")
        buf.seek(0)
    except LabelError as exc:
        return jsonify(error=str(exc)), 400
    except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
        return jsonify(error=str(exc)), 500
    resp = send_file(buf, mimetype="image/png")
    resp.headers["X-Label-Pages"] = str(len(pages))
    resp.headers["Cache-Control"] = "no-store"
    return resp


@app.route("/api/label/test", methods=["POST"])
def api_label_test():
    try:
        name, info, s, language, dpi, w, h = label_target(request.form)
        if Image is None:
            raise LabelError("Label printing needs the python3-pil package. Run install.sh again.")
        data = label_job(language, [test_page(info, s, w, h, dpi, language)], w, h, s, 1)
        job_id = send_label_data(name, data, "Test label")
    except LabelError as exc:
        return jsonify(error=str(exc)), 400
    except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
        return jsonify(error=str(exc)), 500
    remember_settings(name, s)
    return jsonify(ok=True, job=job_id)


@app.route("/api/label/calibrate", methods=["POST"])
def api_label_calibrate():
    try:
        name, info, s, language, dpi, w, h = label_target(request.form)
        job_id = send_label_data(name, calibrate_job(language, s), "Calibrate labels")
    except LabelError as exc:
        return jsonify(error=str(exc)), 400
    except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
        return jsonify(error=str(exc)), 500
    remember_settings(name, s)
    return jsonify(ok=True, job=job_id)


@app.route("/api/airline/master")
def api_airline_master():
    master = read_master()
    resp = jsonify(airlines=[{"code": code, "name": name} for code, name in sorted(master["airlines"].items())],
                   companies=master["companies"])
    resp.headers["Cache-Control"] = "no-store"
    return resp


@app.route("/api/label/airline/preview", methods=["POST"])
def api_airline_preview():
    try:
        name, info, s, language, dpi, w, h = label_target(request.form)
        v = airline_values(request.form, printing=False)
        if Image is None:
            raise LabelError("Label printing needs the python3-pil package. Run install.sh again.")
        art = AirlineArt(v, *canvas_size(s, w, h), dpi)
        page = placed(lambda cw, ch: art.render(v["first"]), s, w, h, dpi)
        buf = io.BytesIO()
        page.crop((0, 0, w, h)).save(buf, "PNG")
        buf.seek(0)
    except LabelError as exc:
        return jsonify(error=str(exc)), 400
    resp = send_file(buf, mimetype="image/png")
    resp.headers["Cache-Control"] = "no-store"
    return resp


@app.route("/api/label/airline", methods=["POST"])
def api_airline_print():
    try:
        name, info, s, language, dpi, w, h = label_target(request.form)
        try:
            copies = max(1, min(99, int(request.form.get("copies") or "1")))
        except ValueError:
            raise LabelError("Copies must be a number.") from None
        v = airline_values(request.form)
        if v["count"] * copies > AIRLINE_MAX_TOTAL:
            raise LabelError("That is %d labels. At most %d can be printed at a time." % (v["count"] * copies, AIRLINE_MAX_TOTAL))
        if Image is None:
            raise LabelError("Label printing needs the python3-pil package. Run install.sh again.")
        art = AirlineArt(v, *canvas_size(s, w, h), dpi)
        if v["numbered"]:  # every label is different: drawn one at a time as they are written
            last = v["first"] + v["count"] - 1
            pages = (placed(lambda cw, ch, k=k: art.render(k), s, w, h, dpi) for k in range(v["first"], last + 1))
            each, numbers = copies, [(v["first"], last)]
        else:  # every label is the same: one picture, which the printer prints as often as needed
            pages = [placed(lambda cw, ch: art.render(v["first"]), s, w, h, dpi)]
            each, numbers = copies * v["count"], None
        chunks = label_chunks(language, pages, w, h, s, each)
        job_id = send_label_chunks(name, chunks, "Airline label %s-%s" % (v["code"], v["awb"]), numbers=numbers,
                                   range_field="Start at box no.")
    except LabelError as exc:
        return jsonify(error=str(exc)), 400
    except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
        return jsonify(error=str(exc)), 500
    remember_settings(name, s)
    remember_master(v["code"], v["name"], v["company"])
    return jsonify(ok=True, job=job_id, labels=v["count"] * copies)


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
    printers, default = get_printers()
    labels, saved = read_json(LABELS_FILE), read_json(LABEL_SETTINGS_FILE)
    for name, p in printers.items():
        if p["state"] == "idle" and isinstance(labels.get(name), dict) and switched_on(labels[name].get("address")) is False:
            p.update(state="off", detail=p["detail"] or "What you print now waits until it is switched on.")
    plist = [{"name": name, "info": p["info"], "state": p["state"], "detail": p["detail"],
              "default": name == default, **printer_details(name),
              "label": label_info(labels.get(name), saved.get(name))} for name, p in printers.items()]
    plist.sort(key=lambda p: (not p["default"], p["info"].lower()))  # default first, then by name
    recent = list(recent_jobs)  # before the next line, or a job sent meanwhile would seem to be over
    active = active_job_ids() if printers else {j["id"] for j in recent if "size" in j}  # (none: CUPS is just restarting)
    jobs = []
    for j in recent:
        status, note = ("cancelled", None) if j.get("cancelled") else ("printing", None) if j["id"] in active else \
            label_job_end(j) if "size" in j else ("sent", None)
        jobs.append({**{key: j[key] for key in ("id", "printer", "name", "copies", "time")}, "note": note,
                     "printer_info": printers[j["printer"]]["info"] if j["printer"] in printers else j["printer"],
                     "status": status})
    maybe_search_scanners()
    scan = {
        "enabled": SCAN_ENABLED,
        "searching": scanners["searching"] and not scanners["list"],
        "busy": scanners["scanning"],
        "scanners": [{"device": s["device"], "name": s["name"],
                      "modes": [[m, MODE_LABELS[m]] for m in ((s["options"] or {}).get("modes") or [])],
                      "dpis": (s["options"] or {}).get("dpis") or []} for s in scanners["list"]],
    }
    return jsonify(printers=plist, setup=setup_notices(), auto_detect=os.path.exists(HOTPLUG_RULE),
                   jobs=jobs, types=sorted(ALLOWED_TYPES), label_types=sorted(LABEL_TYPES),
                   office=bool(SOFFICE), max_mb=MAX_UPLOAD_MB, scan=scan, host=socket.gethostname())


@app.route("/api/print", methods=["POST"])
def api_print():
    printers, default = get_printers()
    if not printers:
        return jsonify(error="No printer is set up on this machine."), 503
    name = request.form.get("printer") or default or next(iter(printers))
    if name not in printers:
        return jsonify(error="That printer is not available any more. Reload the page."), 400

    uploads = [f for f in request.files.getlist("files") if f.filename]
    if not uploads:
        return jsonify(error="Choose a file first."), 400
    if isinstance(read_json(LABELS_FILE).get(name), dict):
        return print_labels({**request.form.to_dict(), "printer": name}, uploads)
    details = printer_details(name)

    try:
        copies = max(1, min(99, int(request.form.get("copies", "1"))))
    except ValueError:
        return jsonify(error="Copies must be a number."), 400
    pages = request.form.get("pages", "").replace(" ", "")
    if pages and not PAGES_RE.match(pages):
        return jsonify(error="Pages must look like 1-3,5."), 400
    # Only what the printer's driver offers: anything else is ignored rather than sent to it.
    sides = SIDES.get(request.form.get("sides", "one")) if details["duplex"] else None
    color = COLOR_MODES.get(request.form.get("color", "")) if details["color"] else None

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
                job_id = submit(name, path, secure_filename(original) or "upload", copies, pages, sides, color)
            except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
                results.append({"name": original, "ok": False, "error": str(exc)})
                continue
        recent_jobs.appendleft({"id": job_id, "printer": name, "name": original, "copies": copies,
                                "time": time.strftime("%H:%M:%S")})
        results.append({"name": original, "ok": True, "job": job_id})
    return jsonify(results=results)


@app.route("/api/cancel/<int:job_id>", methods=["POST"])
def api_cancel(job_id):
    job = next((j for j in recent_jobs if j["id"] == job_id), None)  # only jobs sent from this page
    if job is None:
        return jsonify(error="Unknown job."), 404
    r = run(["cancel", "%s-%d" % (job["printer"], job_id)])
    if r.returncode != 0:
        return jsonify(error=(r.stderr or "Could not cancel the job.").strip()), 500
    job["cancelled"] = True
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

    print(f"Print server listening on http://0.0.0.0:{PORT}", flush=True)
    serve(app, host="0.0.0.0", port=PORT, threads=8, max_request_body_size=(MAX_UPLOAD_MB + 2) * 1024 * 1024)
__APP_PY__
  cat >"$INSTALL_DIR/index.html" <<'__INDEX_HTML__'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>Print Server</title>
<link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'%3E%3Crect width='32' height='32' rx='8' fill='%232563eb'/%3E%3Cpath d='M11 13V7h10v6M9 13h14a2 2 0 0 1 2 2v6H7v-6a2 2 0 0 1 2-2zM11 19h10v6H11z' fill='none' stroke='white' stroke-width='2' stroke-linejoin='round'/%3E%3C/svg%3E">
<style>
  :root {
    --bg: #f4f6f8; --surface: #ffffff; --surface-2: #f8fafc; --hover: #f1f5f9;
    --text: #0f172a; --text-2: #334155; --muted: #64748b; --line: #e2e8f0; --line-2: #cbd5e1;
    --accent: #2563eb; --accent-hover: #1d4ed8; --accent-text: #ffffff;
    --accent-soft: #eff6ff; --accent-ring: rgba(37, 99, 235, .25);
    --ok: #16a34a; --ok-soft: #f0fdf4; --ok-text: #15803d;
    --warn: #d97706; --warn-soft: #fffbeb; --warn-text: #b45309;
    --bad: #dc2626; --bad-soft: #fef2f2; --bad-text: #b91c1c;
    --shadow: 0 1px 2px rgba(15, 23, 42, .04), 0 1px 3px rgba(15, 23, 42, .06);
    --radius: 14px; --radius-sm: 10px;
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --bg: #0b0f17; --surface: #111827; --surface-2: #0f1623; --hover: #182131;
      --text: #e5e9f0; --text-2: #c5ccd8; --muted: #8b95a7; --line: #1f2937; --line-2: #334155;
      --accent: #3b82f6; --accent-hover: #60a5fa; --accent-soft: rgba(59, 130, 246, .12); --accent-ring: rgba(59, 130, 246, .35);
      --ok-soft: rgba(22, 163, 74, .15); --ok-text: #4ade80;
      --warn-soft: rgba(217, 119, 6, .15); --warn-text: #fbbf24;
      --bad-soft: rgba(220, 38, 38, .15); --bad-text: #f87171;
      --shadow: none;
    }
  }
  * { box-sizing: border-box; }
  [hidden] { display: none !important; }  /* also for elements styled display:flex/grid */
  html { -webkit-text-size-adjust: 100%; }
  body { margin: 0; background: var(--bg); color: var(--text);
         font: 15px/1.5 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
         -webkit-font-smoothing: antialiased; }
  button, input, select { font: inherit; color: inherit; }
  .sprite { position: absolute; width: 0; height: 0; overflow: hidden; }
  .icon { width: 20px; height: 20px; flex: none; fill: none; stroke: currentColor; stroke-width: 1.8;
          stroke-linecap: round; stroke-linejoin: round; }

  /* top bar */
  .topbar { position: sticky; top: 0; z-index: 10; border-bottom: 1px solid var(--line);
            background: color-mix(in srgb, var(--surface) 90%, transparent); backdrop-filter: saturate(1.4) blur(10px); }
  .topbar-inner { max-width: 1120px; margin: 0 auto; padding: 12px 20px; display: flex; align-items: center;
                  justify-content: space-between; gap: 16px; }
  .brand { display: flex; align-items: center; gap: 12px; min-width: 0; }
  .logo { width: 36px; height: 36px; border-radius: 10px; background: var(--accent); color: #fff;
          display: grid; place-items: center; flex: none; }
  .brand-name { font-weight: 650; font-size: 16px; letter-spacing: -.01em; line-height: 1.25; }
  .brand-sub { color: var(--muted); font-size: 13px; line-height: 1.3; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .conn { display: inline-flex; align-items: center; gap: 8px; font-size: 13px; color: var(--muted); white-space: nowrap; }
  .dot { width: 8px; height: 8px; border-radius: 50%; background: var(--muted); flex: none; }
  .is-ok .dot { background: var(--ok); box-shadow: 0 0 0 3px var(--ok-soft); }
  .is-warn .dot { background: var(--warn); box-shadow: 0 0 0 3px var(--warn-soft); }
  .is-bad .dot { background: var(--bad); box-shadow: 0 0 0 3px var(--bad-soft); }

  /* layout */
  .layout { max-width: 1120px; margin: 0 auto; padding: 24px 20px 56px; display: grid; gap: 20px;
            grid-template-columns: minmax(0, 1fr); }
  .col-main, .col-side { display: grid; gap: 20px; min-width: 0; align-content: start; }
  @media (min-width: 960px) {
    .layout { grid-template-columns: minmax(0, 1fr) 360px; align-items: start; }
  }

  /* cards */
  .card { background: var(--surface); border: 1px solid var(--line); border-radius: var(--radius);
          box-shadow: var(--shadow); padding: 20px; min-width: 0; }
  .card-head { display: flex; align-items: baseline; justify-content: space-between; gap: 12px; margin-bottom: 14px; }
  .card-head h2 { margin: 0; font-size: 16px; font-weight: 650; letter-spacing: -.01em; }
  .card-meta { color: var(--muted); font-size: 13px; text-align: right; min-width: 0;
               overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .card-meta strong { color: var(--text-2); font-weight: 600; }
  .card-text { color: var(--muted); font-size: 14px; margin: -6px 0 14px; }
  .empty { color: var(--muted); font-size: 14px; padding: 18px; text-align: center;
           border: 1px dashed var(--line-2); border-radius: var(--radius-sm); margin: 0; }

  /* printers */
  .printer-grid { display: grid; gap: 12px; grid-template-columns: repeat(auto-fill, minmax(240px, 1fr)); }
  .printer { position: relative; display: flex; gap: 12px; padding: 14px; cursor: pointer;
             border: 1px solid var(--line); border-radius: var(--radius-sm); background: var(--surface);
             transition: border-color .15s, background-color .15s, box-shadow .15s; }
  .printer:hover { border-color: var(--line-2); background: var(--hover); }
  .printer input { position: absolute; opacity: 0; pointer-events: none; }
  .printer.is-selected { border-color: var(--accent); background: var(--accent-soft); box-shadow: inset 0 0 0 1px var(--accent); }
  .printer:has(input:focus-visible) { box-shadow: inset 0 0 0 1px var(--accent), 0 0 0 4px var(--accent-ring); }
  .printer-icon { width: 40px; height: 40px; border-radius: 10px; display: grid; place-items: center; flex: none;
                  background: var(--surface-2); border: 1px solid var(--line); color: var(--text-2); }
  .printer.is-selected .printer-icon { color: var(--accent); }
  .printer-body { flex: 1; min-width: 0; display: grid; gap: 5px; align-content: start; }
  .printer-name { font-weight: 600; padding-right: 26px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .printer-tags { display: flex; flex-wrap: wrap; gap: 6px; }
  .tag { display: inline-flex; align-items: center; gap: 6px; font-size: 12px; line-height: 20px; padding: 0 8px;
         border-radius: 999px; background: var(--surface-2); border: 1px solid var(--line); color: var(--text-2); white-space: nowrap; }
  .swatch { width: 10px; height: 10px; border-radius: 50%; background: conic-gradient(#06b6d4, #ec4899, #facc15, #06b6d4); }
  .swatch.mono { background: var(--text-2); }
  .printer-status { display: inline-flex; align-items: center; gap: 8px; font-size: 13px; color: var(--text-2); }
  .printer-detail { font-size: 12.5px; line-height: 1.4; color: var(--warn-text); }
  .printer.is-bad .printer-detail { color: var(--bad-text); }
  .check { position: absolute; top: 12px; right: 12px; width: 20px; height: 20px; border-radius: 50%;
           border: 1.5px solid var(--line-2); background: var(--surface); color: transparent; display: grid; place-items: center; }
  .check .icon { width: 12px; height: 12px; stroke-width: 3; }
  .printer.is-selected .check { background: var(--accent); border-color: var(--accent); color: #fff; }

  /* upload */
  .dropzone { display: grid; justify-items: center; gap: 6px; text-align: center; padding: 28px 16px; cursor: pointer;
              border: 1.5px dashed var(--line-2); border-radius: var(--radius-sm); background: var(--surface-2); color: var(--muted);
              transition: border-color .15s, background-color .15s; }
  .dropzone:hover, .dropzone.is-over { border-color: var(--accent); background: var(--accent-soft); }
  .dropzone:focus-visible { outline: none; border-color: var(--accent); box-shadow: 0 0 0 3px var(--accent-ring); }
  .drop-icon { width: 44px; height: 44px; border-radius: 50%; display: grid; place-items: center; margin-bottom: 4px;
               background: var(--surface); border: 1px solid var(--line); color: var(--accent); }
  .dropzone strong { color: var(--accent); font-weight: 600; }
  .dropzone small { font-size: 12.5px; }
  .file-list { list-style: none; margin: 12px 0 0; padding: 0; display: grid; gap: 8px; }
  .file-list:empty { display: none; }
  .file { display: flex; align-items: center; gap: 10px; padding: 6px 6px 6px 12px;
          border: 1px solid var(--line); border-radius: var(--radius-sm); background: var(--surface); }
  .file > .icon { color: var(--muted); }
  .file-name { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .file-size { color: var(--muted); font-size: 13px; white-space: nowrap; }

  /* form fields */
  .fields { display: flex; flex-wrap: wrap; gap: 14px; margin-top: 18px; }
  .field { display: grid; gap: 6px; min-width: 0; align-content: start; }
  .field-copies { width: 110px; }
  .field-pages { width: 170px; }
  .field-sides { width: 230px; }
  .field-label { font-size: 13px; font-weight: 500; color: var(--text-2); }
  .field input, .field select { width: 100%; height: 40px; padding: 0 12px; border: 1px solid var(--line-2);
                                border-radius: 10px; background: var(--surface); color: var(--text);
                                transition: border-color .15s, box-shadow .15s; }
  .field input::placeholder { color: var(--muted); }
  .field input:focus, .field select:focus { outline: none; border-color: var(--accent); box-shadow: 0 0 0 3px var(--accent-ring); }
  .field input[aria-invalid="true"] { border-color: var(--bad); box-shadow: 0 0 0 3px var(--bad-soft); }
  .segmented { display: inline-grid; grid-auto-flow: column; grid-auto-columns: 1fr; gap: 3px; padding: 3px; height: 40px;
               background: var(--surface-2); border: 1px solid var(--line-2); border-radius: 10px; }
  .segmented label, .segmented button { position: relative; display: grid; place-items: center; padding: 0 12px; border: 0;
               border-radius: 7px; background: transparent; font-size: 13.5px; color: var(--text-2); cursor: pointer; white-space: nowrap; }
  .segmented input { position: absolute; opacity: 0; pointer-events: none; }
  .segmented .is-checked { background: var(--surface); color: var(--text); font-weight: 600;
                           box-shadow: 0 1px 2px rgba(15, 23, 42, .12), 0 0 0 1px var(--line); }
  .segmented label:has(input:focus-visible), .segmented button:focus-visible { outline: none; box-shadow: 0 0 0 3px var(--accent-ring); }

  /* buttons */
  .btn { display: inline-flex; align-items: center; justify-content: center; gap: 8px; height: 40px; padding: 0 18px;
         border-radius: 10px; border: 1px solid transparent; font-weight: 600; font-size: 14.5px; cursor: pointer;
         white-space: nowrap; transition: background-color .15s, border-color .15s, box-shadow .15s; }
  .btn:focus-visible { outline: none; box-shadow: 0 0 0 3px var(--accent-ring); }
  .btn:disabled { opacity: .5; cursor: not-allowed; }
  .btn-primary { background: var(--accent); color: var(--accent-text); }
  .btn-primary:hover:not(:disabled) { background: var(--accent-hover); }
  .btn-secondary { background: var(--surface); border-color: var(--line-2); color: var(--text); }
  .btn-secondary:hover:not(:disabled) { background: var(--hover); }
  .btn-sm { height: 34px; padding: 0 12px; font-size: 13px; }
  .btn-sm .icon { width: 16px; height: 16px; }
  .icon-btn { width: 32px; height: 32px; display: grid; place-items: center; flex: none; border: 0; border-radius: 8px;
              background: transparent; color: var(--muted); cursor: pointer; }
  .icon-btn:hover { background: var(--hover); color: var(--bad-text); }
  .icon-btn:focus-visible { outline: none; box-shadow: 0 0 0 3px var(--accent-ring); }
  .icon-btn .icon { width: 16px; height: 16px; }
  .link-btn { border: 0; background: none; padding: 0; font-size: 12.5px; font-weight: 600; color: var(--bad-text); cursor: pointer; }
  .actions { display: flex; align-items: center; gap: 12px; flex-wrap: wrap; margin-top: 20px; }
  .actions .btn-primary { min-width: 150px; }

  /* label printers */
  .tag.is-label { background: var(--accent-soft); border-color: transparent; color: var(--accent); font-weight: 600; }
  .label-panel { display: grid; grid-template-columns: 220px minmax(0, 1fr); gap: 22px; align-items: start;
                 margin-top: 18px; padding-top: 18px; border-top: 1px solid var(--line); }
  .label-preview { display: grid; gap: 10px; justify-items: center; }
  .label-sheet { --ar: .667; position: relative; display: grid; place-items: center; overflow: hidden;
                 width: min(100%, calc(300px * var(--ar))); aspect-ratio: var(--ar); background: #fff; color: #64748b;
                 border: 1px solid var(--line-2); border-radius: 3px;
                 box-shadow: var(--shadow), 0 8px 20px rgba(15, 23, 42, .10); }
  .label-sheet img { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: contain; }
  .label-sheet.is-busy img { opacity: .45; }
  .label-sheet-text { padding: 12px; text-align: center; font-size: 12.5px; line-height: 1.45; }
  .label-caption { margin: 0; font-size: 12.5px; color: var(--muted); text-align: center; }
  .label-options > .fields:first-child { margin-top: 0; }
  .field-size { width: 190px; }
  .field-custom { width: 190px; }
  .field-media { width: 220px; }
  .field-dark, .field-rotate { width: 170px; }
  .field-gap { width: 110px; }
  .pair { display: flex; align-items: center; gap: 8px; color: var(--muted); }
  .toggles { display: flex; flex-wrap: wrap; gap: 10px 22px; margin-top: 16px; }
  .toggle { display: inline-flex; align-items: center; gap: 8px; font-size: 14px; color: var(--text-2); cursor: pointer; }
  .toggle input { width: 16px; height: 16px; margin: 0; accent-color: var(--accent); }
  .advanced { margin-top: 16px; }
  .advanced summary { cursor: pointer; width: max-content; font-size: 13px; font-weight: 600; color: var(--text-2); border-radius: 6px; }
  .advanced summary:focus-visible { outline: none; box-shadow: 0 0 0 3px var(--accent-ring); }
  .advanced .fields { margin-top: 12px; }
  .label-hint { margin: 14px 0 0; padding: 10px 12px; border-radius: 10px; font-size: 13.5px; background: var(--surface-2); color: var(--text-2); }
  .label-hint.is-warn { background: var(--warn-soft); color: var(--warn-text); }
  .label-hint[hidden] { display: none; }
  .field-shift { width: 150px; }
  .help { margin: 0; flex-basis: 100%; font-size: 13px; line-height: 1.45; color: var(--muted); }

  /* air cargo label */
  .mode { margin: 0 0 16px; }
  .airline .fields { margin-top: 14px; }
  .airline .fields:first-child { margin-top: 0; }
  .airline .toggles { margin-top: 16px; }
  .airline .help { margin-top: 10px; }
  .field-code { width: 100px; }
  .field-airline { flex: 1 1 200px; }
  .field-awb { width: 200px; }
  .field-port { width: 130px; }
  .field-num { width: 140px; }
  .field-hawb { width: 210px; }
  .field-company { flex: 1 1 240px; }
  .field-count { width: 200px; }

  /* feedback */
  .progress { height: 6px; margin-top: 14px; overflow: hidden; border-radius: 999px; background: var(--surface-2); border: 1px solid var(--line); }
  .progress-bar { width: 0; height: 100%; background: var(--accent); transition: width .2s; }
  .notice { margin-top: 14px; padding: 10px 12px; border-radius: 10px; font-size: 14px; white-space: pre-line;
            background: var(--surface-2); color: var(--text-2); }
  .notice.is-ok { background: var(--ok-soft); color: var(--ok-text); }
  .notice.is-bad { background: var(--bad-soft); color: var(--bad-text); }

  /* jobs */
  .job-list { list-style: none; margin: 0; padding: 0; }
  .job { display: flex; align-items: center; gap: 12px; padding: 12px 0; border-top: 1px solid var(--line); }
  .job:first-child { border-top: 0; padding-top: 0; }
  .job-icon { width: 34px; height: 34px; border-radius: 9px; display: grid; place-items: center; flex: none;
              background: var(--surface-2); border: 1px solid var(--line); color: var(--muted); }
  .job-icon .icon { width: 17px; height: 17px; }
  .job-main { flex: 1; min-width: 0; display: grid; }
  .job-name { font-weight: 500; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .job-meta { color: var(--muted); font-size: 12.5px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .job-note { margin-top: 4px; color: var(--bad-text); font-size: 13px; line-height: 1.45; }
  .job-side { display: grid; justify-items: end; gap: 2px; }
  .pill { font-size: 12px; font-weight: 600; line-height: 20px; padding: 0 8px; border-radius: 999px; white-space: nowrap; }
  .pill.is-warn { background: var(--warn-soft); color: var(--warn-text); }
  .pill.is-ok { background: var(--ok-soft); color: var(--ok-text); }
  .pill.is-bad { background: var(--bad-soft); color: var(--bad-text); }
  .pill.is-off { background: var(--surface-2); color: var(--muted); border: 1px solid var(--line); line-height: 18px; }
  .empty-line { color: var(--muted); font-size: 14px; }

  /* addresses */
  .addr-list { list-style: none; margin: 14px 0 0; padding: 0; display: grid; gap: 14px; }
  .addr-name { font-size: 13px; font-weight: 600; color: var(--text-2); margin-bottom: 6px; }
  .addr-row { display: flex; gap: 8px; align-items: center; }
  .addr-row code { flex: 1; min-width: 0; padding: 8px 10px; border-radius: 8px; background: var(--surface-2); border: 1px solid var(--line);
                   font: 12.5px/1.4 ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; overflow-wrap: anywhere; }

  /* scanning */
  .scan-pages { list-style: none; margin: 16px 0 0; padding: 0; display: grid; gap: 12px;
                grid-template-columns: repeat(auto-fill, minmax(112px, 1fr)); }
  .scan-pages:empty { display: none; }
  .scan-page { border: 1px solid var(--line); border-radius: var(--radius-sm); overflow: hidden; background: var(--surface-2); }
  .scan-page img { display: block; width: 100%; aspect-ratio: 210 / 297; object-fit: contain; background: #fff; }
  .scan-page-bar { display: flex; align-items: center; gap: 2px; padding: 2px 2px 2px 10px; font-size: 12.5px;
                   color: var(--muted); border-top: 1px solid var(--line); }
  .scan-page-bar span { flex: 1; }
  .scan-page-bar a { color: var(--accent); font-weight: 600; text-decoration: none; padding: 4px 6px; border-radius: 6px; }
  .scan-page-bar a:hover { background: var(--hover); }

  @media (max-width: 560px) {
    .topbar-inner { padding: 10px 16px; }
    .conn-text { display: none; }
    .layout { padding: 16px 16px 40px; gap: 16px; }
    .col-main, .col-side { gap: 16px; }
    .card { padding: 16px; }
    .field-copies, .field-pages { width: calc(50% - 7px); }
    .field-color, .field-sides, .field-scan { width: 100%; }
    .label-panel { grid-template-columns: minmax(0, 1fr); }
    .field-size, .field-custom, .field-media, .field-dark, .field-rotate { width: 100%; }
    .field-dark, .field-rotate { width: calc(50% - 7px); }
    .field-code, .field-port, .field-num, .field-shift { width: calc(50% - 7px); }
    .field-awb, .field-hawb, .field-count { width: 100%; }
    .mode .segmented { width: 100%; }
    .segmented { display: grid; }
    .actions .btn-primary { flex: 1; }
  }
</style>
</head>
<body>
<svg class="sprite" aria-hidden="true">
  <symbol id="i-printer" viewBox="0 0 24 24"><path d="M7 9V3h10v6"/><path d="M7 18H5a2 2 0 0 1-2-2v-5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2h-2"/><path d="M7 14h10v7H7z"/></symbol>
  <symbol id="i-upload" viewBox="0 0 24 24"><path d="M12 15V4"/><path d="m7 9 5-5 5 5"/><path d="M4 15v4a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-4"/></symbol>
  <symbol id="i-file" viewBox="0 0 24 24"><path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5"/></symbol>
  <symbol id="i-check" viewBox="0 0 24 24"><path d="m5 12.5 4.5 4.5L19 7.5"/></symbol>
  <symbol id="i-x" viewBox="0 0 24 24"><path d="M18 6 6 18M6 6l12 12"/></symbol>
  <symbol id="i-copy" viewBox="0 0 24 24"><rect x="9" y="9" width="12" height="12" rx="2"/><path d="M5 15H4.5A1.5 1.5 0 0 1 3 13.5v-9A1.5 1.5 0 0 1 4.5 3h9A1.5 1.5 0 0 1 15 4.5V5"/></symbol>
  <symbol id="i-label" viewBox="0 0 24 24"><path d="M3 3h8.5L21 12.5 12.5 21 3 11.5z"/><circle cx="7.5" cy="7.5" r="1.3"/></symbol>
  <symbol id="i-scan" viewBox="0 0 24 24"><path d="M3 8V5a2 2 0 0 1 2-2h3M16 3h3a2 2 0 0 1 2 2v3M21 16v3a2 2 0 0 1-2 2h-3M8 21H5a2 2 0 0 1-2-2v-3"/><path d="M7 12h10"/></symbol>
</svg>

<header class="topbar">
  <div class="topbar-inner">
    <div class="brand">
      <span class="logo"><svg class="icon" aria-hidden="true"><use href="#i-printer"/></svg></span>
      <div>
        <div class="brand-name">Print Server</div>
        <div class="brand-sub" id="server-name">Print and scan from any device on this network</div>
      </div>
    </div>
    <div class="conn" id="conn" role="status"><span class="dot"></span><span class="conn-text" id="conn-text">Connecting…</span></div>
  </div>
</header>

<main class="layout">
  <div class="col-main">
    <section class="card" aria-labelledby="printers-title">
      <div class="card-head">
        <h2 id="printers-title">Printers</h2>
        <span class="card-meta" id="printer-count"></span>
      </div>
      <div class="printer-grid" id="printers" role="radiogroup" aria-labelledby="printers-title"></div>
      <p class="empty" id="no-printers" hidden></p>
      <div id="setup" aria-live="polite"></div>
    </section>

    <section class="card" aria-labelledby="print-title">
      <div class="card-head">
        <h2 id="print-title">Print</h2>
        <span class="card-meta" id="print-target"></span>
      </div>
      <div class="mode" id="mode" hidden>
        <div class="segmented" role="radiogroup" aria-label="What to print">
          <label class="is-checked"><input type="radio" name="lmode" value="file" checked>A file</label>
          <label><input type="radio" name="lmode" value="airline">Airline label</label>
        </div>
      </div>
      <div class="dropzone" id="drop" tabindex="0" role="button" aria-describedby="types">
        <span class="drop-icon"><svg class="icon" aria-hidden="true"><use href="#i-upload"/></svg></span>
        <div><strong>Choose files</strong> or drag them here</div>
        <small id="types"></small>
      </div>
      <input id="picker" type="file" multiple hidden>
      <ul class="file-list" id="files"></ul>

      <div class="airline" id="airline" hidden>
        <div class="fields">
          <label class="field field-code"><span class="field-label">Airline code</span>
            <input id="al-code" inputmode="numeric" maxlength="3" placeholder="141" autocomplete="off"></label>
          <label class="field field-airline"><span class="field-label">Airline name</span>
            <input id="al-name" list="al-names" maxlength="40" placeholder="FLY DUBAI" autocomplete="off"></label>
          <label class="field field-awb"><span class="field-label">AWB number (8 digits)</span>
            <input id="al-awb" inputmode="numeric" maxlength="14" placeholder="1234 5675" autocomplete="off"></label>
        </div>
        <div class="fields">
          <label class="field field-port"><span class="field-label">Destination</span>
            <input id="al-dest" maxlength="12" placeholder="DXB" autocomplete="off" autocapitalize="characters"></label>
          <label class="field field-port"><span class="field-label">Origin</span>
            <input id="al-origin" maxlength="12" placeholder="BOM" autocomplete="off" autocapitalize="characters"></label>
          <label class="field field-num"><span class="field-label">Total no. of pkts</span>
            <input id="al-pieces" type="number" min="1" max="99999" inputmode="numeric" placeholder="10"></label>
          <label class="field field-num"><span class="field-label">Gross weight (KGS)</span>
            <input id="al-weight" inputmode="decimal" maxlength="13" placeholder="250" autocomplete="off"></label>
        </div>
        <div class="fields">
          <label class="field field-hawb"><span class="field-label">HAWB number</span>
            <input id="al-hawb" maxlength="24" autocomplete="off"></label>
          <label class="field field-company"><span class="field-label">Company name</span>
            <input id="al-company" list="al-companies" maxlength="40" autocomplete="off"></label>
        </div>
        <div class="toggles">
          <label class="toggle"><input type="checkbox" id="al-serial"><span>Serialization</span></label>
          <label class="toggle"><input type="checkbox" id="al-box"><span>Box serial</span></label>
        </div>
        <p class="help">Serialization: the barcode on each label ends with that label's own box number (…00001, …00002)
          instead of the total number of pieces. Box serial: also prints “BOX 3 / 10” on each label. With neither,
          all labels are the same. The airline names and companies you print are remembered.</p>
        <div class="fields">
          <label class="field field-count"><span class="field-label">How many labels to print?</span>
            <input id="al-count" type="number" min="1" max="10000" inputmode="numeric" placeholder="e.g. 50"></label>
          <label class="field field-num" id="al-from-field" hidden><span class="field-label">Start at box no.</span>
            <input id="al-from" type="number" min="1" max="99999" inputmode="numeric" placeholder="1"></label>
          <label class="field field-num" id="al-copies-field" hidden><span class="field-label">Copies of each</span>
            <input id="al-copies" type="number" min="1" max="99" inputmode="numeric" placeholder="1"></label>
        </div>
        <datalist id="al-names"></datalist>
        <datalist id="al-companies"></datalist>
      </div>

      <div class="fields" id="file-fields">
        <label class="field field-copies"><span class="field-label">Copies</span>
          <input id="copies" type="number" min="1" max="99" value="1" inputmode="numeric"></label>
        <label class="field field-pages" id="pages-field"><span class="field-label">Pages</span>
          <input id="pages" type="text" placeholder="All, or e.g. 1-3, 5" autocomplete="off"></label>
        <div class="field field-color" id="color-field" hidden>
          <span class="field-label" id="color-label">Color</span>
          <div class="segmented" role="radiogroup" aria-labelledby="color-label">
            <label class="is-checked"><input type="radio" name="color" value="color" checked>Color</label>
            <label><input type="radio" name="color" value="mono">Black &amp; white</label>
          </div>
        </div>
        <label class="field field-sides" id="sides-field" hidden><span class="field-label">Sides</span>
          <select id="sides">
            <option value="one">One-sided</option>
            <option value="long">Two-sided, long edge</option>
            <option value="short">Two-sided, short edge</option>
          </select></label>
      </div>

      <div class="label-panel" id="label-panel" hidden>
        <div class="label-preview">
          <div class="label-sheet" id="label-sheet">
            <img id="label-img" alt="Preview of the label as it will print" hidden>
            <span class="label-sheet-text" id="label-sheet-text"></span>
          </div>
          <p class="label-caption" id="label-caption"></p>
        </div>
        <div class="label-options">
          <div class="fields">
            <label class="field field-size"><span class="field-label">Size of one label</span><select id="lb-size"></select></label>
            <div class="field field-custom" id="lb-custom" hidden>
              <span class="field-label" id="lb-custom-label">Width × height (mm)</span>
              <span class="pair" role="group" aria-labelledby="lb-custom-label">
                <input id="lb-w" type="number" min="10" max="220" step="0.1" inputmode="decimal" aria-label="Label width in millimetres">×
                <input id="lb-h" type="number" min="5" max="600" step="0.1" inputmode="decimal" aria-label="Label height in millimetres"></span>
            </div>
            <label class="field field-media"><span class="field-label">Label stock</span>
              <select id="lb-media">
                <option value="gap">Gaps between labels</option>
                <option value="mark">Black mark on back</option>
                <option value="continuous">Continuous roll</option>
              </select></label>
            <label class="field field-dark"><span class="field-label">Darkness</span><select id="lb-dark"></select></label>
            <label class="field field-rotate"><span class="field-label">Rotate</span>
              <select id="lb-rotate">
                <option value="auto">Automatic</option>
                <option value="0">Not rotated</option>
                <option value="90">90° clockwise</option>
                <option value="180">180° (upside down)</option>
                <option value="270">90° counter-clockwise</option>
              </select></label>
          </div>
          <div class="toggles" id="lb-toggles">
            <label class="toggle"><input type="checkbox" id="lb-trim"><span>Cut off blank margins</span></label>
            <label class="toggle"><input type="checkbox" id="lb-dither"><span>Photo mode (shades as dots)</span></label>
          </div>
          <details class="advanced" id="lb-position">
            <summary>Adjust position</summary>
            <div class="fields">
              <label class="field field-shift"><span class="field-label">Move right (mm)</span>
                <input id="lb-shx" type="number" min="-10" max="10" step="0.1" inputmode="decimal" placeholder="0"></label>
              <label class="field field-shift"><span class="field-label">Move down (mm)</span>
                <input id="lb-shy" type="number" min="-10" max="10" step="0.1" inputmode="decimal" placeholder="0"></label>
              <p class="help">Is an edge of the label cut off, or is everything a little too far to one side? Move it the other way,
                in small steps: 0.5 mm, then check with “Print test label”. A minus sign moves it left or up.</p>
            </div>
          </details>
          <details class="advanced">
            <summary>Advanced</summary>
            <div class="fields">
              <label class="field"><span class="field-label">Printer language</span><select id="lb-lang"></select></label>
              <label class="field"><span class="field-label">Resolution</span><select id="lb-dpi"></select></label>
              <label class="field field-gap" id="lb-gap-field"><span class="field-label">Gap (mm)</span>
                <input id="lb-gap" type="number" min="0.5" max="25" step="0.5" inputmode="decimal"></label>
            </div>
          </details>
          <p class="label-hint" id="label-hint" role="status" hidden></p>
        </div>
      </div>

      <div class="actions">
        <button class="btn btn-primary" id="print" disabled>
          <svg class="icon" aria-hidden="true"><use href="#i-printer"/></svg><span id="print-label">Print</span></button>
        <button class="btn btn-secondary" id="al-new" type="button" hidden
                title="Clears the form for the next shipment">New</button>
        <button class="btn btn-secondary" id="print-test" type="button" hidden
                title="Prints a label with its edges, a TOP marker and the size, to check the printer">Print test label</button>
        <button class="btn btn-secondary" id="calibrate" type="button" hidden
                title="The printer feeds a few labels to measure them. Do this after loading a new roll">Calibrate</button>
      </div>
      <div class="progress" id="bar-wrap" hidden><div class="progress-bar" id="bar"></div></div>
      <div class="notice" id="msg" role="status" aria-live="polite" hidden></div>
    </section>

    <section class="card" id="scan-card" aria-labelledby="scan-title" hidden>
      <div class="card-head">
        <h2 id="scan-title">Scan</h2>
        <span class="card-meta" id="scan-target"></span>
      </div>
      <p class="card-text" id="scan-hint"></p>
      <div id="scan-controls" hidden>
        <div class="fields">
          <label class="field field-scan" id="scanner-label" hidden><span class="field-label">Scanner</span>
            <select id="scanner"></select></label>
          <label class="field field-scan"><span class="field-label">Quality</span><select id="dpi"></select></label>
          <label class="field field-scan" id="scan-color-label"><span class="field-label">Color</span><select id="scan-color"></select></label>
        </div>
        <div class="actions">
          <button class="btn btn-primary" id="scan">
            <svg class="icon" aria-hidden="true"><use href="#i-scan"/></svg><span id="scan-label">Scan page</span></button>
        </div>
        <div class="notice" id="scan-msg" role="status" aria-live="polite" hidden></div>
        <ul class="scan-pages" id="scan-pages"></ul>
        <div class="actions" id="page-actions" hidden>
          <button class="btn btn-primary" id="save-pdf">Save as PDF</button>
          <button class="btn btn-secondary" id="clear-pages">Clear</button>
        </div>
      </div>
    </section>
  </div>

  <aside class="col-side">
    <section class="card" aria-labelledby="jobs-title">
      <div class="card-head"><h2 id="jobs-title">Recent jobs</h2></div>
      <ul class="job-list" id="jobs"><li class="empty-line">Nothing printed yet.</li></ul>
    </section>

    <section class="card" id="share" aria-labelledby="share-title" hidden>
      <div class="card-head"><h2 id="share-title">Use from other devices</h2></div>
      <p class="card-text">Phones and tablets on this network find the printers by themselves.
        To add one on a computer, use its address.</p>
      <div class="segmented" role="group" aria-label="Computer">
        <button type="button" data-scheme="ipp">Mac &amp; Linux</button>
        <button type="button" data-scheme="http">Windows</button>
      </div>
      <ul class="addr-list" id="addr-list"></ul>
    </section>
  </aside>
</main>

<script>
const $ = id => document.getElementById(id);
const esc = s => String(s).replace(/[&<>"']/g, c => ({"&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"}[c]));
const icon = name => `<svg class="icon" aria-hidden="true"><use href="#i-${name}"/></svg>`;
const fmtSize = n => n >= 1048576 ? (n / 1048576).toFixed(1) + " MB" : Math.max(1, Math.round(n / 1024)) + " KB";
const store = {  // the browser may refuse storage (private mode); everything works without it
  get(k) { try { return localStorage.getItem(k); } catch (_) { return null; } },
  set(k, v) { try { localStorage.setItem(k, v); } catch (_) {} },
};
const STATES = {idle: ["Ready", "is-ok"], printing: ["Printing", "is-warn"], stopped: ["Needs attention", "is-bad"], silent: ["Not answering", "is-bad"],
  off: ["Switched off", "is-off"], stuck: ["Not printing", "is-bad"]};
const JOB_STATES = {printing: ["In queue", "is-warn"], sent: ["Sent", "is-ok"], cancelled: ["Cancelled", "is-off"], stopped: ["Stopped", "is-bad"]};

let printers = [];
let selected = store.get("printer");
let printersSig = "", jobsSig = "", shareSig = "";
let chosen = [];
let uploading = false;
let maxMb = 100;
let fileTypes = {paper: [], label: [], office: false};
let labelFor = null, previewTimer = 0, previewSeq = 0, previewFile = null, previewUrl = "";
let scheme = store.get("scheme") === "http" ? "http" : "ipp";
let labelMode = store.get("labelmode") === "airline" ? "airline" : "file";  // what a label printer is asked to print
let airlineMaster = {airlines: [], companies: []}, masterLoaded = false;

const current = () => printers.find(p => p.name === selected) || null;
const airlineOn = () => { const p = current(); return !!(p && p.label) && labelMode === "airline"; };

function setNotice(el, text, kind) {
  el.textContent = text || "";
  el.className = "notice" + (kind ? " is-" + kind : "");
  el.hidden = !text;
}

// ---------------------------------------------------------------- printers
function printerCard(p) {
  const [label, cls] = STATES[p.state] || STATES.stopped;
  const l = p.label;
  const kind = l
    ? `<span class="tag is-label">Label printer</span><span class="tag">${l.dpi} dpi${l.language_name ? " · " + esc(l.language_name) : ""}</span>`
    : `<span class="tag"><span class="swatch${p.color ? "" : " mono"}"></span>${p.color ? "Color" : "Black &amp; white"}</span>` +
      (p.duplex ? '<span class="tag">Two-sided</span>' : "");
  return `<label class="printer ${cls}" data-name="${esc(p.name)}">
    <input type="radio" name="printer" value="${esc(p.name)}">
    <span class="printer-icon">${icon(l ? "label" : "printer")}</span>
    <span class="printer-body">
      <span class="printer-name" title="${esc(p.info)}">${esc(p.info)}</span>
      <span class="printer-tags">
        ${kind}
        ${p.default ? '<span class="tag">Default</span>' : ""}
      </span>
      <span class="printer-status"><span class="dot"></span>${label}</span>
      ${p.detail ? `<span class="printer-detail">${esc(p.detail)}</span>` : ""}
    </span>
    <span class="check">${icon("check")}</span>
  </label>`;
}

function renderPrinters(list) {
  printers = list;
  if (!current()) {
    const fallback = printers.find(p => p.default) || printers[0];
    selected = fallback ? fallback.name : null;
  }
  $("printer-count").textContent = printers.length > 1 ? printers.length + " printers" : "";
  $("no-printers").hidden = printers.length > 0;
  const sig = JSON.stringify(printers);
  if (sig !== printersSig) {  // rebuild only on a change, so clicks and focus are not lost
    printersSig = sig;
    $("printers").innerHTML = printers.map(printerCard).join("");
  }
  showSelection();
}

// New printers: being set up, just set up, or why that did not work
let setupSig = "";
const SETUP_TEXTS = {
  working: n => [`Setting up ${n.name}… This can take a few minutes if its driver has to be downloaded first.`, ""],
  ready: n => [`${n.name} is ready.`, "ok"],
  failed: n => [`${n.name} is connected but could not be set up.${n.reason ? " " + n.reason : ""}`, "bad"],
  silent: n => [`${n.name} does not answer, so it cannot print. Switch it off, wait 10 seconds and switch it on again. If that does not help, try another USB cable or port.`, "bad"],
};

function renderSetup(list, autoDetect) {
  $("no-printers").textContent = "No printer is set up yet. Plug the printer into the Raspberry Pi and switch it on" +
    (autoDetect ? "; it is then set up by itself." : ", then run the installer again.");
  if (list.some(n => n.state === "working" || n.state === "failed")) $("no-printers").hidden = true;  // the notice says more
  const sig = JSON.stringify(list);
  if (sig === setupSig) return;  // so that screen readers do not read it out again
  setupSig = sig;
  $("setup").replaceChildren(...list.filter(n => SETUP_TEXTS[n.state]).map(n => {
    const el = document.createElement("div");
    setNotice(el, ...SETUP_TEXTS[n.state](n));
    return el;
  }));
}

function showSelection() {
  document.querySelectorAll("#printers .printer").forEach(el => {
    const on = el.dataset.name === selected;
    el.classList.toggle("is-selected", on);
    el.querySelector("input").checked = on;
  });
  const p = current();
  const lbl = !!(p && p.label);
  $("print-target").innerHTML = p ? `to <strong>${esc(p.info)}</strong>` : "";
  // only the options the selected printer's driver offers; label printers have their own
  const air = lbl && labelMode === "airline";
  $("mode").hidden = !printers.some(q => q.label);  // also while another printer is chosen, or nobody finds the airline label
  $("drop").hidden = $("files").hidden = air;
  $("airline").hidden = !air;
  $("file-fields").hidden = air;  // the airline label asks how many to print
  $("al-new").hidden = !air;
  $("lb-toggles").hidden = air;  // cutting margins and photo mode are for files
  $("color-field").hidden = lbl || !(p && p.color);
  $("sides-field").hidden = lbl || !(p && p.duplex);
  if (lbl || !(p && p.color)) setColor("color");
  if (lbl || !(p && p.duplex)) $("sides").value = "one";
  $("label-panel").hidden = !lbl;
  $("print-test").hidden = !lbl;
  $("calibrate").hidden = !(lbl && p.label.calibrate);
  if (lbl) showLabel(p); else labelFor = null;
  showMode();
  updateTypes();
  renderFiles();
  if (air) loadMaster();
}

function updateTypes() {
  const p = current(), lbl = !!(p && p.label);
  $("types").textContent = (lbl ? "PDF, images, printer command files (ZPL, TSPL, EPL)" : "PDF, images, text") +
    (fileTypes.office ? ", Word, Excel, PowerPoint" : "") + " · up to " + maxMb + " MB";
  $("picker").accept = (lbl ? fileTypes.label : fileTypes.paper).map(t => "." + t).join(",");
}

$("printers").addEventListener("change", e => {
  if (e.target.name !== "printer") return;
  selected = e.target.value;
  store.set("printer", selected);
  showSelection();
});

function setColor(value) {
  document.querySelectorAll("input[name=color]").forEach(input => {
    input.checked = input.value === value;
    input.parentElement.classList.toggle("is-checked", input.checked);
  });
}
document.querySelectorAll("input[name=color]").forEach(input => input.addEventListener("change", () => setColor(input.value)));
const colorChoice = () => (document.querySelector("input[name=color]:checked") || {value: "color"}).value;

// ---------------------------------------------------------------- printing
function renderFiles() {
  $("files").innerHTML = chosen.map((f, i) =>
    `<li class="file">${icon("file")}<span class="file-name">${esc(f.name)}</span>` +
    `<span class="file-size">${fmtSize(f.size)}</span>` +
    `<button class="icon-btn" data-i="${i}" aria-label="Remove ${esc(f.name)}">${icon("x")}</button></li>`).join("");
  const air = airlineOn();
  $("print").disabled = uploading || !current() || (air ? !airlineReady() : !chosen.length);
  $("print-test").disabled = $("calibrate").disabled = $("al-new").disabled = uploading;
  $("print-label").textContent = uploading ? "Sending…" : air ? airlineButton() : chosen.length > 1 ? `Print ${chosen.length} files` : "Print";
  if (labelFor && !air && (chosen[0] || null) !== previewFile) schedulePreview();  // the preview follows the first file
}

function addFiles(list) { chosen.push(...list); setNotice($("msg"), ""); renderFiles(); }

$("drop").onclick = () => $("picker").click();
$("drop").onkeydown = e => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); $("picker").click(); } };
$("picker").onchange = e => { addFiles([...e.target.files]); e.target.value = ""; };
$("files").onclick = e => {
  const btn = e.target.closest("button[data-i]");
  if (btn) { chosen.splice(+btn.dataset.i, 1); renderFiles(); }
};
["dragenter", "dragover"].forEach(ev => $("drop").addEventListener(ev, e => { e.preventDefault(); $("drop").classList.add("is-over"); }));
["dragleave", "drop"].forEach(ev => $("drop").addEventListener(ev, e => { e.preventDefault(); $("drop").classList.remove("is-over"); }));
$("drop").addEventListener("drop", e => addFiles([...e.dataTransfer.files]));

$("print").onclick = () => {
  const p = current();
  if (airlineOn()) { printAirline(); return; }
  if (!p || !chosen.length) return;
  const form = new FormData();
  chosen.forEach(f => form.append("files", f));
  form.append("printer", p.name);
  form.append("copies", $("copies").value || "1");
  form.append("pages", $("pages").value);  // for a label printer too: the pages of the file to print
  if (p.label) {
    addLabelFields(form);
  } else {
    if (p.duplex) form.append("sides", $("sides").value);
    if (p.color) form.append("color", colorChoice());
  }

  const xhr = new XMLHttpRequest();
  xhr.open("POST", "/api/print");
  xhr.upload.onprogress = e => { if (e.lengthComputable) $("bar").style.width = (e.loaded / e.total * 100) + "%"; };
  xhr.onloadend = () => {
    uploading = false;
    $("bar-wrap").hidden = true;
    let data = {};
    try { data = JSON.parse(xhr.responseText); } catch (_) {}
    if (!data.results) {
      const tooBig = xhr.status === 413 ? `The files are too large (limit ${maxMb} MB per upload).` : "";
      setNotice($("msg"), data.error || tooBig || "Could not reach the print server.", "bad");
    } else {
      const failed = data.results.filter(r => !r.ok);
      const sent = data.results.length - failed.length;
      const lines = [];
      const labels = data.results.filter(r => r.ok).reduce((n, r) => n + (r.labels || 1), 0);
      const copies = +($("copies").value || 1);
      if (sent && p.label) lines.push(`Sent ${labels === 1 ? "1 label" : labels + " labels"}${copies > 1 ? ` × ${copies} copies` : ""} to ${p.info}.`);
      else if (sent) lines.push(`Sent ${sent === 1 ? "1 file" : sent + " files"} to ${p.info}.`);
      failed.forEach(r => lines.push(`${r.name}: ${r.error}`));
      setNotice($("msg"), lines.join("\n"), failed.length ? "bad" : "ok");
      const bad = new Set(failed.map(r => r.name));  // keep only failed files, to retry them
      chosen = chosen.filter(f => bad.has(f.name));
    }
    renderFiles();
    refresh();
  };
  uploading = true;
  $("bar").style.width = "0";
  $("bar-wrap").hidden = false;
  setNotice($("msg"), "");
  renderFiles();
  xhr.send(form);
};

// ---------------------------------------------------------------- label printers
const LABEL_SIZES = [["100x150", "100 × 150 mm"], ["101.6x152.4", "4 × 6 inch"], ["100x100", "100 × 100 mm"],
  ["100x75", "100 × 75 mm"], ["101.6x76.2", "4 × 3 inch"], ["100x50", "100 × 50 mm"], ["75x50", "75 × 50 mm"], ["60x40", "60 × 40 mm"], ["50x30", "50 × 30 mm"],
  ["50x25", "50 × 25 mm"], ["40x30", "40 × 30 mm"], ["custom", "Other size…"]];
const DARKNESS = [["", "Printer's setting"], ["3", "Lightest"], ["6", "Light"], ["8", "Normal"], ["10", "Dark"],
  ["13", "Darker"], ["15", "Darkest"]];
fillSelect($("lb-size"), LABEL_SIZES);

function loadLabelControls(l) {  // show what is remembered for this printer
  const s = l.settings;
  const key = `${+s.width_mm}x${+s.height_mm}`;
  $("lb-size").value = LABEL_SIZES.some(([v]) => v === key) ? key : "custom";
  $("lb-w").value = s.width_mm;
  $("lb-h").value = s.height_mm;
  $("lb-media").value = s.media;
  $("lb-gap").value = s.gap_mm;
  const dark = s.darkness === null || s.darkness === undefined ? "" : String(s.darkness);
  fillSelect($("lb-dark"), DARKNESS.some(([v]) => v === dark) ? DARKNESS : [...DARKNESS, [dark, "Level " + dark]], dark);
  $("lb-dark").value = dark;
  $("lb-rotate").value = String(s.rotate);
  $("lb-shx").value = +s.shift_x_mm || "";
  $("lb-shy").value = +s.shift_y_mm || "";
  $("lb-position").open = !!(+s.shift_x_mm || +s.shift_y_mm);  // a moved label is not something to hide
  $("lb-trim").checked = !!s.trim;
  $("lb-dither").checked = !!s.dither;
  fillSelect($("lb-lang"), [["", l.detected_name ? "Detected: " + l.detected_name : "Not detected"],
                            ["tspl", "TSPL (TSC and others)"], ["zpl", "ZPL (Zebra and others)"], ["epl", "EPL (older Zebra)"]]);
  $("lb-lang").value = s.language;
  fillSelect($("lb-dpi"), [["0", l.detected_dpi ? "Detected: " + l.detected_dpi + " dpi" : "Default: 203 dpi"],
                           ["203", "203 dpi"], ["300", "300 dpi"], ["600", "600 dpi"]]);
  $("lb-dpi").value = String(s.dpi);
}

function labelFields() {
  const size = $("lb-size").value;
  const [w, h] = size === "custom" ? [$("lb-w").value, $("lb-h").value] : size.split("x");
  return {width_mm: w, height_mm: h, media: $("lb-media").value, gap_mm: $("lb-gap").value, darkness: $("lb-dark").value,
          rotate: $("lb-rotate").value, trim: $("lb-trim").checked ? "1" : "0", dither: $("lb-dither").checked ? "1" : "0",
          language: $("lb-lang").value, dpi: $("lb-dpi").value,
          shift_x_mm: $("lb-shx").value || "0", shift_y_mm: $("lb-shy").value || "0"};
}
const addLabelFields = form => Object.entries(labelFields()).forEach(([k, v]) => form.append(k, v));
const mmText = n => String(Math.round(n * 100) / 100);

function showLabel(p) {
  if (labelFor !== p.name) {
    labelFor = p.name;
    loadLabelControls(p.label);
    previewFile = undefined;  // a new printer: draw the preview again
    schedulePreview();
  }
  syncLabel(p);
}

function syncLabel(p) {  // what depends on the current choices: the custom size, the gap, the preview's shape, warnings
  const f = labelFields(), l = p.label;
  $("lb-custom").hidden = $("lb-size").value !== "custom";
  $("lb-gap-field").hidden = f.media !== "gap";
  const w = +f.width_mm, h = +f.height_mm;
  if (w > 0 && h > 0) $("label-sheet").style.setProperty("--ar", (w / h).toFixed(4));
  const dpi = +f.dpi || l.detected_dpi || 203;
  if (!$("label-img").src || $("label-img").hidden) $("label-caption").textContent = w > 0 && h > 0 ? `${mmText(w)} × ${mmText(h)} mm · ${dpi} dpi` : "";
  const language = f.language || l.detected;
  let hint = "";
  if (!l.ready) hint = "Printing PDFs and images on a label printer needs the python3-pil and ghostscript packages. Run the installer again.";
  else if (!["tspl", "zpl", "epl"].includes(language)) hint = "This printer's command language is not known, so only files that already hold printer commands (.zpl, .tspl, .epl, .prn) can be sent. If it understands TSPL, ZPL or EPL, choose it under Advanced.";
  else if (l.head_mm && w > l.head_mm + 0.5) hint = `This printer prints up to ${mmText(l.head_mm)} mm wide, so the edge of a ${mmText(w)} mm label would be cut off.`;
  else if (airlineOn() && h > w * 1.05) hint = "The airline label is made for a wide label such as 100 × 75 mm. On a tall label it prints small.";
  $("label-hint").textContent = hint;
  $("label-hint").hidden = !hint;
  $("label-hint").classList.toggle("is-warn", !!hint);
}

function onLabelChange(e) {
  const p = current();
  if (!(p && p.label)) return;
  if (e.target.id === "lb-size" && e.target.value !== "custom") {  // keep the custom fields in step, so "Other size…" starts from here
    const [w, h] = e.target.value.split("x");
    $("lb-w").value = w;
    $("lb-h").value = h;
  }
  syncLabel(p);
  previewFile = undefined;
  schedulePreview();
}
$("label-panel").addEventListener("change", onLabelChange);
$("label-panel").addEventListener("input", e => { if (e.target.type === "number") onLabelChange(e); });

function schedulePreview() {
  clearTimeout(previewTimer);
  previewTimer = setTimeout(refreshPreview, 350);
}

function showSheet(url, text, caption) {
  const img = $("label-img");
  if (previewUrl && previewUrl !== url) URL.revokeObjectURL(previewUrl);
  previewUrl = url;
  if (url) img.src = url; else img.removeAttribute("src");
  img.hidden = !url;
  $("label-sheet-text").textContent = text || "";
  $("label-sheet").classList.remove("is-busy");
  if (caption !== undefined) $("label-caption").textContent = caption;
}

async function refreshPreview() {
  const p = current();
  if (!(p && p.label)) return;
  const air = airlineOn();
  const file = air ? null : chosen[0] || null;
  previewFile = file;
  const seq = ++previewSeq;
  const form = new FormData();
  form.append("printer", p.name);
  addLabelFields(form);
  let url;
  if (air) {
    if (!airlineReady()) {
      showSheet("", "Fill in the airline code, the AWB number and the total number of pieces to see the label here");
      syncLabel(p);
      return;
    }
    addAirlineFields(form);
    url = "/api/label/airline/preview";
  } else {
    if (!file) { showSheet("", "Choose a file to see here how it will print"); syncLabel(p); return; }
    form.append("file", file);
    form.append("pages", $("pages").value);
    url = "/api/label/preview";
  }
  $("label-sheet").classList.add("is-busy");
  let r, blob = null, data = {};
  try {
    r = await fetch(url, {method: "POST", body: form});
    if ((r.headers.get("Content-Type") || "").startsWith("image/")) blob = await r.blob();
    else data = await r.json().catch(() => ({}));
  } catch (_) {
    data = {error: "Could not reach the print server."};
  }
  if (seq !== previewSeq) return;  // something newer was asked for meanwhile
  if (blob) {
    const pages = +(r.headers.get("X-Label-Pages") || 1);
    const f = labelFields(), w = +f.width_mm, h = +f.height_mm;
    showSheet(URL.createObjectURL(blob), "", `${mmText(w)} × ${mmText(h)} mm · black is printed` + (pages > 1 ? ` · label 1 of ${pages}` : ""));
  } else if (data.native) {
    showSheet("", "This file already holds printer commands, so it is sent as it is. There is no preview.", "");
  } else {
    showSheet("", data.error || "No preview available.", "");
  }
}

$("pages").addEventListener("input", () => {  // the pages decide which label the preview shows, and how many there are
  if (labelFor && !airlineOn()) { previewFile = undefined; schedulePreview(); }
});

// ---------------------------------------------------------------- air cargo labels
const AIRLINE_IDS = {code: "al-code", name: "al-name", awb: "al-awb", dest: "al-dest", origin: "al-origin", pieces: "al-pieces",
  weight: "al-weight", hawb: "al-hawb", company: "al-company", count: "al-count", from: "al-from", copies: "al-copies"};
const AIRLINE_SAVED = ["code", "name", "awb", "dest", "origin", "pieces", "weight", "hawb", "company"];  // not how many to print: that is always asked

function airlineFields() {
  const f = {};
  for (const [key, id] of Object.entries(AIRLINE_IDS)) f[key] = $(id).value.trim();
  f.serialize = $("al-serial").checked ? "1" : "0";
  f.boxserial = $("al-box").checked ? "1" : "0";
  if (!airlineNumbered()) f.from = f.copies = "";  // all labels are the same: there is only how many
  return f;
}
const airlineNumbered = () => $("al-serial").checked || $("al-box").checked;  // each label is for one box
const addAirlineFields = form => Object.entries(airlineFields()).forEach(([k, v]) => form.append(k, v));

function airlineReady() {  // enough to draw a label; the server checks the rest
  const f = airlineFields(), digits = f.awb.replace(/\D/g, "");
  const awbOk = (digits.length === 8 && /^\d{3}$/.test(f.code)) || digits.length === 11;
  return awbOk && Number.isInteger(+f.pieces) && +f.pieces >= 1;
}

function airlineCount() {  // how many labels to print; 0: not said yet
  const count = +$("al-count").value;
  return Number.isInteger(count) && count >= 1 ? count : 0;
}

function airlineWhich() {  // what will be printed, in words
  const f = airlineFields(), count = airlineCount(), first = +(f.from || 1), copies = +(f.copies || 1);
  if (!airlineNumbered()) return count === 1 ? "1 label" : `${count} labels`;
  return (count === 1 ? `label ${first}` : `labels ${first}–${first + count - 1}`) + (copies > 1 ? ` × ${copies}` : "");
}
const airlineButton = () => airlineCount() ? "Print " + airlineWhich() : "Print labels";

function showNumbered() {  // which box to start at, and copies of each, only make sense when the labels have numbers
  $("al-from-field").hidden = $("al-copies-field").hidden = !airlineNumbered();
}

function askHowMany() {
  $("al-count").setAttribute("aria-invalid", "true");
  setNotice($("msg"), "How many labels do you want to print?", "bad");
  $("al-count").focus();
}

function saveAirline() {
  const f = airlineFields(), keep = {serialize: f.serialize, boxserial: f.boxserial};
  AIRLINE_SAVED.forEach(k => { keep[k] = f[k]; });
  store.set("airline", JSON.stringify(keep));
}

function restoreAirline() {
  let saved = {};
  try { saved = JSON.parse(store.get("airline") || "{}") || {}; } catch (_) {}
  AIRLINE_SAVED.forEach(k => { if (typeof saved[k] === "string") $(AIRLINE_IDS[k]).value = saved[k]; });
  $("al-serial").checked = saved.serialize === "1";
  $("al-box").checked = saved.boxserial === "1";
  showNumbered();
}

async function loadMaster(force) {  // the airlines and companies printed before, offered as suggestions
  if (masterLoaded && !force) return;
  masterLoaded = true;
  try {
    airlineMaster = await (await fetch("/api/airline/master")).json();
  } catch (_) { masterLoaded = false; return; }
  $("al-names").innerHTML = airlineMaster.airlines.map(a => `<option value="${esc(a.name)}">${esc(a.code)}</option>`).join("");
  $("al-companies").innerHTML = airlineMaster.companies.map(c => `<option value="${esc(c)}"></option>`).join("");
  fillAirlineName();
}

function fillAirlineName() {  // the code of a known airline fills in its name, unless the name was typed
  const name = $("al-name");
  const hit = airlineMaster.airlines.find(a => a.code === $("al-code").value.trim());
  if (hit && (!name.value || name.dataset.auto === "1")) { name.value = hit.name; name.dataset.auto = "1"; }
}

function onAirlineInput(e) {
  const id = e.target.id;
  if (id === "al-count" || id === "al-copies") {  // these do not change what the label looks like
    if (airlineCount() && $("al-count").getAttribute("aria-invalid")) {
      $("al-count").removeAttribute("aria-invalid");
      setNotice($("msg"), "");
    }
    renderFiles();
    return;
  }
  if (id === "al-serial" || id === "al-box") {
    showNumbered();
  } else if (id === "al-code") {
    fillAirlineName();
  } else if (id === "al-name") {
    $("al-name").dataset.auto = "";
    const hit = airlineMaster.airlines.find(a => a.name.toLowerCase() === e.target.value.trim().toLowerCase());
    if (hit && !$("al-code").value) $("al-code").value = hit.code;
  } else if (id === "al-awb") {
    const digits = e.target.value.replace(/\D/g, "");
    if (digits.length === 11) {  // the whole number was typed or pasted: 141-1234 5675
      $("al-code").value = digits.slice(0, 3);
      e.target.value = digits.slice(3);
      fillAirlineName();
    }
  }
  saveAirline();
  renderFiles();
  previewFile = undefined;
  schedulePreview();
}
$("airline").addEventListener("input", onAirlineInput);
$("airline").addEventListener("change", e => {
  if (e.target.id === "al-awb") {  // 1234 5675 reads easier than 12345675
    const digits = e.target.value.replace(/\D/g, "");
    if (digits.length === 8) e.target.value = digits.slice(0, 4) + " " + digits.slice(4);
  }
  onAirlineInput(e);
});
restoreAirline();

$("al-new").onclick = () => {
  Object.values(AIRLINE_IDS).forEach(id => { $(id).value = ""; });
  $("al-name").dataset.auto = "";
  $("al-serial").checked = $("al-box").checked = false;
  $("al-count").removeAttribute("aria-invalid");
  showNumbered();
  saveAirline();
  setNotice($("msg"), "");
  renderFiles();
  previewFile = undefined;
  schedulePreview();
  $("al-code").focus();
};

async function printAirline() {
  const p = current();
  if (!(p && p.label) || !airlineReady() || uploading) return;
  if (!airlineCount()) { askHowMany(); return; }
  const form = new FormData(), which = airlineWhich();
  form.append("printer", p.name);
  addLabelFields(form);
  addAirlineFields(form);
  uploading = true;
  setNotice($("msg"), "");
  renderFiles();
  let data;
  try { data = await (await fetch("/api/label/airline", {method: "POST", body: form})).json(); }
  catch (_) { data = {error: "Could not reach the print server."}; }
  uploading = false;
  if (data.ok) {
    setNotice($("msg"), `Sent ${which} to ${p.info}.`, "ok");
    $("al-count").value = "";  // asked again for the next ones, so that a second click does not print them twice
    loadMaster(true);
  } else {
    setNotice($("msg"), data.error || "That did not work.", "bad");
  }
  renderFiles();
  refresh();
}

function showMode() {
  document.querySelectorAll("input[name=lmode]").forEach(input => {
    input.checked = (input.value === "airline") === airlineOn();
    input.parentElement.classList.toggle("is-checked", input.checked);
  });
}
document.querySelectorAll("input[name=lmode]").forEach(input => input.addEventListener("change", () => {
  labelMode = input.value === "airline" ? "airline" : "file";
  store.set("labelmode", labelMode);
  const p = current(), labelPrinter = printers.find(q => q.label);
  if (labelMode === "airline" && labelPrinter && !(p && p.label)) {  // only a label printer can print it
    selected = labelPrinter.name;
    store.set("printer", selected);
  }
  setNotice($("msg"), "");
  previewFile = undefined;
  showSelection();
  schedulePreview();
}));

async function labelAction(url, busy, done) {
  const p = current();
  if (!(p && p.label)) return;
  const form = new FormData();
  form.append("printer", p.name);
  addLabelFields(form);
  setNotice($("msg"), busy);
  let data;
  try { data = await (await fetch(url, {method: "POST", body: form})).json(); }
  catch (_) { data = {error: "Could not reach the print server."}; }
  setNotice($("msg"), data.ok ? done.replace("{printer}", p.info) : data.error || "That did not work.", data.ok ? "ok" : "bad");
  refresh();
}
$("print-test").onclick = () => labelAction("/api/label/test", "Sending a test label…",
  "Test label sent to {printer}. \"TOP\" should be at the top, and the border should show on all four sides of one label. " +
  "Upside down? Set Rotate to 180°. Over two labels, or cut off? Set the label size to the size of one label.");
$("calibrate").onclick = () => labelAction("/api/label/calibrate", "Starting calibration…",
  "Calibrating {printer}: it feeds a few labels to measure them. Wait until it stops, then print.");

// ---------------------------------------------------------------- jobs
function renderJobs(jobs) {
  const sig = JSON.stringify(jobs);
  if (sig === jobsSig) return;
  jobsSig = sig;
  $("jobs").innerHTML = jobs.length ? jobs.map(j => {
    const queued = j.status === "printing";
    const [label, cls] = JOB_STATES[j.status] || JOB_STATES.sent;
    const meta = [j.printer_info, j.time, j.copies > 1 ? j.copies + " copies" : ""].filter(Boolean).join(" · ");
    return `<li class="job"><span class="job-icon">${icon("file")}</span>` +
      `<span class="job-main"><span class="job-name" title="${esc(j.name)}">${esc(j.name)}</span>` +
      `<span class="job-meta">${esc(meta)}</span>` +
      (j.note ? `<span class="job-note">${esc(j.note)}</span>` : "") + `</span>` +
      `<span class="job-side"><span class="pill ${cls}">${label}</span>` +
      (queued ? `<button class="link-btn" data-cancel="${j.id}">Cancel</button>` : "") + `</span></li>`;
  }).join("") : '<li class="empty-line">Nothing printed yet.</li>';
}

$("jobs").onclick = async e => {
  const btn = e.target.closest("button[data-cancel]");
  if (!btn) return;
  btn.disabled = true;
  await fetch("/api/cancel/" + btn.dataset.cancel, {method: "POST"}).catch(() => {});
  refresh();
};

// ---------------------------------------------------------------- addresses for other devices
function renderShare() {
  $("share").hidden = !printers.length;
  document.querySelectorAll("[data-scheme]").forEach(b => {
    b.classList.toggle("is-checked", b.dataset.scheme === scheme);
    b.setAttribute("aria-pressed", b.dataset.scheme === scheme);
  });
  const sig = scheme + JSON.stringify(printers.map(p => [p.name, p.info]));
  if (sig === shareSig) return;
  shareSig = sig;
  $("addr-list").innerHTML = printers.map((p, i) =>
    `<li><div class="addr-name">${esc(p.info)}</div><div class="addr-row">` +
    // <wbr>: where a long address may wrap (after the host, after "/printers/")
    `<code id="addr-${i}">${scheme}://${esc(location.hostname)}:631<wbr>/printers/<wbr>${esc(p.name)}</code>` +
    `<button class="btn btn-secondary btn-sm" data-copy="addr-${i}">${icon("copy")}<span>Copy</span></button></div></li>`).join("");
}

document.querySelectorAll("[data-scheme]").forEach(b => b.onclick = () => {
  scheme = b.dataset.scheme;
  store.set("scheme", scheme);
  renderShare();
});

$("addr-list").onclick = e => {
  const btn = e.target.closest("button[data-copy]");
  if (!btn) return;
  const code = $(btn.dataset.copy), label = btn.querySelector("span");
  const done = () => { label.textContent = "Copied"; setTimeout(() => { label.textContent = "Copy"; }, 1500); };
  if (navigator.clipboard && window.isSecureContext) { navigator.clipboard.writeText(code.textContent).then(done); return; }
  const range = document.createRange();  // plain http on a LAN is not a secure context: select + execCommand
  range.selectNodeContents(code);
  getSelection().removeAllRanges(); getSelection().addRange(range);
  try { document.execCommand("copy"); done(); } catch (_) {}
};

// ---------------------------------------------------------------- scanning
let scanPages = [];   // scanned pages of the current document, in order: [{id}]
let scanners = [];
let scannerSig = "";
let scanning = false;
try { scanPages = JSON.parse(sessionStorage.getItem("scanPages") || "[]"); } catch (_) {}
const savePages = () => { try { sessionStorage.setItem("scanPages", JSON.stringify(scanPages)); } catch (_) {} };

function fillSelect(sel, items, preferred) {  // items: [[value, label]]; keeps the current choice if still offered
  const keep = sel.value, values = items.map(([v]) => String(v));
  sel.innerHTML = items.map(([v, l]) => `<option value="${esc(String(v))}">${esc(String(l))}</option>`).join("");
  sel.value = values.includes(keep) ? keep : values.includes(String(preferred)) ? String(preferred) : (values[0] || "");
}

function updateScanOptions() {
  const s = scanners.find(x => x.device === $("scanner").value) || scanners[0];
  if (!s) return;
  $("scan-target").innerHTML = `with <strong>${esc(s.name)}</strong>`;
  const dpis = s.dpis.length ? s.dpis : [150, 300, 600];
  fillSelect($("dpi"), dpis.map(d => [d, d + " dpi" + (d <= 150 ? " (fast)" : d >= 600 ? " (slow)" : "")]),
             dpis.includes(300) ? 300 : dpis[Math.floor(dpis.length / 2)]);
  $("scan-color-label").hidden = !s.modes.length;  // unknown: let the scanner use its default
  fillSelect($("scan-color"), s.modes, "Color");
}
$("scanner").onchange = updateScanOptions;

function renderScan(scan) {
  $("scan-card").hidden = !scan.enabled;
  if (!scan.enabled) return;
  scanners = scan.scanners;
  $("scan-controls").hidden = !scanners.length;
  $("scan-hint").textContent = !scanners.length
    ? (scan.searching ? "Looking for scanners…" : "No scanner found. Check that the printer is plugged in and switched on.")
    : scan.busy && !scanning ? "The scanner is busy: someone else is scanning."
    : "Put the page face down on the glass, then press Scan page.";
  if (!scanners.length) $("scan-target").textContent = "";
  const sig = JSON.stringify(scanners);
  if (sig === scannerSig) return;  // rebuild the menus only when the scanners change
  scannerSig = sig;
  fillSelect($("scanner"), scanners.map(s => [s.device, s.name]));
  $("scanner-label").hidden = scanners.length < 2;
  updateScanOptions();
}

function renderPages() {
  $("scan-pages").innerHTML = scanPages.map((p, i) =>
    `<li class="scan-page"><img src="/api/scan/${p.id}.jpg?thumb=1" alt="Page ${i + 1}" data-id="${p.id}">` +
    `<div class="scan-page-bar"><span>Page ${i + 1}</span><a href="/api/scan/${p.id}.jpg?download=1" download>JPG</a>` +
    `<button class="icon-btn" data-remove="${i}" aria-label="Remove page ${i + 1}">${icon("x")}</button></div></li>`).join("");
  $("page-actions").hidden = !scanPages.length;
  $("scan-label").textContent = scanning ? "Scanning…" : scanPages.length ? "Scan another page" : "Scan page";
  $("scan").disabled = scanning;
}

$("scan-pages").onclick = e => {
  const btn = e.target.closest("button[data-remove]");
  if (btn) { scanPages.splice(+btn.dataset.remove, 1); savePages(); renderPages(); }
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
  setNotice($("scan-msg"), "Scanning… at high quality this can take a minute.");
  const form = new FormData();
  form.append("device", $("scanner").value);
  form.append("dpi", $("dpi").value);
  if (!$("scan-color-label").hidden) form.append("mode", $("scan-color").value);
  let data;
  try { data = await (await fetch("/api/scan", {method: "POST", body: form})).json(); }
  catch (_) { data = {error: "Could not reach the print server."}; }
  scanning = false;
  if (data.id) {
    scanPages.push({id: data.id});
    savePages();
    setNotice($("scan-msg"), `Page ${scanPages.length} scanned.`, "ok");
  } else {
    setNotice($("scan-msg"), data.error || "Scan failed.", "bad");
  }
  renderPages();
};

$("save-pdf").onclick = async () => {
  $("save-pdf").disabled = true;
  setNotice($("scan-msg"), "Making the PDF…");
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
    setNotice($("scan-msg"), `Saved ${name} (${scanPages.length === 1 ? "1 page" : scanPages.length + " pages"}).`, "ok");
  } catch (e) {
    setNotice($("scan-msg"), e.message, "bad");
  }
  $("save-pdf").disabled = false;
};

$("clear-pages").onclick = () => { scanPages = []; savePages(); setNotice($("scan-msg"), ""); renderPages(); };

// ---------------------------------------------------------------- status, every few seconds
function setConnected(ok) {
  $("conn").className = "conn " + (ok ? "is-ok" : "is-bad");
  $("conn-text").textContent = ok ? "Online" : "Can't reach the print server";
}

async function refresh() {
  let s;
  try { s = await (await fetch("/api/status", {cache: "no-store"})).json(); }
  catch (_) { setConnected(false); return; }
  setConnected(true);
  if (s.host) {
    $("server-name").textContent = s.host;
    document.title = "Print Server · " + s.host;
  }
  maxMb = s.max_mb;
  fileTypes = {paper: s.types, label: s.label_types || s.types, office: s.office};
  renderPrinters(s.printers);
  renderSetup(s.setup || [], s.auto_detect);
  renderJobs(s.jobs);
  renderShare();
  if (s.scan) renderScan(s.scan);
}

renderFiles();
renderPages();
refresh();
setInterval(() => { if (!document.hidden) refresh(); }, 3000);
document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });
</script>
</body>
</html>
__INDEX_HTML__
  chmod 644 "$INSTALL_DIR/app.py" "$INSTALL_DIR/index.html"
}

# Run main when executed (or piped into bash); do nothing when sourced, which the tests do.
if [[ -z ${BASH_SOURCE[0]:-} || ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
