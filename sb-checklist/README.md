# SB Checklist

Turns an **export invoice (PDF)** into a **Shipping Bill checklist PDF** that a freight forwarder
can send to the CHA for confirmation.

- **Automatic, rule-based reading:** no AI and no internet. The invoice is read inside your browser
  and nothing is uploaded anywhere.
- **Same layout as the CHA's checklist:** the PDF follows the checklist a CB's filing software
  prints (Letter, Times; exporter/consignee/buyer, shipment grid, invoice details, item blocks
  with drawback rows, supporting documents, Single Window rows, declarations), so it can be laid
  next to the CHA's checklist and compared line by line. It is marked *Draft for checking*.
- **Every value is marked:** *invoice* (printed on the invoice), *suggested* (worked out, such as
  a port code looked up from the port name or the exchange rate from the INR and USD totals),
  *remembered* (answered on an earlier job for the same exporter) or *missing* (not on an invoice,
  such as the drawback serial). A last **notes page** lists what is missing and what was worked
  out, for the CHA to fill or confirm.
- **Fewer blanks:** values CHAs fill the same way on almost every export are suggested: nature of
  cargo from the customs station (sea/ICD C, air P), scheme by HSN chapter (60 drawback and
  RoSCTL for apparel and made-ups, chapters 61-63; else 19), end use GNX200, RoDTEP claimed (Y),
  LUT when the invoice shows no IGST, the RoDTEP/RoSCTL marks text, the invoice's eSANCHIT row
  (document type 331000) and the usual Single Window rows (STO, DOO, EPT NCPTI, GCESS, SQC,
  RDT). Bank IFSC and forex account are read when the invoice prints them.
- **Exact sums:** values in INR are worked out to the paisa and compared with the invoice, so
  differences such as a taxable value ₹0.01 away from FOB are flagged.

## Using it

Open **`dist/sb-checklist.html`** in Chrome, Edge or Firefox. It is a single file that works
offline. You can double-click it, with nothing to install.

1. Under **Your details**, enter the CHA's name (printed at the top, as on their checklist), the
   next job number, the CHA licence number and the notified exchange rates. These are kept.
2. **Drop the invoice PDFs**, or click *Choose invoice PDFs*. Each invoice becomes a job with the
   next job number.
3. Check the form and correct anything that was misread. Fill in what you know; leave the rest
   for the CHA. Answers you type for an exporter (AD code, class, scheme, drawback serial and
   rates, district...) are remembered and filled in on the next invoice from that exporter.
4. **Download checklist PDF** and send it to the CHA.

What is read from the invoice: exporter (name, address, IEC, GSTIN, AD code), consignee, buyer
(notify party), invoice number and date, currency, terms (FOB/CIF/CFR...), payment (DA/DP/LC/
advance and days), ports of loading/discharge and final destination, package count and numbers,
net and gross weight, item lines (description, HSN, quantity, unit, rate, amount, INR value,
IGST), totals and the IGST rate. Item lines are found arithmetically: any line where *quantity
× rate = amount*. This works for most invoice layouts.

Limits: the invoice must be a PDF with text, as produced by billing or accounting software. A
scanned image has no text to read. In that case the tool says so and you type the details in.
Codes looked up from names (ports, countries, units) are always shown as *suggested*.

## Full Shipping Bill editor (for later)

`dist/sb-editor.html` keeps the complete editor for all 32 parts of the ICEGATE `CACHE01`
Shipping Bill message. It validates the job and writes the `.sb` flat file. It also reads
ICEGATE `.ack`/`.nak` replies. The sections below describe that editor.

## What it checks

- Every field against the official message format: mandatory fields, type, length, decimals and
  code lists for all 32 parts of `CACHE01`.
- Rules from the spec notes: one exchange row per currency, CIF/CF/CI freight and insurance,
  scheme-wise tables (e.g. scheme 19 needs drawback rows; 46/47/48/73/74/75 allow brand rate
  only), DB001–DB003 statements for drawback serials ending in A/C, NFEI not mixed with other
  schemes, nature-of-cargo package/container rules, air vs sea/ICD differences, GSTIN PAN = IEC.
- Identifier formats: GSTIN check character, IEC, PAN, CB licence code, port codes, 8-digit RITC,
  16-digit IRN, ISO 6346 container check digit.
- **eSANCHIT IRN / ICEGATE ID**: warns when a document's uploader ID differs from the filing ID,
  the cause of ICEGATE's `Invalid IRN No/ICEGATE ID … in supporting document` rejection.
- **Values the checklist shows**: FOB and INR are calculated with exact decimal arithmetic
  (half-up to the paisa). A taxable value or IGST amount that differs from FOB in INR, even by
  ₹0.01, is flagged, because IGST refunds are matched against it.

Errors block the `.sb` download. Warnings are for the CB to look at.

## File layout settings to confirm with your CB

The published spec does not say how each `<TABLE>` section is closed, whether every field is
followed by a separator, or which spelling of some tags ICEGATE expects (`SUPPORTINGDOCS`,
`Supportingdocs`, `SUPPORTING_DOCS` all appear in ICEGATE's own documents). The defaults are:

| Setting | Default |
|---|---|
| Section start / end | `<TABLE>SB` … `<END-SB>` |
| Separator after the last field | no |
| Empty sections | left out |
| Line endings | CRLF |
| Text case | CAPITALS (file type `pdf` kept as typed) |

They can be changed under **Job → File layout settings**. Compare one `.sb` file that your CB's
software filed successfully and set them to match; the checklist says when the defaults are
still in use.

Also confirm with the CB:
- the eSANCHIT **document type code** they use (CB checklists commonly show `331000` for the commercial invoice);
- the **item serial** to quote for an invoice-level document (the tool uses item 1).

## Command line

```sh
node cli.mjs make  job.json --out out/   # writes out/<job><year>.sb and the checklist HTML
node cli.mjs check job.json              # lists problems; exit code 1 if there are errors
node cli.mjs reply 5132026.nak           # parses an ICEGATE reply as JSON
```

## Source of the rules

`spec/cache01.json` is a transcription of **ICES 1.5 CHA-Customs Message Exchange – Exports,
Message Format Document v3.5 (22.09.2026)**, published on ICEGATE under Message Filing
Guidelines. Every table was transcribed and then independently re-checked field by field against
the PDF. Its `uncertainties` list records places where the PDF itself is unclear or
inconsistent. `scripts/build-spec.mjs` turns it into `src/spec/cache01.js`. When ICEGATE
publishes a new version, update the JSON and rebuild.

## Development

```sh
npm install        # pdf.js and jsPDF (bundled into the app), esbuild (build only)
npm test           # node --test (Node 22.13+)
npm run build      # dist/sb-checklist.html and dist/sb-editor.html
node scripts/build-spec.mjs   # after editing spec/cache01.json
```

Layout: `src/` holds the logic. It has no DOM code and is shared by the apps and the CLI:

- `pdftext.js`: invoice text with its layout
- `extract.js`: rule-based reading
- `lookups.js`: port, country and unit codes
- `invoice2job.js`
- `checklist-pdf.js`
- the `.sb` side: `flatfile.js`, `validate.js`, `compute.js`, `ack.js`, `job.js`

The browser UIs are in `app/`: `quick.js` is the invoice tool and `main.js` is the full
editor. The tests draw fictional invoices with jsPDF and read them back, so no real invoices
are kept in the repository.
