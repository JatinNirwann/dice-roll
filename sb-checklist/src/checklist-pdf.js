// Checklist PDF for the CHA to confirm, built from a job created from an invoice.
// checklistModel() decides the content (testable without a PDF library); renderChecklistPdf()
// draws it with jsPDF + jspdf-autotable (passed in, so this file works in the browser and Node).

import { computeJob } from './compute.js';
import { validate } from './validate.js';
import { sanitize, toYmd, ymdToDisplay, inr, fc, cmp, sub } from './format.js';
import { tableByTag } from './flatfile.js';
import { GST_STATES } from './lookups.js';

const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const up = (v) => String(v ?? '').trim().toUpperCase();
const date = (v) => ymdToDisplay(toYmd(v)) || String(v ?? '');
const money = (v) => (blank(v) ? '' : inr(v));
const meaning = (tag, id, v) => {
  const f = tableByTag[tag]?.fields.find(x => x.id === id);
  const hit = f?.allowed?.find(a => a.code.toUpperCase() === up(v));
  return hit ? `${up(v)} - ${hit.meaning}` : String(v ?? '');
};

/** What the CHA has to fill in or confirm, in checklist order. */
function confirmList(job) {
  const s = job.settings || {};
  const sb = job.records.SB?.[0] || {};
  const inv = job.records.INVOICE?.[0] || {};
  const ex = job.records.EXCHANGE?.[0] || {};
  const prov = job.extra?.provenance || {};
  const names = job.extra?.names || {};
  const rows = [];
  const add = (label, value, provKey, note = '') => {
    const how = blank(value) ? 'fill' : prov[provKey] === 'suggested' ? 'confirm' : null;
    if (how) rows.push({ label, value: blank(value) ? '' : String(value), status: how, note });
  };
  add('Customs station', s.customHouse ? `${up(s.customHouse)} ${names[up(s.customHouse)] || ''}`.trim() : '', 'settings.customHouse', 'From the port of loading on the invoice.');
  add('CHA licence number', sb.cha_license_no, 'SB.cha_license_no');
  add('IEC', sb.iec, 'SB.iec', 'Taken from the PAN in the GSTIN.');
  add('IEC branch serial no.', sb.branch_sr_no, 'SB.branch_sr_no', 'Usually 0.');
  add('GSTN type', sb.gstn_type && meaning('SB', 'gstn_type', sb.gstn_type), 'SB.gstn_type');
  add('AD code', sb.ad_code, 'SB.ad_code', 'Must be registered at the customs station.');
  add('Exporter type', sb.exporter_type && meaning('SB', 'exporter_type', sb.exporter_type), 'SB.exporter_type');
  add('Exporter class (merchant / manufacturer)', sb.exporter_class && meaning('SB', 'exporter_class', sb.exporter_class), 'SB.exporter_class');
  add('State of origin', sb.state_of_origin && `${sb.state_of_origin} ${GST_STATES[sb.state_of_origin] || GST_STATES[Number(sb.state_of_origin)] || ''}`.trim(), 'SB.state_of_origin', 'From the GSTIN state code.');
  add('Consignee country', sb.consignee_country, 'SB.consignee_country');
  add('Port of loading code', sb.port_of_loading, 'SB.port_of_loading', 'Looked up from the port name.');
  add('Port of discharge code', sb.port_of_discharge, 'SB.port_of_discharge', 'Looked up from the port name.');
  add('Country of discharge', sb.country_of_discharge, 'SB.country_of_discharge');
  add('Port of final destination code', sb.port_of_final_destination, 'SB.port_of_final_destination');
  add('Country of final destination', sb.country_of_final_destination, 'SB.country_of_final_destination');
  add('Nature of cargo', sb.nature_of_cargo && meaning('SB', 'nature_of_cargo', sb.nature_of_cargo), 'SB.nature_of_cargo', 'C containerised, CP containerised and packaged, P packaged (air: P only).');
  add('Total packages', sb.total_packages, 'SB.total_packages');
  add('Gross / net weight', blank(sb.gross_weight) && blank(sb.net_weight) ? '' : `${sb.gross_weight || '?'} / ${sb.net_weight || '?'} ${sb.unit_of_measurement || ''}`, 'SB.gross_weight');
  add('Nature of contract', inv.nature_of_contract, 'INVOICE.0.nature_of_contract');
  add('Unit price includes (add freight)', inv.add_freight && meaning('INVOICE', 'add_freight', inv.add_freight), 'INVOICE.0.add_freight');
  add('Nature of payment', inv.nature_of_payment && meaning('INVOICE', 'nature_of_payment', inv.nature_of_payment), 'INVOICE.0.nature_of_payment');
  add('Payment period (days)', inv.payment_period_days, 'INVOICE.0.payment_period_days');
  if (up(inv.invoice_currency) !== 'INR') {
    add(`Exchange rate (1 ${up(inv.invoice_currency) || 'FC'} in INR)`, ex.rate && prov['EXCHANGE.0.rate'] === 'suggested' ? `${ex.rate} (from invoice totals)` : ex.rate, 'EXCHANGE.0.rate', 'Notified rate for the date of filing.');
  }
  const itemRows = [];
  const addItem = (srNo, label, value, provKey, note = '') => {
    const how = blank(value) ? 'fill' : prov[provKey] === 'suggested' ? 'confirm' : null;
    if (how) itemRows.push({ srNo, label, value: blank(value) ? '' : String(value), status: how, note });
  };
  add('District of origin', job.extra?.districtOfOrigin, 'extra.districtOfOrigin', 'District code where the goods are made.');
  (job.records.ITEM || []).forEach((it, n) => {
    const tag = it.item_sr_no;
    const add = (label, value, provKey, note) => addItem(tag, label.replace(/^\d+: /, ''), value, provKey, note);
    const k = `${Number(it.invoice_sr_no)}/${Number(it.item_sr_no)}`;
    add('RITC (ITC-HS)', it.ritc_code, `ITEM.${n}.ritc_code`);
    add('unit (UQC)', it.unit_of_measurement, `ITEM.${n}.unit_of_measurement`, 'Customs unit code for the unit printed on the invoice.');
    add('scheme code', it.scheme_code, `ITEM.${n}.scheme_code`, 'e.g. 19 drawback, 60 drawback and RoSCTL, 00 free SB.');
    const dbk = (job.records.DBK || []).find(d => `${Number(d.invoice_sr_no)}/${Number(d.item_sr_no)}` === k);
    const scheme = String(it.scheme_code || '').trim().padStart(2, '0');
    if (!dbk?.dbk_serial_no && (blank(it.scheme_code) || !['00', '99'].includes(scheme))) add('drawback serial no. and rate', '', '', blank(it.scheme_code) ? 'If drawback is claimed.' : '');
    else if (dbk?.dbk_serial_no) add('drawback serial no.', dbk.dbk_serial_no, `DBK.${k}.dbk_serial_no`);
    add('end use', it.end_use, `ITEM.${n}.end_use`, 'e.g. GNX200.');
    if (blank(it.pmv)) add('present market value (INR)', '', `ITEM.${n}.pmv`, 'Usually the unit price in INR.');
    add('RoDTEP / RoSCTL claim (reward item)', it.reward_item && meaning('ITEM', 'reward_item', it.reward_item), `ITEM.${n}.reward_item`);
    add('IGST payment status', it.igst_payment_status && meaning('ITEM', 'igst_payment_status', it.igst_payment_status), `ITEM.${n}.igst_payment_status`, 'P when IGST is paid, LUT when exported under LUT.');
  });
  // One row per question: "Items 1, 2, 3: scheme code" instead of a row per item.
  const merged = new Map();
  for (const r of itemRows) {
    const key = `${r.label}|${r.status}|${r.value}|${r.note}`;
    if (!merged.has(key)) merged.set(key, { ...r, items: [] });
    merged.get(key).items.push(r.srNo);
  }
  const count = (job.records.ITEM || []).length;
  for (const r of merged.values()) {
    const who = count === 1 ? `Item ${r.items[0]}` : r.items.length === count ? 'All items' : `Item${r.items.length > 1 ? 's' : ''} ${r.items.join(', ')}`;
    rows.push({ label: `${who}: ${r.label}`, value: r.value, status: r.status, note: r.note });
  }
  if (!(job.records.SUPPORTINGDOCS || []).some(d => !blank(d.image_reference_number))) add('eSANCHIT IRN of the invoice', '', '', 'Upload the invoice on eSANCHIT and quote its IRN.');
  return rows;
}

