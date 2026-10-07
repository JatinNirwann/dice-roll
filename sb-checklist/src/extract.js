// Reads the details a Shipping Bill needs out of an export invoice's text, by rules only
// (labels, positions and arithmetic). Input is the result of readPdf() in pdftext.js.
//
// Output (every field may be null):
//   { exporter: {name, address[], city, state, pin, iec, gstin, adCode},
//     consignee: {name, address[], country}, buyer: {name, address[]} | null,
//     invoice: {number, date, currency, terms, termsRaw, paymentNature, paymentDays},
//     shipment: {loadingPort, dischargePort, finalDestination: {name, code, country},
//                countryOfFinalDestination, packages, packageNumbers, grossWeight, netWeight, weightUnit},
//     items: [{description, hsn, quantity, unit, unitWord, unitPrice, amount, amountInr, igstAmount}],
//     totals: {amount, amountInr, igstAmount}, igstRate, exchangeRate,
//     provenance: {"path": "invoice" | "suggested"}, notes: [] }
// "invoice" means printed on the invoice; "suggested" means worked out from it (a code looked
// up from a name, a rate from two totals): the CHA should confirm those.

import { checkGstin } from './rules.js';
import { uqcOf, countryCode, portCode, GST_STATES, UQC_WORDS } from './lookups.js';
import { mul, div, round, cmp, add, sub } from './format.js';

const NUM_RE = /(?<![\w./-])\d{1,3}(?:,\d{2,3})+(?:\.\d+)?(?![\w/-])|(?<![\w./-])\d+(?:\.\d+)?(?![\w/-])/g;
const MONTHS = { JAN: 1, FEB: 2, MAR: 3, APR: 4, MAY: 5, JUN: 6, JUL: 7, AUG: 8, SEP: 9, SEPT: 9, OCT: 10, NOV: 11, DEC: 12 };

const LABELS = {
  exporter: /^(exporter|shipper|seller|consignor|manufacturer\s*&\s*exporter)\b/i,
  consignee: /^consignee\b/i,
  buyer: /^(buyer|notify|bill\s*to|sold\s*to)/i,
  loadingPort: /port\s*of\s*loading|port\s*of\s*shipment|loading\s*port/i,
  dischargePort: /port\s*of\s*discharge|discharge\s*port/i,
  finalDestination: /^(final\s*destination|place\s*of\s*delivery|port\s*of\s*destination)/i,
  countryOfFinal: /country\s*of\s*(final\s*)?destination/i,
  countryOfOrigin: /country\s*of\s*origin/i,
  placeOfReceipt: /place\s*of\s*receipt/i,
  preCarriage: /pre[-\s]*carriage/i,
  vessel: /vessel|flight\s*no/i,
  terms: /terms|payment/i,
  invoiceNo: /invoice\s*(no|number|#)/i,
  exporterRef: /exporter.?s?\s*ref|other\s*reference/i,
  other: /^(description|marks|quantity|rate|total|amount|declaration|sl\.?\s*no|s\.?\s*no|kind\s*of|no\.?\s*&\s*kind)/i,
};
const isLabel = (s) => Object.values(LABELS).some(re => re.test(s.trim()));
const clean = (s) => String(s ?? '').replace(/\s+/g, ' ').replace(/^[\s:,;.\-–]+|[\s,;:\-–]+$/g, '').trim();
const plain = (n) => (n == null ? null : String(n).replace(/,/g, ''));

/** dd/mm/yyyy, dd-mm-yy, 30 Sep 2026, 30-SEP-2026 → yyyy-mm-dd (Indian day-first order). */
export function parseInvoiceDate(s) {
  if (!s) return null;
  let m = String(s).match(/(\d{1,2})[/.\-](\d{1,2})[/.\-](\d{2,4})/);
  let d, mo, y;
  if (m) [, d, mo, y] = m;
  else if ((m = String(s).match(/(\d{1,2})(?:st|nd|rd|th)?[\s\-.,]*([A-Za-z]{3,9})[\s\-.,]*(\d{2,4})/))) {
    [, d, , y] = m;
    mo = MONTHS[m[2].slice(0, 4).toUpperCase()] || MONTHS[m[2].slice(0, 3).toUpperCase()];
  } else return null;
  if (!mo) return null;
  if (String(y).length === 2) y = `20${y}`;
  const dt = new Date(Date.UTC(+y, +mo - 1, +d));
  if (dt.getUTCDate() !== +d || dt.getUTCMonth() !== +mo - 1) return null;
  return `${y}-${String(mo).padStart(2, '0')}-${String(d).padStart(2, '0')}`;
}

/** Runs of text on each line with their horizontal extent. */
function runsOf(pdf) {
  const out = [];
  pdf.pages.forEach((page, p) => page.lines.forEach((line) => {
    out.push({ page: p, y: line.y, h: line.h, runs: line.words.map(w => ({ str: w.str, x: w.x, x2: w.x + w.w })), text: line.words.map(w => w.str).join(' ') });
  }));
  return out;
}

/** Text that follows a label inside the same run ("Exporter : ACME" -> "ACME"). */
function afterLabel(str, m) {
  let rest = str.slice(m.index + m[0].length);
  if (rest.includes(':')) rest = rest.slice(rest.lastIndexOf(':') + 1);
  else rest = rest.replace(/^[\s.]*(?:&|and)?\s*(?:date|no\.?|number|by)?\b/i, '');
  return clean(rest.replace(/^[\s\-–]*\([^)]*\)/, '').replace(/^[\s\-–]+/, ''));
}

