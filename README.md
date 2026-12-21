# USB Wi-Fi Print Server

Turn USB printers into network printers with a Raspberry Pi. Plug the printers into the Pi
(one or several) and run **one script**. Afterwards, anyone on the same Wi-Fi can

- **print from a web page**: open the Pi's address, pick a printer, upload a file, press Print, or
- **print normally** from Windows, Mac, Linux, iPhone or Android, because every printer is
  also shared on the network, and
- **scan from the web page**, if a printer is also a scanner: scan pages and save them as
  JPG or as one PDF.

**Label and barcode printers** (TSC, Zebra and similar, such as the TSC TE244) work too: they are
recognised by their model, and the web page prints PDFs and images on their labels (see
*Label printers*).

```
[ PC / phone ] --Wi-Fi/LAN--> [ Raspberry Pi: web page + shared printers ] --USB--> [ printer 1 ]
                                                                           --USB--> [ printer 2 ]
```

## Install

Everything is in a single file, `install.sh`. On the Raspberry Pi (Raspberry Pi OS, Debian
or Ubuntu), with the printers plugged in and switched on:

```bash
sudo bash install.sh
```

Get the file onto the Pi either with `git clone https://github.com/JatinNirwann/dice-roll.git`
or by copying just that file, e.g. `scp install.sh pi@raspberrypi.local:` from your PC.

Or download and run it in one line, straight from GitHub (this works while the repository is
public; a private one answers `404` to `curl`):

```bash
curl -fsSL https://raw.githubusercontent.com/JatinNirwann/dice-roll/refs/heads/claude/determined-johnson-8li62j/install.sh | sudo bash
```

With a clone of a private repository, the one line is `git -C <clone> pull && sudo bash <clone>/install.sh`.

Either way, the script first shows what it is about to do and asks **Continue? [y/N]**; nothing
changes unless you answer `y`. To answer yes in advance (e.g. from another script), add
`--yes`; when piping from `curl`, options go after `bash -s --`, e.g.
`... | sudo bash -s -- --yes --port 9100`.

The script installs CUPS and the printer drivers, finds every USB printer and sets each one up
with its maker's driver for that exact model (label printers need no driver: see *Label printers*),
shares them on your network,
and starts the web page as a service that comes back after every reboot. The first run
downloads a lot of driver packages, so it takes a few minutes on a Pi. At the end it prints
the addresses to use.

**Adding a printer later:** plug it in, switch it on and run the script again. Re-running is
safe: printers that are already set up are left exactly as they are (their addresses do not
change), and only new ones are added.

| Option | What it does |
| --- | --- |
| `--port N` | Port of the web page. Default **9080**. The script stops early if the port is already taken. |
| `--office` | Also install LibreOffice so Word / Excel / PowerPoint files can be printed. Large download, and conversions are slow on a Pi. |
| `--reset-printer` | Remove the setup of every USB printer and set up the ones connected now again (e.g. after replacing a printer). Printers that are not connected at that moment are removed. |
| `--label-printer L` | Treat a USB printer that nothing else could set up as a label printer that speaks language `L`: `tspl` (TSC and many others), `zpl` (Zebra) or `epl` (older Zebra / Eltron). Only needed for a label printer the installer does not recognise by itself (see *Label printers*). |
| `--yes` | Do not ask for confirmation before installing. |

## Print from the web page

Open `http://<pi-address>:9080` (the script prints it; `http://<pi-hostname>.local:9080`
also works on most networks). The page shows every printer as a card with its status
(Ready, Printing, Needs attention and why, e.g. "Out of paper"):

1. **Pick the printer** (the page remembers your choice).
2. **Choose files** or drop them on the page.
3. Set copies and pages if needed. The other options follow the printer you picked:
   **Color / Black & white** for color printers (black & white uses only the black ink),
   and **one- or two-sided** for printers whose driver offers it.
4. Press **Print**. Recent jobs show which printer they went to; a job still waiting can be
   cancelled.

