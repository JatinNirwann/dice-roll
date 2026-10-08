// Checklist PDF laid out like the Shipping Bill checklist a CB's filing software prints
// (Letter page, Times, the same sections, labels and positions), so the draft can be laid next
// to the CHA's checklist and compared line by line. A last page lists what is still to be
// filled in and which values were worked out from the invoice rather than printed on it.
//
// chaChecklistModel() decides the content (testable without a PDF library);
// renderChaChecklistPdf() draws it with jsPDF (passed in, so this works in the browser and Node).

import { computeJob } from './compute.js';
import { sanitize, toYmd, round, fc, add } from './format.js';
import { COUNTRIES, GST_STATES, portName } from './lookups.js';
import { checklistModel } from './checklist-pdf.js';
import { GLOSSARY } from './choices.js';
import { RATE_SOURCES } from './rates.js';

const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const up = (v) => String(v ?? '').trim().toUpperCase();
const keyOf = (r) => `${Number(r.invoice_sr_no)}/${Number(r.item_sr_no)}`;
const fixed = (v, places = 2) => (blank(v) ? '' : round(String(v).replace(/,/g, ''), places) ?? String(v));
const zero = (v, places = 2) => fixed(blank(v) ? '0' : v, places);
const plain = (v) => (blank(v) ? '' : String(v).replace(/(\.\d*?)0+$/, '$1').replace(/\.$/, ''));
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/** 28/9/2026: day and month without leading zeros, as the checklist prints invoice dates. */
function shortDate(v) {
  const ymd = toYmd(v);
  return ymd ? `${Number(ymd.slice(6, 8))}/${Number(ymd.slice(4, 6))}/${ymd.slice(0, 4)}` : String(v ?? '');
}
/** 30-Sep-2026, as the supporting-document table prints dates. */
function docDate(v) {
  const ymd = toYmd(v);
  return ymd ? `${ymd.slice(6, 8)}-${MONTHS[Number(ymd.slice(4, 6)) - 1]}-${ymd.slice(0, 4)}` : String(v ?? '');
}
const countryName = (code) => (blank(code) ? '' : COUNTRIES[up(code)]?.[0] || up(code));

/** Scheme names as the checklist prints them beside the scheme code. */
export const SCHEME_NAMES = { '00': 'FREE SHIPPING BILL', 19: 'Drawback(DBK)', 60: 'DBK AND ROSCTL', 99: 'NFEI' };

/** The customs unit the Single Window SQC row uses: pieces are declared as numbers (NOS). */
const sqcUnit = (uqc) => (up(uqc) === 'PCS' ? 'NOS' : up(uqc));

/**
 * Single Window rows per item. Rows already in the job are used as they are; otherwise the
 * rows CHAs file on almost every export are generated: state and district of origin, EPT,
 * GST cess nil, the quantity in the standard unit, and the RoDTEP claim (not for scheme 60,
 * where RoSCTL is claimed instead).
 */
export function singleWindowRows(job) {
  const sb = job.records.SB?.[0] || {};
  const own = job.records.SW_INFO_TYPE || [];
  const out = [];
  let generated = false;
  for (const it of job.records.ITEM || []) {
    const mine = own.filter(r => keyOf(r) === keyOf(it));
    if (mine.length) { out.push(...mine.map(r => ({ ...r }))); continue; }
    generated = true;
    const base = { invoice_sr_no: it.invoice_sr_no, item_sr_no: it.item_sr_no };
    const unit = sqcUnit(it.unit_of_measurement);
    out.push(
      { ...base, info_type: 'ORC', info_qualifier: 'STO', info_code: sb.state_of_origin || '' },
      { ...base, info_type: 'ORC', info_qualifier: 'DOO', info_code: job.extra?.districtOfOrigin || '' },
      { ...base, info_type: 'ORC', info_qualifier: 'EPT', info_code: 'NCPTI' },
      { ...base, info_type: 'DTY', info_qualifier: 'GCESS', info_msr: '0', info_uqc: 'INR' },
      { ...base, info_type: 'CHR', info_qualifier: 'SQC', info_msr: it.quantity || '', info_uqc: unit },
    );
    const scheme = String(it.scheme_code || '').trim().padStart(2, '0');
    if (scheme !== '60' && scheme !== '99' && !blank(it.reward_item)) {
      out.push({ ...base, info_type: 'DTY', info_qualifier: 'RDT', info_code: up(it.reward_item) === 'Y' ? 'RODTEPY' : 'RODTEPN', info_msr: it.quantity || '', info_uqc: unit });
    }
  }
  return { rows: out, generated };
}