const centre = (r) => (r.x + r.x2) / 2;

/**
 * Text written under (or after) a label, staying in the label's column. When several labels
 * share a line, each value belongs to the label whose centre is nearest. Stops at the next
 * label or a large vertical gap.
 */
function blockAfter(lines, re, { maxLines = 6, sameLine = true } = {}) {
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const k = line.runs.findIndex(r => re.test(r.str));
    if (k < 0) continue;
    const label = line.runs[k];
    // Column headings can sit on this line or on the line just above (a value under
    // "Exporter's Ref." can share a line with the "Invoice no" label).
    const overlaps = (a, b) => !(a.x2 < b.x || a.x > b.x2);
    const above = i > 0 && lines[i - 1].page === line.page ? lines[i - 1].runs.filter(r => isLabel(r.str) && !overlaps(r, label)) : [];
    const labels = [...line.runs.filter(r => r === label || isLabel(r.str)), ...above];
    const ours = (r) => labels.reduce((best, l) => (Math.abs(centre(l) - centre(r)) < Math.abs(centre(best) - centre(r)) ? l : best), label) === label
      && r.x2 > label.x - Math.max(40, (label.x2 - label.x));
    const out = [];
    if (sameLine) {
      const tail = line.runs.slice(k + 1).filter(r => !isLabel(r.str) && ours(r)).map(r => r.str).join(' ');
      const first = clean(`${afterLabel(label.str, label.str.match(re))} ${tail}`);
      if (first) out.push(first);
    }
    let lastY = line.y;
    for (let j = i + 1; j < lines.length && out.length < maxLines; j++) {
      const l = lines[j];
      if (l.page !== line.page || lastY - l.y > Math.max(3 * l.h, 28)) break;
      const inCol = l.runs.filter(ours);
      if (!inCol.length) { if (out.length) break; else continue; }
      if (inCol.some(r => isLabel(r.str))) break;
      out.push(clean(inCol.map(r => r.str).join(' ')));
      lastY = l.y;
    }
    return out.filter(Boolean);
  }
  return [];
}

function numbersIn(text) {
  const out = [];
  for (const m of text.matchAll(NUM_RE)) out.push({ value: plain(m[0]), index: m.index, raw: m[0] });
  return out;
}

