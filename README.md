# USB Wi-Fi Print Server

Turn USB printers into network printers with a Raspberry Pi. Plug the printers into the Pi
(one or several) and run **one script**. A printer you plug in later is **detected and set up by
itself**. Afterwards, anyone on the same Wi-Fi can

- **print from a web page**: open the Pi's address, pick a printer, upload a file, press Print, or
- **print normally** from Windows, Mac, Linux, iPhone or Android, because every printer is
  also shared on the network, and
- **scan from the web page**, if a printer is also a scanner: scan pages and save them as
  JPG or as one PDF.

**Label and barcode printers** (TSC, Zebra and similar, such as the TSC TE244) work too: they are
recognised by their model, and the web page prints PDFs and images on their labels, and ready-made
**airline (AWB) labels** with a barcode (see *Airline (AWB) labels*). **To / From labels** with the addresses, the
invoice and the packet number can be printed on labels or on A4 paper, or saved as a PDF (see *To / From labels*).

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
curl -fsSL https://raw.githubusercontent.com/JatinNirwann/dice-roll/main/install.sh | sudo bash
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

**Adding a printer later:** plug it in and switch it on, that is all. The Pi notices it, sets it up with
its driver and shares it (**auto detect**). The web page shows how that goes: "Setting up ...", then
"... is ready". That usually takes a minute or two (some printers need a while after they are switched on before
they answer), and longer if the driver has to be downloaded first, which needs the internet. The Pi also
**reconnects a printer that stops answering** while a job waits for it (see *Troubleshooting*). To turn both
off, run the script with `--no-auto-detect`.

**Updating, or running it again:** use the same command. That is safe: printers that are already set up are
left exactly as they are (their addresses do not change), and only new ones are added. The web page keeps
running meanwhile. The installer keeps a copy of itself, `/opt/usb-wifi-print/install.sh`, for auto detect.

| Option | What it does |
| --- | --- |
| `--port N` | Port of the web page. Default **9080**. The script stops early if the port is already taken. |
| `--office` | Also install LibreOffice so Word / Excel / PowerPoint files can be printed. Large download, and conversions are slow on a Pi. |
| `--reset-printer` | Remove the setup of every USB printer and set up the ones connected now again (e.g. after replacing a printer). Printers that are not connected at that moment are removed. |
| `--label-printer L` | Treat a USB printer that nothing else could set up as a label printer that speaks language `L`: `tspl` (TSC and many others), `zpl` (Zebra) or `epl` (older Zebra / Eltron). Only needed for a label printer the installer does not recognise by itself (see *Label printers*). |
| `--no-auto-detect` | Do not set up printers by themselves when they are plugged in later, and do not reconnect one that stops answering (also turns this off if an earlier run turned it on). |
| `--diagnose` | Install nothing and change nothing: print what the Pi sees (USB devices, whether each printer answers, what CUPS finds, set-up printers, drivers, auto detect, scanners, recent kernel messages) and, for each printer, where it gets stuck. Serial numbers are hidden and the text has no passwords, so it is safe to paste when asking for help. |
| `--yes` | Do not ask for confirmation before installing. |

## Print from the web page

Open `http://<pi-address>:9080` (the script prints it; `http://<pi-hostname>.local:9080`
also works on most networks). The page has five sections, on the left (on a phone: at the bottom):

| Section | What it is for |
| --- | --- |
| **Files** | Print PDFs, pictures and text, on paper or on labels. |
| **Airline label** | The air cargo label with its barcode, on a label printer: see *Airline (AWB) labels*. |
| **To / From label** | One label for each packet of a shipment, on labels, on paper or as a PDF: see *To / From labels*. |
| **Scan** | Turn paper into a PDF or pictures: see *Scan from the web page*. |
| **Printers** | What is connected, and the address of each printer for your other devices. |

To print a file:

1. **Pick the printer** (each section remembers your choice).
2. **Choose files** or drop them on the page.
3. Set copies and pages if needed. The other options follow the printer you picked:
   **Color / Black & white** for color printers (black & white uses only the black ink),
   and **one- or two-sided** for printers whose driver offers it.
4. Press **Print**. Recent jobs show which printer they went to; a job still waiting can be
   cancelled.

Every printer is shown with what is true at that moment:

| The page says | Meaning |
| --- | --- |
| **Ready**, **Printing** | It is connected and switched on. |
| **Not connected** | It is switched off or its USB cable is unplugged. What you print now waits, and prints by itself when the printer is back. |
| **Not answering**, **Not printing** | It is connected but does not react, or takes no data (out of labels, cover open, paused). The page says what to do. |
| **Needs attention** | It stopped, and the page says why, e.g. "Out of paper". |

The button at the top right switches between a light and a dark page; until you press it, the page follows your device.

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

On the page the printer's card says **Label printer**, with its language and resolution. Pick it under **Files** and
choose a file. Instead of Color / Sides you get a preview of the label as it will print
(black is printed; click it to see it larger) and these settings, which the page remembers for that printer:

| Setting | What it does |
| --- | --- |
| **Size of one label** | Set it to the size of **one** label on the roll (measure it, or read it on the roll's box), not of the whole strip. Default 100 × 150 mm (the usual shipping label); also 100 × 75, 100 × 100, 100 × 50, 75 × 50, 60 × 40, 50 × 30, 50 × 25 and 40 × 30 mm, exactly 4 × 3 and 4 × 6 inch, or *Other size…* for any width × height. Labels sold as "4 × 3" are usually **100 × 75 mm**, which is a little *narrower* than 4 × 3 inch (101.6 × 76.2 mm): choose 100 × 75 mm for them. |
| **Label stock** | *Gaps between labels* (the usual kind), *Black mark on back*, or a *Continuous roll*. |
| **Darkness** | The printer's own setting, or lighter / darker. |
| **Rotate** | *Automatic* turns wide artwork a quarter turn to fit a tall label (and the reverse), as a landscape shipping label on a portrait roll needs; Word / Excel / PowerPoint pages are never turned automatically, so text stays upright. Or choose the turn yourself; *180°* if your printer's labels come out upside down. It applies to every label that the page draws, too. |
| **Cut off blank margins** | Crops the white around the artwork so it fills the label: an A4 PDF holding a small shipping label prints as that label. On by default. |
| **Photo mode** | Prints shades of grey as dots, for photos. Leave it off for text, barcodes and QR codes, which are sharpest without it. |
| **Move left / right**, **Move up / down** | Moves everything the printer prints (files, test label, airline and To / From labels), for a printer that does not print in the middle of the label. Each press on an arrow is 0.5 mm; a finer number can be typed (−10 to 10 mm, minus is left / up). If the print sits too far to the right, press the left arrow, and check with *Print test label*. Whatever falls outside the label is cut off, never printed on the next one. The preview shows the shift. |
| **Advanced** | The printer language and resolution, if the detected ones are wrong, and the size of the gap between labels. |

**Borders.** "4 inch" labels are often only 100 mm wide, and many printers print a millimetre or two beside the middle, so
a border right at the edge would miss the paper. What the page draws or fits onto a label therefore stays about 4 mm away from the
left and right edge and about 3 mm from the top and bottom (less on small labels). A file that has the size of the label already
is printed in exactly its own size, so that its barcodes stay sharp, unless it comes nearer than 1 mm to an edge.

Supported files: PDF, images (PNG, JPG, GIF, BMP, TIFF, WebP), printer command files (below) and, with
`--office`, Word / Excel / PowerPoint. A PDF with several pages prints one label per page (up to 50);
*Copies* is the number of copies of each label. Files that already hold printer commands (`.zpl`, `.tspl`, `.epl`, `.prn`, ...), for
example a label exported from your shipping software, are sent to the printer exactly as they are
and are not previewed. A `.txt` file is only treated that way if it looks like printer commands.

**Pages.** To print only some pages of a PDF (or of a multi-page TIFF), type them in the *Pages* box:
`3` is page 3, `1-3` is pages 1 to 3, and `1-3, 5, 8-10` is pages 1, 2, 3, 5, 8, 9 and 10. They print in the
order of the document, each once, however you write them. Empty means all pages. The range applies to every file
you chose; a single image is its own page 1, and printer command files ignore it. The preview shows the first
page you chose. If you choose more than 50 pages, the page says so (it does not cut the job off silently):
print up to 50 at a time, for example `1-50` and then `51-100`. Paper printers take the same notation.

**The first time**, press **Print test label**. It prints a label with a border, rulers, an arrow
marked TOP and the size, so you can see at once whether size, position and direction are right: the
border should show on all four sides of *one* label, and TOP should be at the top. If it comes out
upside down, set *Rotate* to 180°. If it runs over two labels, the size is wrong. If it is not in the middle, or a side of
the border is missing, move the print with the arrows (see *Troubleshooting*). The rulers have a tick every 10 mm, so you can measure a label with them. After loading a new roll, or changing the label size,
press **Calibrate**: the printer feeds a few labels to measure them (TSPL and ZPL printers; there is
nothing to calibrate on a continuous roll).

**When the printer is switched off.** Labels that were already sent to the printer are never sent again by themselves:

- *Switched off before you print:* the job waits, and prints when the printer is switched on. (After 3 hours CUPS
  drops it, and the page says "Cancelled".)
- *Switched off in the middle of a job:* the job ends there. The printer forgets the labels that it had received but not
  printed yet, and nobody can tell from outside how many those were. So *Recent jobs* shows the job as **Stopped** and
  the number of the last label that was sent. Look at the last label that came out, for example number 12, and print
  the rest: starting at box no. `13` for numbered airline labels, or with *Pages* `13-40` for a PDF of 40 labels.
- *Switched off when everything was sent already:* the page cannot notice that (it says "Sent"). Airline labels that are
  all the same are sent at once, so this is the usual case for them. Count the labels that came out and print the rest.
- *Out of labels or ribbon, cover open, paused:* the page says "Not printing" after 20 seconds, and the job goes on by itself
  when that is solved.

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

### Airline (AWB) labels

Open **Airline label** in the menu (it picks the label printer for you). The page draws the label itself (airline
name, a Code 128 barcode, the air waybill number, destination, origin, number of pieces, weight, HAWB number
and your company name) and prints it on the label printer, as many times as you say. The preview next to the
form is the label as it prints. It is made for a wide label such as 100 × 75 mm (other sizes work: the label is
scaled to fit, but on a tall one it prints small, and the page says so).

| Field | What to enter |
| --- | --- |
| **Airline code** | The 3 digits at the start of the air waybill number, e.g. `141`. The name of an airline you printed before is filled in for you (and the code, if you type the name first). |
| **Airline name** | Printed at the top, e.g. `FLY DUBAI` (up to 40 characters). Optional. |
| **AWB number** | The 8 digits that follow the airline code, e.g. `1234 5675`. The whole 11 digits (`141-1234 5675`) can be pasted into it: the first 3 go to *Airline code*. The check digit is not verified. |
| **Destination**, **Origin** | Airport codes, e.g. `DXB`, `BOM` (up to 12 characters, printed in capitals). Optional. |
| **Total no. of pkts** | The number of boxes in the shipment, 1 to 99999. It is printed on the label; it does not decide how many labels are printed. |
| **Gross weight (KGS)** | e.g. `250` or `125.5`. Optional. |
| **HAWB number**, **Company name** | Optional text for the bottom of the label. The company names you print are remembered. |
| **Serialization**, **Box serial** | Off: every label of the shipment is the same, and the barcode ends with the total number of pieces. *Serialization* on: the barcode of each label ends with that label's box number. *Box serial* on: each label also shows "BOX 3 / 10". Switch both on for numbered boxes. |
| **How many labels to print?** | Asked every time: it is empty again after printing. The button says what will be printed, e.g. "Print 50 labels". |
| **Start at box no.**, **Copies of each** | Only with *Serialization* or *Box serial*, where each label has its own number: the number of the first label (1, if empty) and how often to print each one. 50 labels starting at box no. 51 are the labels 51 to 100. |

The barcode holds 16 digits: airline code, the 8 digits of the AWB number, and a 5-digit number (the total
number of pieces, or the box number with *Serialization*), for example `141 12345675 00010`.
Please compare these labels with what you are used to (or with your old label program's output) before you
rely on them: the layout and the way *Serialization* and *Box serial* work are modelled on screenshots of
a Windows label program and may differ in detail from yours. The page prints up to 1000 labels at a time when they differ from
each other (serialized) and up to 10000 identical ones. Identical labels are sent to the printer once, with a
repeat count, so even a big job is quick.

The airline names and companies you print are kept in `/var/lib/usb-wifi-print/airline.json`, for example
`{"airlines": {"141": "FLY DUBAI"}, "companies": ["My Company Ltd"]}`. The page offers them again next time
(`141` is the only entry to begin with). Edit the file to correct or add entries: it is read again at once, and
running the installer again leaves it alone.

### To / From labels

Address labels for the packets of a shipment, as in [label-pub](https://github.com/JatinNirwann/label-pub): consignee, shipper /
exporter, invoice number and a large "Pkt No. 1/180", one label for each packet. Open **To / From label**, fill in the form, and

- press **Print** with a **label printer**: the label is drawn for the size of your labels, the texts as large as they fit, or
- press **Print** with a **paper printer**: each label is an A4 page, landscape, or
- press **Download PDF** to save those A4 pages as one PDF. This works without any printer, too.

| Field | What to enter |
| --- | --- |
| **Consignee**, **Shipper / Exporter** | Name (up to 100 characters) and address (up to 300, in as many lines as you like). Long texts wrap and get smaller; if they still do not fit, the page says so. |
| **Invoice number** | Up to 40 characters, printed as "INV. ..." |
| **Packet range** | `1-25/180` prints packets 1 to 25 of 180, so 25 labels. `152/188` prints just packet 152. Up to 1000 labels at a time. |

All fields are needed. The labels can hold the letters of Western European languages; the page names any other letter that it
cannot print. What you typed stays in your browser until you press **Clear**.

## Scan from the web page

If the printer is an all-in-one, the page has a **Scan** section. Put the page face down on the
glass, pick the quality (300 dpi is good for documents) and color, and press **Scan page**.
Each page shows up as a thumbnail with a **JPG** download; scan more pages, then press
**Save as PDF** to get them all in one file. **Remove all** starts a new document.

Scanning uses SANE, the standard Linux scanner drivers. That covers most USB scanners and
all-in-ones (the Canon MF3010 works with SANE's own `pixma` driver; no Canon download needed)
and, through `sane-airscan`, modern driverless scanners. HP all-in-ones (e.g. the Ink Tank 310) scan
through HP's own SANE driver, `libsane-hpaio`, together with `hplip-data` (HP's table of models; without
it the driver does not know the printer can scan). The installer adds both when an HP printer is plugged in.
The driver needs the system's D-Bus service (every normal Pi OS / Ubuntu has it); if it made scanning
fail, the installer removes it again and says so. One person scans at a time; the page says when the
scanner is busy.

## Print directly from your devices

Every printer is shared under its own name, for example **`HP_Ink_Tank_310`** (a printer set up
by an older version of this script keeps its name **`USB_Printer`**). The page lists each
printer's address under **Printers**, with a Copy button, and the installer prints them at the end. Below,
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
- Whether a printer is connected: CUPS calls a USB printer idle even when it is unplugged. The web app therefore looks for
  each printer in the kernel's list of USB devices (`/sys/bus/usb/devices`), by the serial number and model in its address,
  every time the page asks. Of printers in the network it only says what CUPS says.
- The page is one file that loads nothing from the internet. Its font is Geist (SIL Open Font License 1.1), its icons are
  from Lucide (ISC license); both are inside the page.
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
  LP / TLP 2xxx models). The *Pages* range is handed to Ghostscript, which draws only those pages; the
  position setting moves each finished bitmap by whole printer dots before it is sent, so the preview
  and the print are the same picture. The test label, the airline label and the To / From label are drawn by the web app with
  Pillow (text in Liberation Sans, package `fonts-liberation`, with DejaVu as a fallback) and the Code 128 barcode is
  encoded by the app itself; a serialized job is drawn and written one label at a time, so even 1000 labels need
  little memory. For paper, the app writes the To / From labels as a PDF itself and prints it on A4, scaled down a little
  if the printer cannot print that near to the edge.
- **Sending to a label printer** is done by a small CUPS backend of its own, `/usr/lib/cups/backend/usb-label`, not by
  the one that comes with CUPS. That one is made for paper printers: when the printer is switched off in the middle of a
  job, CUPS sends the *whole* job again some minutes later, so labels come out twice. It also asks the printer who it is
  before each job, also before jobs for the *other* USB printers, which not every label printer takes well while it
  prints. `usb-label` finds the printer in the kernel's list by its USB id and serial number, asks it nothing, and counts
  the labels that it hands over (it knows the print commands of TSPL, ZPL and EPL). It keeps a note about each job in
  `/var/lib/usb-wifi-print-labels`. When CUPS is restarted in the middle of a job, as Ubuntu does at night to rotate the
  logs, the job goes on with the next label. It runs as CUPS' unprivileged user `lp`. A file in `/usr/share/cups/usb` tells CUPS to leave
  these printers alone, so `lpinfo -v` does not list them. Where the kernel does not list the USB devices (some
  containers), CUPS' own backend is used, with a setting that keeps it from sending a job twice.
- Sharing uses CUPS' built-in IPP server on port 631, announced over mDNS (avahi).
- Scanning runs SANE's `scanimage`. The web app's user is in the `scanner` group, which SANE
  allows to open supported USB scanners (a udev rule, `70-usb-wifi-print-scanner.rules`, gives HP
  all-in-ones that group too). Scanned pages are kept for 2 hours in the service's
  private temporary folder, then deleted.
- Finding printers: CUPS can search for USB printers, but it opens them one after the other and gives up after
  15 seconds, so one printer that hangs hides all the others. The installer therefore takes the list of
  connected printers from the kernel (`/sys/bus/usb/devices`) and asks all of them at the same time who they
  are. A printer that does not answer yet gets up to a minute, or three with auto detect (some take a while after
  they are switched on).
- Auto detect: a udev rule, `71-usb-wifi-print-hotplug.rules`, starts the service
  `usb-wifi-print-hotplug@<port>` whenever a USB printer is plugged in or switched on, and once for each connected
  printer when the Pi starts. The service runs the installer's copy in `/opt/usb-wifi-print` with `--hotplug`: it
  sets up printers that have no queue yet, exactly as the installer does, and ends at once if there are none. Its
  messages: `journalctl -u "usb-wifi-print-hotplug@*"`.
- Reconnecting: the service `usb-wifi-print-watch` asks CUPS every 10 seconds whether a job is waiting for a USB
  printer that CUPS cannot find. If that printer is connected but does not answer twice in a row, the service resets
  its USB connection, which to the printer is like being unplugged and plugged in again, and CUPS then sends the job. It
  does that at most twice, then the page asks for the power switch. A printer that answers is never reset, and a label
  printer is left alone altogether, because it may be printing. Its messages: `journalctl -u usb-wifi-print-watch`.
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

Auto detect sets up and shares any USB printer that somebody plugs into the Pi, and may download its driver
(from your distribution, or Canon's own, which is checked against a pinned checksum). If people you do not trust
can reach the Pi itself, turn it off with `--no-auto-detect`.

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

**A printer is missing from the page** (for example the HP Ink Tank 310). Plug it in and **switch it on**; it
should appear within a minute or two (see *Adding a printer later*). If the page says why it could not be set
up, start there. If nothing happens, ask the Pi what it sees; this changes nothing:

```bash
sudo bash /opt/usb-wifi-print/install.sh --diagnose
```

The last part of the report ("In short") says, for each printer, whether it is connected, whether it answers
and whether it is set up. The usual reasons and what to do:

- *It is plugged in but does not answer.* Switch the printer off, wait 10 seconds, switch it on and wait until its
  lights stop blinking. Plug it straight into the Pi (not through a hub) with a short cable, or try another USB
  port. A weak power supply for the Pi can also make USB devices drop out.
- *It is not in the "USB devices the kernel sees" list.* That is the cable, the USB port or the printer: try
  another cable and port, and check the printer is on.
- *It is connected but not set up.* Run the installer again and read what it says for that printer
  (for example "No driver found").

**The page says "Not connected" although the printer is switched on.** The Pi does not see it on any USB port. Check that
the cable is plugged in at both ends, try another cable and another port of the Pi (not a hub), and switch the printer off
and on. `lsusb` on the Pi lists what it sees.

**The page says "Not answering" (older versions: "Waiting for printer to become available"), or jobs start half a
minute late.** The printer has stopped answering on USB although it looks fine. It
cannot print then, and because CUPS asks the USB printers one after the other, jobs for the *other* printers have to
wait for it as well. If a job is waiting, the Pi tries to reconnect the printer by itself, which takes about a minute
(not with `--no-auto-detect`). If that does not help, switch the printer off at its power switch, wait 10 seconds and
switch it on again. Waiting jobs then print by themselves, so there is no need to send them again. Also look at the
printer's own light. If it keeps happening, try another USB cable and another USB port, and unplug the printer while
you do not need it.

**A label printer prints old labels again after it was switched off and on, or stops answering afterwards.** Update with
the one-line command (see *Install*): versions before 2026-12-23.2 sent the whole job again, and they asked the printer who
it is while it was printing. The update cancels label jobs that are still waiting, because they may be half printed; print
what is missing again.

**A label printer says "Not printing".** It has not taken any data for 20 seconds. Look at its light: labels or ribbon may be
used up, the cover may be open, or it may be paused. If none of that is the case, switch it off, wait 10 seconds and
switch it on again; the job then ends, and *Recent jobs* says up to which label it was sent.

**"No driver found for ...".** The installer only picks a driver that matches your exact
model (a wrong driver prints garbage). Search for yours with
`lpinfo -m | grep -i "<model>"`, and if there is a hit, set the printer up by hand (pick a
name for it, e.g. `My_Printer`):

```bash
sudo lpinfo --timeout 28 --include-schemes usb -v    # its address
sudo lpadmin -p My_Printer -E -v "<usb:// address from above>" -m "<driver from lpinfo -m>" \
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

**Only the right (or left, top, bottom) border is cut off, or the print is not in the middle.** First set the real size of the
labels: "4 × 3" labels are usually 100 × 75 mm, not 4 × 3 inch (101.6 × 76.2 mm). Then press **Print test label**, measure
how far the border is from the left and from the right edge of the label, and move the print by half of the difference with
the arrows of **Move left / right** (**Move up / down** for the top and the bottom). Example: 5.5 mm on the left and 2.5 mm on
the right: move it 1.5 mm to the left (three presses on the left arrow, or type −1.5). The setting is remembered for that
printer when you print, and it applies to files and all labels.

**A thin light line runs along the print**, for example through the black square of the test label. That
is the printer, not the software: a wrinkle in the ribbon, or dirt on the print head. Thread the ribbon
again so that it lies flat, and clean the print head with a cotton swab and isopropyl alcohol while the
printer is off and cool.

**A label comes out upside down, shifted, or cut off at an edge.** Upside down: set *Rotate* to 180°. Shifted
or cut off at the top or bottom: the *Label size* or *Label stock* does not match the roll, or the printer has
not been calibrated for it (press **Calibrate**); if only a millimetre or so is missing, move the print with the arrows
(see above). Cut off at the side: the label is wider than the print head (the page warns about that), or the print sits a
little off to one side (move it with the arrows).

**"This file has more than 50 pages to print."** A label job holds at most 50 labels. Choose a part of the
file with the *Pages* box (for example `1-50`, then `51-100`).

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
re-run `sudo bash install.sh`. For an HP printer, the scanner driver `libsane-hpaio` and HP's
model table `hplip-data` must be installed (`dpkg -l libsane-hpaio hplip-data`); the installer adds
them when it sees an HP printer, so run it again with the printer plugged in and switched on.
`sudo bash /opt/usb-wifi-print/install.sh --diagnose` shows the scanner part of the picture, too.

**A job "disappears" without printing.** The printer's last error is shown on its card on the
web page. For more detail: `sudo tail -n 50 /var/log/cups/error_log`.

**The web page does not load.** `systemctl status usb-wifi-print` and
`journalctl -u usb-wifi-print -n 50`.

## Uninstall

```bash
lpstat -v                      # lists the printers; remove each with:  sudo lpadmin -x <name>
sudo rm -f /etc/udev/rules.d/71-usb-wifi-print-hotplug.rules /etc/udev/rules.d/70-usb-wifi-print-scanner.rules
sudo udevadm control --reload-rules
sudo systemctl disable --now usb-wifi-print-watch usb-wifi-print
sudo rm -f /etc/systemd/system/usb-wifi-print.service /etc/systemd/system/usb-wifi-print-watch.service
sudo rm -f /etc/systemd/system/usb-wifi-print-hotplug@.service
sudo rm -f /usr/lib/cups/backend/usb-label /usr/share/cups/usb/usb-wifi-print.usb-quirks
sudo rm -rf /opt/usb-wifi-print /var/lib/usb-wifi-print /var/lib/usb-wifi-print-labels
sudo systemctl daemon-reload
sudo userdel usbprint
sudo cupsctl --no-share-printers
```

If the installer added Ubuntu's updates package source
(`/etc/apt/sources.list.d/usb-wifi-print-ubuntu-updates.sources`), keep it: it is part of a
normal Ubuntu setup, and without it apt cannot install some packages.
