// What a checklist built from an invoice asks of the CHA: the values still to fill in, the
// values worked out from the invoice to confirm, and the checks to look at. checklistModel()
// is used by the app's counts and by the notes page of the checklist PDF (checklist-cha.js).

import { computeJob } from './compute.js';
import { validate } from './validate.js';
import { inr, cmp, sub } from './format.js';
import { tableByTag } from './flatfile.js';
import { GST_STATES, COUNTRIES } from './lookups.js';

const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const up = (v) => String(v ?? '').trim().toUpperCase();
const money = (v) => (blank(v) ? '' : inr(v));
const country = (code) => (blank(code) ? '' : `${up(code)}${COUNTRIES[up(code)] ? ` ${COUNTRIES[up(code)][0]}` : ''}`);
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
  add('Consignee country', country(sb.consignee_country), 'SB.consignee_country');
  add('Port of loading code', sb.port_of_loading, 'SB.port_of_loading', 'Looked up from the port name.');
  add('Port of discharge code', sb.port_of_discharge, 'SB.port_of_discharge', 'Looked up from the port name.');
  add('Country of discharge', country(sb.country_of_discharge), 'SB.country_of_discharge');
  add('Port of final destination code', sb.port_of_final_destination, 'SB.port_of_final_destination');
  add('Country of final destination', country(sb.country_of_final_destination), 'SB.country_of_final_destination');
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
    add('scheme code', it.scheme_code, `ITEM.${n}.scheme_code`, blank(it.scheme_code) ? 'e.g. 19 drawback, 60 drawback and RoSCTL, 00 free SB.' : 'Usual scheme for this HSN chapter (60 for apparel and made-ups, else 19).');
    const dbk = (job.records.DBK || []).find(d => `${Number(d.invoice_sr_no)}/${Number(d.item_sr_no)}` === k);
    const scheme = String(it.scheme_code || '').trim().padStart(2, '0');
    if (!dbk?.dbk_serial_no && (blank(it.scheme_code) || !['00', '99'].includes(scheme))) add('drawback serial no. and rate', '', '', blank(it.scheme_code) ? 'If drawback is claimed.' : '');
    else if (dbk?.dbk_serial_no) add('drawback serial no.', dbk.dbk_serial_no, `DBK.${k}.dbk_serial_no`);
    add('end use', it.end_use, `ITEM.${n}.end_use`, blank(it.end_use) ? 'e.g. GNX200.' : 'Usual code for general goods.');
    if (blank(it.pmv)) add('present market value (INR)', '', `ITEM.${n}.pmv`, 'Usually the unit price in INR.');
    add('RoDTEP / RoSCTL claim (reward item)', it.reward_item && meaning('ITEM', 'reward_item', it.reward_item), `ITEM.${n}.reward_item`);
    add('IGST payment status', it.igst_payment_status && meaning('ITEM', 'igst_payment_status', it.igst_payment_status), `ITEM.${n}.igst_payment_status`, blank(it.igst_payment_status) ? 'P when IGST is paid, LUT when exported under LUT.' : up(it.igst_payment_status) === 'LUT' ? 'The invoice shows no IGST.' : 'The invoice shows IGST.');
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
    // Leave out what the checklist already lists to fill, and containers (known only after stuffing).
    .filter(i => !/is mandatory\.$|^Add the |^Declare the RoDTEP|needs DBK details|^Enter the ICEGATE ID|^Number of containers/.test(i.message))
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

/** What the CHA has to fill in or confirm, and the checks to look at. */
export function checklistModel(job) {
  return { toConfirm: confirmList(job), checks: checksOf(job, computeJob(job)) };
}