function parseAddress(lines) {
  const kept = lines.map(l => clean(l.replace(/^(address|adress|addr)\s*[:\-–.]*\s*/i, '')))
    .filter(l => l && !/(phone|tel\b|mob|e-?mail|mail\s*id|fax|website|www\.|@)/i.test(l));
  const [name, ...address] = kept;
  const all = kept.join(', ');
  const pin = all.match(/\b(\d{6})\b/)?.[1] || null;
  return { name: name || null, address, pin };
}

function stateOf(text) {
  const t = ` ${String(text).toUpperCase().replace(/[^A-Z ]/g, ' ')} `;
  let best = null;
  for (const name of Object.values(GST_STATES)) if (t.includes(` ${name} `) && (!best || name.length > best.length)) best = name;
  return best;
}

const CURRENCY_WORDS = [
  [/\bUSD\b|US\s*DOLLARS?|U\.S\.\s*DOLLARS?|\$/i, 'USD'], [/\bEUR\b|EUROS?\b|€/i, 'EUR'], [/\bGBP\b|POUNDS?\s*STERLING|£/i, 'GBP'],
  [/\bAED\b|DIRHAMS?/i, 'AED'], [/\bJPY\b|\bYEN\b/i, 'JPY'], [/\bSGD\b|SINGAPORE\s*DOLLARS?/i, 'SGD'], [/\bAUD\b|AUSTRALIAN\s*DOLLARS?/i, 'AUD'],
  [/\bCAD\b|CANADIAN\s*DOLLARS?/i, 'CAD'], [/\bSAR\b|SAUDI\s*RIYALS?/i, 'SAR'], [/\bCNY\b|\bRMB\b|YUAN/i, 'CNY'], [/\bCHF\b|SWISS\s*FRANCS?/i, 'CHF'],
];