export function chaChecklistModel(job, { now = new Date() } = {}) {
  const s = job.settings || {};
  const sb = job.records.SB?.[0] || {};
  const inv = job.records.INVOICE?.[0] || {};
  const x = job.extra?.invoice || {};
  const names = job.extra?.names || {};
  const calc = computeJob(job);
  const ic = calc.invoices[0] || {};
  const pad = (n) => String(n).padStart(2, '0');
  const year = (toYmd(s.jobDate) || '').slice(0, 4) || String(now.getFullYear());
  const hours = now.getHours() % 12 || 12;
  const port = (code) => (blank(code) ? '' : names[up(code)] || portName(code) || '');
  const jobNo = String(s.jobNo || '').replace(/,/g, '').trim();
  const jobLabel = /^\d+$/.test(jobNo) ? fc(jobNo, 0) : jobNo; // 1,325 as the checklist prints it
  const lines = (...v) => v.flat().filter(t => !blank(t)).map(t => sanitize(String(t).trim()));

  const exporterAddress = x.exporterAddress?.length ? x.exporterAddress
    : [sb.exporter_address1, sb.exporter_address2, [sb.exporter_city, sb.exporter_pin].filter(Boolean).join(' ')];
  const consigneeAddress = x.consigneeAddress?.length ? x.consigneeAddress
    : [sb.consignee_address1, sb.consignee_address2, sb.consignee_address3, sb.consignee_address4];
  const buyer = x.buyer?.name ? lines(x.buyer.name, x.buyer.address || [])
    : !blank(inv.buyer_name) ? lines(inv.buyer_name, inv.buyer_address1, inv.buyer_address2, inv.buyer_address3, inv.buyer_address4)
      : lines(sb.consignee_name, consigneeAddress);

  const items = calc.items.map((row) => {
    const it = row.record;
    const k = row.key;
    const ex = job.extra?.items?.[k] || {};
    const dbk = (job.records.DBK || []).find(d => keyOf(d) === k);
    const scheme = String(it.scheme_code || '').trim();
    const unit = up(it.unit_of_measurement);
    const lut = up(it.igst_payment_status) === 'LUT';
    // the rate that decides the amount, as the CB's checklist prints it: the % of FOB, or the
    // per-unit cap ("143.8 PRS 1") when the cap is lower
    const capRate = !blank(ex.dbkRate) ? `${plain(ex.dbkRate)} ${unit} 1` : '';
    const dbkRate = !blank(ex.dbkPercent) && !row.dbkCapped ? plain(ex.dbkPercent) : capRate || plain(ex.dbkPercent);
    const wantsDbk = dbk || ['19', '60'].includes(scheme.padStart(2, '0'));
    return {
      sl: String(it.item_sr_no ?? ''),
      ritc: String(it.ritc_code || ''),
      description: sanitize([it.description_1, it.description_2, it.description_3].filter(Boolean).join(' ')),
      scheme,
      schemeName: SCHEME_NAMES[scheme.padStart(2, '0')] || SCHEME_NAMES[Number(scheme)] || '',
      reward: up(it.reward_item),
      quantity: fixed(it.quantity, 4),
      unit,
      price: blank(it.unit_price) ? '' : fixed(it.unit_price, 5),
      per: blank(it.unit_price) ? '' : String(it.no_of_units || 1),
      rateUnit: up(it.unit_of_rate || it.unit_of_measurement),
      fobInr: fixed(row.fobInr),
      amount: fixed(row.valueFc),
      pmv: blank(it.pmv) ? '' : fc(it.pmv) || String(it.pmv),
      rosl: dbk?.dbk_serial_no ? String(dbk.dbk_serial_no).replace(/[A-Z]+$/i, '') : '',
      endUse: up(it.end_use),
      igstStatus: up(it.igst_payment_status),
      igstAmount: lut ? '0.00' : zero(it.igst_amount),
      taxable: lut ? '0.00' : zero(it.taxable_value),
      drawback: wantsDbk ? {
        serial: dbk?.dbk_serial_no || '',
        rate: dbkRate,
        quantity: fixed(dbk?.dbk_quantity || it.quantity, 4),
        amount: fixed(row.dbkInr),
      } : null,
    };
  });

  const docs = (job.records.SUPPORTINGDOCS || []).filter(d => !blank(d.image_reference_number) || !blank(d.document_type_code) || !blank(d.document_reference_no));
  const invoiceNoOf = (sr) => (job.records.INVOICE || []).find(i => Number(i.invoice_sr_no) === Number(sr))?.invoice_no || '';
  const supporting = docs.map(d => ({
    jobNo: jobLabel,
    invNo: invoiceNoOf(d.invoice_sr_no) || d.document_reference_no || '',
    irn: d.image_reference_number || '',
    dtCode: d.document_type_code || '',
    dipName: d.document_issue_party_name || '',
    date: docDate(d.document_issue_date),
    dbpName: d.document_beneficiary_party_name || '',
  }));

  const sw = singleWindowRows(job);
  const igstTotal = add(2, '0', ...items.map(i => i.igstAmount || '0'));
  const taxableTotal = add(2, '0', ...items.map(i => i.taxable || '0'));
  const notes = checklistModel(job);

  return {
    header: {
      cbName: sanitize(s.cbName || ''),
      cbCode: sanitize(sb.cha_license_no || ''),
      jobNo: jobNo ? `${jobLabel}/${year}` : '',
      printDate: `${pad(now.getDate())}/${pad(now.getMonth() + 1)}/${now.getFullYear()}`,
      printTime: `${pad(hours)}:${pad(now.getMinutes())}:${pad(now.getSeconds())}${now.getHours() < 12 ? 'AM' : 'PM'}`,
      fileName: sanitize(x.fileName || ''),
    },
    exporter: {
      iec: sb.iec || '', branch: sb.branch_sr_no ?? '', name: sanitize(sb.exporter_name || ''),
      address: lines(exporterAddress), gstnType: sb.gstn_type || '', gstin: sb.gstn_id || '',
    },
    consignee: { name: sanitize(sb.consignee_name || ''), address: lines(consigneeAddress) },
    buyer,
    marks: sanitize(sb.marks_and_numbers || ''),
    shipment: {
      portOfLoading: port(sb.port_of_loading),
      state: blank(sb.state_of_origin) ? '' : GST_STATES[String(sb.state_of_origin).trim().padStart(2, '0')] || '',
      ifsc: x.ifsc || '',
      countryOfDest: countryName(sb.country_of_final_destination),
      portOfDest: port(sb.port_of_final_destination), portOfDestCode: up(sb.port_of_final_destination),
      countryOfDisch: countryName(sb.country_of_discharge),
      rbiWaiverNo: sb.rbi_waiver_no || '', rbiWaiverDate: sb.rbi_waiver_date ? shortDate(sb.rbi_waiver_date) : '',
      portOfDisch: port(sb.port_of_discharge), portOfDischCode: up(sb.port_of_discharge),
      adCode: sb.ad_code || '', exporterClass: up(sb.exporter_class),
      totalPackages: sb.total_packages || '', loosePackets: blank(sb.loose_packets) ? '0' : String(sb.loose_packets),
      netWeight: fixed(sb.net_weight, 4), grossWeight: fixed(sb.gross_weight, 4), weightUnit: up(sb.unit_of_measurement) || (blank(sb.net_weight) ? '' : 'KGS'),
      containers: blank(sb.no_of_containers) ? String((job.records.CONTAINER || []).length) : String(sb.no_of_containers),
      forexAccount: x.forexAccount || '', natureOfCargo: up(sb.nature_of_cargo),
    },
    invoice: {
      no: inv.invoice_no || '', date: shortDate(inv.invoice_date), contract: up(inv.nature_of_contract),
      currency: up(inv.invoice_currency), addFreight: up(inv.add_freight),
      value: fixed(ic.valueFc), fob: fixed(ic.fobFc), valueInr: fixed(ic.valueInr), dbk: fixed(ic.dbkInr), rosctl: fixed(ic.rodtepInr),
      fobInr: fixed(ic.fobInr),
      payment: up(inv.nature_of_payment), paymentDays: inv.payment_period_days || '',
      rate: ic.rate ? String((job.records.EXCHANGE || []).find(e => up(e.currency_code) === ic.currency)?.rate || ic.rate) : (ic.currency === 'INR' ? '1' : ''),
      charges: [
        ['Freight', '', inv.freight_currency, zero(inv.freight_amount)],
        ['Insurance', zero(inv.insurance_rate), inv.insurance_currency, zero(inv.insurance_amount)],
        ['Commission', zero(inv.commission_rate), inv.commission_currency, zero(inv.commission_amount)],
        ['Discount', zero(inv.discount_rate), inv.discount_currency, zero(inv.discount_amount)],
        ['Pack Charge', '', '', zero(inv.packing_charges)],
        ['Oth. Deduc', fixed(inv.other_deductions_rate), inv.other_deductions_currency, zero(inv.other_deductions_amount)],
      ].map(([label, rate, cur, amount]) => ({ label, rate, cur: up(cur), amount })),
    },
    items,
    supporting,
    singleWindow: {
      generated: sw.generated,
      rows: sw.rows.map(r => ({
        jobNo, year, invNo: invoiceNoOf(r.invoice_sr_no), temNo: String(r.item_sr_no ?? ''),
        type: up(r.info_type), qualifier: up(r.info_qualifier), code: r.info_code || '', text: r.info_text || '',
        msr: blank(r.info_msr) ? '' : fc(r.info_msr) || String(r.info_msr), uqc: up(r.info_uqc),
      })),
    },
    igstTotal: fc(igstTotal),
    taxableTotal: fc(taxableTotal),
    fields: notes.toConfirm,
    checks: notes.checks,
    glossary: GLOSSARY,
    sources: calc.items.some(r => r.dbkInr || r.rodtepInr) || notes.toConfirm.some(r => /DrawBack|ROSCTL/.test(r.label)) ? Object.values(RATE_SOURCES) : [],
  };
}