Supported files: PDF, PostScript, plain text and images (PNG, JPG, GIF, BMP, TIFF). With
`--office` also DOC(X), ODT, RTF, XLS(X), ODS, PPT(X), ODP. Upload limit: 100 MB.

## Label printers (TSC, Zebra, ...)

Label and barcode printers, such as the **TSC TE244**, do not understand PDF or ordinary printer
drivers: they speak their own command language (TSC: *TSPL*; Zebra: *ZPL*; older Zebra and
Eltron models: *EPL*). The installer recognises them by what the printer reports about itself
(the maker's name decides if it reports nothing), sets each one up as a **raw queue**, where CUPS
hands the data to the printer untouched, and tells the web page about it. The page then does the
converting: a PDF or an image becomes a picture of exactly one label, sent to the printer in its
own language. There is no driver to download.

On the page the printer's card says **Label printer**, with its resolution and language. Pick it and
choose a file. Instead of Pages / Color / Sides you get a preview of the label as it will print
(black is printed) and these settings, which the page remembers for that printer:

| Setting | What it does |
| --- | --- |
| **Size of one label** | Set it to the size of **one** label on the roll (measure it, or read it on the roll's box), not of the whole strip. Default 100 × 150 mm (4 × 6 inch, the usual shipping label); also 100 × 75 mm (4 × 3 inch), 100 × 100, 100 × 50, 75 × 50, 60 × 40, 50 × 30, 50 × 25 and 40 × 30 mm, or *Other size…* for any width × height. |
| **Label stock** | *Gaps between labels* (the usual kind), *Black mark on back*, or a *Continuous roll*. |
| **Darkness** | The printer's own setting, or lighter / darker. |
| **Rotate** | *Automatic* turns wide artwork a quarter turn to fit a tall label (and the reverse), as a landscape shipping label on a portrait roll needs; Word / Excel / PowerPoint pages are never turned automatically, so text stays upright. Or choose the turn yourself; *180°* if your printer's labels come out upside down. |
| **Cut off blank margins** | Crops the white around the artwork so it fills the label: an A4 PDF holding a small shipping label prints as that label. On by default. |
| **Photo mode** | Prints shades of grey as dots, for photos. Leave it off for text, barcodes and QR codes, which are sharpest without it. |
| **Advanced** | The printer language and resolution, if the detected ones are wrong, and the size of the gap between labels. |

Supported files: PDF, images (PNG, JPG, GIF, BMP, TIFF, WebP), printer command files (below) and, with
`--office`, Word / Excel / PowerPoint. A PDF with several pages prints one label per page (up to 50);
*Copies* is the number of copies of each label. Files that already hold printer commands (`.zpl`, `.tspl`, `.epl`, `.prn`, ...), for
example a label exported from your shipping software, are sent to the printer exactly as they are
and are not previewed. A `.txt` file is only treated that way if it looks like printer commands.

**The first time**, press **Print test label**. It prints a label with a border, rulers, an arrow
marked TOP and the size, so you can see at once whether size, position and direction are right: the
border should show on all four sides of *one* label, and TOP should be at the top. If it comes out
upside down, set *Rotate* to 180°. If it runs over two labels or its border is cut off, the size is
wrong (see *Troubleshooting*). The rulers have a tick every 10 mm, so you can measure a label with them. After loading a new roll, or changing the label size,
press **Calibrate**: the printer feeds a few labels to measure them (TSPL and ZPL printers; there is
nothing to calibrate on a continuous roll).

**Other makes.** A printer that reports TSPL, ZPL or EPL is set up automatically, whatever its
make. A label printer the installer can only recognise by its maker, without being told its language
(Godex, Argox, SATO, Datamax, Intermec, Honeywell, Postek), is set up as well, but until you choose
TSPL, ZPL or EPL under *Advanced* (if the printer has such an emulation: see its manual) the page can
only send it files that already hold its own commands. A label printer the installer does not
recognise at all ends with "No driver found for ..."; run

```bash
sudo bash install.sh --label-printer tspl    # or zpl, or epl
```

to set up every USB printer that nothing else could handle as a label printer of that language.

**Where it is kept.** The label printers are listed in `/var/lib/usb-wifi-print/labels.json`: the
language, the resolution (`dpi`) and the width of the print head (`head_mm`, used to warn about a
label that is wider). The installer guesses them from the model name (a TSC TE244 is 203 dpi, 108 mm);
if a guess is wrong, edit the file. It is read again at once, and running the installer again keeps
what you wrote. The settings chosen on the page are kept per printer in `label-settings.json` next to it.

**Printing from your own software** (a label designer, a shop or shipping program): add the printer
by its address on that PC (see *Print directly from your devices*) and choose the printer maker's own
driver there, for example TSC's for the TE244, not a generic one. The data it produces goes through the Pi to
the printer untouched. Phones and tablets cannot print to a label printer, because they send PDF or
pictures, which it cannot read: use the web page from the phone's browser instead.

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

Every printer is shared under its own name, for example **`HP_Ink_Tank_310`** (a printer set up
by an older version of this script keeps its name **`USB_Printer`**). The page lists each
printer's address with a Copy button, and the installer prints them at the end. Below,
`<name>` is that name:

| Device | How |
| --- | --- |
| **iPhone / iPad / Mac** | Usually appears by itself (AirPrint). On a Mac: System Settings → Printers & Scanners → Add → *IP* tab → Protocol *IPP*, Address `<pi-address>:631`, Queue `printers/<name>`. |
| **Android** | Settings → connected devices → printing → *Default Print Service* (or Mopria) finds it automatically. Otherwise add by address `ipp://<pi-address>:631/printers/<name>`. |
| **Windows 10 / 11** | Settings → Printers & scanners → Add device. If it is not listed: *Add manually* → *Select a shared printer by name* → `http://<pi-address>:631/printers/<name>`. Choose the *Microsoft IPP Class Driver* (or *Generic / Microsoft PS Class Driver*) if asked. |
| **Linux** | Settings → Printers → Add, or `lpadmin -p pi -E -v ipp://<pi-address>:631/printers/<name> -m everywhere`. |

No driver for your printer is needed on those devices: they send PDF/image data and the
Pi's CUPS converts it for the printer. (A label printer is the exception: it has no conversion
step. A PC adds it with the maker's own driver, and phones use the web page: see *Label printers*.)

## How it works

- `install.sh` contains everything: the installer logic and, near the bottom (`write_app`),
  the small Flask web app (`app.py`) and its page (`index.html`). Edit them there.
- Before installing anything, it repairs what would stop the install: it waits for a package
  install that is already running (Ubuntu's automatic updates), finishes one that was cut off,
  reinstalls packages whose files or records a power cut left empty or missing, and on Ubuntu
  adds the `<release>-updates` package source if it is missing.
- The web app saves an upload to a temp file, hands it to CUPS with `lp` for the chosen
  printer, and deletes it. Printing, drivers and format conversion are all done by CUPS; the
  page only offers the options (color, two-sided) the chosen printer's driver supports.
- Each USB printer gets its own CUPS queue, named after the printer (e.g. `HP_Ink_Tank_310`)
  and shown by its model name. If CUPS has no default printer yet, one of them becomes the
  default; the web page marks it and selects it first.
- Modern printers are set up driverless (`ipp-usb`); older ones get a driver matched to the
  exact model from `printer-driver-all`, preferring the printer maker's own driver:
  - **HP** printers get HP's own Linux driver, HPLIP (`hpcups`, or HP's PostScript driver
    where HP recommends it). HP publishes it as open source and the distribution ships it, so
    it is installed from there (the script installs it if it is missing); no download from HP
    is needed. HP models whose HPLIP driver needs HP's proprietary plug-in (some older
    LaserJets) get an open-source driver instead.
  - **Canon** lasers that no open-source driver supports (e.g. the i-SENSYS / imageCLASS
    MF3010) get Canon's own UFR II driver: the script downloads it from Canon, checks it
    against a pinned checksum, and installs it. This needs a 64-bit system (64-bit Raspberry
    Pi OS or Ubuntu).
- **Label printers** (TSC, Zebra, ...) get a raw queue (`lpadmin -m raw`) and an entry in
  `/var/lib/usb-wifi-print/labels.json`. For a PDF the web app lets Ghostscript draw each page, for an
  image it uses Pillow; either way it ends up as one black-and-white bitmap per label at the printer's
  resolution, with the artwork fitted to the label. That bitmap is written in the printer's language
  (TSPL `BITMAP`, ZPL `^GFA`, EPL `GW`, together with the label size, gap or mark, darkness and number of
  copies) and sent with `lp -o raw`, so CUPS passes it on unchanged. The language comes from the `CMD:` field of the
  printer's IEEE 1284 device id; where it is missing, from the maker (TSC: TSPL; Zebra and Eltron: ZPL, or EPL for the old
  LP / TLP 2xxx models).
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

