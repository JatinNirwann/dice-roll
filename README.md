# USB Wi-Fi Print Server

Turn a USB printer into a network printer with a Raspberry Pi. Plug the printer into the Pi
and run **one script**. Afterwards, anyone on the same Wi-Fi can

- **print from a web page**: open the Pi's address, upload a file, press Print, or
- **print normally** from Windows, Mac, Linux, iPhone or Android, because the printer is
  also shared on the network, and
- **scan from the web page**, if the printer is also a scanner: scan pages and save them as
  JPG or as one PDF.

```
[ PC / phone ] --Wi-Fi/LAN--> [ Raspberry Pi: web page + shared printer ] --USB--> [ printer ]
```

## Install

Everything is in a single file, `install.sh`. On the Raspberry Pi (Raspberry Pi OS, Debian
or Ubuntu), with the printer plugged in and switched on:

```bash
sudo bash install.sh
```

Get the file onto the Pi either with `git clone https://github.com/JatinNirwann/dice-roll.git`
or by copying just that file, e.g. `scp install.sh pi@raspberrypi.local:` from your PC.

The script installs CUPS and the printer drivers, finds the USB printer and sets it up,
shares it on your network, and starts the web page as a service that comes back after every
reboot. The first run downloads a lot of driver packages, so it takes a few minutes on a Pi.
At the end it prints the addresses to use.

Re-running it is safe: it updates the app and leaves the printer alone if it is already set up.

| Option | What it does |
| --- | --- |
| `--port N` | Port of the web page. Default **9080**. The script stops early if the port is already taken. |
| `--office` | Also install LibreOffice so Word / Excel / PowerPoint files can be printed. Large download, and conversions are slow on a Pi. |
| `--reset-printer` | Delete the printer setup and detect the printer again (e.g. after switching printers). |

## Print from the web page

Open `http://<pi-address>:9080` (the script prints it; `http://<pi-hostname>.local:9080`
also works on most networks), tap **Choose files** or drop files on the page, pick copies /
pages / one- or two-sided if you need to, and press **Print**.

Supported files: PDF, PostScript, plain text and images (PNG, JPG, GIF, BMP, TIFF). With
`--office` also DOC(X), ODT, RTF, XLS(X), ODS, PPT(X), ODP. Upload limit: 100 MB.

## Scan from the web page

If the printer is an all-in-one, the page has a **Scan** section. Put the page face down on the
glass, pick the quality (300 dpi is good for documents) and color, and press **Scan page**.
Each page shows up as a thumbnail with a **JPG** download; scan more pages, then press
**Save as PDF** to get them all in one file. **Clear** starts a new document.