// ---------------------------------------------------------------------------------------
// drawing. Coordinates are points from the top-left of a Letter page; y is the text baseline.

const TOP = 51;      // where content continues on a new page, below the page header
const LIMIT = 778;   // content may not run below this

/** Draw the checklist. `jsPDF` is the jsPDF class. Returns the jsPDF document. */
export function renderChaChecklistPdf(jsPDF, job, { now = new Date() } = {}) {
  const m = chaChecklistModel(job, { now });
  const doc = new jsPDF({ unit: 'pt', format: 'letter', orientation: 'portrait', compress: true });
  doc.setProperties({ title: `Checklist ${m.header.jobNo || m.invoice.no}`.trim(), creator: 'sb-checklist' });
  doc.setTextColor(0);
  doc.setDrawColor(0);

  const font = (size, bold) => { doc.setFont('times', bold ? 'bold' : 'normal'); doc.setFontSize(size); };
  const width = (t, size, bold) => { font(size, bold); return doc.getTextWidth(t); };
  /** Cut text to fit `max` points. */
  const fit = (t, max, size, bold) => {
    let s = sanitize(t);
    if (!max || width(s, size, bold) <= max) return s;
    while (s.length > 1 && width(`${s}`, size, bold) > max) s = s.slice(0, -1);
    return s.trimEnd();
  };
  const wrap = (t, max, size, bold) => { font(size, bold); return doc.splitTextToSize(sanitize(t), max); };
  /** text(t, x, y, size, { bold, align, max, underline }) */
  const text = (t, x, y, size = 8, o = {}) => {
    if (blank(t)) return;
    const s = fit(String(t), o.max, size, o.bold);
    font(size, o.bold);
    doc.text(s, x, y, { align: o.align || 'left' });
    if (o.underline) {
      const w = doc.getTextWidth(s);
      const x0 = o.align === 'right' ? x - w : o.align === 'center' ? x - w / 2 : x;
      rule(x0, x0 + w, y + 1, o.underline === true ? 0.85 : o.underline);
    }
  };
  const rule = (x1, x2, y, lw = 1, dash) => {
    doc.setLineWidth(lw);
    if (dash) doc.setLineDashPattern(dash, 0);
    doc.line(x1, y, x2, y);
    if (dash) doc.setLineDashPattern([], 0);
  };
  /** label : value rows of the shipment and invoice grids */
  const pair = (label, value, lx, cx, vx, y, o = {}) => {
    text(label, lx, y, 8, { bold: o.labelBold });
    text(':', cx, y, 8);
    text(value, vx, y + (o.dy ?? 0.8), o.size || 9, { bold: o.bold, max: o.max, underline: o.underline });
  };

  // ---- page 1: parties ------------------------------------------------------------------
  text('SB No - Date:', 12, 69.1, 12.4, { bold: true });
  rule(12, 88.7, 70.4, 1.2);
  text('CONSIGNEE DETAILS', 371, 69.3, 8, { bold: true });
  text('EXPORTER DETAILS', 12, 83.3, 8, { bold: true });
  text(m.consignee.name, 372, 90.1, 9, { max: 214 });
  text(m.exporter.gstnType, 235.3, 93.1, 9);
  text(m.exporter.gstin, 236.5, 106.8, 8.8, { bold: true });
  text(m.exporter.iec, 12, 95.3, 8, { max: 80 });
  text('Branch Code:', 96, 95.3, 8);
  text(String(m.exporter.branch), 158, 95.1, 8);
  text(m.exporter.name, 12, 107.3, 8, { max: 220 });
  const joined = (list) => list.map(l => l.replace(/[,\s]+$/, '')).join(', ');
  wrap(joined(m.exporter.address), 220, 8).slice(0, 3).forEach((l, i) => text(l, 12, 116.8 + i * 9.5, 8));
  wrap(joined(m.consignee.address), 214, 9).slice(0, 4).forEach((l, i) => text(l, 372, 113.7 + i * 11.8, 9));
  text('BUYER DETAILS', 12, 145.6, 8, { bold: true });
  text('Marks & Nos', 288, 144.1, 8.8, { bold: true });
  // buyer name on its own line, then the address
  [...wrap(m.buyer[0] || '', 268, 9), ...wrap(joined(m.buyer.slice(1)), 268, 9)].slice(0, 4).forEach((l, i) => text(l, 12, 162.1 + i * 11.8, 9));
  wrap(m.marks, 282, 9).slice(0, 4).forEach((l, i) => text(l, 288, 162.1 + i * 11.8, 9));
  rule(12, 570, 203.4);

  // ---- shipment grid --------------------------------------------------------------------
  const sh = m.shipment;
  const row = (i) => 211.6 + i * 12;
  pair('Port of Loading', sh.portOfLoading, 12, 78, 90, row(0), { max: 270 });
  pair('State', sh.state, 12, 78, 90, row(1), { max: 270 });
  pair('IFSC A/C No', sh.ifsc, 12, 78, 90, row(2), { max: 270 });
  pair('Country of Dest.', sh.countryOfDest, 12, 78, 90, row(3), { max: 270 });
  pair('Port of Dest.', sh.portOfDest, 12, 78, 90, row(4), { max: 122 });
  text(sh.portOfDestCode, 216, row(4) + 0.8, 9);
  pair('Country of Disch.', sh.countryOfDisch, 12, 78, 90, row(5), { max: 116 });
  pair('RBI Wvr No', sh.rbiWaiverNo, 210, 264, 270, row(5), { max: 96 });
  pair('Port of Discharge', sh.portOfDisch, 12, 78, 90, row(6), { max: 122 });
  text(sh.portOfDischCode, 216, row(6) + 0.8, 9);
  pair('Master AWB No', '', 12, 78, 90, row(7));
  pair('AD Code', sh.adCode, 12, 78, 90, row(8), { max: 74 });
  pair('Merchant/Manufacturer R/F', sh.exporterClass, 168, 276, 282, row(8));
  pair('Total Pkgs.', sh.totalPackages, 372, 456, 470.2, row(0));
  pair('Loose Pckts.', sh.loosePackets, 372, 456, 470.2, row(1));
  pair('Net Wt.', sh.netWeight, 372, 456, 470.2, row(2));
  if (sh.netWeight) text(sh.weightUnit, 534, row(2) + 0.8, 9);
  pair('No of Ctrs', sh.containers, 372, 456, 470.2, row(3));
  pair('House AWB No', '', 372, 456, 470.2, row(4));
  pair('RBI Wvr Date', sh.rbiWaiverDate, 372, 456, 470.2, row(5));
  pair('Forex Bank a/c No', sh.forexAccount, 372, 456, 470.2, row(6), { max: 110 });
  pair('Gross Wt.', sh.grossWeight, 372, 456, 470.2, row(7));
  if (sh.grossWeight) text(sh.weightUnit, 546, row(7) + 0.8, 9);
  pair('Nature of Cargo', sh.natureOfCargo, 372, 456, 468, row(8));

  // ---- invoice details ------------------------------------------------------------------
  const iv = m.invoice;
  text('INVOICE DETAILS', 12, 325.1, 8);
  rule(12, 570, 328.8);
  const irow = (i) => 337.1 + i * 12;
  pair('Inv. No.', iv.no, 12, 84, 96, irow(0), { dy: 0.7, max: 116 });
  pair('Inv Date', iv.date, 12, 84, 96, irow(1), { dy: 0.7 });
  pair('Nature of Contract', iv.contract, 12, 84, 96, irow(2), { dy: 0.7 });
  pair('Inv Curr', iv.currency, 12, 84, 96, irow(3), { dy: 0.7 });
  pair('Add Freight', iv.addFreight, 12, 84, 96, irow(4), { dy: 0.7 });
  pair('Inv Val', iv.value, 216, 282, 296.2, irow(0), { dy: 1, size: 8.8, bold: true });
  pair('FOB Val', iv.fob, 216, 282, 296.2, irow(1));
  pair('Inv Value(INR)', iv.valueInr, 216, 282, 296.2, irow(2));
  pair('DBK Val', iv.dbk, 216, 282, 296.2, irow(3), { dy: 1, size: 8.8, bold: true, underline: true });
  pair('ROSCTL', iv.rosctl, 216, 282, 296.2, irow(4));
  pair('FOB Value (INR)', iv.fobInr, 384, 468, 482.2, irow(1), { dy: 1, size: 8.8, bold: true, labelBold: true });

  text('RATE', 108, 403.1, 8); text('CUR', 138, 403.1, 8); text('AMOUNT', 174.4, 403.1, 8);
  rule(12, 215.2, 408.1, 0.5, [1, 2]);
  text('Third Party Information', 268.5, 406.8, 8.8, { bold: true });
  iv.charges.forEach((c, i) => {
    const y = 421.1 + i * 12;
    text(c.label, 12, y, 8); text(':', 84, y, 8);
    text(c.rate, 98, y - 0.2, 8); text(c.cur, 138, y - 0.2, 8); text(c.amount, 176, y - 0.2, 8);
  });
  text('Aeo Code:', 264, 457.8, 8.8, { bold: true });
  text('Aeo Country', 426, 457.8, 8.8, { bold: true });
  text('Aeo Role:', 504, 457.8, 8.8, { bold: true });
  pair('Nature Of', iv.payment, 12, 84, 96, 499.1, { dy: 0.7 });
  pair('Payment Prd', iv.paymentDays, 228, 282, 300, 499.1, { dy: 0.7 });
  pair('Exchange Rate', iv.rate, 378, 444, 458.2, 499.1);

  // ---- flowing part: items, documents, Single Window, declarations ---------------------
  let y = 499.1;
  /** Place a block `h` high, `pre` below the last one; a block that does not fit starts a new page. */
  const block = (pre, h, draw) => {
    if (y + pre + h > LIMIT) { doc.addPage('letter', 'portrait'); y = TOP; pre = 0; }
    const top = y + pre;
    draw(top);
    y = top + h;
  };

  m.items.forEach((it, n) => {
    block(n === 0 ? 16 : 10.5, 35, (t) => {
      rule(12, 588, t); rule(12, 588, t + 35);
      text('Sl No', 18, t + 8.2, 8); text('Description', 180, t + 8.2, 8);
      text('Quantity', 18, t + 20.2, 8); text('RITC', 78.8, t + 20.2, 8); text('Unit Price', 180, t + 20.2, 8);
      text('REWARD ITEM', 432, t + 20.2, 8); text('PMV(INR)', 504, t + 20.2, 8);
      text('Unit', 18, t + 32.3, 8); text('Scheme', 78, t + 32.3, 8); text('Rate', 180, t + 32.3, 8);
      text('FOB(INR)', 288, t + 32.3, 8); text('Quantity', 350.1, t + 32.3, 8); text('Amount', 390, t + 32.3, 8);
      text('THIRD PARTY', 432, t + 32.3, 8); text('ROSL', 526.1, t + 32.3, 8, { bold: true });
    });
    const desc = wrap(it.description, 436, 9);
    block(0, 16 + (Math.max(desc.length, 1) - 1) * 11.8, (t) => {
      text(it.sl, 20.2, t + 16, 9);
      text(it.ritc, 75.8, t + 15.3, 8, { bold: true });
      desc.forEach((l, i) => text(l, 150, t + 16 + i * 11.8, 9));
    });
    block(0, 24, (t) => {
      text(it.scheme, 18, t + 24, 8.8, { bold: true });
      text(it.schemeName, 78, t + 24, 8.8, { bold: true, max: 150 });
      text(it.reward, 474, t + 24, 8.8, { bold: true });
    });
    block(0, 11.7, (t) => {
      const b = t + 11.7;
      text(it.quantity, 20.2, b, 9); text(it.unit, 91.5, b, 9);
      if (it.price) { text(`${it.price} PER`, 156, b, 8); text(it.per, 204.7, b, 9); text(it.rateUnit, 211.4, b, 8); }
      text(it.fobInr, 290.2, b, 9); text(it.amount, 392.2, b, 9); text(it.pmv, 552.5, b, 9, { align: 'right' });
    });
    block(0, 12, (t) => text(it.rosl, 551.5, t + 12, 8.8, { bold: true, align: 'right' }));
    block(0, 14.3, (t) => {
      const b = t + 14.3;
      text('End use:', 19.3, b, 9); text(it.endUse, 60, b, 9);
      text('IGST Payment:', 103.8, b, 9); text(it.igstStatus, 170.5, b, 9);
      text('IGST Amount:', 203.8, b, 9); text(it.igstAmount, 336.5, b, 9, { align: 'right' });
      text('Taxable Value:', 340, b, 9); text(it.taxable, 478.5, b, 9, { align: 'right' });
    });
    if (it.drawback) {
      block(0, 15, (t) => {
        const b = t + 15;
        text('DrawBack', 18, b, 9); text(it.drawback.serial, 77, b, 9); text(it.drawback.rate, 174, b, 9, { max: 150 });
        text(it.drawback.quantity, 333.7, b, 9); text(it.drawback.amount, 392.2, b, 9);
      });
    }
  });

  block(10.5, 46, (t) => {
    text('Supporting Document', 21, t + 15, 8.8, { bold: true, underline: true });
    [['JobNo', 30.1], ['InvNo', 57.7], ['IRN No', 123.7], ['DTCode', 217.4], ['DIPName', 268.8], ['Date', 384], ['DBPName', 441.3]]
      .forEach(([l, x]) => text(l, x, t + 45, 8.8, { bold: true, underline: true }));
  });
  // an empty row, as the CB's checklist prints, when no document is attached yet
  for (const d of m.supporting.length ? m.supporting : [{}]) {
    block(0, 12, (t) => {
      const b = t + 12;
      text(d.jobNo, 23, b, 9); text(d.invNo, 57.7, b, 9, { max: 68 }); text(d.irn, 129.7, b, 9);
      text(d.dtCode, 228, b, 9); text(d.dipName, 269.2, b, 9, { max: 112 }); text(d.date, 384, b, 9);
      text(d.dbpName, 441.3, b, 9, { max: 140 });
    });
  }
  block(0, 5.9, (t) => { rule(18, 570, t + 2.9, 1); rule(18, 576, t + 5.9, 3.5); });
  block(0, 32.5, (t) => {
    text("License Detail's", 21, t + 13.5, 8.8, { bold: true });
    [['Sr.No', 25.8], ['ItemSrNo', 54], ['LIC/Reg No', 102], ['Date', 174], ['Sr.No.E', 226], ['Qty', 271.9], ['Expunit', 318],
      ['Sr.No.PartC', 357.8], ['Qty', 419.6], ['IMPUnit', 456], ['IndiImpt', 504]]
      .forEach(([l, x]) => text(l, x, t + 31.5, 8.8, { bold: true, underline: true }));
  });

  block(14.9, 53, (t) => {
    text('Single Window Details', 21.7, t + 28.6, 9.8, { bold: true, underline: 0.95 });
    [['JobNo', 23], ['JobYear', 57], ['InvNo', 101.8], ['TEMNO', 144.6], ['Type', 183.5], ['Qualifier', 210], ['InfoCode', 264],
      ['InfoText', 324], ['Msr', 439.8], ['UQC', 480]]
      .forEach(([l, x]) => text(l, x, t + 51.1, 8.8, { bold: true, underline: true }));
  });
  m.singleWindow.rows.forEach((r, i) => {
    block(0, i === 0 ? 12 : 11.9, (t) => {
      const b = t + (i === 0 ? 12 : 11.9);
      text(r.jobNo, 23.6, b, 9); text(r.year, 56.2, b, 9); text(r.invNo, 118, b, 9, { align: 'center', max: 58 });
      text(r.temNo, 172.5, b, 9, { align: 'right' }); text(r.type, 181.1, b, 9);
      text(r.qualifier, 231, b, 9, { align: 'center' }); text(r.code, 291, b, 9, { align: 'center' });
      text(r.text, 324, b, 9, { max: 100 }); text(r.msr, 469.5, b, 9, { align: 'right' }); text(r.uqc, 480, b, 9);
    });
  });
  block(0, 17.9, (t) => {
    const b = t + 17.9;
    text('IGST Amount', 267, b, 8.8, { bold: true }); text(m.igstTotal, 402.5, b, 8.8, { bold: true, align: 'right' });
    text('Taxable Value', 420, b, 8.8, { bold: true }); text(m.taxableTotal, 564.5, b, 8.8, { bold: true, align: 'right' });
  });
  block(0, 143.3, (t) => {
    text('I / We undertake to abide by the provisions of Foreign Exchange Management Act, 1999, as amended from time to time, including realisation', 12, t + 18, 9);
    text('or repatriation of foreign exchange to or from India.', 12, t + 29.8, 9);
    text('* To be submitted with the exports goods in the warehouse.', 12, t + 53.4, 9);
    text('I/We hereby declare that the particulars given herein are true and are correct', 18, t + 125.3, 8);
    text('Signature of', 492, t + 131.3, 8);
    text('Exporter/CHA with date', 450, t + 143.3, 8);
  });

  // ---- notes for whoever checks the draft (not part of the CHA's checklist) -------------
  drawNotes(doc, m, { text, wrap, rule, width });

  // ---- page header on every page --------------------------------------------------------
  const pages = doc.internal.getNumberOfPages();
  for (let p = 1; p <= pages; p++) {
    doc.setPage(p);
    text('CHECK LIST FOR SHIPPING BILL', 236.5, 21.0, 8.8, { bold: true, align: 'center' });
    text(m.header.cbName, 237.5, 36.0, 12.4, { bold: true, align: 'center', max: 280 });
    if (m.header.cbCode) text(`(${m.header.cbCode})`, 238.5, 52.5, 12.4, { bold: true, align: 'center' });
    text('Page No:', 462.5, 20.3, 8); text(`Page ${p} of ${pages}`, 498, 21.0, 9);
    text('Job No:', 466.9, 32.3, 8); text(m.header.jobNo, 498, 33.0, 9);
    text('Print Date/Time:', 438.1, 50.3, 8); text(m.header.printDate, 498, 51.0, 9); text(m.header.printTime, 540, 51.0, 9);
    doc.setTextColor(110);
    text('DRAFT FOR CHECKING', 12, 21.0, 8, { bold: true });
    text('Prepared from the invoice', 12, 30.5, 7);
    text(m.header.fileName, 12, 39, 7, { max: 135 });
    doc.setTextColor(0);
  }
  return doc;
}