**"Could not install: ..." with "unmet dependencies ... but ... is to be installed"** (for
example `acl : Depends: libacl1 (= 2.3.2-1build1) but 2.3.2-1build1.1 is to be installed`).
Your package sources are missing Ubuntu's `noble-updates` section, while the system already has
libraries from it, so apt cannot install packages that need them. Scanning is affected (it
needs `acl`); printing is not. On Ubuntu the installer adds the missing section by itself
(installer version 2026-12-17.3 and later; it says so before it starts), in
`/etc/apt/sources.list.d/usb-wifi-print-ubuntu-updates.sources`. To add it by hand instead:

```bash
grep -n "^Suites" /etc/apt/sources.list.d/ubuntu.sources   # shows "Suites: noble" and "Suites: noble-security"
sudo sed -i 's/^Suites: noble$/Suites: noble noble-updates noble-backports/' /etc/apt/sources.list.d/ubuntu.sources
sudo apt update
sudo bash install.sh
```

**"CUPS did not start", with `error while loading shared libraries: ... file too short` or
`... is empty, not checked`.** Some system files are empty: the Pi lost power while they were
being written (it was unplugged without shutting down, for example during the first start after
flashing, when Ubuntu installs packages), or its SD card is wearing out. The same power cut
often damages the records dpkg keeps of those packages as well, so `dpkg -S` and similar tools
may not work on them. Run `sudo bash install.sh` again (version 2026-12-17.4 or later): it finds
empty files, packages whose records are missing or empty, and libraries a program cannot load,
and reinstalls the packages they belong to. To fix the usual case by hand, reinstall by name,
which needs no records, and restart CUPS:

```bash
sudo apt-get install --reinstall avahi-daemon libavahi-common3 libavahi-core7 libavahi-client3 libdaemon0 libnss-mdns
sudo systemctl reset-failed cups cups.socket cups.path
sudo systemctl restart cups
lpstat -r                          # "scheduler is running" means it worked
```

To keep it from happening again, shut the Pi down with `sudo poweroff` and wait for the green
light to stop blinking before unplugging it, and use a proper power supply (the official one
for your Pi model). After flashing a fresh card, give the Pi a few minutes to finish its first
start before you unplug it. If files keep getting damaged, replace the SD card.

**"dpkg frontend lock was locked by another process".** Another program is installing packages;
on a fresh Ubuntu that is usually its automatic updates, which can take a long while on a Pi.
The installer waits for it (up to an hour) and then carries on. To see what it is:
`ps aux | grep -E 'apt|dpkg|unattended'`. Do not switch the Pi off meanwhile.

**A printer is missing from the page.** Check it is plugged in and switched on, then run
`sudo bash install.sh` again: it adds printers that are not set up yet. If it still does not
appear, see what the Pi sees:

```bash
lsusb                              # is the printer listed at all?
lpinfo -v --include-schemes usb    # does CUPS see it?
```

**"No driver found for ...".** The installer only picks a driver that matches your exact
model (a wrong driver prints garbage). Search for yours with
`lpinfo -m | grep -i "<model>"`, and if there is a hit, set the printer up by hand (pick a
name for it, e.g. `My_Printer`):

```bash
sudo lpadmin -p My_Printer -E -v "<usb:// URI from lpinfo -v>" -m "<driver from lpinfo -m>" \
     -D "<name to show>" -o printer-is-shared=true
```