/** Problems the CHA should look at: format errors, spec rules, mismatches with the invoice. */
function checksOf(job, calc) {
  const relevant = new Set(['SETTINGS', 'SB', 'INVOICE', 'EXCHANGE', 'ITEM']);
  const out = validate(job)
    .filter(i => relevant.has(i.table) && i.table !== 'SETTINGS' && i.severity !== 'info')
    .filter(i => !/is mandatory\.$|^Add the |^Declare the RoDTEP|needs DBK details|^Enter the ICEGATE ID/.test(i.message))
    .map(i => ({ severity: i.severity, message: i.message }));
  const totals = job.extra?.invoice?.totals || {};
  const inv = calc.invoices[0];
  if (inv && totals.amountInr && inv.valueInr && cmp(inv.valueInr, totals.amountInr) !== 0) {
    out.push({ severity: 'warning', message: `Invoice INR total ${money(totals.amountInr)} differs from ${money(inv.valueInr)} worked out at the exchange rate (difference ${money(sub(2, totals.amountInr, inv.valueInr))}).` });
  }
  for (const n of job.extra?.invoice?.notes || []) out.push({ severity: 'warning', message: n });
  const seen = new Set();
  return out.filter(i => (seen.has(i.message) ? false : seen.add(i.message)));
}

export function checklistModel(job, { now = new Date() } = {}) {
  const s = job.settings || {};
  const sb = job.records.SB?.[0] || {};
  const inv = job.records.INVOICE?.[0] || {};
  const x = job.extra?.invoice || {};
  const names = job.extra?.names || {};
  const prov = job.extra?.provenance || {};
  const calc = computeJob(job);
  const ic = calc.invoices[0] || {};
  const star = (key) => (prov[key] === 'suggested' ? ' *' : '');
  const port = (code, key) => (blank(code) ? '' : `${names[up(code)] ? `${names[up(code)]} ` : ''}(${up(code)})${star(key)}`);
  const lines = (...v) => v.flat().filter(t => !blank(t)).map(t => sanitize(t));
  const year = (toYmd(s.jobDate) || '').slice(0, 4);
  const pad = (n) => String(n).padStart(2, '0');

  return {
    title: 'CHECKLIST FOR SHIPPING BILL',
    subtitle: 'Draft for CHA confirmation',
    preparedBy: sanitize(s.cbName || ''),
    meta: [
      ['Job No', blank(s.jobNo) ? 'not set' : `${s.jobNo}/${year}`],
      ['Job date', date(s.jobDate)],
      ['Customs station', blank(s.customHouse) ? '' : `${up(s.customHouse)}${star('settings.customHouse')}`],
      ['Prepared', `${pad(now.getDate())}/${pad(now.getMonth() + 1)}/${now.getFullYear()} ${pad(now.getHours())}:${pad(now.getMinutes())}`],
      ['Invoice file', sanitize(x.fileName || '')],
    ],
    exporter: lines(
      sb.exporter_name,
      (x.exporterAddress?.length ? x.exporterAddress : [sb.exporter_address1, sb.exporter_address2, [sb.exporter_city, sb.exporter_state, sb.exporter_pin].filter(Boolean).join(', ')]),
      `IEC: ${sb.iec || '-'}${star('SB.iec')}   Branch: ${sb.branch_sr_no ?? '-'}${star('SB.branch_sr_no')}`,
      `GSTIN: ${sb.gstn_id || '-'} (${sb.gstn_type || '-'}${star('SB.gstn_type')})`,
      `AD code: ${sb.ad_code || '-'}`,
      `State of origin: ${sb.state_of_origin || '-'}${star('SB.state_of_origin')}   District: ${job.extra?.districtOfOrigin || '-'}`,
      `Class: ${sb.exporter_class ? meaning('SB', 'exporter_class', sb.exporter_class) : '-'}`,
    ),
    consignee: lines(sb.consignee_name, x.consigneeAddress?.length ? x.consigneeAddress : [sb.consignee_address1, sb.consignee_address2, sb.consignee_address3, sb.consignee_address4], `Country: ${sb.consignee_country || '-'}${star('SB.consignee_country')}`),
    buyer: x.buyer?.name ? lines(x.buyer.name, x.buyer.address || []) : lines('Same as consignee'),
    shipment: [
      ['Port of loading', port(sb.port_of_loading, 'SB.port_of_loading')],
      ['Port of discharge', `${port(sb.port_of_discharge, 'SB.port_of_discharge')}${sb.country_of_discharge ? ` ${sb.country_of_discharge}${star('SB.country_of_discharge')}` : ''}`],
      ['Final destination', `${port(sb.port_of_final_destination, 'SB.port_of_final_destination')}${sb.country_of_final_destination ? ` ${sb.country_of_final_destination}${star('SB.country_of_final_destination')}` : ''}`],
      ['Packages', [sb.total_packages, x.packageKind, x.packageNumbers ? `(Nos. ${x.packageNumbers})` : ''].filter(Boolean).join(' ')],
      ['Gross weight', blank(sb.gross_weight) ? '' : `${sb.gross_weight} ${sb.unit_of_measurement || ''}`],
      ['Net weight', blank(sb.net_weight) ? '' : `${sb.net_weight} ${sb.unit_of_measurement || ''}`],
      ['Nature of cargo', sb.nature_of_cargo ? meaning('SB', 'nature_of_cargo', sb.nature_of_cargo) : ''],
      ['Marks & nos.', sb.marks_and_numbers || ''],
    ].map(([k, v]) => [k, sanitize(v)]),
    invoice: [
      ['Invoice no. / date', `${inv.invoice_no || '-'}  dated ${date(inv.invoice_date) || '-'}`],
      ['Currency', up(inv.invoice_currency)],
      ['Terms', `${inv.nature_of_contract || '-'}${star('INVOICE.0.nature_of_contract')}${x.termsRaw && x.termsRaw !== inv.nature_of_contract ? ` (invoice says ${x.termsRaw})` : ''}`],
      ['Payment', [inv.nature_of_payment, inv.payment_period_days ? `${inv.payment_period_days} days` : ''].filter(Boolean).join(', ')],
      ['Exchange rate', ic.rate ? `1 ${ic.currency} = INR ${ic.rate}${star('EXCHANGE.0.rate')}` : 'not entered'],
    ].map(([k, v]) => [k, sanitize(v)]),
    values: [
      ['Invoice value', ic.valueFc ? `${ic.currency} ${fc(ic.valueFc)}` : ''],
      ['FOB value', ic.fobFc ? `${ic.currency} ${fc(ic.fobFc)}${ic.fobExact ? '' : ' (est.)'}` : ''],
      ['Invoice value (INR)', money(ic.valueInr)],
      ['FOB value (INR)', money(ic.fobInr)],
      ['IGST (INR)', money(ic.igstInr)],
      ['Drawback (INR, est.)', money(ic.dbkInr)],
      ['RoDTEP / RoSCTL (INR, est.)', money(ic.rodtepInr)],
    ].filter(([, v]) => !blank(v)),
    items: calc.items.map((row, n) => {
      const it = row.record;
      const dbk = (job.records.DBK || []).find(d => `${Number(d.invoice_sr_no)}/${Number(d.item_sr_no)}` === row.key);
      return {
        sl: String(it.item_sr_no),
        description: sanitize([it.description_1, it.description_2, it.description_3].filter(Boolean).join(' ')),
        ritc: `${it.ritc_code || ''}`,
        qty: `${it.quantity || ''} ${it.unit_of_measurement || ''}`.trim(),
        price: blank(it.unit_price) ? '' : `${it.unit_price} / ${it.no_of_units || 1} ${it.unit_of_rate || ''}`.trim(),
        amount: blank(row.valueFc) ? '' : fc(row.valueFc),
        fobInr: money(row.fobInr),
        taxable: money(it.taxable_value),
        igst: blank(it.igst_amount) ? '' : `${money(it.igst_amount)}${row.igstRate ? ` @${row.igstRate}%` : ''}`,
        scheme: it.scheme_code || '',
        pmv: blank(it.pmv) ? '' : `${money(it.pmv)}${prov[`ITEM.${n}.pmv`] === 'suggested' ? ' *' : ''}`,
        dbk: dbk ? `${dbk.dbk_serial_no || ''}${row.dbkInr ? ` ${money(row.dbkInr)}` : ''}` : '',
      };
    }),
    toConfirm: confirmList(job),
    checks: checksOf(job, calc),
    declaration: [
      'I/We undertake to abide by the provisions of the Foreign Exchange Management Act, 1999, as amended from time to time, including realisation or repatriation of foreign exchange to or from India.',
      'I/We hereby declare that the particulars given herein are true and correct.',
    ],
  };
}