export function extractInvoice(pdf) {
  const lines = runsOf(pdf);
  const text = lines.map(l => l.text).join('\n');
  const flat = text.replace(/\s+/g, ' ');
  const prov = {};
  const notes = [];
  const set = (obj, key, value, path, how = 'invoice') => {
    if (value === null || value === undefined || value === '') return;
    obj[key] = value;
    prov[path] = how;
  };

  // ---- identifiers -------------------------------------------------------------------
  const exporter = { name: null, address: [], city: null, state: null, pin: null, iec: null, gstin: null, adCode: null };
  const gstins = [...flat.matchAll(/\b\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]\b/g)].map(m => m[0]);
  set(exporter, 'gstin', gstins.find(g => !checkGstin(g)) || gstins[0] || null, 'exporter.gstin');
  if (exporter.gstin && checkGstin(exporter.gstin)) notes.push(`GSTIN ${exporter.gstin} fails its check character; it may be mistyped on the invoice.`);
  set(exporter, 'iec', flat.match(/\bI\.?\s*E\.?\s*C\.?(?:\s*(?:NO|CODE|NUMBER))?\.?\s*[:\-–.]*\s*([A-Z0-9]{10})\b/i)?.[1]?.toUpperCase(), 'exporter.iec');
  if (!exporter.iec && exporter.gstin) set(exporter, 'iec', exporter.gstin.slice(2, 12), 'exporter.iec', 'suggested');
  set(exporter, 'adCode', flat.match(/\bA\.?\s*D\.?\s*CODE(?:\s*NO)?\.?\s*[:\-–.]*\s*(\d{7})/i)?.[1], 'exporter.adCode');
  set(exporter, 'ifsc', flat.match(/\bIFSC(?:\s*CODE)?\s*[:\-–.]*\s*([A-Z]{4}0[A-Z0-9]{6})\b/i)?.[1]?.toUpperCase(), 'exporter.ifsc');
  set(exporter, 'forexAccount', flat.match(/\b(?:FOREX|EEFC|BANK)\s*A\/?C(?:COUNT)?\s*(?:NO|NUMBER)?\.?\s*[:\-–.]*\s*(\d{9,18})\b/i)?.[1], 'exporter.forexAccount');

  // ---- parties -----------------------------------------------------------------------
  const exp = parseAddress(blockAfter(lines, LABELS.exporter, { maxLines: 7 }));
  set(exporter, 'name', exp.name, 'exporter.name');
  if (exp.address.length) { exporter.address = exp.address; prov['exporter.address'] = 'invoice'; }
  set(exporter, 'pin', exp.pin, 'exporter.pin');
  const st = stateOf(exp.address.join(' ')) || (exporter.gstin ? GST_STATES[exporter.gstin.slice(0, 2)] || GST_STATES[Number(exporter.gstin.slice(0, 2))] : null);
  set(exporter, 'state', st, 'exporter.state', stateOf(exp.address.join(' ')) ? 'invoice' : 'suggested');
  const pinLine = exp.address.find(l => exp.pin && l.includes(exp.pin)) || exp.address[exp.address.length - 1] || '';
  const cityGuess = clean(pinLine.split(exp.pin || '\u0000')[0].split(',').map(clean).filter(Boolean).pop() || '');
  set(exporter, 'city', /^[A-Z .]{3,}$/i.test(cityGuess) && !/^INDIA$/i.test(cityGuess) ? cityGuess.toUpperCase() : null, 'exporter.city', 'suggested');

  const con = parseAddress(blockAfter(lines, LABELS.consignee, { maxLines: 7 }));
  const consignee = { name: null, address: [], country: null };
  set(consignee, 'name', con.name, 'consignee.name');
  if (con.address.length) { consignee.address = con.address; prov['consignee.address'] = 'invoice'; }
  const conCountry = [...con.address].reverse().map(countryCode).find(Boolean) || null;
  set(consignee, 'country', conCountry, 'consignee.country', 'suggested');

  const buy = parseAddress(blockAfter(lines, LABELS.buyer, { maxLines: 7 }));
  const buyer = buy.name && !/^same\s*as/i.test(buy.name) ? { name: buy.name, address: buy.address } : null;
  if (buyer) { prov['buyer.name'] = 'invoice'; if (buyer.address.length) prov['buyer.address'] = 'invoice'; }

  // ---- invoice -----------------------------------------------------------------------
  const invoice = { number: null, date: null, currency: null, terms: null, termsRaw: null, paymentNature: null, paymentDays: null };
  const invBlock = blockAfter(lines, LABELS.invoiceNo, { maxLines: 2 }).join(' ');
  const invSource = invBlock || (flat.match(/INVOICE\s*(?:NO|NUMBER|#)\.?\s*(?:&|AND)?\s*(?:DATE)?\s*[:\-–.]*\s*([^\n]{0,60})/i)?.[1] || '');
  const invNo = invSource.match(/^\s*([A-Z0-9][A-Z0-9/\-_.]*[A-Z0-9])/i)?.[1];
  set(invoice, 'number', invNo && /\d/.test(invNo) ? invNo.toUpperCase() : null, 'invoice.number');
  const dateText = invSource.match(/(?:DATED|DATE|DT)\.?\s*[:\-–]*\s*([0-9]{1,2}[^\n]{0,14})/i)?.[1] || invSource.replace(invNo || '', '');
  set(invoice, 'date', parseInvoiceDate(dateText) || parseInvoiceDate(flat.match(/\b(?:DATED|INVOICE\s*DATE|DATE)\s*[:\-–.]*\s*(\d{1,2}[/.\-]\d{1,2}[/.\-]\d{2,4})/i)?.[1]), 'invoice.date');

  for (const [re, code] of CURRENCY_WORDS) if (re.test(flat)) { set(invoice, 'currency', code, 'invoice.currency'); break; }

  // Delivery terms and payment terms are often separate labels; read both blocks.
  const paymentText = blockAfter(lines, /payment/i, { maxLines: 2 }).join(' ');
  const termsText = [blockAfter(lines, /terms\s*of\s*delivery|delivery\s*terms|inco\s*terms?|terms/i, { maxLines: 2 }).join(' '), paymentText].join(' ').trim() || flat;
  const tm = termsText.match(/\b(FOB|F\.O\.B|CIF|C\.I\.F|CFR|C\s*&\s*F|C\s*AND\s*F|CNF|CPT|CIP|C\s*&\s*I|EXW|EX[-\s]?WORKS|FCA|DAP|DDP|DPU)\b/i)
    || flat.match(/\b(FOB|CIF|CFR|C\s*&\s*F|CNF|CIP|CPT|EXW|FCA|DAP|DDP)\b/i);
  if (tm) {
    const raw = tm[1].toUpperCase().replace(/[.\s]/g, '');
    set(invoice, 'termsRaw', raw, 'invoice.termsRaw');
    const map = { FOB: 'FOB', CIF: 'CIF', CIP: 'CIF', CFR: 'CF', 'C&F': 'CF', CANDF: 'CF', CNF: 'CF', CPT: 'CF', 'C&I': 'CI' };
    if (map[raw]) set(invoice, 'terms', map[raw], 'invoice.terms', raw === map[raw] ? 'invoice' : 'suggested');
    else notes.push(`Invoice terms are ${raw}; a Shipping Bill takes FOB, CIF, CF or CI. Confirm with the CHA.`);
  }
  const PAY_RE = /\b(D\s*\/?\s*A|D\s*\/?\s*P|L\s*\/?\s*C|ADVANCE|ADV)\b/i;
  const pm = (paymentText.match(PAY_RE) || termsText.match(PAY_RE));
  if (pm) set(invoice, 'paymentNature', { DA: 'DA', DP: 'DP', LC: 'LC', ADVANCE: 'AP', ADV: 'AP' }[pm[1].toUpperCase().replace(/[\s/]/g, '')], 'invoice.paymentNature');
  set(invoice, 'paymentDays', (paymentText.match(/\b(\d{1,3})\s*DAYS\b/i) || termsText.match(/\b(\d{1,3})\s*DAYS\b/i))?.[1], 'invoice.paymentDays');

  // ---- shipment ----------------------------------------------------------------------
  const one = (re) => clean(blockAfter(lines, re, { maxLines: 1, sameLine: true })[0] || '') || null;
  const shipment = { loadingPort: null, dischargePort: null, finalDestination: null, countryOfFinalDestination: null, packages: null, packageKind: null, packageNumbers: null, grossWeight: null, netWeight: null, weightUnit: null };
  const place = (name, path) => {
    if (!name) return null;
    const code = portCode(name);
    const country = countryCode(name.split(',').pop()) || (code && !code.startsWith('IN') ? code.slice(0, 2) : null);
    prov[`${path}.name`] = 'invoice';
    if (code) prov[`${path}.code`] = 'suggested';
    if (country) prov[`${path}.country`] = 'suggested';
    return { name: name.toUpperCase(), code, country };
  };
  shipment.loadingPort = place(one(LABELS.loadingPort), 'shipment.loadingPort');
  shipment.dischargePort = place(one(LABELS.dischargePort), 'shipment.dischargePort');
  shipment.finalDestination = place(one(LABELS.finalDestination), 'shipment.finalDestination');
  const cofd = one(LABELS.countryOfFinal);
  set(shipment, 'countryOfFinalDestination', countryCode(cofd) || null, 'shipment.countryOfFinalDestination', 'suggested');
  if (!shipment.finalDestination && shipment.dischargePort) { shipment.finalDestination = { ...shipment.dischargePort }; prov['shipment.finalDestination.name'] = 'suggested'; }
  // CHAs declare the discharge port as the port of final destination when the goods end in
  // the same country (a city such as "DUBAI UAE" is not a port code).
  const fd = shipment.finalDestination, dp = shipment.dischargePort;
  if (fd && dp?.code && (!fd.code || (fd.country && fd.country === dp.country))) {
    fd.code = dp.code;
    fd.country ||= dp.country;
    prov['shipment.finalDestination.code'] = 'suggested';
  }

  const KINDS = 'BOX(?:ES)?|CARTONS?|CTNS?|PKGS?|PKTS?|PACKAGES|BALES|BAGS|PALLETS|CASES|DRUMS|ROLLS|CRATES';
  const pk = flat.match(new RegExp(`TOTAL\\s*(?:NO\\.?\\s*OF\\s*)?(${KINDS})\\.?\\s*[:\\-–.]*\\s*(\\d[\\d,]*)`, 'i'))
    || flat.match(new RegExp(`\\b(?:NO\\.?\\s*OF\\s*)?(${KINDS})\\.?\\s*(?:NO\\.?)?\\s*[:\\-–.]*\\s*(\\d[\\d,]*)\\b(?![\\d,]|\\s*(?:TO|-)\\s*\\d)`, 'i'))
    || flat.match(/\b(\d[\d,]*)\s*(CARTONS|CTNS|BOXES|PACKAGES|PKGS|PKTS|BALES|BAGS|PALLETS|CASES|DRUMS|CRATES)\b/i);
  if (pk) {
    const [count, kind] = /^\d/.test(pk[1]) ? [pk[1], pk[2]] : [pk[2], pk[1]];
    set(shipment, 'packages', plain(count), 'shipment.packages');
    set(shipment, 'packageKind', kind.toUpperCase(), 'shipment.packageKind');
  }
  const itemArea = lines.slice(Math.max(0, lines.findIndex(l => /DESCRIPTION/i.test(l.text)))).map(l => l.text).join('\n');
  const pn = itemArea.match(/\b(\d{1,5})\s*TO\s*(\d{1,5})\b/i);
  set(shipment, 'packageNumbers', pn ? `${pn[1]} TO ${pn[2]}` : null, 'shipment.packageNumbers');
  if (!shipment.packages && pn && Number(pn[2]) >= Number(pn[1])) set(shipment, 'packages', String(Number(pn[2]) - Number(pn[1]) + 1), 'shipment.packages', 'suggested');
  const wt = (re) => {
    const m = flat.match(re);
    return m ? { value: plain(m[1]), unit: m[2] ? uqcOf(m[2]) || 'KGS' : null } : null;
  };
  const net = wt(/\b(?:NET|NT)\.?\s*(?:WT|WEIGHT|WGT)\.?\s*(?:\(\s*KGS?\s*\))?\s*[:\-–.]*\s*(\d[\d,]*(?:\.\d+)?)\s*(KGS?|KILOS?|KILOGRAMS?)?/i);
  const gross = wt(/\b(?:GROSS|GR|GRS)\.?\s*(?:WT|WEIGHT|WGT)\.?\s*(?:\(\s*KGS?\s*\))?\s*[:\-–.]*\s*(\d[\d,]*(?:\.\d+)?)\s*(KGS?|KILOS?|KILOGRAMS?)?/i);
  set(shipment, 'netWeight', net?.value, 'shipment.netWeight');
  set(shipment, 'grossWeight', gross?.value, 'shipment.grossWeight');
  set(shipment, 'weightUnit', net?.unit || gross?.unit || (net || gross ? 'KGS' : null), 'shipment.weightUnit', net?.unit || gross?.unit ? 'invoice' : 'suggested');

  // ---- items: lines where quantity x rate = amount --------------------------------------
  const igstRate = flat.match(/IGST\s*@?\s*(\d{1,2}(?:\.\d+)?)\s*%/i)?.[1] || null;
  if (igstRate) prov.igstRate = 'invoice';
  const hsnAt = [];
  lines.forEach((l, i) => {
    for (const m of l.text.matchAll(/(?:HSN|HS\s*CODE|ITC[-\s]*HS|RITC)?[\s:(\-]*\b(\d{8})\b/gi)) hsnAt.push({ i, code: m[1], labelled: /HSN|HS|ITC|RITC/i.test(m[0]) });
  });
  const headerIdx = lines.findIndex(l => /DESCRIPTION/i.test(l.text));
  const totalIdx = lines.findIndex((l, i) => i > headerIdx && /^\s*(GRAND\s*)?TOTAL\b/i.test(l.text) && !/(WT|WEIGHT|BOX|PAIR|PCS|CARTON|PKG|PACKAGE)/i.test(l.text) && numbersIn(l.text).length >= 2);
  const items = [];
  const close = (a, b) => { const d = sub(4, a, b); const tol = cmp(div(4, b, 1000), '0.05') > 0 ? div(4, b, 1000) : '0.05'; return d !== null && cmp(d.replace('-', ''), tol) <= 0; };
  const itemLines = new Set();
  for (let i = Math.max(0, headerIdx); i < (totalIdx > 0 ? totalIdx : lines.length); i++) {
    const l = lines[i];
    if (/^\s*(GRAND\s*)?TOTAL\b/i.test(l.text)) continue;
    // Blank out package ranges, HSN codes and percentages, keeping positions unchanged.
    const blankOut = (t, re) => t.replace(re, (m) => ' '.repeat(m.length));
    const textNoRanges = blankOut(blankOut(blankOut(l.text, /\b\d{1,5}\s*(?:TO|-)\s*\d{1,5}\b/gi), /\b\d{8}\b/g), /\d+(?:\.\d+)?\s*%/g);
    const nums = numbersIn(textNoRanges);
    let hit = null;
    for (let a = 0; a < nums.length && !hit; a++) {
      for (let b = a + 1; b < nums.length && !hit; b++) {
        for (let c = b + 1; c < nums.length && !hit; c++) {
          const prod = mul(4, nums[a].value, nums[b].value);
          if (cmp(nums[c].value, 0) > 0 && close(prod, nums[c].value)) hit = { q: nums[a], r: nums[b], amt: nums[c], rest: nums.slice(c + 1) };
        }
      }
    }
    if (!hit) continue;
    itemLines.add(i);
    // description: words before the quantity on this line, else nearby text lines above/below
    // Words before the quantity, from the original text (keeps "100% COTTON").
    const before = clean(l.text.slice(0, hit.q.index)
      .replace(/\b\d{1,5}\s*(?:TO|-)\s*\d{1,5}\b/gi, ' ').replace(/\b\d{8}\b/g, ' ')
      .replace(/[$€£₹]|\b(USD|INR|EUR|GBP)\b/g, '').replace(/^\s*\d{1,3}[.)]?\s+(?=[A-Za-z0-9])/, ''));
    const descLines = [];
    if (/[A-Za-z]{3,}/.test(before) && !isLabel(before)) descLines.push(before);
    for (let j = i - 1; j > headerIdx && j >= i - 3 && !itemLines.has(j); j--) {
      const t = clean(lines[j].text.replace(/\(?\s*(HSN|HS CODE|ITC[-\s]*HS)[^)]*\)?/gi, ''));
      if (!/[A-Za-z]{3,}/.test(t) || /(QUANTITY|RATE|AMOUNT|TOTAL|DESCRIPTION|PER\s|BOXES|CRTN|IGST|MARKS)/i.test(t) || numbersIn(t).length > 1) break;
      descLines.unshift(t);
    }
    const near = hsnAt.filter(h => Math.abs(h.i - i) <= 3).sort((x, y) => (y.labelled - x.labelled) || Math.abs(x.i - i) - Math.abs(y.i - i))[0];
    // unit: a unit word after the quantity, or in the header above the quantity column
    let unitWord = l.text.slice(hit.q.index + hit.q.raw.length).match(/^\s*([A-Za-z]{2,8})\b/)?.[1];
    if (!uqcOf(unitWord)) unitWord = null;
    if (!unitWord) {
      for (let j = i - 1; j >= Math.max(0, headerIdx - 1) && !unitWord; j--) {
        unitWord = lines[j].runs.map(r => r.str.trim().replace(/\.$/, '')).find(w => UQC_WORDS[w.toUpperCase()] && !/^(BOX|BOXES|CTN|CTNS|CARTON|CARTONS)$/i.test(w));
      }
    }
    if (!unitWord) unitWord = flat.match(new RegExp(`TOTAL\\s*([A-Z]{2,8})\\.?\\s*[:\\-]*\\s*${hit.q.raw.replace(/[.,]/g, '[.,]?')}\\b`, 'i'))?.[1];
    // amounts after the line amount: INR value (larger) then IGST
    const amountInr = hit.rest.find(n => cmp(n.value, hit.amt.value) > 0)?.value || null;
    const igstAmount = amountInr ? hit.rest.find(n => n.index > hit.rest.find(x => x.value === amountInr).index)?.value || null : null;
    items.push({
      description: descLines.join(' ') || null, hsn: near?.code || null,
      quantity: hit.q.value, unitWord: unitWord ? unitWord.toUpperCase() : null, unit: uqcOf(unitWord),
      unitPrice: hit.r.value, amount: hit.amt.value, amountInr, igstAmount,
    });
  }
  items.forEach((it, n) => {
    for (const k of ['description', 'hsn', 'quantity', 'unitPrice', 'amount', 'amountInr', 'igstAmount', 'unitWord']) if (it[k]) prov[`items.${n}.${k}`] = 'invoice';
    if (it.unit) prov[`items.${n}.unit`] = it.unit === it.unitWord ? 'invoice' : 'suggested';
  });

  // ---- totals and the exchange rate they imply -------------------------------------------
  const totals = { amount: null, amountInr: null, igstAmount: null };
  const sumFc = items.length ? add(2, ...items.map(i => i.amount)) : null;
  const totalLine = totalIdx > 0 ? lines[totalIdx].text : null;
  if (totalLine) {
    const nums = numbersIn(totalLine.replace(/\b\d{1,5}\s*(?:TO|-)\s*\d{1,5}\b/gi, ' '));
    const fc = sumFc ? nums.find(n => cmp(n.value, sumFc) === 0) : nums.find(n => n.raw.includes('.'));
    if (fc) {
      totals.amount = fc.value; prov['totals.amount'] = 'invoice';
      const later = nums.filter(n => n.index > fc.index);
      const inr = later.find(n => cmp(n.value, fc.value) > 0);
      if (inr) {
        totals.amountInr = inr.value; prov['totals.amountInr'] = 'invoice';
        const ig = later.find(n => n.index > inr.index);
        if (ig) { totals.igstAmount = ig.value; prov['totals.igstAmount'] = 'invoice'; }
      }
    }
  }
  if (!totals.amount && sumFc) { totals.amount = sumFc; prov['totals.amount'] = 'suggested'; }
  if (sumFc && totals.amount && cmp(sumFc, totals.amount) !== 0) notes.push(`Item amounts add up to ${sumFc} but the invoice total is ${totals.amount}.`);

  let exchangeRate = null;
  const printed = flat.match(/(?:EXCHANGE\s*RATE|EXCH\.?\s*RATE|CONVERSION\s*RATE|RATE\s*OF\s*EXCHANGE)\s*[:@\-–.]*\s*(?:1\s*[A-Z$]{1,3}\s*=\s*)?(?:INR|RS\.?|₹)?\s*(\d{1,4}(?:\.\d{1,4})?)/i);
  if (printed) { exchangeRate = printed[1]; prov.exchangeRate = 'invoice'; }
  else if (totals.amount && totals.amountInr) {
    const r2 = round(div(6, totals.amountInr, totals.amount), 2);
    const back = mul(2, totals.amount, r2);
    exchangeRate = cmp(sub(2, back, totals.amountInr).replace('-', ''), '0.05') <= 0 ? r2 : round(div(6, totals.amountInr, totals.amount), 4);
    prov.exchangeRate = 'suggested';
  }

  return {
    exporter, consignee, buyer, invoice, shipment, items, totals, igstRate, exchangeRate,
    provenance: prov, notes, text,
  };
}
