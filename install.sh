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
VERSION=2026-12-27.2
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
    """Every CUPS queue as {name: {state, detail, info, address}}, and the name of the default one.

    "state" is idle, printing, stopped or silent (a job waits for it, but CUPS cannot find it); "info" is the
    printer's description, e.g. "HP Ink Tank 310 series"; "address" is what CUPS calls the device URI.
    CUPS does not notice when an idle printer is switched off or unplugged: see connected_printers.
    Returns ({}, None) if CUPS is unavailable.
    """
    try:
        out = run(["lpstat", "-l", "-d", "-p", "-v"]).stdout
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
            current = printers[name] = {"state": state, "detail": "", "info": name, "address": ""}
            expect_reason = True
            continue
        m = re.match(r"device for (\S+): (.*)", line)  # these come after all printers
        if m:
            current = None
            if m.group(1) in printers:
                printers[m.group(1)]["address"] = m.group(2)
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


class PdfFile:
    """Writes a PDF object by object, and in the end the table that says where each of them is."""
    def __init__(self):
        self.out, self.offsets = io.BytesIO(), {}
        self.out.write(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")

    def add(self, number, body, data=None):
        """An object: its dictionary, and `data` if it is a stream."""
        self.offsets[number] = self.out.tell()
        self.out.write(b"%d 0 obj\n" % number)
        if data is None:
            self.out.write(body.encode("ascii"))
        else:
            self.out.write(body.removesuffix(">>").encode("ascii") + b"/Length %d >>\nstream\n" % len(data) + data + b"\nendstream")
        self.out.write(b"\nendobj\n")

    def finished(self):
        """The file. (Object 1 is its catalog, and the numbers must have no gaps.)"""
        table = self.out.tell()
        self.out.write(b"xref\n0 %d\n0000000000 65535 f \n" % (len(self.offsets) + 1))
        for number in range(1, len(self.offsets) + 1):
            self.out.write(b"%010d 00000 n \n" % self.offsets[number])
        self.out.write(b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%EOF\n" % (len(self.offsets) + 1, table))
        self.out.seek(0)
        return self.out


def submit(printer, path, title, copies, pages, sides, color, raw=False, paper=None):
    cmd = ["lp", "-d", printer, "-n", str(copies), "-t", title]
    if raw:  # printer commands: CUPS passes them to the printer untouched
        cmd += ["-o", "raw"]
    if pages:
        cmd += ["-P", pages]
    if sides:
        cmd += ["-o", "sides=" + sides]
    if color:
        cmd += ["-o", "print-color-mode=" + color]
    if paper:  # fit: printers cannot print up to the edge, and some leave out more than others
        cmd += ["-o", "media=" + paper, "-o", "print-scaling=fit"]
    r = run(cmd + [path])
    m = re.search(r"request id is \S+-(\d+)", r.stdout)
    if r.returncode != 0 or not m:
        raise RuntimeError((r.stderr or r.stdout).strip() or "lp failed")
    return int(m.group(1))


# ------------------------------------------------------------------ is the printer connected?
# CUPS says "idle" of a printer that is switched off or unplugged, too: it only looks for a printer when there is something to
# print. Linux knows better, since a USB device is gone from its list the moment it is off.
USB_DEVICES = "/sys/bus/usb/devices"


def usb_value(dev, name):
    """What Linux says of a USB device, with "?" for every character that is not ASCII, as CUPS has it in its addresses."""
    try:
        with open(os.path.join(USB_DEVICES, dev, name), "rb") as f:
            units = f.read().removesuffix(b"\n").decode("utf-8", "replace").encode("utf-16-le")
    except OSError:
        return ""
    return "".join(chr(low) if low < 128 and not high else "?" for low, high in zip(units[::2], units[1::2]))


def model_key(name):
    """A name to compare: only letters and digits, "Hewlett-Packard" as "hp", no "series" at the end (as install.sh does it)."""
    return re.sub("series$", "", re.sub("[^a-z0-9]", "", name.lower().replace("hewlett-packard", "hp")))


def usb_devices():
    """What is connected by USB right now, or None if Linux does not say."""
    try:
        entries = sorted(os.listdir(USB_DEVICES))
    except OSError:
        return None
    devices = []
    for dev in entries:
        if ":" in dev or not usb_value(dev, "idVendor") or usb_value(dev, "bDeviceClass") == "09":  # (09: a hub)
            continue
        parts = [e for e in entries if e.startswith(dev + ":")]
        maker, product = usb_value(dev, "manufacturer"), usb_value(dev, "product")
        names = [product, maker + " " + product] if product else []
        for part in parts:  # what the printer says of itself, if Linux asked it
            says = dict(field.strip().partition(":")[::2] for field in usb_value(part, "ieee1284_id").split(";"))
            model = says.get("MDL") or says.get("MODEL")
            if model:
                names += [model, (says.get("MFG") or says.get("MANUFACTURER") or "") + " " + model]
        kinds = {tuple(usb_value(part, "bInterface" + key) for key in ("Class", "SubClass", "Protocol")) for part in parts}
        devices.append({"dev": dev, "ids": usb_value(dev, "idVendor") + ":" + usb_value(dev, "idProduct"), "serial": usb_value(dev, "serial"),
                        "names": {model_key(n) for n in names} - {""}, "prints": any(k[0] == "07" for k in kinds),
                        "ipp": ("07", "01", "04") in kinds})
    return devices


def label_device(address, devices):
    """The device that a usb-label:// address stands for, by the same rules as usb-label, which prints on it."""
    options = dict(o.partition("=")[::2] for o in address.partition("?")[2].split("&"))
    wanted, same = unquote(options.get("serial", "")), [d for d in devices if d["ids"] == options.get("id", "").lower()]
    return next((d for d in same if d["serial"] == wanted), same[0] if len(same) == 1 and not (wanted and same[0]["serial"]) else None)


def connected_printers(printers):
    """For each of CUPS' printers whether it is connected to this machine and switched on: {name: True, False, or None if that
    cannot be said}. Nothing can be said of printers in the network."""
    devices, answers, models, taken = usb_devices(), dict.fromkeys(printers), {}, []
    if devices is None:
        return answers
    for name, p in printers.items():
        address = p["address"]
        usb = re.match(r"(?:usb://|hp(?:fax)?:/usb/)([^?]*)\??(.*)", address)
        if address.startswith("usb-label://"):
            found = label_device(address, devices)
        elif usb:
            path, serial = unquote(usb.group(1)), unquote(dict(o.partition("=")[::2] for o in usb.group(2).split("&")).get("serial", ""))
            serial = "" if serial == "?" else serial
            names = {model_key(path), model_key(path.partition("/")[2])} - {""}
            # by its serial number, or by its model if one of the two serial numbers is not known
            same = [d for d in devices if d["names"] & names]
            found = next((d for d in devices if serial and d["serial"] == serial), next((d for d in same if not (serial and d["serial"])), None))
            models[name] = lambda d, same=same, serial=serial: d in same or d["prints"] and not d["names"] and not (serial and d["serial"])
        elif re.match(r"ipps?://(127\.0\.0\.1|localhost|\[::1\]):6\d{4}/", address):  # ipp-usb: a USB printer that needs no driver
            names = {model_key(p["info"]), model_key(name)} - {""}
            found = next((d for d in devices if d["ipp"] and d["names"] & names), None)
            models[name] = lambda d: d["ipp"]
        else:
            continue
        answers[name] = found is not None
        if found:
            taken.append(found["dev"])
    for name, may_be in models.items():  # it may be a printer that no queue is known for: another one of its model, or one that tells no name
        if not answers[name] and any(may_be(d) for d in devices if d["dev"] not in taken):
            answers[name] = None
    return answers


# ------------------------------------------------------------------ new printers
# install.sh sets up a USB printer, by hand or by itself when one is plugged in, and writes down how that goes.
SETUP_FILE = os.environ.get("SETUP_FILE") or "/run/usb-wifi-print/setup.json"
HOTPLUG_RULE = "/etc/udev/rules.d/71-usb-wifi-print-hotplug.rules"  # there while auto detect is on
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
# What is printed keeps this distance from the left / right and from the top / bottom edge. "4 inch" labels are often only
# 100 mm wide, and printers print up to 2 mm beside the middle: a border nearer to the edge misses the paper.
LABEL_MARGINS_MM = (4.0, 3.0)
LABEL_EDGE_MM = 1.0            # artwork that already has the label's size may come this near to the edge: it keeps its pixels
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


def label_margins(w_mm, h_mm):
    """How far inside the edges of a label its border is, in millimetres: (left and right, top and bottom)."""
    return min(LABEL_MARGINS_MM[0], max(1.5, 0.05 * w_mm)), min(LABEL_MARGINS_MM[1], max(1.5, 0.05 * h_mm))


def fit_scale(size, w, h, dpi):
    """How much larger or smaller artwork of this size gets on a label of w x h dots."""
    px = dpi / 25.4
    margin_x, margin_y = label_margins(w / px, h / px)
    scale = min(max(1, w - 2 * margin_x * px) / size[0], max(1, h - 2 * margin_y * px) / size[1])
    if scale <= 1.04 and size[0] <= w - 2 * LABEL_EDGE_MM * px and size[1] <= h - 2 * LABEL_EDGE_MM * px:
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


# ---- label jobs that did not get to their end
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
    margin_x, margin_y = canvas_size(s, *label_margins(*canvas_size(s, w / px, h_mm)))  # those of the label, which Rotate may turn
    sheet = Image.new("L", (w, h), 255)
    d = ImageDraw.Draw(sheet)
    line = max(2, round(0.3 * px))
    d.rectangle([round(margin_x * px), round(margin_y * px), w - 1 - round(margin_x * px), h - 1 - round(margin_y * px)], outline=0, width=line)
    for i in range(1, int(max(w, h) / px / 10) + 1):          # rulers: a tick every 10 mm, longer every 50 mm
        tick = round((6 if i % 5 == 0 else 3) * px)
        pos = round(i * 10 * px)
        if pos < w - tick:
            d.line([pos, 0, pos, tick], fill=0, width=line)
        if pos < h - tick:
            d.line([0, pos, tick, pos], fill=0, width=line)
    cx = w // 2
    arrow = round(3.5 * px)
    top = round((margin_y + 2) * px)
    d.polygon([(cx, top), (cx - arrow, top + round(arrow * 1.4)), (cx + arrow, top + round(arrow * 1.4))], fill=0)
    spec = "%s x %s mm - %d dpi - %s" % (mm_text(s["width_mm"]), mm_text(s["height_mm"]), dpi, LANGUAGES.get(language, "?"))
    if h_mm >= 70:
        lines = [("TOP", 6), ("Label test", 7), (printer, 4.5), (spec, 3.6),
                 ("The border should show on all four sides.", 3.2),
                 ("Not in the middle? Move it with the arrows on the page.", 3.2),
                 ("Over two labels? Set the size of one label.", 3.2)]
    elif h_mm >= 35:
        lines = [("TOP", 5), ("Label test", 5), (spec, 3)]
    else:
        lines = [("TOP", 4), (spec, 3)]
    boxes = h_mm >= 70
    box = round(10 * px)
    floor = h - round((margin_y + (12.5 if boxes else 1.5)) * px)
    y = top + arrow * 1.4 + 1.5 * px
    height = sum(size * px * 1.45 for _, size in lines)
    factor = min(1.0, (floor - y) / height) if height else 1.0
    for text, size in lines:
        font_px = max(8, round(size * px * factor))
        font = label_font(font_px)
        while font_px > 8 and d.textlength(text, font=font) > w - 2 * (margin_x + 1.5) * px:  # shrink to fit the width
            font_px -= 1
            font = label_font(font_px)
        d.text((cx - d.textlength(text, font=font) / 2, y), text, fill=0, font=font)
        y += size * px * 1.45 * factor
    if boxes:  # a solid square and a fine checkerboard: they show how dark and sharp the printing is
        base = h - round((margin_y + 2) * px) - box
        left = round((margin_x + 2) * px)
        d.rectangle([left, base, left + box, base + box], fill=0)
        cell = max(1, round(0.5 * px))
        left += box + round(3 * px)
        for r in range(box // cell):
            for c in range(box // cell):
                if (r + c) % 2 == 0:
                    d.rectangle([left + c * cell, base + r * cell, left + (c + 1) * cell - 1, base + (r + 1) * cell - 1], fill=0)
        font = label_font(max(8, round(4 * px)))
        d.text((w - round((margin_x + 2) * px) - d.textlength("BOTTOM", font=font), base + box - round(4 * px)), "BOTTOM", fill=0, font=font)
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
    LEFT, TOP, RIGHT, BOTTOM = 4.0, 3.0, 96.0, 72.0  # the frame: see LABEL_MARGINS_MM
    RULES = (32.2, 42.8, 53.4, 64.0)                 # the lines between the rows, in mm from the top of the design
    SPLIT = 50.0                                     # the line between the two columns of the middle rows
    TEXT_L, TEXT_R, TEXT_W = 6.3, 93.7, 87.4         # where text inside the frame begins and ends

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
        d.rectangle([round(self.x(self.LEFT)), round(self.y(self.TOP)), round(self.x(self.RIGHT)) - 1, round(self.y(self.BOTTOM)) - 1],
                    outline=0, width=max(1, round(0.5 * self.u)))
        for y in self.RULES:
            self.hline(y, self.LEFT, self.RIGHT)
        self.vline(self.SPLIT, self.RULES[1], self.RULES[3])
        if v["name"]:
            self.text(d, v["name"], 6.8, 50, 7.7, "c", True, self.TEXT_W, middle=True)
        middle = (self.RULES[0] + self.RULES[1]) / 2
        self.text(d, "Air Waybill No.", 3.0, self.TEXT_L, middle, "l", False, middle=True)
        awb = "%s-%s %s" % (v["code"], v["awb"][:4], v["awb"][4:])
        self.text(d, awb, 7.4, self.TEXT_R, middle, "r", True, 63, middle=True)
        for row, (left_caption, left_value, right_caption, right_value) in enumerate((
                ("Destination", v["dest"], "Total No. of Pkts.", str(v["pieces"])),
                ("Origin", v["origin"], "Total Weight (KGS)", v["weight"]))):
            y = self.RULES[1 + row]
            for x, caption, value in ((self.TEXT_L, left_caption, left_value), (self.SPLIT + 2.6, right_caption, right_value)):
                self.text(d, caption, 2.7, x, y + 1.3, "l", False)
                self.text(d, value, 6.2, x, y + 4.5, "l", True, 41)
        if v["hawb"]:
            self.text(d, "HAWB No : " + v["hawb"], 3.1, self.TEXT_L, 65.0, "l", False, self.TEXT_W)
        if v["company"]:
            self.text(d, v["company"], 3.5, self.TEXT_L, 68.0, "l", True, 51 if v["box"] else self.TEXT_W)

    def render(self, number):
        """The label for box `number`, as a grayscale image of the whole canvas."""
        v = self.v
        sheet = self.base.copy()
        d = ImageDraw.Draw(sheet)
        data = airline_barcode(v, number)
        modules = code128c(data)
        # whole dots per module (sharp bars), as large as fits with the 10 module wide blank space either side that a barcode needs
        module = max(1, int((self.RIGHT - self.LEFT - 1) * self.u // (len(modules) + 20)))
        start = round(self.x(50) - len(modules) * module / 2)
        top, bottom = round(self.y(11.9)), round(self.y(27.5))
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
        self.text(d, data, 3.4, 50, 28.6, "c", False, 86)
        if v["box"]:
            self.text(d, "BOX %d / %d" % (number, v["pieces"]), 3.5, self.TEXT_R, 68.0, "r", True, 34)
        return sheet


# ---- To / From label (a shipping label: whom it goes to, whom it is from, the invoice, the number of the packet)
# Drawn from one design: as a PDF (A4, landscape, one page for each packet) for a paper printer or to save, and as a bitmap
# for a label printer and the preview.
TOFROM_MAX_LABELS = 1000      # in one go
TOFROM_PAGE, TOFROM_PAGE_MARGINS = (297.0, 210.0), (10.0, 10.0)  # A4, landscape
TOFROM_FIELDS = (("to_name", "Consignee name", 100), ("to_address", "Consignee address", 300), ("from_name", "Shipper name", 100),
                 ("from_address", "Shipper address", 300), ("invoice", "Invoice number", 40))
MM_PER_POINT = 25.4 / 72

# The fonts every PDF reader and printer has, so they need not be in the file: the widths of their characters (from space on,
# in the order of Windows-1252, in thousandths of the size), which are needed to break and centre lines.
HELVETICA_WIDTHS = {
    False: (
    "278 278 355 556 556 889 667 191 333 333 389 584 278 333 278 278 556 556 556 556 556 556 556 556 556 556 278 278 584 "
    "584 584 556 1015 667 667 722 722 667 611 778 722 278 500 667 556 833 722 778 667 778 722 667 611 722 667 944 667 667 "
    "611 278 278 278 469 556 333 556 556 500 556 556 278 556 556 222 222 500 222 833 556 556 556 556 333 500 278 556 500 "
    "722 500 500 500 334 260 334 584 278 556 0 222 556 333 1000 556 556 333 1000 667 333 1000 0 611 0 0 222 222 333 333 "
    "350 556 1000 333 1000 500 333 944 0 500 667 278 333 556 556 556 556 260 556 333 737 370 556 584 0 737 333 400 584 "
    "333 333 333 556 537 278 333 333 365 556 834 834 834 611 667 667 667 667 667 667 1000 722 667 667 667 667 278 278 278 "
    "278 722 722 778 778 778 778 778 584 778 722 722 722 722 667 667 611 556 556 556 556 556 556 889 500 556 556 556 556 "
    "278 278 278 278 556 556 556 556 556 556 556 584 611 556 556 556 556 500 556 500").split(),
    True: (
    "278 333 474 556 556 889 722 238 333 333 389 584 278 333 278 278 556 556 556 556 556 556 556 556 556 556 333 333 584 "
    "584 584 611 975 722 722 722 722 667 611 778 722 278 556 722 611 833 722 778 667 778 722 667 611 722 667 944 667 667 "
    "611 333 278 333 584 556 333 556 611 556 611 556 333 611 611 278 278 556 278 889 611 611 611 611 389 556 333 611 556 "
    "778 556 556 500 389 280 389 584 278 556 0 278 556 500 1000 556 556 333 1000 667 333 1000 0 611 0 0 278 278 500 500 "
    "350 556 1000 333 1000 556 333 944 0 500 667 278 333 556 556 556 556 280 556 333 737 370 556 584 0 737 333 400 584 "
    "333 333 333 611 556 278 333 333 365 556 834 834 834 611 722 722 722 722 722 722 1000 722 667 667 667 667 278 278 278 "
    "278 722 722 778 778 778 778 778 584 778 722 722 722 722 667 667 611 556 556 556 556 556 556 889 556 556 556 556 556 "
    "278 278 278 278 611 611 611 611 611 611 611 584 611 611 611 611 611 556 611 556").split(),
}


def helvetica_length(text, size, bold):
    return sum(int(HELVETICA_WIDTHS[bold][c - 32]) for c in text.encode("cp1252", "replace") if c >= 32) * size / 1000


def liberation_length(text, size, bold):  # the font the bitmaps are drawn with (it has the same widths, as long as it is installed)
    return label_font(200, bold).getlength(text) * size / 200


def packet_range(text):
    """"1-25/180" -> (1, 25, 180), "152/188" -> (152, 152, 188)."""
    text = re.sub(r"\s+", "", str(text or "")).replace("\u2013", "-").replace("\u2014", "-")
    m = re.fullmatch(r"([0-9]{1,7})(?:-([0-9]{1,7}))?/([0-9]{1,7})", text)
    if not m:
        raise LabelError("Enter the packets as 1-25/180 (packets 1 to 25 of 180) or 152/188 (just packet 152).")
    first, last, total = int(m.group(1)), int(m.group(2) or m.group(1)), int(m.group(3))
    if first < 1 or last < first or total < last:
        raise LabelError("The packets do not add up: in 1-25/180 the first is 1 or more, the last is not smaller, and the total is not smaller than the last.")
    if last - first >= TOFROM_MAX_LABELS:
        raise LabelError("At most %d labels can be made at a time. Make %d-%d/%d first."
                         % (TOFROM_MAX_LABELS, first, first + TOFROM_MAX_LABELS - 1, total))
    return first, last, total


def tofrom_values(form):
    """The fields of the To / From label from a form, checked and tidied. A LabelError says what to fix."""
    v = {}
    for key, what, limit in TOFROM_FIELDS:
        text = str(form.get(key) or "").replace("\r\n", "\n").replace("\r", "\n").replace("\t", " ")
        for old, new in (("\u2018", "'"), ("\u2019", "'"), ("\u201c", '"'), ("\u201d", '"'), ("\u2013", "-"), ("\u2014", "-"), ("\xa0", " ")):
            text = text.replace(old, new)
        text = re.sub(r"[\x00-\x09\x0b-\x1f\x7f\xad\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufeff]", "", text)
        text = "\n".join(line.strip() for line in text.split("\n")).strip()
        if "address" not in key:
            text = re.sub(r"\s+", " ", text)
        if not text:
            raise LabelError("%s is empty." % what)
        if len(text) > limit:
            raise LabelError("%s can have up to %d characters." % (what, limit))
        for c in text:
            if c != "\n" and not c.encode("cp1252", "ignore"):
                raise LabelError("%s contains “%s”, which cannot be printed. Write it with English letters." % (what, c))
        v[key] = text
    v["first"], v["last"], v["total"] = packet_range(form.get("packets"))
    return v


def wrapped(text, room, length):
    """The lines of a text that are no longer than `room`: broken at spaces, and inside a word only if it needs more than a line."""
    lines = []
    for paragraph in text.split("\n"):
        line = ""
        for word in paragraph.split(" "):
            if length(line + " " + word if line else word) <= room:
                line = line + " " + word if line else word
                continue
            if line:
                lines.append(line)
            while len(word) > 1 and length(word) > room:
                n = next(n for n in range(len(word) - 1, 0, -1) if n == 1 or length(word[:n]) <= room)
                lines.append(word[:n])
                word = word[n:]
            line = word
        lines.append(line)
    return lines


class ToFromDesign:
    """Where everything on a To / From label goes, in millimetres from its top left corner. `parts` is what all labels of a job
    share, packet(n) is what differs: ("frame" or "line", x0, y0, x1, y1, thickness, gray) and ("text", x, y of the baseline,
    size, bold, gray, text). It is designed for A4 and scaled for a label, where the text is made larger if there is room."""
    LINE = 1.18      # the height of a line of text, in sizes
    ASCENT = 0.85    # from the top of a line to its baseline
    CAPITALS = 0.716

    def __init__(self, v, size, margins, length, on_label=False):
        self.v, self.length, self.on_label = v, length, on_label
        (w, h), (margin_x, margin_y) = size, margins
        right, bottom = w - margin_x, h - margin_y
        height = bottom - margin_y
        u = self.u = min((right - margin_x) / 277, height / 190)  # what a millimetre of the A4 design is here
        block, light = height * 70 / 190, 0 if on_label else 150 / 255  # (a label printer has no gray)
        self.left, self.room, self.middle = margin_x + 8 * u, right - margin_x - 16 * u, w / 2
        self.parts = [("frame", margin_x, margin_y, right, bottom, max(u, 0.35), 0)]
        self.party("Consignee", v["to_name"], v["to_address"], margin_y, block)
        self.party("Shipper / Exporter", v["from_name"], v["from_address"], margin_y + block, block)
        foot = margin_y + 2 * block
        for y in (margin_y + block, foot):
            self.parts.append(("line", margin_x + 4 * u, y, right - 4 * u, y, max(u / 2, 0.25), light))
        invoice, bigger = "INV. " + v["invoice"], 1.15 if on_label else 1
        size = self.fitted(invoice, 28 * MM_PER_POINT * u * bigger)
        self.parts.append(("text", self.left, foot + 14 * u + (size - 28 * MM_PER_POINT * u) * self.CAPITALS, size, True, 0, invoice))
        self.number_size = self.fitted(self.number(v["last"]), 54 * MM_PER_POINT * u * (1.3 if on_label else 1))
        self.number_y = bottom - 8 * u

    def number(self, packet):
        return "Pkt No. %d/%d" % (packet, self.v["total"])

    def packet(self, packet):
        text = self.number(packet)
        return "text", self.middle - self.length(text, self.number_size, True) / 2, self.number_y, self.number_size, True, 0, text

    def fitted(self, text, size):
        width = self.length(text, size, True)
        return size if width <= self.room else size * self.room / width

    def party(self, title, name, address, top, height):
        u = self.u
        title_size = 16 * MM_PER_POINT * u * (1.25 if self.on_label else 1)
        self.parts.append(("text", self.left, top + 3 * u + title_size * self.ASCENT, title_size, True, 0 if self.on_label else 90 / 255, title.upper()))
        y = top + 12 * u + title_size - 16 * MM_PER_POINT * u
        room = top + height - 3 * u - y
        step = 30 if self.on_label else 20
        while step >= 9:  # in steps of 5 %, down to 45 %
            name_size, address_size = 30 * MM_PER_POINT * u * step / 20, 23 * MM_PER_POINT * u * step / 20
            if self.on_label and address_size < 1.6:
                break  # too small to read
            names = wrapped(name, self.room, lambda text: self.length(text, name_size, True))
            lines = wrapped(address, self.room, lambda text: self.length(text, address_size, False))
            if (len(names) * name_size + len(lines) * address_size) * self.LINE <= room:
                for size, bold, texts in ((name_size, True, names), (address_size, False, lines)):
                    for text in texts:
                        self.parts.append(("text", self.left, y + size * self.ASCENT, size, bold, 0, text))
                        y += size * self.LINE
                return
            step -= 1
        raise LabelError("The name and address of the %s are too long for the label. Shorten them or use fewer lines." % title.lower())


def pdf_drawing(part, page_height):
    """The PDF commands that draw one part of a ToFromDesign."""
    if part[0] == "text":
        _, x, y, size, bold, gray, text = part
        text = re.sub(rb"[\x80-\xff]", lambda m: b"\\%03o" % m.group()[0], re.sub(rb"([\\()])", rb"\\\1", text.encode("cp1252"))).decode("ascii")
        return "BT /F%d %.3f Tf %.3f g %.3f %.3f Td (%s) Tj ET\n" % (
            2 if bold else 1, size / MM_PER_POINT, gray, x / MM_PER_POINT, (page_height - y) / MM_PER_POINT, text)
    shape, x0, y0, x1, y1, thickness, gray = part
    x0, y0, x1, y1 = x0 / MM_PER_POINT, (page_height - y0) / MM_PER_POINT, x1 / MM_PER_POINT, (page_height - y1) / MM_PER_POINT
    path = "%.3f %.3f %.3f %.3f re S" % (x0, y1, x1 - x0, y0 - y1) if shape == "frame" else "%.3f %.3f m %.3f %.3f l S" % (x0, y0, x1, y1)
    return "%.3f G %.3f w %s\n" % (gray, thickness / MM_PER_POINT, path)


def tofrom_pdf(v):
    """The labels as a PDF: A4 pages (landscape), one for each packet."""
    design = ToFromDesign(v, TOFROM_PAGE, TOFROM_PAGE_MARGINS, helvetica_length)
    width, height = TOFROM_PAGE
    count, pdf = v["last"] - v["first"] + 1, PdfFile()
    pdf.add(1, "<< /Type /Catalog /Pages 2 0 R >>")
    pdf.add(2, "<< /Type /Pages /Kids [%s] /Count %d /MediaBox [0 0 %.2f %.2f] /Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> >>"
            % (" ".join("%d 0 R" % (6 + 2 * i) for i in range(count)), count, width / MM_PER_POINT, height / MM_PER_POINT))
    for number, font in ((3, "Helvetica"), (4, "Helvetica-Bold")):
        pdf.add(number, "<< /Type /Font /Subtype /Type1 /BaseFont /%s /Encoding /WinAnsiEncoding >>" % font)
    pdf.add(5, "<< >>", "".join(pdf_drawing(part, height) for part in design.parts).encode("ascii"))  # the same on every page
    for i in range(count):
        pdf.add(6 + 2 * i, "<< /Type /Page /Parent 2 0 R /Contents [5 0 R %d 0 R] >>" % (7 + 2 * i))
        pdf.add(7 + 2 * i, "<< >>", pdf_drawing(design.packet(v["first"] + i), height).encode("ascii"))
    return pdf.finished()


class ToFromArt:
    """To / From labels as grayscale images of cw x ch dots, for a label printer or (`page`) as they are on an A4 page.
    `dots` are dots per millimetre. What is the same on every label is drawn once."""
    def __init__(self, v, cw, ch, dots, margins, page=False):
        self.design = ToFromDesign(v, (cw / dots, ch / dots), margins, liberation_length, not page)
        self.dots, self.base = dots, Image.new("L", (cw, ch), 255)
        for part in self.design.parts:
            self.draw(self.base, part)

    def draw(self, image, part):
        d, dots = ImageDraw.Draw(image), self.dots
        if part[0] == "text":
            _, x, y, size, bold, gray, text = part
            d.text((x * dots, y * dots), text, fill=round(gray * 255), font=label_font(max(6, round(size * dots)), bold), anchor="ls")
            return
        shape, x0, y0, x1, y1, thickness, gray = part
        t = max(1, round(thickness * dots))
        box = [round(x0 * dots - t / 2), round(y0 * dots - t / 2), round(x1 * dots - t / 2) + t - 1, round(y1 * dots - t / 2) + t - 1]
        if shape == "frame":
            d.rectangle(box, outline=round(gray * 255), width=t)
        else:
            d.rectangle(box, fill=round(gray * 255))

    def render(self, packet):
        image = self.base.copy()
        self.draw(image, self.design.packet(packet))
        return image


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


def tofrom_sheets(v, s, w, h, dpi):
    """To / From labels for a label printer, drawn one at a time. They are wide: on a tall label they are turned, unless Rotate says otherwise."""
    s = {**s, "rotate": 270} if s["rotate"] == "auto" and h > w * 1.05 else s
    dots = dpi / 25.4
    art = ToFromArt(v, *canvas_size(s, w, h), dots, canvas_size(s, *label_margins(w / dots, h / dots)))
    return (placed(lambda cw, ch, n=n: art.render(n), s, w, h, dpi) for n in range(v["first"], v["last"] + 1))


def is_label_printer(name):
    return isinstance(read_json(LABELS_FILE).get(name), dict)


@app.route("/api/tofrom/preview", methods=["POST"])
def api_tofrom_preview():
    """The first label as a picture: as the chosen label printer prints it, else as an A4 page."""
    try:
        v = tofrom_values(request.form)
        if Image is None:
            raise LabelError("The preview needs the python3-pil package. Run install.sh again.")
        if is_label_printer(request.form.get("printer")):
            name, info, s, language, dpi, w, h = label_target(request.form)
            picture = next(tofrom_sheets(v, s, w, h, dpi)).crop((0, 0, w, h))
        else:
            picture = ToFromArt(v, *(round(mm * 4) for mm in TOFROM_PAGE), 4, TOFROM_PAGE_MARGINS, page=True).render(v["first"])
        buf = io.BytesIO()
        picture.save(buf, "PNG")
        buf.seek(0)
    except LabelError as exc:
        return jsonify(error=str(exc)), 400
    resp = send_file(buf, mimetype="image/png")
    resp.headers["Cache-Control"] = "no-store"
    return resp


@app.route("/api/tofrom/pdf", methods=["POST"])
def api_tofrom_pdf():
    try:
        v = tofrom_values(request.form)
        pdf = tofrom_pdf(v)
    except LabelError as exc:
        return jsonify(error=str(exc)), 400
    invoice = re.sub(r"[^A-Za-z0-9 ._()+-]+", "-", v["invoice"])
    return attachment(send_file(pdf, mimetype="application/pdf"), "labels-%s_%d-%d.pdf" % (invoice, v["first"], v["last"]))


@app.route("/api/tofrom", methods=["POST"])
def api_tofrom_print():
    printers, default = get_printers()
    name = request.form.get("printer") or default or ""
    if name not in printers:
        return jsonify(error="That printer is not available any more. Reload the page."), 400
    try:
        v = tofrom_values(request.form)
        title = "To/From label %s" % v["invoice"]
        if is_label_printer(name):
            name, info, s, language, dpi, w, h = label_target(request.form)
            if Image is None:
                raise LabelError("Label printing needs the python3-pil package. Run install.sh again.")
            chunks = label_chunks(language, tofrom_sheets(v, s, w, h, dpi), w, h, s, 1)
            job_id = send_label_chunks(name, chunks, title, numbers=[(v["first"], v["last"])], range_field="Packet range")
            remember_settings(name, s)
        else:
            pdf = tofrom_pdf(v)
            with tempfile.TemporaryDirectory(prefix="print-") as tmp:
                path = os.path.join(tmp, "labels.pdf")
                with open(path, "wb") as f:
                    f.write(pdf.getbuffer())
                job_id = submit(name, path, title, 1, "", SIDES["one"] if printer_details(name)["duplex"] else None, None, paper="A4")
            recent_jobs.appendleft({"id": job_id, "printer": name, "name": title, "copies": 1, "time": time.strftime("%H:%M:%S")})
    except LabelError as exc:
        return jsonify(error=str(exc)), 400
    except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
        return jsonify(error=str(exc)), 500
    return jsonify(ok=True, job=job_id, labels=v["last"] - v["first"] + 1)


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
    pdf = PdfFile()
    pdf.add(1, "<< /Type /Catalog /Pages 2 0 R >>")
    pdf.add(2, "<< /Type /Pages /Kids [%s] /Count %d >>" % (" ".join("%d 0 R" % (3 + 3 * i) for i in range(len(page_list))), len(page_list)))
    for i, page in enumerate(page_list):
        with open(page["path"], "rb") as f:
            data = f.read()
        number = 3 + 3 * i
        width, height = page["w"] * 72 / page["dpi"], page["h"] * 72 / page["dpi"]
        pdf.add(number, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.2f %.2f] /Contents %d 0 R /Resources << /XObject << /Im0 %d 0 R >> >> >>"
                % (width, height, number + 1, number + 2))
        pdf.add(number + 1, "<< >>", b"q %.2f 0 0 %.2f 0 0 cm /Im0 Do Q" % (width, height))
        pdf.add(number + 2, "<< /Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /%s /BitsPerComponent 8 /Filter /DCTDecode >>"
                % (page["w"], page["h"], "DeviceGray" if page["gray"] else "DeviceRGB"), data)
    return pdf.finished()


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
    connected = connected_printers(printers)
    for name, p in printers.items():
        if connected[name] is not False:
            continue
        if p["state"] == "idle":
            p.update(state="off", detail=p["detail"] or "It is switched off or its USB cable is unplugged. What you print now waits until it is back.")
        elif p["state"] in ("printing", "silent") and not isinstance(labels.get(name), dict):  # (usb-label says it by itself)
            p.update(state="off", detail="A job is waiting for it. Switch it on and check its USB cable: then it prints by itself.")
    plist = [{"name": name, "info": p["info"], "state": p["state"], "detail": p["detail"], "connected": connected[name],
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
    if is_label_printer(name):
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
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Print server</title>
<link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'%3E%3Crect width='32' height='32' rx='6' fill='%230a1b2e'/%3E%3Cg fill='none' stroke='%2343c2ad' stroke-width='2' stroke-linejoin='round'%3E%3Cpath d='M11 13V7h10v6M11 21H9a2 2 0 0 1-2-2v-4a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v4a2 2 0 0 1-2 2h-2'/%3E%3Cpath d='M11 18h10v7H11z'/%3E%3C/g%3E%3C/svg%3E">
<script>
// The theme: the one chosen on this device, else the one the device prefers. Set here, before anything is drawn.
(() => {
  const dark = matchMedia("(prefers-color-scheme: dark)");
  window.showTheme = () => {
    let chosen = null;
    try { chosen = localStorage.getItem("theme"); } catch (_) {}
    document.documentElement.dataset.theme = ["light", "dark"].includes(chosen) ? chosen : dark.matches ? "dark" : "light";
  };
  showTheme();
  if (dark.addEventListener) dark.addEventListener("change", showTheme);
})();
</script>
<style>
  /* The font is Geist (geist-font by Vercel, SIL Open Font License 1.1, openfontlicense.org), cut down to Latin letters, so that the page
     looks the same on every device and needs no internet. */
  @font-face { font-family: Geist; font-weight: 400; font-display: block; src: url("data:font/woff2;base64,\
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") format("woff2"); }
  @font-face { font-family: Geist; font-weight: 600; font-display: block; src: url("data:font/woff2;base64,\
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\
bX9L/C8G/s/KxyRzUn4g4aAA==") format("woff2"); }
  /* Ink on paper with one accent. Color always means something: done, active, waiting, blocked or idle.
     Two weights of text: 400, and 600 for what matters. Every text has a contrast of 4.5 or more in both themes. */
  :root {
    color-scheme: light;
    --background: #ffffff; --foreground: #0a1b2e; --card: #ffffff;
    --primary: #0a1b2e; --primary-hover: #3b4958; --primary-fg: #fafafa;
    --muted: #f2f5f8; --muted-fg: #5c646e; --border: #dee2e8; --input: #dee2e8; --input-bg: transparent;
    --brand: #16796a; --brand-bg: #ddf7f1; --ring: rgba(22, 121, 106, .5);
    --blocked: #cc272e; --blocked-bg: #ffedeb; --waiting: #8c5e12; --waiting-bg: #fff1e1;
    --active: #157297; --active-bg: #e4f5fe; --done: #11693c; --done-bg: #daf7e3; --idle: #53595f; --idle-bg: #eef1f5;
    --invalid: rgba(231, 0, 11, .2); --shadow: 0 1px 2px rgba(10, 27, 46, .08);
    --chevron: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='none' stroke='%235c646e' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='m6 9 6 6 6-6'/%3E%3C/svg%3E");
    --radius: 8px; --radius-md: 6px; --radius-sm: 4px;
  }
  :root[data-theme="dark"] {
    color-scheme: dark;
    --background: #0a1420; --foreground: #f2f5f9; --card: #131e2a;
    --primary: #e2e9f0; --primary-hover: #b9c0c8; --primary-fg: #0a1b2e;
    --muted: #202a36; --muted-fg: #9ea5af; --border: #2b343f; --input: #37404a; --input-bg: rgba(255, 255, 255, .045);
    --brand: #43c2ad; --brand-bg: #0e352e; --ring: rgba(67, 194, 173, .5);
    --blocked: #fa766f; --blocked-bg: #47211e; --waiting: #fcb44c; --waiting-bg: #402c11;
    --active: #4bb8e8; --active-bg: #0a303f; --done: #5bc083; --done-bg: #12301e; --idle: #999fa6; --idle-bg: #292c2f;
    --invalid: rgba(255, 100, 103, .4); --shadow: none;
    --chevron: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='none' stroke='%239ea5af' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='m6 9 6 6 6-6'/%3E%3C/svg%3E");
  }
  * { box-sizing: border-box; }
  [hidden] { display: none !important; }  /* also what is a grid or a flex box */
  html { height: 100%; -webkit-text-size-adjust: 100%; font-synthesis-weight: none; }
  body { margin: 0; height: 100vh; height: 100dvh; padding: 0 env(safe-area-inset-right) 0 env(safe-area-inset-left); display: flex; background: var(--background); color: var(--foreground);
         font: 400 14px/20px Geist, ui-sans-serif, system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
         -webkit-font-smoothing: antialiased; }
  h1, h2, h3, p, ul { margin: 0; padding: 0; }
  h1, h2, h3 { font-size: 14px; font-weight: 600; }
  ul { list-style: none; }
  a { color: inherit; text-decoration: none; }
  button, input, select, textarea { font: inherit; color: inherit; margin: 0; }
  :focus-visible { outline: 2px solid var(--brand); outline-offset: 2px; }
  .sprite { position: absolute; width: 0; height: 0; overflow: hidden; }
  .icon { width: 16px; height: 16px; flex: none; fill: none; stroke: currentColor; stroke-width: 2; stroke-linecap: round; stroke-linejoin: round; }
  .small { font-size: 12px; line-height: 16px; }
  .muted { color: var(--muted-fg); }
  .wordmark { font-size: 14px; line-height: 14px; font-weight: 600; letter-spacing: .22em; text-transform: uppercase; white-space: nowrap; }

  /* the frame: sections at the side (on a phone at the bottom), the page, what to do with it below */
  .sidebar { display: none; width: 224px; flex: none; flex-direction: column; border-right: 1px solid var(--border); background: var(--card); }
  .sidebar-head { height: 48px; flex: none; display: flex; align-items: center; padding: 0 16px; border-bottom: 1px solid var(--border); }
  .nav { flex: 1; min-height: 0; overflow-y: auto; display: flex; flex-direction: column; gap: 20px; padding: 12px 8px; }
  .nav-title { padding: 0 8px 6px; font-size: 11px; line-height: 16px; font-weight: 400; letter-spacing: .05em; text-transform: uppercase; color: var(--muted-fg); }
  .nav li + li { margin-top: 1px; }
  .nav a { display: flex; align-items: center; gap: 10px; padding: 6px 8px; border-radius: var(--radius-md); transition: background-color .15s, color .15s; }
  .nav a:hover { background: var(--muted); }
  .nav a[aria-current] { background: var(--brand-bg); color: var(--brand); font-weight: 600; }
  .sidebar-foot { display: block; flex: none; padding: 8px 12px; border-top: 1px solid var(--border); font-size: 12px; line-height: 16px; }
  .sidebar-foot:hover { background: var(--muted); }
  .sidebar-foot b { display: block; font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .frame { flex: 1; min-width: 0; min-height: 0; display: flex; flex-direction: column; }
  .topbar { height: 48px; flex: none; display: flex; align-items: center; justify-content: space-between; padding: 0 8px 0 16px;
            border-bottom: 1px solid var(--border); background: var(--card); }
  .offline { flex: none; padding: 8px 16px; background: var(--blocked-bg); color: var(--blocked); }
  main { flex: 1; min-height: 0; display: flex; flex-direction: column; }
  .scroll { flex: 1; min-height: 0; overflow-y: auto; }
  .page-head { display: flex; align-items: center; justify-content: space-between; gap: 16px; padding: 12px 16px; border-bottom: 1px solid var(--border); background: var(--background); }
  .page-head h1 { font-size: 16px; line-height: 24px; }
  .page-body { display: grid; grid-template-columns: minmax(0, 1fr); gap: 20px; padding: 16px; }
  .side { display: contents; }
  .page-body.is-single { gap: 0; }
  .area-label { order: 3; } .area-preview { order: 2; } .area-jobs { order: 4; } .area-form { order: 1; }
  .tabbar { flex: none; display: grid; grid-auto-flow: column; grid-auto-columns: minmax(0, 1fr); padding: 0 4px env(safe-area-inset-bottom);
            border-top: 1px solid var(--border); background: var(--card); }
  .tabbar a { display: grid; justify-items: center; align-content: center; gap: 3px; height: 52px; font-size: 11px; line-height: 14px; color: var(--muted-fg); white-space: nowrap; }
  .tabbar .icon { width: 20px; height: 20px; }
  .tabbar a[aria-current] { color: var(--brand); font-weight: 600; }
  .actionbar { flex: none; display: grid; gap: 10px; padding: 10px 16px; border-top: 1px solid var(--border); background: var(--card); }
  .actions { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }

  /* sections of a form */
  .section { padding: 20px 0; border-top: 1px solid var(--border); }
  .section.is-first { padding-top: 0; border-top: 0; }
  .section-head { margin-bottom: 12px; }
  .section-head.is-row { display: flex; align-items: center; justify-content: space-between; height: 20px; }
  .section-head p { margin-top: 2px; font-size: 12px; line-height: 16px; color: var(--muted-fg); }
  .grid { display: grid; gap: 16px; grid-template-columns: minmax(0, 1fr); align-items: start; }
  .grid.is-three { grid-template-columns: repeat(2, minmax(0, 1fr)); }  /* three, where there is room */
  .is-three > .is-wide, .span-all { grid-column: 1 / -1; }
  .section > .grid + .grid, .section > .grid + .checks, .section > .checks + *, .section > .grid + details, .section > * + .label-actions { margin-top: 16px; }
  .field { display: flex; flex-direction: column; gap: 6px; min-width: 0; }
  .field-label { line-height: 14px; }
  .hint { font-size: 12px; line-height: 16px; color: var(--muted-fg); }
  .input { display: block; width: 100%; min-width: 0; height: 40px; padding: 4px 10px; border: 1px solid var(--input); border-radius: var(--radius);
           background: var(--input-bg); font-size: 16px; outline: none; transition: border-color .15s, box-shadow .15s; }
  textarea.input { height: auto; min-height: 104px; padding: 8px 10px; line-height: 20px; resize: vertical; }
  select.input { padding: 4px 28px 4px 10px; appearance: none; -webkit-appearance: none; text-overflow: ellipsis;
                 background: var(--background) var(--chevron) no-repeat right 8px center / 16px; }
  .input::placeholder { color: var(--muted-fg); opacity: 1; }
  .input:focus { border-color: var(--brand); box-shadow: 0 0 0 3px var(--ring); }
  .input[aria-invalid="true"] { border-color: var(--blocked); box-shadow: 0 0 0 3px var(--invalid); }
  .checks { display: grid; gap: 12px; }
  .checks.is-row { display: flex; flex-wrap: wrap; gap: 12px 24px; }
  .check { display: grid; grid-template-columns: 16px minmax(0, 1fr); gap: 0 8px; cursor: pointer; }
  .check input { width: 16px; height: 16px; margin: 2px 0 0; accent-color: var(--brand); }
  .check .hint { grid-column: 2; }
  .size-pair { display: grid; grid-template-columns: minmax(0, 1fr) auto minmax(0, 1fr); align-items: center; gap: 8px; color: var(--muted-fg); }
  .size-pair .input { color: var(--foreground); }
  .stepper { display: grid; grid-template-columns: auto minmax(0, 1fr) auto; gap: 8px; }
  .stepper .input { text-align: center; }
  details summary { width: max-content; cursor: pointer; border-radius: var(--radius-sm); }
  details .grid { margin-top: 16px; }
  .tabs { display: inline-grid; grid-auto-flow: column; grid-auto-columns: 1fr; height: 40px; padding: 3px; border-radius: var(--radius); background: var(--muted); }
  .tabs label, .tabs button { position: relative; display: grid; place-items: center; padding: 0 12px; border: 1px solid transparent; border-radius: var(--radius-md);
                              background: none; color: var(--muted-fg); white-space: nowrap; cursor: pointer; transition: color .15s, background-color .15s; }
  .tabs .is-checked { background: var(--background); color: var(--foreground); box-shadow: var(--shadow); }
  :root[data-theme="dark"] .tabs .is-checked { border-color: var(--input); }
  .tabs input { position: absolute; opacity: 0; pointer-events: none; }
  .tabs input:focus-visible + span { outline: 2px solid var(--brand); outline-offset: 5px; border-radius: 2px; }

  /* buttons */
  .btn { display: inline-flex; align-items: center; justify-content: center; gap: 6px; height: 40px; padding: 0 12px; border: 1px solid transparent;
         border-radius: var(--radius); background: none; white-space: nowrap; cursor: pointer; user-select: none; -webkit-user-select: none;
         transition: background-color .15s, border-color .15s, box-shadow .15s; }
  .btn:focus-visible { outline: none; border-color: var(--brand); box-shadow: 0 0 0 3px var(--ring); }
  .btn:active:not(:disabled) { transform: translateY(1px); }
  .btn:disabled { opacity: .5; cursor: default; }
  .btn-primary { background: var(--primary); color: var(--primary-fg); }
  .btn-primary:hover:not(:disabled) { background: var(--primary-hover); }
  .btn-outline { border-color: var(--input); background: var(--background); }
  .btn-outline:hover:not(:disabled), .btn-ghost:hover:not(:disabled) { background: var(--muted); }
  .btn-icon { width: 40px; padding: 0; }
  .btn-sm { height: 32px; padding: 0 10px; font-size: 13px; border-radius: var(--radius-md); }
  .btn-sm.btn-icon { width: 32px; padding: 0; }

  /* what the page says */
  .badge { display: inline-flex; align-items: center; padding: 2px 6px; border-radius: var(--radius-md); font-size: 12px; line-height: 16px; font-weight: 600; white-space: nowrap; }
  .is-done { background: var(--done-bg); color: var(--done); } .is-active { background: var(--active-bg); color: var(--active); }
  .is-waiting { background: var(--waiting-bg); color: var(--waiting); } .is-blocked { background: var(--blocked-bg); color: var(--blocked); }
  .is-idle { background: var(--idle-bg); color: var(--idle); }
  .notice { padding: 8px 12px; border-radius: var(--radius-md); background: var(--muted); white-space: pre-line; overflow-wrap: anywhere; }
  .notice.is-ok { background: var(--done-bg); color: var(--done); }
  .notice.is-bad { background: var(--blocked-bg); color: var(--blocked); }
  .notice.is-warn { background: var(--waiting-bg); color: var(--waiting); }
  .setup { display: grid; gap: 8px; padding: 16px 16px 0; }
  .setup:empty { display: none; }
  .empty { padding: 24px 16px; border: 1px dashed var(--border); border-radius: var(--radius); text-align: center; color: var(--muted-fg); }
  .empty b { display: block; margin-bottom: 4px; font-weight: 600; color: var(--foreground); }
  .actionbar .notice { max-height: 30vh; overflow-y: auto; }
  .target { font-size: 12px; line-height: 16px; color: var(--muted-fg); }
  .target.is-away { color: var(--waiting); }
  .progress { height: 4px; overflow: hidden; border-radius: 2px; background: var(--muted); }
  .progress-bar { width: 0; height: 100%; background: var(--brand); transition: width .2s; }

  /* printers */
  .printers { display: grid; gap: 8px; grid-template-columns: minmax(0, 1fr); }
  .printer { position: relative; display: block; cursor: pointer; }
  .printer input { position: absolute; opacity: 0; pointer-events: none; }
  .printer-box, .device { display: grid; grid-template-columns: 16px minmax(0, 1fr) auto; gap: 2px 10px; align-content: start; align-items: start; padding: 10px 12px; }
  .printer-box { height: 100%; border: 1px solid var(--border); border-radius: var(--radius); transition: background-color .15s, border-color .15s; }
  .printer:hover .printer-box { background: var(--muted); }
  .printer.is-selected .printer-box { border-color: var(--brand); box-shadow: inset 0 0 0 1px var(--brand); }
  .printer input:focus-visible + .printer-box { outline: 2px solid var(--brand); outline-offset: 2px; }
  .printer .icon, .device .icon { margin-top: 2px; }
  .printer-name { font-weight: 600; overflow-wrap: anywhere; }
  .printer-meta, .printer-detail { grid-column: 2 / -1; font-size: 12px; line-height: 16px; color: var(--muted-fg); overflow-wrap: anywhere; }
  .printer-detail.is-problem { color: var(--blocked); }

  /* files */
  .dropzone { display: grid; justify-items: center; gap: 10px; padding: 24px 16px; border: 1px dashed var(--input); border-radius: var(--radius); text-align: center;
              cursor: pointer; transition: border-color .15s, background-color .15s; }
  .dropzone:hover { border-color: var(--brand); }
  .dropzone.is-over { border-color: var(--brand); background: var(--brand-bg); }
  .list { border: 1px solid var(--border); border-radius: var(--radius); }
  .list > li + li { border-top: 1px solid var(--border); }
  .files { margin-top: 12px; }
  .files:empty { display: none; }
  .dropzone .icon { color: var(--muted-fg); }
  .dropzone b { font-weight: 600; }
  .file { display: flex; align-items: center; gap: 10px; padding: 4px 4px 4px 12px; }
  .file .icon { color: var(--muted-fg); }
  .file-name { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  #file-fields { margin-top: 16px; }

  /* the preview */
  .preview-head { display: flex; align-items: center; justify-content: space-between; height: 20px; margin-bottom: 12px; }
  .label-sheet { --ar: 1.333; position: relative; display: grid; place-items: center; overflow: hidden; width: min(100%, calc(420px * var(--ar)), 420px);
                 aspect-ratio: var(--ar); background: #ffffff; color: #5c646e; border: 1px solid var(--input); border-radius: 2px; }
  .label-sheet img { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: contain; cursor: zoom-in; }
  .label-sheet.is-busy img { opacity: .5; }
  .label-sheet-text { max-width: 280px; padding: 12px; text-align: center; font-size: 12px; line-height: 16px; }
  .label-caption { margin-top: 8px; font-size: 12px; line-height: 16px; color: var(--muted-fg); }
  .area-preview .notice { margin-top: 12px; font-size: 12px; line-height: 16px; }
  dialog { width: min(1000px, calc(100vw - 32px)); max-height: calc(100vh - 32px); padding: 0; overflow: auto; border: 1px solid var(--border); border-radius: 11px;
           background: var(--card); color: var(--foreground); }
  dialog::backdrop { background: rgba(10, 20, 32, .5); }
  .dialog-head { display: flex; align-items: center; justify-content: space-between; padding: 8px 8px 8px 16px; }
  dialog img { display: block; max-width: calc(100% - 32px); max-height: calc(100vh - 112px); margin: 0 auto 16px; background: #ffffff; border: 1px solid var(--border); }

  /* jobs */
  #all-jobs { margin-top: 8px; }
  .job { display: grid; grid-template-columns: minmax(0, 1fr) auto; gap: 2px 8px; align-items: center; padding: 8px 12px; }
  .job-name { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .job-meta { font-size: 12px; line-height: 16px; color: var(--muted-fg); font-variant-numeric: tabular-nums lining-nums; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .job-note { grid-column: 1 / -1; font-size: 12px; line-height: 16px; color: var(--blocked); }
  .job .btn { height: 24px; padding: 0 8px; justify-self: end; font-size: 12px; }

  /* addresses for other devices */
  .addr { display: grid; grid-template-columns: minmax(0, 1fr) auto; gap: 6px 8px; align-items: center; margin-top: 16px; }
  .addr-name { grid-column: 1 / -1; }
  .addr code { padding: 8px 10px; border-radius: var(--radius); background: var(--muted); font: 12px/16px ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; overflow-wrap: anywhere; }

  /* scanned pages */
  .scan-pages { display: grid; gap: 12px; grid-template-columns: repeat(auto-fill, minmax(120px, 1fr)); margin-top: 16px; }
  .scan-pages:empty { display: none; }
  .scan-page { overflow: hidden; border: 1px solid var(--border); border-radius: var(--radius); }
  .scan-page img { display: block; width: 100%; aspect-ratio: 210 / 297; object-fit: contain; background: #ffffff; }
  .scan-page-bar { display: flex; align-items: center; padding: 2px 2px 2px 10px; border-top: 1px solid var(--border); font-size: 12px; }
  .scan-page-bar span { flex: 1; }

  @media (max-width: 899.98px) {
    .actionbar .btn-primary { flex: 1 1 160px; }
    .target { flex-basis: 100%; }
    .field .tabs, .section > .tabs { display: grid; }
  }
  @media (min-width: 640px) {
    .grid:not(.is-stack) { grid-template-columns: repeat(2, minmax(0, 1fr)); }
    .grid.is-three { grid-template-columns: repeat(3, minmax(0, 1fr)); }
    .is-three > .is-wide { grid-column: auto; }
    .printers { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  }
  @media (min-width: 900px) {
    .sidebar { display: flex; }
    .tabbar, .topbar .wordmark { display: none; }
    .topbar { justify-content: flex-end; padding: 0 16px; }
    .page-head { position: sticky; top: 0; z-index: 1; padding: 16px 24px; }
    .page-body { padding: 24px; }
    .setup { padding: 24px 24px 0; }
    .actionbar { padding: 12px 24px; }
    .offline { padding: 8px 24px; }
  }
  @media (min-width: 900px) and (pointer: fine) {  /* with a mouse, everything can be a little smaller */
    .input { height: 32px; font-size: 14px; }
    .btn, .tabs { height: 32px; }
    .btn-icon { width: 32px; }
    .btn-sm { height: 28px; }
    .btn-sm.btn-icon { width: 28px; }
    .actionbar .btn { height: 36px; }
    .actionbar .btn-primary { min-width: 144px; }
  }
  @media (max-width: 1099.98px) {
    .area-label .section { padding: 0; border-top: 0; }
    .area-form > .section:last-child, .area-form > div:not([hidden]) > .section:last-child { padding-bottom: 0; }
    .area-preview, .area-label, .area-jobs { padding-top: 20px; border-top: 1px solid var(--border); }
  }
  @media (min-width: 1100px) {
    .page-body.has-side { grid-template-columns: minmax(0, 56rem) 320px; grid-template-rows: auto 1fr; gap: 0 32px; }
    .page-body.is-single { grid-template-columns: minmax(0, 56rem); }
    .has-side .area-form { grid-column: 1; grid-row: 1; }
    .has-side .area-label { grid-column: 1; grid-row: 2; }
    .has-side .side { display: grid; gap: 24px; align-content: start; grid-column: 2; grid-row: 1 / 3; }
  }
  @media (prefers-reduced-motion: reduce) { * { transition: none !important; } }
</style>
</head>
<body>
<!-- The icons are from Lucide (lucide.dev). ISC License, Copyright (c) 2026 Lucide Icons and Contributors: Permission to use, copy, modify,
  and/or distribute this software for any purpose with or without fee is hereby granted, provided that the above copyright notice and this
  permission notice appear in all copies. THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH REGARD TO THIS SOFTWARE
  INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT, INDIRECT, OR
  CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR
  OTHER TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
  Some of them come from Feather. The MIT License, Copyright (c) 2013-present Cole Bemis: Permission is hereby granted, free of charge, to any
  person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction,
  including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and
  to permit persons to whom the Software is furnished to do so, subject to the following conditions: The above copyright notice and this
  permission notice shall be included in all copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY
  OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
  NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
  OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE. -->
<svg class="sprite" aria-hidden="true">
  <symbol id="i-file-text" viewBox="0 0 24 24"><path d="M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z"/><path d="M14 2v5a1 1 0 0 0 1 1h5"/><path d="M10 9H8"/><path d="M16 13H8"/><path d="M16 17H8"/></symbol>
  <symbol id="i-plane" viewBox="0 0 24 24"><path d="M17.8 19.2 16 11l3.5-3.5C21 6 21.5 4 21 3c-1-.5-3 0-4.5 1.5L13 8 4.8 6.2c-.5-.1-.9.1-1.1.5l-.3.5c-.2.5-.1 1 .3 1.3L9 12l-2 3H4l-1 1 3 2 2 3 1-1v-3l3-2 3.5 5.3c.3.4.8.5 1.3.3l.5-.2c.4-.3.6-.7.5-1.2"/></symbol>
  <symbol id="i-package" viewBox="0 0 24 24"><path d="M11 21.73a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73z"/><path d="M12 22V12"/><polyline points="3.29 7 12 12 20.71 7"/><path d="m7.5 4.27 9 5.15"/></symbol>
  <symbol id="i-scan-line" viewBox="0 0 24 24"><path d="M3 7V5a2 2 0 0 1 2-2h2"/><path d="M17 3h2a2 2 0 0 1 2 2v2"/><path d="M21 17v2a2 2 0 0 1-2 2h-2"/><path d="M7 21H5a2 2 0 0 1-2-2v-2"/><path d="M7 12h10"/></symbol>
  <symbol id="i-printer" viewBox="0 0 24 24"><path d="M6 18H4a2 2 0 0 1-2-2v-5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2h-2"/><path d="M6 9V3a1 1 0 0 1 1-1h10a1 1 0 0 1 1 1v6"/><rect x="6" y="14" width="12" height="8" rx="1"/></symbol>
  <symbol id="i-tag" viewBox="0 0 24 24"><path d="M12.586 2.586A2 2 0 0 0 11.172 2H4a2 2 0 0 0-2 2v7.172a2 2 0 0 0 .586 1.414l8.704 8.704a2.426 2.426 0 0 0 3.42 0l6.58-6.58a2.426 2.426 0 0 0 0-3.42z"/><circle cx="7.5" cy="7.5" r=".5" fill="currentColor"/></symbol>
  <symbol id="i-sun" viewBox="0 0 24 24"><circle cx="12" cy="12" r="4"/><path d="M12 2v2"/><path d="M12 20v2"/><path d="m4.93 4.93 1.41 1.41"/><path d="m17.66 17.66 1.41 1.41"/><path d="M2 12h2"/><path d="M20 12h2"/><path d="m6.34 17.66-1.41 1.41"/><path d="m19.07 4.93-1.41 1.41"/></symbol>
  <symbol id="i-moon" viewBox="0 0 24 24"><path d="M20.985 12.486a9 9 0 1 1-9.473-9.472c.405-.022.617.46.402.803a6 6 0 0 0 8.268 8.268c.344-.215.825-.004.803.401"/></symbol>
  <symbol id="i-upload" viewBox="0 0 24 24"><path d="M12 3v12"/><path d="m17 8-5-5-5 5"/><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/></symbol>
  <symbol id="i-download" viewBox="0 0 24 24"><path d="M12 15V3"/><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><path d="m7 10 5 5 5-5"/></symbol>
  <symbol id="i-x" viewBox="0 0 24 24"><path d="M18 6 6 18"/><path d="m6 6 12 12"/></symbol>
  <symbol id="i-copy" viewBox="0 0 24 24"><rect width="14" height="14" x="8" y="8" rx="2" ry="2"/><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/></symbol>
  <symbol id="i-maximize-2" viewBox="0 0 24 24"><path d="M15 3h6v6"/><path d="m21 3-7 7"/><path d="m3 21 7-7"/><path d="M9 21H3v-6"/></symbol>
  <symbol id="i-arrow-left" viewBox="0 0 24 24"><path d="m12 19-7-7 7-7"/><path d="M19 12H5"/></symbol>
  <symbol id="i-arrow-right" viewBox="0 0 24 24"><path d="M5 12h14"/><path d="m12 5 7 7-7 7"/></symbol>
  <symbol id="i-arrow-up" viewBox="0 0 24 24"><path d="m5 12 7-7 7 7"/><path d="M12 19V5"/></symbol>
  <symbol id="i-arrow-down" viewBox="0 0 24 24"><path d="M12 5v14"/><path d="m19 12-7 7-7-7"/></symbol>
</svg>

<aside class="sidebar" aria-label="Menu">
  <div class="sidebar-head"><span class="wordmark">Print server</span></div>
  <nav class="nav" aria-label="Sections">
    <div>
      <p class="nav-title" id="nav-print">Print</p>
      <ul aria-labelledby="nav-print">
        <li><a href="#/file" data-nav="file"><svg class="icon" aria-hidden="true"><use href="#i-file-text"/></svg>Files</a></li>
        <li><a href="#/airline" data-nav="airline"><svg class="icon" aria-hidden="true"><use href="#i-plane"/></svg>Airline label</a></li>
        <li><a href="#/tofrom" data-nav="tofrom"><svg class="icon" aria-hidden="true"><use href="#i-package"/></svg>To / From label</a></li>
      </ul>
    </div>
    <div>
      <p class="nav-title" id="nav-devices">Devices</p>
      <ul aria-labelledby="nav-devices">
        <li><a href="#/scan" data-nav="scan"><svg class="icon" aria-hidden="true"><use href="#i-scan-line"/></svg>Scan</a></li>
        <li><a href="#/printers" data-nav="printers"><svg class="icon" aria-hidden="true"><use href="#i-printer"/></svg>Printers</a></li>
      </ul>
    </div>
  </nav>
  <a class="sidebar-foot" href="#/printers"><b id="server-name">Print server</b><span class="muted" id="printer-count">Connecting…</span></a>
</aside>

<div class="frame">
  <header class="topbar">
    <span class="wordmark">Print server</span>
    <button class="btn btn-ghost btn-sm btn-icon" id="theme" type="button"></button>
  </header>
  <p class="offline" id="offline" role="alert" hidden></p>

  <main>
    <div class="scroll" id="scroll">
      <div class="page-head">
        <div>
          <h1 id="title"></h1>
          <p class="muted" id="subtitle"></p>
        </div>
        <button class="btn btn-outline" id="al-new" type="button" data-in="airline" hidden title="Clears the form for the next shipment">New</button>
        <button class="btn btn-outline" id="tf-clear" type="button" data-in="tofrom" hidden title="Clears the whole form">Clear</button>
      </div>
      <div class="setup" id="setup" aria-live="polite"></div>

      <div class="page-body has-side" data-in="file airline tofrom" hidden>
        <div class="area-form">
          <section class="section is-first" aria-labelledby="printers-title">
            <div class="section-head"><h2 id="printers-title">Printer</h2></div>
            <div class="printers" id="printers" role="radiogroup" aria-labelledby="printers-title"></div>
            <p class="empty" id="no-printers" hidden></p>
          </section>

          <section class="section" data-in="file" aria-labelledby="files-title" hidden>
            <div class="section-head"><h2 id="files-title">Files</h2></div>
            <div class="dropzone" id="drop" tabindex="0" role="button" aria-describedby="types">
              <svg class="icon" aria-hidden="true"><use href="#i-upload"/></svg>
              <span><b>Choose files</b> or drag them here</span>
              <span class="hint" id="types"></span>
            </div>
            <input id="picker" type="file" multiple hidden>
            <ul class="list files" id="files" aria-label="Files to print"></ul>
            <div class="grid is-three" id="file-fields">
              <label class="field"><span class="field-label">Copies</span>
                <input class="input" id="copies" type="number" min="1" max="99" value="1" inputmode="numeric"></label>
              <label class="field" id="pages-field"><span class="field-label">Pages</span>
                <input class="input" id="pages" type="text" placeholder="All, or 1-3, 5" autocomplete="off"></label>
              <div class="field is-wide" id="color-field" hidden>
                <span class="field-label" id="color-label">Color</span>
                <div class="tabs" role="radiogroup" aria-labelledby="color-label">
                  <label class="is-checked"><input type="radio" name="color" value="color" checked><span>Color</span></label>
                  <label><input type="radio" name="color" value="mono"><span>Black &amp; white</span></label>
                </div>
              </div>
              <label class="field is-wide" id="sides-field" hidden><span class="field-label">Sides</span>
                <select class="input" id="sides">
                  <option value="one">One-sided</option>
                  <option value="long">Two-sided, long edge</option>
                  <option value="short">Two-sided, short edge</option>
                </select></label>
            </div>
          </section>

          <div id="airline" data-in="airline" hidden>
            <section class="section" aria-labelledby="awb-title">
              <div class="section-head"><h2 id="awb-title">Air waybill</h2>
                <p>What is printed on the label. Only the code, the AWB number and the total are needed.</p></div>
              <div class="grid is-three">
                <label class="field"><span class="field-label">Airline code</span>
                  <input class="input" id="al-code" inputmode="numeric" maxlength="3" placeholder="141" autocomplete="off"></label>
                <label class="field"><span class="field-label">Airline name</span>
                  <input class="input" id="al-name" list="al-names" maxlength="40" placeholder="FLY DUBAI" autocomplete="off"></label>
                <label class="field is-wide"><span class="field-label">AWB number (8 digits)</span>
                  <input class="input" id="al-awb" inputmode="numeric" maxlength="14" placeholder="1234 5675" autocomplete="off"></label>
                <label class="field"><span class="field-label">Destination</span>
                  <input class="input" id="al-dest" maxlength="12" placeholder="DXB" autocomplete="off" autocapitalize="characters"></label>
                <label class="field"><span class="field-label">Origin</span>
                  <input class="input" id="al-origin" maxlength="12" placeholder="BOM" autocomplete="off" autocapitalize="characters"></label>
                <label class="field"><span class="field-label">Total no. of pkts</span>
                  <input class="input" id="al-pieces" type="number" min="1" max="99999" inputmode="numeric" placeholder="10"></label>
                <label class="field"><span class="field-label">Gross weight (KGS)</span>
                  <input class="input" id="al-weight" inputmode="decimal" maxlength="13" placeholder="250" autocomplete="off"></label>
                <label class="field is-wide"><span class="field-label">HAWB number</span>
                  <input class="input" id="al-hawb" maxlength="24" autocomplete="off"></label>
                <label class="field is-wide"><span class="field-label">Company name</span>
                  <input class="input" id="al-company" list="al-companies" maxlength="40" autocomplete="off"></label>
              </div>
              <datalist id="al-names"></datalist>
              <datalist id="al-companies"></datalist>
            </section>
            <section class="section" aria-labelledby="count-title">
              <div class="section-head"><h2 id="count-title">Labels to print</h2></div>
              <div class="grid is-three">
                <label class="field is-wide"><span class="field-label">How many labels to print?</span>
                  <input class="input" id="al-count" type="number" min="1" max="10000" inputmode="numeric" placeholder="e.g. 50"></label>
                <label class="field" id="al-from-field" hidden><span class="field-label">Start at box no.</span>
                  <input class="input" id="al-from" type="number" min="1" max="99999" inputmode="numeric" placeholder="1"></label>
                <label class="field" id="al-copies-field" hidden><span class="field-label">Copies of each</span>
                  <input class="input" id="al-copies" type="number" min="1" max="99" inputmode="numeric" placeholder="1"></label>
              </div>
              <div class="checks">
                <label class="check"><input type="checkbox" id="al-serial"><span>Serialization</span>
                  <span class="hint">The barcode of each label ends with its own box number (…00001, …00002) instead of the total.</span></label>
                <label class="check"><input type="checkbox" id="al-box"><span>Box serial</span>
                  <span class="hint">Also prints “BOX 3 / 10” on each label.</span></label>
              </div>
            </section>
          </div>

          <div id="tofrom" data-in="tofrom" hidden>
            <section class="section" aria-labelledby="party-title">
              <div class="section-head"><h2 id="party-title">Addresses</h2></div>
              <div class="grid">
                <div class="grid is-stack">
                  <label class="field"><span class="field-label">Consignee name (to)</span>
                    <input class="input" id="tf-to-name" maxlength="100" placeholder="Client Company Ltd." autocomplete="off"></label>
                  <label class="field"><span class="field-label">Consignee address</span>
                    <textarea class="input" id="tf-to-address" rows="4" maxlength="300" placeholder="Street&#10;City, Postal Code&#10;Country"></textarea></label>
                </div>
                <div class="grid is-stack">
                  <label class="field"><span class="field-label">Shipper / Exporter name (from)</span>
                    <input class="input" id="tf-from-name" maxlength="100" placeholder="Your Company LLC" autocomplete="off"></label>
                  <label class="field"><span class="field-label">Shipper / Exporter address</span>
                    <textarea class="input" id="tf-from-address" rows="4" maxlength="300" placeholder="Street&#10;City, Postal Code&#10;Country"></textarea></label>
                </div>
              </div>
            </section>
            <section class="section" aria-labelledby="packets-title">
              <div class="section-head"><h2 id="packets-title">Labels to print</h2></div>
              <div class="grid">
                <label class="field"><span class="field-label">Invoice number</span>
                  <input class="input" id="tf-invoice" maxlength="40" placeholder="INV-001" autocomplete="off"></label>
                <label class="field"><span class="field-label">Packet range</span>
                  <input class="input" id="tf-packets" maxlength="30" placeholder="1-25/180 or 152/188" autocomplete="off" aria-describedby="tf-hint">
                  <span class="hint" id="tf-hint"></span></label>
              </div>
            </section>
          </div>
        </div>

        <div class="area-label" id="label-panel" hidden>
          <section class="section" aria-labelledby="label-title">
            <div class="section-head"><h2 id="label-title">Label settings</h2><p>Remembered for this printer when you print.</p></div>
            <div class="grid">
              <label class="field"><span class="field-label">Size of one label</span><select class="input" id="lb-size"></select></label>
              <div class="field" id="lb-custom" hidden>
                <span class="field-label" id="lb-custom-label">Width × height (mm)</span>
                <span class="size-pair" role="group" aria-labelledby="lb-custom-label">
                  <input class="input" id="lb-w" type="number" min="10" max="220" step="0.1" inputmode="decimal" aria-label="Label width in millimetres">×
                  <input class="input" id="lb-h" type="number" min="5" max="600" step="0.1" inputmode="decimal" aria-label="Label height in millimetres"></span>
              </div>
              <label class="field"><span class="field-label">Label stock</span>
                <select class="input" id="lb-media">
                  <option value="gap">Gaps between labels</option>
                  <option value="mark">Black mark on back</option>
                  <option value="continuous">Continuous roll</option>
                </select></label>
              <label class="field"><span class="field-label">Darkness</span><select class="input" id="lb-dark"></select></label>
              <label class="field"><span class="field-label">Rotate</span>
                <select class="input" id="lb-rotate">
                  <option value="auto">Automatic</option>
                  <option value="0">Not rotated</option>
                  <option value="90">90° clockwise</option>
                  <option value="180">180° (upside down)</option>
                  <option value="270">90° counter-clockwise</option>
                </select></label>
            </div>
            <div class="grid" id="lb-position">
              <div class="field"><label class="field-label" for="lb-shx">Move left / right (mm)</label>
                <span class="stepper">
                  <button class="btn btn-outline btn-icon" type="button" data-step="lb-shx" data-by="-0.5" aria-label="Move 0.5 mm to the left"><svg class="icon" aria-hidden="true"><use href="#i-arrow-left"/></svg></button>
                  <input class="input" id="lb-shx" type="number" min="-10" max="10" step="0.1" inputmode="decimal" placeholder="0" aria-describedby="lb-position-hint">
                  <button class="btn btn-outline btn-icon" type="button" data-step="lb-shx" data-by="0.5" aria-label="Move 0.5 mm to the right"><svg class="icon" aria-hidden="true"><use href="#i-arrow-right"/></svg></button></span></div>
              <div class="field"><label class="field-label" for="lb-shy">Move up / down (mm)</label>
                <span class="stepper">
                  <button class="btn btn-outline btn-icon" type="button" data-step="lb-shy" data-by="-0.5" aria-label="Move 0.5 mm up"><svg class="icon" aria-hidden="true"><use href="#i-arrow-up"/></svg></button>
                  <input class="input" id="lb-shy" type="number" min="-10" max="10" step="0.1" inputmode="decimal" placeholder="0" aria-describedby="lb-position-hint">
                  <button class="btn btn-outline btn-icon" type="button" data-step="lb-shy" data-by="0.5" aria-label="Move 0.5 mm down"><svg class="icon" aria-hidden="true"><use href="#i-arrow-down"/></svg></button></span></div>
              <p class="hint span-all" id="lb-position-hint">Is the print not in the middle of the label, or is an edge cut off? Move it the other way
                with the arrows, then check with “Print test label”.</p>
            </div>
            <div class="checks is-row" id="lb-toggles" data-in="file">
              <label class="check"><input type="checkbox" id="lb-trim"><span>Cut off blank margins</span></label>
              <label class="check"><input type="checkbox" id="lb-dither"><span>Photo mode (shades as dots)</span></label>
            </div>
            <details class="advanced">
              <summary>Advanced</summary>
              <div class="grid is-three">
                <label class="field is-wide"><span class="field-label">Printer language</span><select class="input" id="lb-lang"></select></label>
                <label class="field"><span class="field-label">Resolution</span><select class="input" id="lb-dpi"></select></label>
                <label class="field" id="lb-gap-field"><span class="field-label">Gap (mm)</span>
                  <input class="input" id="lb-gap" type="number" min="0.5" max="25" step="0.5" inputmode="decimal"></label>
              </div>
            </details>
            <div class="actions label-actions">
              <button class="btn btn-outline" id="print-test" type="button"
                      title="Prints a label with its edges, a TOP marker and the size, to check the printer">Print test label</button>
              <button class="btn btn-outline" id="calibrate" type="button"
                      title="The printer feeds a few labels to measure them. Do this after loading a new roll">Calibrate</button>
            </div>
          </section>
        </div>

        <div class="side">
          <section class="area-preview" id="preview" aria-labelledby="preview-title" hidden>
            <div class="preview-head"><h2 id="preview-title">Preview</h2>
              <button class="btn btn-ghost btn-sm btn-icon" id="enlarge" type="button" aria-label="Show the preview larger" hidden><svg class="icon" aria-hidden="true"><use href="#i-maximize-2"/></svg></button></div>
            <div class="label-sheet" id="label-sheet">
              <img id="label-img" alt="Preview of the label as it will print" hidden>
              <span class="label-sheet-text" id="label-sheet-text"></span>
            </div>
            <p class="label-caption" id="label-caption"></p>
            <p class="notice is-warn" id="label-hint" role="status" hidden></p>
          </section>

          <section class="area-jobs" aria-labelledby="jobs-title">
            <div class="section-head"><h2 id="jobs-title">Recent jobs</h2></div>
            <ul class="list" id="jobs" hidden></ul>
            <p class="empty" id="no-jobs">Nothing printed yet.</p>
            <button class="btn btn-ghost btn-sm" id="all-jobs" type="button" hidden></button>
          </section>
        </div>
      </div>

      <div class="page-body is-single" data-in="scan" hidden>
        <section class="section is-first" aria-labelledby="scan-title">
          <div class="section-head"><h2 id="scan-title">Scanner</h2><p id="scan-hint"></p></div>
          <div class="grid is-three" id="scan-controls" hidden>
            <label class="field is-wide" id="scanner-label"><span class="field-label">Scanner</span><select class="input" id="scanner"></select></label>
            <label class="field"><span class="field-label">Quality</span><select class="input" id="dpi"></select></label>
            <label class="field" id="scan-color-label"><span class="field-label">Color</span><select class="input" id="scan-color"></select></label>
          </div>
        </section>
        <section class="section" aria-labelledby="scanned-title">
          <div class="section-head is-row"><h2 id="scanned-title">Scanned pages</h2>
            <button class="btn btn-ghost btn-sm" id="clear-pages" type="button" hidden>Remove all</button></div>
          <ul class="scan-pages" id="scan-pages"></ul>
          <p class="empty" id="no-pages">The pages you scan appear here. Save them as one PDF, or each as a picture.</p>
        </section>
      </div>

      <div class="page-body is-single" data-in="printers" hidden>
        <section class="section is-first" aria-labelledby="devices-title">
          <div class="section-head"><h2 id="devices-title">Set up on this print server</h2><p id="add-printer"></p></div>
          <ul class="list" id="devices"></ul>
        </section>
        <section class="section" id="share" aria-labelledby="share-title" hidden>
          <div class="section-head"><h2 id="share-title">Print from other devices</h2>
            <p>Phones and tablets on this network find the printers by themselves. To add one on a computer, use its address.</p></div>
          <div class="tabs" role="group" aria-label="Computer">
            <button type="button" data-scheme="ipp">Mac &amp; Linux</button>
            <button type="button" data-scheme="http">Windows</button>
          </div>
          <ul id="addr-list"></ul>
        </section>
      </div>
    </div>

    <div class="actionbar" data-in="file airline tofrom" hidden>
      <div class="notice" id="msg" role="status" aria-live="polite" hidden></div>
      <div class="progress" id="bar-wrap" hidden><div class="progress-bar" id="bar"></div></div>
      <div class="actions">
        <button class="btn btn-primary" id="print" type="button" disabled>
          <svg class="icon" aria-hidden="true"><use href="#i-printer"/></svg><span id="print-label">Print</span></button>
        <button class="btn btn-outline" id="tf-pdf" type="button" data-in="tofrom" hidden>
          <svg class="icon" aria-hidden="true"><use href="#i-download"/></svg>Download PDF</button>
        <p class="target" id="print-target"></p>
      </div>
    </div>
    <div class="actionbar" id="scan-bar" data-in="scan" hidden>
      <div class="notice" id="scan-msg" role="status" aria-live="polite" hidden></div>
      <div class="actions">
        <button class="btn btn-primary" id="scan" type="button">
          <svg class="icon" aria-hidden="true"><use href="#i-scan-line"/></svg><span id="scan-label">Scan page</span></button>
        <button class="btn btn-primary" id="save-pdf" type="button" hidden>
          <svg class="icon" aria-hidden="true"><use href="#i-download"/></svg>Save as PDF</button>
      </div>
    </div>
  </main>

  <nav class="tabbar" aria-label="Sections">
    <a href="#/file" data-nav="file"><svg class="icon" aria-hidden="true"><use href="#i-file-text"/></svg>Files</a>
    <a href="#/airline" data-nav="airline"><svg class="icon" aria-hidden="true"><use href="#i-plane"/></svg>Airline</a>
    <a href="#/tofrom" data-nav="tofrom"><svg class="icon" aria-hidden="true"><use href="#i-package"/></svg>To / From</a>
    <a href="#/scan" data-nav="scan"><svg class="icon" aria-hidden="true"><use href="#i-scan-line"/></svg>Scan</a>
    <a href="#/printers" data-nav="printers"><svg class="icon" aria-hidden="true"><use href="#i-printer"/></svg>Printers</a>
  </nav>
</div>

<dialog id="large" aria-labelledby="large-title">
  <div class="dialog-head"><h2 id="large-title">Preview</h2>
    <button class="btn btn-ghost btn-sm btn-icon" id="large-close" type="button" aria-label="Close"><svg class="icon" aria-hidden="true"><use href="#i-x"/></svg></button></div>
  <img id="large-img" alt="Preview of the label as it will print">
</dialog>

<script>
const $ = id => document.getElementById(id);
const esc = s => String(s).replace(/[&<>"']/g, c => ({"&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"}[c]));
const icon = name => `<svg class="icon" aria-hidden="true"><use href="#i-${name}"/></svg>`;
const fmtSize = n => n >= 1048576 ? (n / 1048576).toFixed(1) + " MB" : Math.max(1, Math.round(n / 1024)) + " KB";
const plural = (n, one, many) => n === 1 ? "1 " + one : `${n} ${many || one + "s"}`;
const store = {  // the browser may refuse storage (private mode); everything works without it
  get(k) { try { return localStorage.getItem(k); } catch (_) { return null; } },
  set(k, v) { try { localStorage.setItem(k, v); } catch (_) {} },
  read(k) { try { return JSON.parse(this.get(k)) || {}; } catch (_) { return {}; } },
};

const SECTIONS = {
  file: ["Files", "Print documents, pictures and ready-made labels."],
  airline: ["Airline label", "The air cargo label, with the barcode of the air waybill."],
  tofrom: ["To / From label", "Consignee, shipper, invoice and packet number."],
  scan: ["Scan", "Turn paper into a PDF or a picture."],
  printers: ["Printers", "What is connected, and how to print from other devices."],
};
const STATES = {idle: ["Ready", "is-done"], printing: ["Printing", "is-active"], off: ["Not connected", "is-idle"], silent: ["Not answering", "is-blocked"],
  stuck: ["Not printing", "is-blocked"], stopped: ["Needs attention", "is-blocked"], unknown: ["Unknown", "is-idle"]};
const JOB_STATES = {printing: ["In queue", "is-active"], waiting: ["Waiting", "is-waiting"], sent: ["Sent", "is-done"],
  cancelled: ["Cancelled", "is-idle"], stopped: ["Stopped", "is-blocked"]};

let section = "file";
let printers = [], loaded = false, online = true, autoDetect = true;
const choice = store.read("printers"), automatic = {};  // the printer of each section: chosen there, or picked by current()
if (!choice.file && store.get("printer")) choice.file = store.get("printer");  // (as earlier versions of this page kept it)
let chosen = [];
let sending = false;
let maxMb = 100;
let fileTypes = {paper: [], label: [], office: false};
let labelFor = null, previewKey = "", previewOf = "", previewTimer = 0, previewSeq = 0, previewUrl = "";
let scheme = store.get("scheme") === "http" ? "http" : "ipp";
let airlineMaster = {airlines: [], companies: []}, masterLoaded = false;

const noticeTimers = {};
function setNotice(el, text, kind, seconds) {  // seconds: it goes away by itself after that time
  clearTimeout(noticeTimers[el.id]);
  el.textContent = text || "";
  el.className = "notice" + (kind ? " is-" + kind : "");
  el.hidden = !text;
  if (seconds) noticeTimers[el.id] = setTimeout(() => setNotice(el, ""), seconds * 1000);
}

const drawn = {};
function draw(id, html) {  // only if something changed, so that clicks and the focus are not lost every three seconds
  if (drawn[id] === html) return;
  drawn[id] = html;
  const el = $(id), active = document.activeElement, key = el.contains(active) && active.dataset.key;
  el.innerHTML = html;
  const again = key && [...el.querySelectorAll("[data-key]")].find(e => e.dataset.key === key);
  if (again) again.focus();
}

async function post(url, form) {
  try { return await (await fetch(url, {method: "POST", body: form})).json(); }
  catch (_) { return {error: "Could not reach the print server."}; }
}

async function download(url, form, name) {  // saves what the server answers; returns the name of the file
  const r = await fetch(url, {method: "POST", body: form}).catch(() => { throw new Error("Could not reach the print server."); });
  if (!r.ok) throw new Error((await r.json().catch(() => ({}))).error || "Could not make the PDF.");
  const a = document.createElement("a");
  a.href = URL.createObjectURL(await r.blob());
  a.download = (/filename="([^"]+)"/.exec(r.headers.get("Content-Disposition") || "") || [])[1] || name;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 60000);
  return a.download;
}

// ---------------------------------------------------------------- sections, each with its own address (#/file, #/airline, ...)
function openSection() {
  const asked = location.hash.replace(/^#\/?/, "");
  const last = store.get("section") || (store.get("labelmode") === "airline" ? "airline" : "");
  section = SECTIONS[asked] ? asked : SECTIONS[last] ? last : "file";
  if (section !== asked) history.replaceState(null, "", "#/" + section);
  if (section !== "printers") store.set("section", section);  // where the page opens the next time
  const [title, subtitle] = SECTIONS[section];
  $("title").textContent = title;
  $("subtitle").textContent = subtitle;
  document.title = title + " · Print server";
  document.querySelectorAll("[data-nav]").forEach(a => {
    if (a.dataset.nav === section) a.setAttribute("aria-current", "page"); else a.removeAttribute("aria-current");
  });
  document.querySelectorAll("[data-in]").forEach(el => { el.hidden = !el.dataset.in.split(" ").includes(section); });
  setNotice($("msg"), "");
  $("scroll").scrollTop = 0;
  if (section === "airline") loadMaster();
  showPrinters();
}
window.addEventListener("hashchange", openSection);

// ---------------------------------------------------------------- the theme
function showThemeButton() {
  const other = document.documentElement.dataset.theme === "dark" ? "light" : "dark";
  $("theme").innerHTML = icon(other === "light" ? "sun" : "moon");
  $("theme").setAttribute("aria-label", `Switch to ${other} theme`);
  $("theme").onclick = () => {
    document.documentElement.dataset.theme = other;
    store.set("theme", other);
    showThemeButton();
  };
}
new MutationObserver(showThemeButton).observe(document.documentElement, {attributeFilter: ["data-theme"]});  // the device's own theme changed
showThemeButton();

// ---------------------------------------------------------------- printers
const offered = () => section === "airline" ? printers.filter(p => p.label) : printers;  // only a label printer can print the airline label

function current() {  // the printer of this section: the one chosen here, else the one that fits best
  const list = offered(), named = name => list.find(p => p.name === name);
  if (named(choice[section])) return named(choice[section]);
  if (!named(automatic[section]) && list.length) {  // kept from then on: it must not change while someone fills in the form
    const rank = p => (p.connected === false ? 0 : 4) + (p.default ? 2 : 0) + (p.label ? 0 : 1);
    automatic[section] = [...list].sort((a, b) => rank(b) - rank(a))[0].name;
  }
  return named(automatic[section]) || null;
}

function about(p) {  // what kind of printer it is
  return (p.label ? ["Label printer", p.label.language_name, p.label.dpi + " dpi"] : [p.color ? "Color" : "Black & white", p.duplex ? "two-sided" : ""])
    .filter(Boolean).join(" · ");
}

function printerFace(p) {
  const [state, kind] = STATES[p.state] || STATES.stopped;
  return `${icon(p.label ? "tag" : "printer")}<span class="printer-name">${esc(p.info)}</span><span class="badge ${kind}">${state}</span>` +
    `<span class="printer-meta">${esc(about(p))}</span>` +
    (p.detail ? `<span class="printer-detail${kind === "is-blocked" ? " is-problem" : ""}">${esc(p.detail)}</span>` : "");
}

function showPrinters() {
  const list = offered(), p = current();
  draw("printers", list.map(q => `<label class="printer" data-name="${esc(q.name)}">` +
    `<input type="radio" name="printer" value="${esc(q.name)}" data-key="${esc(q.name)}"><span class="printer-box">${printerFace(q)}</span></label>`).join(""));
  document.querySelectorAll("#printers .printer").forEach(el => {
    const on = !!p && el.dataset.name === p.name;
    el.classList.toggle("is-selected", on);
    el.querySelector("input").checked = on;
  });
  draw("devices", printers.map(q => `<li class="device" data-name="${esc(q.name)}">${printerFace(q)}</li>`).join(""));
  $("devices").hidden = !printers.length;
  const how = autoDetect ? "Plug it into the Raspberry Pi with a USB cable and switch it on: it is then set up by itself."
    : "Plug it into the Raspberry Pi with a USB cable, switch it on and run the installer again.";
  const quiet = !loaded || !online || $("setup").querySelector("[data-state=working], [data-state=failed]");  // (the notice says more)
  $("no-printers").hidden = !!quiet || list.length > 0;
  $("add-printer").textContent = printers.length ? "One more printer? " + how : quiet ? "" : "No printer is set up yet. " + how;
  draw("no-printers", printers.length ? `<b>No label printer is set up yet.</b> The airline label needs one, such as a TSC or a Zebra. ${how}`
    : `<b>No printer is set up yet.</b> ${how}`);
  const count = answer => printers.filter(q => q.connected === answer).length, on = count(true), off = count(false);  // (the others: nobody knows)
  $("printer-count").textContent = !online ? "Can't be reached" : !loaded ? "Connecting…" : !printers.length ? "No printer yet" :
    plural(printers.length, "printer") + (on === printers.length ? (on > 1 ? ", all connected" : ", connected") : on + off === printers.length ? `, ${on} connected` : off ? `, ${off} not connected` : "");
  showOptions();
}

$("printers").addEventListener("change", e => {
  if (e.target.name !== "printer") return;
  choice[section] = e.target.value;
  store.set("printers", JSON.stringify(choice));
  showPrinters();
});

// New printers: being set up, just set up, or why that did not work
let setupSig = "";
const SETUP_TEXTS = {
  working: n => [`Setting up ${n.name}… This can take a few minutes if its driver has to be downloaded first.`, ""],
  ready: n => [`${n.name} is ready.`, "ok"],
  failed: n => [`${n.name} is connected but could not be set up.${n.reason ? " " + n.reason : ""}`, "bad"],
  silent: n => [`${n.name} does not answer, so it cannot print. Switch it off, wait 10 seconds and switch it on again. If that does not help, try another USB cable or port.`, "bad"],
};

function renderSetup(list) {
  const sig = JSON.stringify(list);
  if (sig === setupSig) return;  // so that screen readers do not read it out again
  setupSig = sig;
  $("setup").replaceChildren(...list.filter(n => SETUP_TEXTS[n.state]).map(n => {
    const el = document.createElement("div");
    setNotice(el, ...SETUP_TEXTS[n.state](n));
    el.dataset.state = n.state;
    return el;
  }));
}

function showOptions() {  // only what the printer of this section can do
  const p = current(), lbl = !!(p && p.label);
  $("color-field").hidden = lbl || !(p && p.color);
  $("sides-field").hidden = lbl || !(p && p.duplex);
  if (lbl || !(p && p.color)) setColor("color");
  if (lbl || !(p && p.duplex)) $("sides").value = "one";
  $("label-panel").hidden = !lbl;
  $("calibrate").hidden = !(lbl && p.label.calibrate);
  $("types").textContent = (lbl ? "PDF, images, printer command files (ZPL, TSPL, EPL)" : "PDF, images, text") +
    (fileTypes.office ? ", Word, Excel, PowerPoint" : "") + " · up to " + maxMb + " MB";
  $("picker").accept = (lbl ? fileTypes.label : fileTypes.paper).map(t => "." + t).join(",");
  const away = !!p && p.connected === false;
  $("print-target").textContent = !p ? "" : away ? `${p.info} is not connected. What you print now waits until it is back.` : "to " + p.info;
  $("print-target").classList.toggle("is-away", away);
  if (lbl && labelFor !== p.name) {
    labelFor = p.name;
    loadLabelControls(p.label);
  }
  showLabel();
  showButtons();
}

function setColor(value) {
  document.querySelectorAll("input[name=color]").forEach(input => {
    input.checked = input.value === value;
    input.parentElement.classList.toggle("is-checked", input.checked);
  });
}
document.querySelectorAll("input[name=color]").forEach(input => input.addEventListener("change", () => setColor(input.value)));
const colorChoice = () => (document.querySelector("input[name=color]:checked") || {value: "color"}).value;

// ---------------------------------------------------------------- printing
function showButtons() {
  const p = current();
  $("print").disabled = sending || !p || (section === "file" && !chosen.length);
  for (const id of ["print-test", "calibrate", "al-new", "tf-pdf", "tf-clear"]) $(id).disabled = sending;
  $("print-label").textContent = sending ? "Sending…" : section === "airline" ? airlineButton() : section === "tofrom" ? tofromButton() :
    chosen.length > 1 ? `Print ${chosen.length} files` : "Print";
}
const sentTo = p => `to ${p.info}.` + (p.connected === false ? " It is not connected now: this prints by itself as soon as it is back." : "");

$("print").onclick = () => ({file: printFiles, airline: printAirline, tofrom: printTofrom})[section]();

function missing(id, text) {  // says what is still needed, right where it goes
  $(id).setAttribute("aria-invalid", "true");
  setNotice($("msg"), text, "bad");
  $(id).focus();
}

function given(input) {  // the field that was missing is being filled in
  if (!input.getAttribute("aria-invalid")) return;
  input.removeAttribute("aria-invalid");
  setNotice($("msg"), "");
}

async function sendLabels(url, form, done) {
  sending = true;
  setNotice($("msg"), "");
  showButtons();
  const data = await post(url, form);
  sending = false;
  if (data.ok) done(data); else setNotice($("msg"), data.error || "That did not work.", "bad");
  showButtons();
  refresh();
}

// ---------------------------------------------------------------- files
function renderFiles() {
  draw("files", chosen.map((f, i) => `<li class="file">${icon("file-text")}<span class="file-name">${esc(f.name)}</span>` +
    `<span class="small muted">${fmtSize(f.size)}</span>` +
    `<button class="btn btn-ghost btn-sm btn-icon" type="button" data-i="${i}" data-key="${i}" aria-label="Remove ${esc(f.name)}">${icon("x")}</button></li>`).join(""));
  showButtons();
  showPreview();
}

function addFiles(list) {
  if (!list.length) return;
  chosen.push(...list);
  setNotice($("msg"), "");
  renderFiles();
}

$("drop").onclick = () => $("picker").click();
$("drop").onkeydown = e => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); $("picker").click(); } };
$("picker").onchange = e => { addFiles([...e.target.files]); e.target.value = ""; };
$("files").onclick = e => {
  const btn = e.target.closest("button[data-i]");
  if (btn) { chosen.splice(+btn.dataset.i, 1); renderFiles(); }
};
// Anywhere on the page: a file dropped beside the box must not replace the page
document.addEventListener("dragover", e => { e.preventDefault(); $("drop").classList.add("is-over"); });
document.addEventListener("dragleave", e => { if (!e.relatedTarget) $("drop").classList.remove("is-over"); });
document.addEventListener("drop", e => {
  e.preventDefault();
  $("drop").classList.remove("is-over");
  if (section === "file") addFiles([...e.dataTransfer.files]);
});

function printFiles() {
  const p = current();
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
    sending = false;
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
      if (sent) lines.push(`Sent ${p.label ? plural(labels, "label") + (copies > 1 ? ` × ${copies} copies` : "") : plural(sent, "file")} ${sentTo(p)}`);
      failed.forEach(r => lines.push(`${r.name}: ${r.error}`));
      setNotice($("msg"), lines.join("\n"), failed.length ? "bad" : "ok", failed.length ? 0 : 10);
      const bad = new Set(failed.map(r => r.name));  // keep only failed files, to retry them
      chosen = chosen.filter(f => bad.has(f.name));
    }
    renderFiles();
    refresh();
  };
  sending = true;
  $("bar").style.width = "0";
  $("bar-wrap").hidden = false;
  setNotice($("msg"), "");
  renderFiles();
  xhr.send(form);
}

// ---------------------------------------------------------------- label printers
const LABEL_SIZES = [["100x75", "100 × 75 mm (4 × 3 in)"], ["100x150", "100 × 150 mm (4 × 6 in)"], ["100x100", "100 × 100 mm (4 × 4 in)"],
  ["100x50", "100 × 50 mm (4 × 2 in)"], ["75x50", "75 × 50 mm (3 × 2 in)"], ["60x40", "60 × 40 mm"], ["50x30", "50 × 30 mm"],
  ["50x25", "50 × 25 mm (2 × 1 in)"], ["40x30", "40 × 30 mm"], ["101.6x76.2", "101.6 × 76.2 mm (exactly 4 × 3 in)"],
  ["101.6x152.4", "101.6 × 152.4 mm (exactly 4 × 6 in)"], ["custom", "Other size…"]];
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
const addFields = (form, fields) => Object.entries(fields).forEach(([k, v]) => form.append(k, v));
const addLabelFields = form => addFields(form, labelFields());
const mmText = n => String(Math.round(n * 100) / 100);

function showLabel() {  // what depends on the settings of the label: the fields that go with them, the preview, warnings
  const p = current(), l = p && p.label;
  let hint = "";
  if (l) {
    const f = labelFields(), w = +f.width_mm, h = +f.height_mm, language = f.language || l.detected;
    $("lb-custom").hidden = $("lb-size").value !== "custom";
    $("lb-gap-field").hidden = f.media !== "gap";
    if (!l.ready) hint = "Printing PDFs and images on a label printer needs the python3-pil and ghostscript packages. Run the installer again.";
    else if (!["tspl", "zpl", "epl"].includes(language)) hint = "This printer's command language is not known, so only files that already hold printer commands (.zpl, .tspl, .epl, .prn) can be sent. If it understands TSPL, ZPL or EPL, choose it under Advanced.";
    else if (l.head_mm && w > l.head_mm + 0.5) hint = `This printer prints up to ${mmText(l.head_mm)} mm wide, so the edge of a ${mmText(w)} mm label would be cut off.`;
    else if (section === "airline" && h > w * 1.05) hint = "The airline label is made for a wide label such as 100 × 75 mm. On a tall label it prints small.";
  }
  $("label-hint").textContent = hint;
  $("label-hint").hidden = !hint;
  showPreview();
}

function onLabelChange(e) {
  if (e.target.id === "lb-size" && e.target.value !== "custom") {  // keep the custom fields in step, so "Other size…" starts from here
    const [w, h] = e.target.value.split("x");
    $("lb-w").value = w;
    $("lb-h").value = h;
  }
  showLabel();
}
$("label-panel").addEventListener("change", onLabelChange);
$("label-panel").addEventListener("input", e => { if (e.target.type === "number") onLabelChange(e); });
$("label-panel").addEventListener("click", e => {
  const btn = e.target.closest("button[data-step]");
  if (!btn) return;
  const input = $(btn.dataset.step), moved = Math.round(((+input.value || 0) + +btn.dataset.by) * 10) / 10;
  input.value = Math.max(-10, Math.min(10, moved)) || "";
  showLabel();
});

async function labelAction(url, busy, done) {
  const p = current();
  if (!(p && p.label)) return;
  const form = new FormData();
  form.append("printer", p.name);
  addLabelFields(form);
  setNotice($("msg"), busy);
  const data = await post(url, form);
  setNotice($("msg"), data.ok ? done.replace("{printer}", p.info) : data.error || "That did not work.", data.ok ? "ok" : "bad");
  refresh();
}
$("print-test").onclick = () => labelAction("/api/label/test", "Sending a test label…",
  "Test label sent to {printer}. \"TOP\" should be at the top, and the border should show on all four sides of one label. " +
  "Not in the middle? Move it with the arrows. Upside down? Set Rotate to 180°. Over two labels? Set the size of one label.");
$("calibrate").onclick = () => labelAction("/api/label/calibrate", "Starting calibration…",
  "Calibrating {printer}: it feeds a few labels to measure them. Wait until it stops, then print.");

// ---------------------------------------------------------------- the preview
const A4 = [297, 210];
const fileNumbers = new WeakMap();
let filesSeen = 0;
function fileNumber(f) {  // to tell two files with the same name apart
  if (!fileNumbers.has(f)) fileNumbers.set(f, ++filesSeen);
  return fileNumbers.get(f);
}

function sheetSize() {  // of what the preview shows, in mm
  const p = current();
  if (!(p && p.label)) return A4;
  const f = labelFields();
  return [+f.width_mm, +f.height_mm];
}

function sheetText() {
  const p = current(), [w, h] = sheetSize();
  return !(p && p.label) ? "A4 page" : w > 0 && h > 0 ? `${mmText(w)} × ${mmText(h)} mm` : "";
}

function showPreview() {  // draws it again if anything that it shows has changed
  const p = current(), lbl = p && p.label, on = section === "tofrom" || !!lbl;  // (paper printers print files as they are)
  $("preview").hidden = !on;
  if (!on || !loaded || section === "scan" || section === "printers") return;
  const what = section === "airline" ? {...airlineFields(), count: "", copies: ""} : section === "tofrom" ? tofromFields() :
    [chosen[0] ? fileNumber(chosen[0]) : 0, $("pages").value];
  const key = JSON.stringify([section, lbl ? [p.name, labelFields()] : "", what]);
  if (key === previewKey) return;
  previewKey = key;
  const [w, h] = sheetSize();
  if (w > 0 && h > 0) $("label-sheet").style.setProperty("--ar", (w / h).toFixed(4));
  clearTimeout(previewTimer);
  if (previewOf === section) {
    previewTimer = setTimeout(refreshPreview, 350);  // not for every letter that is typed
  } else {  // another section: what it showed there is gone at once
    previewOf = section;
    showSheet("", "", sheetText());
    refreshPreview();
  }
}

function showSheet(url, text, caption) {
  const img = $("label-img");
  if (previewUrl && previewUrl !== url) URL.revokeObjectURL(previewUrl);
  previewUrl = url;
  if (url) img.src = url; else img.removeAttribute("src");
  img.hidden = $("enlarge").hidden = !url;
  $("label-sheet-text").textContent = text || "";
  $("label-sheet").classList.remove("is-busy");
  $("label-caption").textContent = caption;
}

async function refreshPreview() {
  const p = current(), lbl = !!(p && p.label), file = chosen[0] || null, seq = ++previewSeq, form = new FormData();
  const ask = section === "airline" ? airlineMissing() && "Fill in the airline code, the AWB number and the total number of pieces to see the label here" :
    section === "tofrom" ? tofromMissing() && "Fill in the form to see the label here" : !file && "Choose a file to see here how it will print";
  if (ask) { showSheet("", ask, sheetText()); return; }
  if (p) form.append("printer", p.name);
  if (lbl) addLabelFields(form);
  let url = "/api/label/preview";
  if (section === "airline") {
    addFields(form, airlineFields());
    url = "/api/label/airline/preview";
  } else if (section === "tofrom") {
    addFields(form, tofromFields());
    url = "/api/tofrom/preview";
  } else {
    form.append("file", file);
    form.append("pages", $("pages").value);
  }
  const count = section === "tofrom" ? packetCount() : 0;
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
    const pages = count || +(r.headers.get("X-Label-Pages") || 1);
    showSheet(URL.createObjectURL(blob), "", sheetText() + (lbl ? " · black is printed" : "") + (pages > 1 ? ` · label 1 of ${pages}` : ""));
  } else if (data.native) {
    showSheet("", "This file already holds printer commands, so it is sent as it is. There is no preview.", "");
  } else {
    showSheet("", data.error || "No preview available.", "");
  }
}

$("pages").addEventListener("input", showPreview);  // the pages decide which label the preview shows, and how many there are

$("enlarge").onclick = $("label-img").onclick = () => {
  if (!previewUrl) return;
  if (!$("large").showModal) { window.open(previewUrl); return; }  // (an old browser)
  $("large-img").src = previewUrl;
  $("large").showModal();
};
$("large-close").onclick = () => $("large").close();
$("large").onclick = e => { if (e.target === $("large")) $("large").close(); };  // beside it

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

function airlineMissing() {  // what is still needed to draw a label: [field, text]; the server checks the rest
  const f = airlineFields(), digits = f.awb.replace(/\D/g, "");
  if (digits.length !== 11 && !/^\d{3}$/.test(f.code)) return ["al-code", "Enter the airline code: the 3 digits in front of the AWB number."];
  if (digits.length !== 11 && digits.length !== 8) return ["al-awb", "Enter the AWB number: the 8 digits after the airline code."];
  if (!(Number.isInteger(+f.pieces) && +f.pieces >= 1)) return ["al-pieces", "Enter the total number of packets of this AWB."];
  return null;
}

function airlineCount() {  // how many labels to print; 0: not said yet
  const count = +$("al-count").value;
  return Number.isInteger(count) && count >= 1 ? count : 0;
}

function airlineWhich() {  // what will be printed, in words
  const f = airlineFields(), count = airlineCount(), first = +(f.from || 1), copies = +(f.copies || 1);
  if (!airlineNumbered()) return plural(count, "label");
  return (count === 1 ? `label ${first}` : `labels ${first}–${first + count - 1}`) + (copies > 1 ? ` × ${copies}` : "");
}
const airlineButton = () => airlineCount() ? "Print " + airlineWhich() : "Print labels";

function showNumbered() {  // which box to start at, and copies of each, only make sense when the labels have numbers
  $("al-from-field").hidden = $("al-copies-field").hidden = !airlineNumbered();
}

function saveAirline() {
  const f = airlineFields(), keep = {serialize: f.serialize, boxserial: f.boxserial};
  AIRLINE_SAVED.forEach(k => { keep[k] = f[k]; });
  store.set("airline", JSON.stringify(keep));
}

function restoreAirline() {
  const saved = store.read("airline");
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
  given(e.target);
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
  showButtons();
  showPreview();
}
$("airline").addEventListener("input", onAirlineInput);
$("airline").addEventListener("change", e => {
  if (e.target.id === "al-awb") {  // 1234 5675 reads easier than 12345675
    const digits = e.target.value.replace(/\D/g, "");
    if (digits.length === 8) e.target.value = digits.slice(0, 4) + " " + digits.slice(4);
  }
  onAirlineInput(e);
});

$("al-new").onclick = () => {
  Object.values(AIRLINE_IDS).forEach(id => { $(id).value = ""; $(id).removeAttribute("aria-invalid"); });
  $("al-name").dataset.auto = "";
  $("al-serial").checked = $("al-box").checked = false;
  showNumbered();
  saveAirline();
  setNotice($("msg"), "");
  showButtons();
  showPreview();
  $("al-code").focus();
};

function printAirline() {
  const p = current(), needed = airlineMissing(), form = new FormData(), which = airlineWhich();
  if (needed) return missing(...needed);
  if (!airlineCount()) return missing("al-count", "How many labels do you want to print?");
  form.append("printer", p.name);
  addLabelFields(form);
  addFields(form, airlineFields());
  sendLabels("/api/label/airline", form, () => {
    setNotice($("msg"), `Sent ${which} ${sentTo(p)}`, "ok", 10);
    $("al-count").value = "";  // asked again for the next ones, so that a second click does not print them twice
    loadMaster(true);
  });
}

// ---------------------------------------------------------------- To / From labels
const TOFROM_IDS = {to_name: "tf-to-name", to_address: "tf-to-address", from_name: "tf-from-name", from_address: "tf-from-address",
  invoice: "tf-invoice", packets: "tf-packets"};
const TOFROM_NEEDED = {to_name: "Enter the name of the consignee.", to_address: "Enter the address of the consignee.",
  from_name: "Enter the name of the shipper.", from_address: "Enter the address of the shipper.", invoice: "Enter the invoice number."};

function tofromFields() {
  const f = {};
  for (const [key, id] of Object.entries(TOFROM_IDS)) f[key] = $(id).value.trim();
  return f;
}

function packetCount() {  // how many labels the packet range stands for: 1-25/180 -> 25, 152/188 -> 1; 0: it is not one
  const m = /^(\d+)(?:-(\d+))?\/(\d+)$/.exec($("tf-packets").value.replace(/\s+/g, "").replace(/[–—]/g, "-"));
  if (!m) return 0;
  const first = +m[1], last = +(m[2] || m[1]), total = +m[3];
  return first >= 1 && last >= first && total >= last ? last - first + 1 : 0;
}

function tofromMissing() {
  const f = tofromFields(), key = Object.keys(TOFROM_NEEDED).find(k => !f[k]);
  if (key) return [TOFROM_IDS[key], TOFROM_NEEDED[key]];
  return packetCount() ? null : ["tf-packets", "Enter the packets as 1-25/180 (packets 1 to 25 of 180) or 152/188 (just packet 152)."];
}
const tofromButton = () => packetCount() ? "Print " + plural(packetCount(), "label") : "Print labels";

function showPacketHint() {
  $("tf-hint").textContent = packetCount() ? plural(packetCount(), "label") + ", one for each packet" : "First-last/total, or one number/total";
}

$("tofrom").addEventListener("input", e => {
  given(e.target);
  store.set("tofrom", JSON.stringify(tofromFields()));
  showPacketHint();
  showButtons();
  showPreview();
});

$("tf-clear").onclick = () => {
  if (!Object.values(tofromFields()).some(Boolean) || !confirm("Clear the whole form?")) return;
  Object.values(TOFROM_IDS).forEach(id => { $(id).value = ""; $(id).removeAttribute("aria-invalid"); });
  store.set("tofrom", "{}");
  setNotice($("msg"), "");
  showPacketHint();
  showButtons();
  showPreview();
  $("tf-to-name").focus();
};

function printTofrom() {
  const p = current(), needed = tofromMissing(), form = new FormData();
  if (needed) return missing(...needed);
  form.append("printer", p.name);
  if (p.label) addLabelFields(form);
  addFields(form, tofromFields());
  sendLabels("/api/tofrom", form, data => setNotice($("msg"), `Sent ${plural(data.labels, "label")} ${sentTo(p)}`, "ok", 10));
}

$("tf-pdf").onclick = async () => {
  const needed = tofromMissing(), form = new FormData();
  if (needed) return missing(...needed);
  addFields(form, tofromFields());
  setNotice($("msg"), "Making the PDF…");
  try {
    setNotice($("msg"), `Saved ${await download("/api/tofrom/pdf", form, "labels.pdf")}: ${plural(packetCount(), "A4 page")}, one for each packet.`, "ok", 10);
  } catch (e) {
    setNotice($("msg"), e.message, "bad");
  }
};

// ---------------------------------------------------------------- jobs
const JOBS_SHOWN = 5;
let jobs = [], allJobs = false;
function renderJobs() {
  draw("jobs", jobs.slice(0, allJobs ? jobs.length : JOBS_SHOWN).map(j => {
    const queued = j.status === "printing", p = printers.find(q => q.name === j.printer);
    const held = queued && p && ["off", "silent", "stuck", "stopped"].includes(p.state);
    const [label, kind] = JOB_STATES[held ? "waiting" : j.status] || JOB_STATES.sent;
    const meta = [j.printer_info, j.time, j.copies > 1 ? j.copies + " copies" : ""].filter(Boolean).join(" · ");
    return `<li class="job"><span class="job-name" title="${esc(j.name)}">${esc(j.name)}</span><span class="badge ${kind}">${label}</span>` +
      `<span class="job-meta" title="${esc(meta)}">${esc(meta)}</span>` +
      (queued ? `<button class="btn btn-outline" type="button" data-cancel="${j.id}" data-key="${j.id}" aria-label="Cancel ${esc(j.name)}">Cancel</button>` : "") +
      (j.note ? `<span class="job-note">${esc(j.note)}</span>` : "") + "</li>";
  }).join(""));
  $("jobs").hidden = !jobs.length;
  $("no-jobs").hidden = jobs.length > 0;
  $("all-jobs").hidden = jobs.length <= JOBS_SHOWN;
  $("all-jobs").textContent = allJobs ? "Show fewer" : `Show all ${jobs.length}`;
}
$("all-jobs").onclick = () => { allJobs = !allJobs; renderJobs(); };

$("jobs").onclick = async e => {
  const btn = e.target.closest("button[data-cancel]");
  if (!btn) return;
  btn.disabled = true;
  await fetch("/api/cancel/" + btn.dataset.cancel, {method: "POST"}).catch(() => {});
  drawn.jobs = null;  // if it could not be cancelled, the button works again
  refresh();
};

// ---------------------------------------------------------------- addresses for other devices
function renderShare() {
  $("share").hidden = !printers.length;
  document.querySelectorAll("[data-scheme]").forEach(b => {
    b.classList.toggle("is-checked", b.dataset.scheme === scheme);
    b.setAttribute("aria-pressed", b.dataset.scheme === scheme);
  });
  draw("addr-list", printers.map((p, i) => `<li class="addr"><span class="addr-name">${esc(p.info)}</span>` +
    // <wbr>: where a long address may wrap (after the host, after "/printers/")
    `<code id="addr-${i}">${scheme}://${esc(location.hostname)}:631<wbr>/printers/<wbr>${esc(p.name)}</code>` +
    `<button class="btn btn-outline" type="button" data-copy="addr-${i}" data-key="${i}">${icon("copy")}<span>Copy</span></button></li>`).join(""));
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
  const dpis = s.dpis.length ? s.dpis : [150, 300, 600];
  fillSelect($("dpi"), dpis.map(d => [d, d + " dpi" + (d <= 150 ? " (fast)" : d >= 600 ? " (slow)" : "")]),
             dpis.includes(300) ? 300 : dpis[Math.floor(dpis.length / 2)]);
  $("scan-color-label").hidden = !s.modes.length;  // unknown: let the scanner use its default
  fillSelect($("scan-color"), s.modes, "Color");
}
$("scanner").onchange = updateScanOptions;

function renderScan(scan) {
  document.querySelectorAll("[data-nav=scan]").forEach(a => { a.hidden = !scan.enabled; });
  if (!scan.enabled) {
    if (section === "scan") location.replace("#/file");
    return;
  }
  scanners = scan.scanners;
  $("scan-controls").hidden = !scanners.length;
  $("scan-hint").textContent = !scanners.length
    ? (scan.searching ? "Looking for scanners…" : "No scanner found. Check that the printer is plugged in and switched on.")
    : scan.busy && !scanning ? "The scanner is busy: someone else is scanning."
    : `Put the page face down on the glass${scanners.length < 2 ? ` of ${scanners[0].name}` : ""}, then press Scan page.`;
  showScanButtons();
  const sig = JSON.stringify(scanners);
  if (sig === scannerSig) return;  // rebuild the menus only when the scanners change
  scannerSig = sig;
  fillSelect($("scanner"), scanners.map(s => [s.device, s.name]));
  $("scanner-label").hidden = scanners.length < 2;
  updateScanOptions();
}

function showScanButtons() {
  const some = scanPages.length > 0;
  $("scan").disabled = scanning || !scanners.length;
  $("scan").className = "btn " + (some ? "btn-outline" : "btn-primary");  // one main button: scan first, then save
  $("scan-label").textContent = scanning ? "Scanning…" : some ? "Scan another page" : "Scan page";
  $("save-pdf").hidden = $("clear-pages").hidden = !some;
}

function renderPages() {
  draw("scan-pages", scanPages.map((p, i) =>
    `<li class="scan-page"><img src="/api/scan/${p.id}.jpg?thumb=1" alt="Page ${i + 1}" data-id="${p.id}">` +
    `<div class="scan-page-bar"><span>Page ${i + 1}</span><a class="btn btn-ghost btn-sm" href="/api/scan/${p.id}.jpg?download=1" download aria-label="Save page ${i + 1} as a picture">JPG</a>` +
    `<button class="btn btn-ghost btn-sm btn-icon" type="button" data-remove="${i}" aria-label="Remove page ${i + 1}">${icon("x")}</button></div></li>`).join(""));
  $("no-pages").hidden = scanPages.length > 0;
  showScanButtons();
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
  const data = await post("/api/scan", form);
  scanning = false;
  if (data.id) {
    scanPages.push({id: data.id});
    savePages();
    setNotice($("scan-msg"), `Page ${scanPages.length} scanned.`, "ok", 10);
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
    setNotice($("scan-msg"), `Saved ${await download("/api/scan/pdf", form, "scan.pdf")} (${plural(scanPages.length, "page")}).`, "ok", 10);
  } catch (e) {
    setNotice($("scan-msg"), e.message, "bad");
  }
  $("save-pdf").disabled = false;
};

$("clear-pages").onclick = () => { scanPages = []; savePages(); setNotice($("scan-msg"), ""); renderPages(); };

// ---------------------------------------------------------------- status, every few seconds
let asked = 0, answered = 0;
async function refresh() {
  const number = ++asked, abort = new AbortController(), timer = setTimeout(() => abort.abort(), 10000);
  let s = null;
  try { s = await (await fetch("/api/status", {cache: "no-store", signal: abort.signal})).json(); } catch (_) {}
  clearTimeout(timer);
  if (number < answered) return;  // a later answer is on the page already
  answered = number;
  if (s && !online) previewKey = "";  // a preview may have failed meanwhile
  online = !!s;
  $("offline").hidden = online;
  $("offline").textContent = online ? "" : "Can't reach the print server. Is the Raspberry Pi switched on, and is this device in the same network?";
  if (s) {
    loaded = true;
    printers = s.printers;
    autoDetect = s.auto_detect;
    maxMb = s.max_mb;
    fileTypes = {paper: s.types, label: s.label_types || s.types, office: s.office};
    jobs = s.jobs;
    if (s.host) $("server-name").textContent = s.host;
    renderSetup(s.setup || []);
    if (s.scan) renderScan(s.scan);
  } else {
    printers = printers.map(p => ({...p, state: "unknown", detail: "", connected: null}));  // what was true before may not be true any more
  }
  showPrinters();
  renderJobs();
  renderShare();
}

restoreAirline();
const savedTofrom = store.read("tofrom");
for (const [key, id] of Object.entries(TOFROM_IDS)) if (typeof savedTofrom[key] === "string") $(id).value = savedTofrom[key];
showPacketHint();
openSection();
renderFiles();
renderPages();
refresh();
setInterval(() => { if (!document.hidden && answered === asked) refresh(); }, 3000);  // (not while it is slow to answer)
document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });
</script>
</body>
</html>
__INDEX_HTML__
  chmod 644 "$INSTALL_DIR/app.py" "$INSTALL_DIR/index.html"
}

# Run main when executed (or piped into bash); do nothing when sourced, which the tests do.
if [[ -z ${BASH_SOURCE[0]:-} || ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