/**
 * Last page(s): the checklist fields still blank or only suggested, each coded field with its
 * options and what they mean (the box of the option on the draft is ticked), the checks, and
 * what the codes printed on the checklist mean.
 */
function drawNotes(doc, m, { text, wrap, rule, width }) {
  if (!m.fields.length && !m.checks.length && !m.glossary.length && !m.sources.length) return;
  const TOP_NOTES = 76;
  let y = TOP_NOTES;
  const newPage = () => { doc.addPage('letter', 'portrait'); y = TOP_NOTES; };
  const need = (h) => { if (y + h > LIMIT) newPage(); };
  const box = (x, yb, ticked) => {
    doc.setLineWidth(0.6);
    doc.rect(x, yb - 6.2, 6.5, 6.5);
    if (ticked) { doc.line(x + 1.2, yb - 5, x + 5.3, yb - 0.9); doc.line(x + 5.3, yb - 5, x + 1.2, yb - 0.9); }
  };
  const heading = (title) => {
    need(40);
    y += 8;
    text(title, 12, y, 9.8, { bold: true });
    rule(12, 588, y + 3, 0.5);
    y += 15;
  };

  doc.addPage('letter', 'portrait');
  text('TO FILL OR CONFIRM ON THIS CHECKLIST', 12, y, 10, { bold: true, underline: 0.95 });
  y += 14;
  wrap('Only fields printed on the checklist. "Fill" = not on the invoice; "Confirm" = worked out from the invoice. For a field with options, the ticked box is what this draft shows: tick the right one if it is different.', 576, 9)
    .forEach(l => { text(l, 12, y, 9); y += 11; });

  let section = null;
  for (const f of m.fields) {
    const label = wrap(f.label, 150, 9, true);
    const options = f.options || [];
    // a long value without options (marks, addresses) runs across both right-hand columns
    const wide = !options.length && f.value && width(f.value, 9) > 118;
    const value = f.value ? wrap(f.value, wide ? 420 : 118, 9) : [];
    const codeW = options.length ? Math.max(...options.map(o => width(o.code, 8.5, true))) : 0;
    const mx = 306 + Math.max(codeW + 6, 28); // meanings line up after the longest code
    const opts = options.map(o => ({ ...o, lines: wrap(o.meaning, 588 - mx, 8.5) }));
    const optH = opts.reduce((h, o) => h + o.lines.length * 10 + 1.5, 0);
    const nx = wide ? 168 : 296;
    const note = f.note ? wrap(f.note, 588 - nx, 8.5) : [];
    const h = wide
      ? Math.max(label.length * 11 + 10, value.length * 11 + note.length * 10) + 6
      : Math.max(label.length * 11 + 10, value.length * 11, optH + note.length * 10) + 6;
    if (f.section !== section) { heading(f.section); section = f.section; }
    need(h);
    label.forEach((l, i) => text(l, 12, y + i * 11, 9, { bold: true }));
    doc.setTextColor(90);
    text(f.status === 'fill' ? 'Fill' : 'Confirm', 12, y + label.length * 11 - 0.5, 7.5);
    doc.setTextColor(0);
    if (value.length) value.forEach((l, i) => text(l, 168, y + i * 11, 9));
    else rule(168, 286, y + 1.5, 0.5, [1, 1.5]);
    let oy = wide ? y + value.length * 11 : y;
    for (const o of opts) {
      box(296, oy, up(o.code) === up(f.value));
      text(o.code, 306, oy, 8.5, { bold: true });
      o.lines.forEach((l, i) => text(l, mx, oy + i * 10, 8.5));
      oy += o.lines.length * 10 + 1.5;
    }
    doc.setTextColor(70);
    note.forEach((l, i) => text(l, nx, oy + i * 10, 8.5));
    doc.setTextColor(0);
    y += h;
  }

  if (m.checks.length) {
    heading('Checks');
    for (const c of m.checks) {
      const body = wrap(c.message, 420, 9);
      need(body.length * 11 + 3);
      text(c.severity === 'error' ? 'Error' : 'Check', 12, y, 9, { bold: true });
      body.forEach((l, i) => text(l, 168, y + i * 11, 9));
      y += body.length * 11 + 3;
    }
  }

  if (m.sources.length) {
    heading('Where the rates come from');
    for (const src of m.sources) {
      const body = wrap(src, 576, 8.5);
      need(body.length * 10 + 2);
      body.forEach((l, i) => text(l, 12, y + i * 10, 8.5));
      y += body.length * 10 + 2;
    }
  }

  if (m.glossary.length) {
    heading('What the codes on this checklist mean');
    for (const g of m.glossary) {
      const body = wrap(g.meaning, 420, 8.5);
      need(body.length * 10 + 2);
      text(g.term, 12, y, 8.5, { bold: true, max: 150 });
      body.forEach((l, i) => text(l, 168, y + i * 10, 8.5));
      y += body.length * 10 + 2;
    }
  }
}
