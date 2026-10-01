# USB Wi-Fi Print Server

Turn a USB printer into a network printer with a Raspberry Pi. Plug the printer into the
Pi, run one script, then print from any PC or phone on your network by uploading a file in
your browser.

```
[ your PC / phone ] --Wi-Fi/LAN--> [ Raspberry Pi: web page + CUPS ] --USB--> [ printer ]
```

## Install

On the Raspberry Pi (Raspberry Pi OS, Debian or Ubuntu), with the printer plugged in and
switched on:

```bash
git clone https://github.com/JatinNirwann/dice-roll.git
cd dice-roll
sudo bash install.sh
```

The script installs CUPS and the printer drivers, finds the USB printer and sets it up,
and starts the web app as a service that comes back after every reboot. The first run
downloads a lot of driver packages, so it takes a few minutes on a Pi. At the end it
prints the address to open, for example `http://192.168.1.50:8080`.

Re-running `install.sh` is safe: it updates the app and leaves the printer alone if it is
already set up.

| Option | What it does |
| --- | --- |
| `--office` | Also install LibreOffice so Word / Excel / PowerPoint files can be printed. Large download, and conversions are slow on a Pi. |
| `--port N` | Use another port than `8080`. |
| `--reset-printer` | Delete the printer setup and detect the printer again (e.g. after switching printers). |

## Use

Open the address on any device on the same network, tap **Choose files** (or drop files on
the page), pick copies / pages / one- or two-sided if you need to, and press **Print**.
You can also open `http://<pi-hostname>.local:8080`.

Supported files: PDF, PostScript, plain text and images (PNG, JPG, GIF, BMP, TIFF). With
`--office` also DOC(X), ODT, RTF, XLS(X), ODS, PPT(X), ODP. The upload limit is 100 MB.

## How it works

- `install.sh` sets everything up (see above).
- `server/app.py` is a small Flask app (served with waitress). It saves the upload to a
  temp file, hands it to CUPS with `lp`, and deletes it again. Printing, drivers and
  format conversion are all done by CUPS.
- `ipp-usb` + driverless printing is used for modern printers; older ones get a matching
  driver from `printer-driver-all`.
- The service runs as an unprivileged `usbprint` user and installs to `/opt/usb-wifi-print`.

## Security

There is **no login**: anyone who can reach the Pi's port can print on your printer. That
is fine on a home or office network you trust. Do not expose the port to the internet.

## Troubleshooting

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
sudo lpadmin -p USB_Printer -E -v "<usb:// URI from lpinfo -v>" -m "<driver from lpinfo -m>"
sudo lpadmin -d USB_Printer
```

Some HP printers need HP's proprietary plugin (`hp-plugin`) or a firmware file loaded at
power-on; see the HPLIP / foo2zjs documentation for your model.

**A job "disappears" without printing.** The printer's last error is shown under the
status badge on the page. For more detail: `sudo tail -n 50 /var/log/cups/error_log`.

**The web page does not load.** `systemctl status usb-wifi-print` and
`journalctl -u usb-wifi-print -n 50`.

## Uninstall

```bash
sudo systemctl disable --now usb-wifi-print
sudo rm -rf /etc/systemd/system/usb-wifi-print.service /opt/usb-wifi-print /var/lib/usb-wifi-print
sudo userdel usbprint
sudo lpadmin -x USB_Printer
```