/** Draw the checklist. `jsPDF` is the jsPDF class, `autoTable` the jspdf-autotable function. */
export function renderChecklistPdf(jsPDF, autoTable, job, { now = new Date() } = {}) {
  const m = checklistModel(job, { now });
  const doc = new jsPDF({ orientation: 'landscape', unit: 'mm', format: 'a4', compress: true });
  const W = doc.internal.pageSize.getWidth();
  const H = doc.internal.pageSize.getHeight();
  const M = 10;
  doc.setProperties({ title: `Checklist ${job.settings?.jobNo || ''}`.trim(), creator: 'sb-checklist' });
  const base = { theme: 'grid', styles: { font: 'helvetica', fontSize: 8, cellPadding: 1.4, textColor: 20, lineColor: 120, lineWidth: 0.15, overflow: 'linebreak', valign: 'top' }, headStyles: { fillColor: [232, 232, 232], textColor: 20, fontStyle: 'bold' }, margin: { left: M, right: M, top: 14, bottom: 14 } };
  let y = M;

  // header box
  doc.setDrawColor(20); doc.setLineWidth(0.4);
  doc.rect(M, y, W - 2 * M, 18);
  doc.setFont('helvetica', 'bold'); doc.setFontSize(14);
  doc.text(m.title, M + 3, y + 7);
  doc.setFont('helvetica', 'normal'); doc.setFontSize(9);
  doc.text(m.subtitle + (m.preparedBy ? `  -  ${m.preparedBy}` : ''), M + 3, y + 13);
  doc.setFontSize(8);
  m.meta.forEach(([k, v], i) => { doc.text(`${k}: ${v}`, W - M - 3, y + 4.5 + i * 3.2, { align: 'right' }); });
  y += 21;

  const third = (W - 2 * M) / 3;
  autoTable(doc, {
    ...base, startY: y,
    head: [['Exporter', 'Consignee', 'Buyer (if other than consignee)']],
    body: [[m.exporter.join('\n'), m.consignee.join('\n'), m.buyer.join('\n')]],
    columnStyles: { 0: { cellWidth: third }, 1: { cellWidth: third }, 2: { cellWidth: third } },
  });
  y = doc.lastAutoTable.finalY + 3;

  const kvRows = (rows) => rows.map(([k, v]) => [{ content: k, styles: { textColor: 80 } }, { content: v || '', styles: { fontStyle: 'bold' } }]);
  const half = (W - 2 * M - 4) / 3;
  const startY = y;
  autoTable(doc, { ...base, startY, head: [['Shipment', '']], body: kvRows(m.shipment), margin: { ...base.margin, right: W - M - half }, columnStyles: { 0: { cellWidth: 30 } } });
  const y1 = doc.lastAutoTable.finalY;
  autoTable(doc, { ...base, startY, head: [['Invoice', '']], body: kvRows(m.invoice), margin: { ...base.margin, left: M + half + 2, right: W - M - 2 * half - 2 }, columnStyles: { 0: { cellWidth: 26 } } });
  const y2 = doc.lastAutoTable.finalY;
  autoTable(doc, { ...base, startY, head: [['Values', '']], body: kvRows(m.values), margin: { ...base.margin, left: M + 2 * half + 4 }, columnStyles: { 0: { cellWidth: 32 } } });
  y = Math.max(y1, y2, doc.lastAutoTable.finalY) + 3;

  autoTable(doc, {
    ...base, startY: y,
    head: [['Sl', 'Description', 'RITC', 'Quantity', 'Unit price', 'Amount', 'FOB (INR)', 'PMV (INR)', 'Taxable value (INR)', 'IGST (INR)', 'Scheme', 'Drawback']],
    body: m.items.map(i => [i.sl, i.description, i.ritc, i.qty, i.price, i.amount, i.fobInr, i.pmv, i.taxable, i.igst, i.scheme, i.dbk]),
    columnStyles: { 0: { cellWidth: 8 }, 1: { cellWidth: 52 }, 5: { halign: 'right' }, 6: { halign: 'right' }, 7: { halign: 'right' }, 8: { halign: 'right' }, 9: { halign: 'right' } },
  });
  y = doc.lastAutoTable.finalY + 3;

  if (m.checks.length) {
    autoTable(doc, {
      ...base, startY: y,
      head: [['Checks', '']],
      body: m.checks.map(c => [{ content: c.severity === 'error' ? 'ERROR' : 'Check', styles: { fontStyle: 'bold', textColor: c.severity === 'error' ? [170, 20, 20] : [120, 70, 0] } }, sanitize(c.message)]),
      columnStyles: { 0: { cellWidth: 16 } },
    });
    y = doc.lastAutoTable.finalY + 3;
  }

  // Two short tables instead of one long one: what the CHA must fill in (two per row), and
  // the values worked out from the invoice for the CHA to confirm (three per row).
  const pairs = (list, per) => {
    const rows = [];
    for (let i = 0; i < list.length; i += per) rows.push(list.slice(i, i + per));
    return rows;
  };
  const fill = m.toConfirm.filter(r => r.status === 'fill');
  const confirm = m.toConfirm.filter(r => r.status === 'confirm');
  const half2 = (W - 2 * M) / 2;
  if (fill.length) {
    autoTable(doc, {
      ...base, startY: y, styles: { ...base.styles, cellPadding: 1.1 },
      head: [[{ content: 'To fill (not on the invoice)', colSpan: 4 }]],
      body: pairs(fill, 2).map(row => row.flatMap(r => [{ content: r.label, styles: { fontStyle: 'bold' } }, { content: sanitize(r.note), styles: { textColor: 90 } }])),
      columnStyles: { 0: { cellWidth: half2 * 0.45 }, 1: { cellWidth: half2 * 0.55 }, 2: { cellWidth: half2 * 0.45 }, 3: { cellWidth: half2 * 0.55 } },
    });
    y = doc.lastAutoTable.finalY + 3;
  }
  if (confirm.length) {
    const third3 = (W - 2 * M) / 3;
    autoTable(doc, {
      ...base, startY: y, styles: { ...base.styles, cellPadding: 1.1 },
      head: [[{ content: 'Please confirm (worked out from the invoice)', colSpan: 6 }]],
      body: pairs(confirm, 3).map(row => row.flatMap(r => [{ content: r.label, styles: { textColor: 80 } }, { content: sanitize(r.value), styles: { fontStyle: 'bold' } }])),
      columnStyles: Object.fromEntries([0, 1, 2, 3, 4, 5].map(c => [c, { cellWidth: c % 2 ? third3 * 0.42 : third3 * 0.58 }])),
    });
    y = doc.lastAutoTable.finalY + 4;
  }

  if (y > H - 40) { doc.addPage(); y = 16; }
  doc.setFontSize(8); doc.setFont('helvetica', 'normal');
  for (const t of m.declaration) {
    const wrapped = doc.splitTextToSize(t, W - 2 * M);
    doc.text(wrapped, M, y);
    y += wrapped.length * 3.6 + 1;
  }
  y += 12;
  doc.setDrawColor(20); doc.setLineWidth(0.2);
  doc.line(M, y, M + 90, y); doc.line(W - M - 90, y, W - M, y);
  doc.text('Exporter: signature, name and date', M, y + 4);
  doc.text('CHA: signature, name and date', W - M - 90, y + 4);

  const pages = doc.internal.getNumberOfPages();
  for (let i = 1; i <= pages; i++) {
    doc.setPage(i);
    doc.setFontSize(7); doc.setTextColor(90);
    doc.text('* worked out from the invoice (not printed on it): please confirm.  Prepared by reading the invoice automatically; ICES computes the final FOB and benefits.', M, H - 6);
    const ref = job.settings?.jobNo ? `Job ${job.settings.jobNo}` : `Invoice ${job.records.INVOICE?.[0]?.invoice_no || ''}`.trim();
    doc.text(`${sanitize(ref)}  -  page ${i} of ${pages}`, W - M, H - 6, { align: 'right' });
    doc.setTextColor(20);
  }
  return doc;
}