If it is a label or barcode printer, run `sudo bash install.sh --label-printer tspl` (`zpl` for
Zebra, `epl` for older Zebra / Eltron models): see *Label printers*.

For Canon printers the script tries Canon's own driver first (see *How it works*). If that
fails, it says why and links Canon's download page; on a 32-bit system there is no Canon driver.

For HP printers the script installs HP's driver (HPLIP) if it is missing. Some older HP
LaserJets need HP's proprietary plug-in (`hp-plugin`) or a firmware file loaded at power-on;
see the HPLIP / foo2zjs documentation for your model.

**A label printer prints blank labels.** Check, in this order: that the labels are the kind the printer
expects (a *thermal-transfer* printer such as the TE244 needs a ribbon, correctly threaded, for ordinary
labels, and none for heat-sensitive direct-thermal labels); that *Darkness* is not on its lightest;
that the label size on the page is the size of the labels on the roll; and that you pressed **Calibrate**
after loading the roll. **Print test label** shows quickly what the printer does with the size you chose.

**The test label runs over two labels, or a side of its border is missing.** *Size of one label* is
bigger than the labels on the roll (the default is 4 × 6 inch). Measure one label, set that size (*Other
size…* if it is not in the list) and press **Calibrate**, then print the test label again. The rulers on
the test label have a tick every 10 mm: hold a ruler against them. If they are not 10 mm apart, the
*Resolution* under *Advanced* is wrong.

**A thin light line runs along the print**, for example through the black square of the test label. That
is the printer, not the software: a wrinkle in the ribbon, or dirt on the print head. Thread the ribbon
again so that it lies flat, and clean the print head with a cotton swab and isopropyl alcohol while the
printer is off and cool.

**A label comes out upside down, shifted, or cut off at an edge.** Upside down: set *Rotate* to 180°. Shifted
or cut off at the top or bottom: the *Label size* or *Label stock* does not match the roll, or the printer has
not been calibrated for it (press **Calibrate**). Cut off at the side: the label is wider than the print head
(the page warns about that), or the artwork is wider than the label.

**A label printer skips labels, feeds blank ones, or stops in the wrong place.** *Label stock* must be right
for the roll (gaps, black mark or continuous), and the printer has to measure that roll: press **Calibrate**.

**Other devices don't find the printers by themselves.** Add them by address (see the table
above). To check they are announced: `ippfind` on the Pi should list
`ipp://<hostname>.local:631/printers/<name>` for each; if not, check
`systemctl status avahi-daemon cups`. Make sure the devices are on the same Wi-Fi/subnet
as the Pi (guest Wi-Fi networks often isolate devices from each other).

**The Scan section says "No scanner found".** Check the printer is switched on and its USB
cable is plugged into the Pi, wait a few seconds and reload the page. To see what the Pi finds:
`sudo -u usbprint scanimage -L`. If `sudo scanimage -L` finds the scanner but the first command
does not, the web app is not allowed to open it: unplug the USB cable, plug it back in, and
re-run `sudo bash install.sh`.

**A job "disappears" without printing.** The printer's last error is shown on its card on the
web page. For more detail: `sudo tail -n 50 /var/log/cups/error_log`.

**The web page does not load.** `systemctl status usb-wifi-print` and
`journalctl -u usb-wifi-print -n 50`.

## Uninstall

```bash
sudo systemctl disable --now usb-wifi-print
sudo rm -rf /etc/systemd/system/usb-wifi-print.service /opt/usb-wifi-print /var/lib/usb-wifi-print
sudo rm -f /etc/udev/rules.d/70-usb-wifi-print-scanner.rules
sudo userdel usbprint
lpstat -v                      # lists the printers; remove each with:  sudo lpadmin -x <name>
sudo cupsctl --no-share-printers
```

If the installer added Ubuntu's updates package source
(`/etc/apt/sources.list.d/usb-wifi-print-ubuntu-updates.sources`), keep it: it is part of a
normal Ubuntu setup, and without it apt cannot install some packages.