Scanning uses SANE, the standard Linux scanner drivers. That covers most USB scanners and
all-in-ones (the Canon MF3010 works with SANE's own `pixma` driver; no Canon download needed)
and, through `sane-airscan`, modern driverless scanners. One person scans at a time; the
page says when the scanner is busy.

## Print directly from your devices

The printer is shared as **`USB_Printer`**, with these addresses (the page also shows them,
with Copy buttons):

| Device | How |
| --- | --- |
| **iPhone / iPad / Mac** | Usually appears by itself (AirPrint). On a Mac: System Settings → Printers & Scanners → Add → *IP* tab → Protocol *IPP*, Address `<pi-address>:631`, Queue `printers/USB_Printer`. |
| **Android** | Settings → connected devices → printing → *Default Print Service* (or Mopria) finds it automatically. Otherwise add by address `ipp://<pi-address>:631/printers/USB_Printer`. |
| **Windows 10 / 11** | Settings → Printers & scanners → Add device. If it is not listed: *Add manually* → *Select a shared printer by name* → `http://<pi-address>:631/printers/USB_Printer`. Choose the *Microsoft IPP Class Driver* (or *Generic / Microsoft PS Class Driver*) if asked. |
| **Linux** | Settings → Printers → Add, or `lpadmin -p pi -E -v ipp://<pi-address>:631/printers/USB_Printer -m everywhere`. |

No driver for your printer is needed on those devices: they send PDF/image data and the
Pi's CUPS converts it for the printer.

## How it works

- `install.sh` contains everything: the installer logic and, near the bottom (`write_app`),
  the small Flask web app (`app.py`) and its page (`index.html`). Edit them there.
- The web app saves an upload to a temp file, hands it to CUPS with `lp`, and deletes it.
  Printing, drivers and format conversion are all done by CUPS.
- Modern printers are set up driverless (`ipp-usb`); older ones get a driver matched to the
  exact model from `printer-driver-all`.
- Canon lasers that no open-source driver supports (e.g. the i-SENSYS / imageCLASS MF3010) get
  Canon's own UFR II driver: the script downloads it from Canon, checks it against a pinned
  checksum, and installs it. This needs a 64-bit system (64-bit Raspberry Pi OS or Ubuntu).
- Sharing uses CUPS' built-in IPP server on port 631, announced over mDNS (avahi).
- Scanning runs SANE's `scanimage`. The web app's user is in the `scanner` group, which SANE
  allows to open supported USB scanners. Scanned pages are kept for 2 hours in the service's
  private temporary folder, then deleted.
- The web page runs as an unprivileged `usbprint` user and is installed to `/opt/usb-wifi-print`.

## Security

Both ways of printing are **open to everyone on your local network, with no login**:

- the web page (port 9080) has no password, and
- the shared printer (port 631) accepts print jobs from the same subnet only. CUPS refuses
  anything else, and remote administration of CUPS stays disabled.

Scanning has no login either: anyone on your network who opens the page can scan from the
glass. Scanned pages can only be fetched with their random ID, which only the browser that
scanned them knows, and they are deleted after 2 hours.

That is fine on a home or office network you trust. Do not forward these ports to the
internet. To switch off direct printing and keep only the web page:
`sudo cupsctl --no-share-printers`.

## Troubleshooting

**`apt-get update` shows errors (e.g. `402 Payment Required`, `is no longer signed`).** These
come from a third-party repository you added for something else. The installer warns and
carries on, because everything it needs comes from your distribution. To clean up the warning,
find the source with `grep -rl <host> /etc/apt/sources.list.d/` and fix or remove it.

**"Could not install: ..." with "unmet dependencies ... but ... is to be installed".** Your
package sources are missing Ubuntu's `noble-updates` section (the installer says so), while the
system already has libraries from it, so apt cannot install packages that need them. Scanning
is affected (it needs `acl`); printing is not. Check, then add it back:

```bash
grep -n "^Suites" /etc/apt/sources.list.d/ubuntu.sources   # shows "Suites: noble" and "Suites: noble-security"
sudo sed -i 's/^Suites: noble$/Suites: noble noble-updates noble-backports/' /etc/apt/sources.list.d/ubuntu.sources
sudo apt update
sudo ./install.sh
```

**The page says "No printer".** Check the printer is plugged in and switched on, then run
`sudo bash install.sh --reset-printer`. If it still fails, see what the Pi sees:

```bash
lsusb                              # is the printer listed at all?
lpinfo -v --include-schemes usb    # does CUPS see it?
```

**"No driver found for ...".** The installer only picks a driver that matches your exact
model (a wrong driver prints garbage). Search for yours with
`lpinfo -m | grep -i "<model>"`, and if there is a hit, set the printer up by hand:

```bash
sudo lpadmin -p USB_Printer -E -v "<usb:// URI from lpinfo -v>" -m "<driver from lpinfo -m>" \
     -o printer-is-shared=true
sudo lpadmin -d USB_Printer
```

For Canon printers the script tries Canon's own driver first (see *How it works*). If that
fails, it says why and links Canon's download page; on a 32-bit system there is no Canon driver.

Some HP printers need HP's proprietary plugin (`hp-plugin`) or a firmware file loaded at
power-on; see the HPLIP / foo2zjs documentation for your model.

**Other devices don't find the printer by themselves.** Add it by address (see the table
above). To check it is announced: `ippfind` on the Pi should list
`ipp://<hostname>.local:631/printers/USB_Printer`; if not, check
`systemctl status avahi-daemon cups`. Make sure the devices are on the same Wi-Fi/subnet
as the Pi (guest Wi-Fi networks often isolate devices from each other).

**The Scan section says "No scanner found".** Check the printer is switched on and its USB
cable is plugged into the Pi, wait a few seconds and reload the page. To see what the Pi finds:
`sudo -u usbprint scanimage -L`. If `sudo scanimage -L` finds the scanner but the first command
does not, the web app is not allowed to open it: unplug the USB cable, plug it back in, and
re-run `sudo bash install.sh`.

**A job "disappears" without printing.** The printer's last error is shown under the status
badge on the web page. For more detail: `sudo tail -n 50 /var/log/cups/error_log`.

**The web page does not load.** `systemctl status usb-wifi-print` and
`journalctl -u usb-wifi-print -n 50`.

## Uninstall

```bash
sudo systemctl disable --now usb-wifi-print
sudo rm -rf /etc/systemd/system/usb-wifi-print.service /opt/usb-wifi-print /var/lib/usb-wifi-print
sudo rm -f /etc/udev/rules.d/70-usb-wifi-print-scanner.rules
sudo userdel usbprint
sudo lpadmin -x USB_Printer
sudo cupsctl --no-share-printers
```
