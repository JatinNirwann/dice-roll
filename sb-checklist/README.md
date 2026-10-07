# SB Checklist

Prepares an **export Shipping Bill checklist** and the **ICEGATE `CACHE01` flat file (`.sb`)** for a
Customs Broker (CB) to check, sign and file. It is written for freight forwarders who collect the
shipment details from the exporter and hand a ready job to their CB.

It does not file anything. The CB still reviews the checklist, signs the `.sb` with their DSC and
uploads it to ICEGATE.

## Using it

Open **`dist/sb-checklist.html`** in Chrome, Edge or Firefox. It is one file that runs entirely
in the browser, with no installation, server or internet connection (fonts load from Google when online). No
shipment data leaves the computer. The draft is kept in that browser as you type; use **Save job
file** to keep a copy or send it to your CB.

1. **Job**: filing ICEGATE ID (usually the CB's), customs station (e.g. `INTKD6`), job number and date.
2. **Exporter and shipment**: IEC, GSTIN, AD code, consignee, ports, cargo.
3. **Invoices and items**: invoice terms, buyer, items (RITC, quantity, price, scheme, IGST),
   drawback rows, Single Window rows (**Add standard rows** adds STO, DOO, EPT, GCESS, SQC and RDT).
4. **eSANCHIT documents**: **Add invoice … as a document** pre-fills the row; enter the IRN.
5. **Containers and packing**: containers, stuffing, packing list, EOU sealing.
6. **Check and export**: fix any errors, then **Download `<job><year>.sb`**, **Print checklist**
   (A4 landscape) or save it as HTML.
7. **Read ICEGATE reply**: open the `.ack` / `.nak` the CB receives to see the SB number or the
   rejection reasons in plain words.

**Next job, same exporter** copies the job and clears what changes per shipment: invoice numbers,
quantities, weights, values, IRNs and containers.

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
npm install        # esbuild, used only to build the single-file app
npm test           # node --test
npm run build      # dist/sb-checklist.html
node scripts/build-spec.mjs   # after editing spec/cache01.json
```

Layout: `src/` holds the logic, which has no DOM code and is shared by the app and the CLI
(`flatfile.js` generator, `validate.js`, `compute.js`, `checklist.js`, `ack.js` reply parser,
`job.js`). The browser UI is in `app/`, and `examples/sample-job.json` is a fictional job.
