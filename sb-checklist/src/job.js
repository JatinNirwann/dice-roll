// Job model helpers shared by the app and the command line. A job is plain JSON:
//   { format, settings: {...}, records: { SB: [..], INVOICE: [..], ... }, extra: {...} }

import { tableByTag } from './flatfile.js';
import { computeJob } from './compute.js';
import { percentOf } from './format.js';

export const JOB_FORMAT = 'sb-checklist/1';
const up = (v) => String(v ?? '').trim().toUpperCase();
const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const isoToday = (d = new Date()) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

export function emptyJob(today = new Date()) {
  return {
    format: JOB_FORMAT,
    settings: { filerId: '', cbName: '', customHouse: '', jobNo: '', jobDate: isoToday(today), mode: 'P', controlNo: '' },
    records: {
      SB: [{ exporter_type: 'P', branch_sr_no: '0', gstn_type: 'GSN' }],
      INVOICE: [{ invoice_sr_no: '1', nature_of_contract: 'FOB', add_freight: 'N' }],
      EXCHANGE: [],
      ITEM: [{ invoice_sr_no: '1', item_sr_no: '1', no_of_units: '1', third_party: 'N', igst_payment_status: 'P' }],
    },
    extra: { names: {}, items: {} },
  };
}

/** Bring an opened file up to the current shape without losing anything. */
export function normalizeJob(raw) {
  const job = typeof raw === 'string' ? JSON.parse(raw) : structuredClone(raw);
  if (!job || typeof job !== 'object' || !job.records) throw new Error('This is not an sb-checklist job file.');
  job.format = JOB_FORMAT;
  job.settings = { mode: 'P', ...job.settings };
  job.extra = { names: {}, items: {}, ...job.extra };
  for (const tag of Object.keys(job.records)) {
    if (!tableByTag[tag]) delete job.records[tag];
    else if (!Array.isArray(job.records[tag])) job.records[tag] = [];
  }
  return job;
}

const linkFields = (tag) => {
  const t = tableByTag[tag];
  return { inv: t.fields.find(f => f.role === 'invSr')?.id, item: t.fields.find(f => f.role === 'itemSr')?.id };
};

/**
 * Renumber invoices 1..n and items 1..m within each invoice in their current order, and
 * move every child record (and checklist-only extras) to the new numbers.
 */
export function renumber(job) {
  const invMap = new Map();
  (job.records.INVOICE || []).forEach((inv, i) => { invMap.set(String(Number(inv.invoice_sr_no)), String(i + 1)); inv.invoice_sr_no = String(i + 1); });
  const itemMap = new Map();
  const counters = new Map();
  for (const it of job.records.ITEM || []) {
    const oldKey = `${Number(it.invoice_sr_no)}/${Number(it.item_sr_no)}`;
    const inv = invMap.get(String(Number(it.invoice_sr_no))) ?? it.invoice_sr_no;
    const n = (counters.get(inv) || 0) + 1;
    counters.set(inv, n);
    it.invoice_sr_no = inv;
    it.item_sr_no = String(n);
    itemMap.set(oldKey, `${inv}/${n}`);
  }
  for (const [tag, rows] of Object.entries(job.records)) {
    if (tag === 'INVOICE' || tag === 'ITEM') continue;
    const { inv, item } = linkFields(tag);
    if (!inv) continue;
    for (const r of rows) {
      if (item) {
        const mapped = itemMap.get(`${Number(r[inv])}/${Number(r[item])}`);
        if (mapped) [r[inv], r[item]] = mapped.split('/');
      } else {
        r[inv] = invMap.get(String(Number(r[inv]))) ?? r[inv];
      }
    }
  }
  const extras = {};
  for (const [k, v] of Object.entries(job.extra?.items || {})) extras[itemMap.get(k) || k] = v;
  if (job.extra) job.extra.items = extras;
  return job;
}

/** Remove an invoice with its items and every record attached to them. */
export function removeInvoice(job, invoiceSr) {
  const sr = Number(invoiceSr);
  for (const [tag, rows] of Object.entries(job.records)) {
    const { inv } = linkFields(tag);
    if (inv) job.records[tag] = rows.filter(r => Number(r[inv]) !== sr);
  }
  for (const k of Object.keys(job.extra?.items || {})) if (Number(k.split('/')[0]) === sr) delete job.extra.items[k];
  return renumber(syncExchange(job));
}

/** Remove one item and its attached records. */
export function removeItem(job, invoiceSr, itemSr) {
  const k = `${Number(invoiceSr)}/${Number(itemSr)}`;
  for (const [tag, rows] of Object.entries(job.records)) {
    if (tag === 'INVOICE') continue;
    const { inv, item } = linkFields(tag);
    if (inv && item) job.records[tag] = rows.filter(r => `${Number(r[inv])}/${Number(r[item])}` !== k);
  }
  delete job.extra?.items?.[k];
  return renumber(job);
}

export function addInvoice(job) {
  const n = (job.records.INVOICE || []).length + 1;
  const prev = job.records.INVOICE?.[n - 2] || {};
  (job.records.INVOICE ||= []).push({
    invoice_sr_no: String(n), nature_of_contract: prev.nature_of_contract || 'FOB', add_freight: prev.add_freight || 'N',
    invoice_currency: prev.invoice_currency || '', buyer_name: prev.buyer_name || '', buyer_address1: prev.buyer_address1 || '',
    buyer_address2: prev.buyer_address2 || '', nature_of_payment: prev.nature_of_payment || '', payment_period_days: prev.payment_period_days || '',
  });
  addItem(job, n);
  return syncExchange(job);
}

export function addItem(job, invoiceSr) {
  const items = (job.records.ITEM ||= []);
  const inInv = items.filter(i => Number(i.invoice_sr_no) === Number(invoiceSr));
  const prev = inInv[inInv.length - 1] || items[items.length - 1] || {};
  items.push({
    invoice_sr_no: String(invoiceSr), item_sr_no: String(inInv.length + 1), no_of_units: '1',
    scheme_code: prev.scheme_code || '', unit_of_measurement: prev.unit_of_measurement || '', unit_of_rate: prev.unit_of_rate || '',
    third_party: prev.third_party || 'N', reward_item: prev.reward_item || '', end_use: prev.end_use || '',
    igst_payment_status: prev.igst_payment_status || 'P',
  });
  // keep items grouped by invoice so file order and screen order agree
  items.sort((a, b) => Number(a.invoice_sr_no) - Number(b.invoice_sr_no) || Number(a.item_sr_no) - Number(b.item_sr_no));
  return job;
}

/** One EXCHANGE row per foreign currency used in the invoices; keeps rates already typed. */
export function syncExchange(job) {
  const used = [];
  for (const inv of job.records.INVOICE || []) {
    for (const f of ['invoice_currency', 'freight_currency', 'insurance_currency', 'commission_currency', 'discount_currency', 'other_deductions_currency']) {
      const c = up(inv[f]);
      if (/^[A-Z]{3}$/.test(c) && c !== 'INR' && !used.includes(c)) used.push(c);
    }
  }
  const rows = (job.records.EXCHANGE ||= []);
  for (const c of used) if (!rows.some(r => up(r.currency_code) === c)) rows.push({ currency_code: c, is_standard_currency: 'Y' });
  job.records.EXCHANGE = rows.filter(r => used.includes(up(r.currency_code)) || !blank(r.rate));
  return job;
}

/**
 * The Single Window rows CBs add for each export item: state and district of origin, export
 * promotion, compensation cess, statistical quantity and the RoDTEP claim. Adds only the
 * qualifiers that are missing; returns how many rows were added.
 */
export function addStandardSwRows(job, invoiceSr, itemSr) {
  const it = (job.records.ITEM || []).find(i => Number(i.invoice_sr_no) === Number(invoiceSr) && Number(i.item_sr_no) === Number(itemSr));
  if (!it) return 0;
  const sb = job.records.SB?.[0] || {};
  const rows = (job.records.SW_INFO_TYPE ||= []);
  const mine = rows.filter(r => Number(r.invoice_sr_no) === Number(invoiceSr) && Number(r.item_sr_no) === Number(itemSr));
  const base = { invoice_sr_no: String(invoiceSr), item_sr_no: String(itemSr) };
  const wanted = [
    { info_type: 'ORC', info_qualifier: 'STO', info_code: sb.state_of_origin || '' },
    { info_type: 'ORC', info_qualifier: 'DOO', info_code: '' },
    { info_type: 'ORC', info_qualifier: 'EPT', info_code: '' },
    { info_type: 'DTY', info_qualifier: 'GCESS', info_msr: '0', info_uqc: 'INR' },
    { info_type: 'CHR', info_qualifier: 'SQC', info_msr: it.quantity || '', info_uqc: it.unit_of_measurement || '' },
    { info_type: 'DTY', info_qualifier: 'RDT', info_code: up(it.reward_item) === 'N' ? 'RODTEPN' : 'RODTEPY', info_msr: it.quantity || '', info_uqc: it.unit_of_measurement || '' },
  ];
  let added = 0;
  for (const w of wanted) {
    if (mine.some(r => up(r.info_qualifier) === w.info_qualifier)) continue;
    rows.push({ ...base, ...w });
    added++;
  }
  return added;
}

/** A supporting-document row for an invoice, pre-filled from the invoice, exporter and consignee. */
export function invoiceAsDocument(job, invoiceSr, { documentTypeCode = '' } = {}) {
  const inv = (job.records.INVOICE || []).find(i => Number(i.invoice_sr_no) === Number(invoiceSr));
  if (!inv) return null;
  const sb = job.records.SB?.[0] || {};
  const row = {
    invoice_sr_no: String(invoiceSr),
    item_sr_no: '1',
    image_reference_number: '',
    document_type_code: documentTypeCode,
    document_reference_no: inv.invoice_no || '',
    document_issue_date: inv.invoice_date || '',
    place_of_issue: sb.exporter_city || '',
    file_type: 'pdf',
    document_issue_party_name: sb.exporter_name || '',
    document_issuing_party_name_address1: sb.exporter_address1 || '',
    document_issuing_party_name_address2: sb.exporter_address2 || '',
    document_issuing_party_name_city: sb.exporter_city || '',
    document_issuing_party_name_pin: sb.exporter_pin || '',
    document_beneficiary_party_name: sb.consignee_name || '',
    document_beneficiary_party_name_address1: sb.consignee_address1 || '',
    document_beneficiary_party_name_address2: sb.consignee_address2 || '',
  };
  (job.records.SUPPORTINGDOCS ||= []).push(row);
  return row;
}

/** Set taxable value to the item's FOB in INR and IGST to taxable x rate (rate from job.extra). */
export function fillIgstFromFob(job, invoiceSr, itemSr) {
  const k = `${Number(invoiceSr)}/${Number(itemSr)}`;
  const row = computeJob(job).items.find(i => i.key === k);
  if (!row?.fobInr) return false;
  row.record.taxable_value = row.fobInr;
  const rate = String(job.extra?.items?.[k]?.igstRate ?? '').replace('%', '').trim();
  const amount = rate ? percentOf(2, row.fobInr, rate) : null;
  if (amount !== null) row.record.igst_amount = amount;
  return true;
}

/**
 * Start the next shipment for the same exporter: keeps parties, ports, goods and codes;
 * clears what changes per shipment (job no/date, invoice numbers and dates, quantities,
 * weights, values, IRNs and containers).
 */
export function nextJobFrom(job, today = new Date()) {
  const next = structuredClone(job);
  const s = next.settings;
  s.jobNo = /^\d+$/.test(String(s.jobNo)) ? String(Number(s.jobNo) + 1) : '';
  s.jobDate = isoToday(today);
  s.controlNo = '';
  const clear = (tag, fields) => (next.records[tag] || []).forEach(r => fields.forEach(f => { delete r[f]; }));
  clear('SB', ['gross_weight', 'net_weight', 'total_packages', 'loose_packets', 'no_of_containers', 'mawb_no', 'hawb_no']);
  clear('INVOICE', ['invoice_no', 'invoice_date', 'freight_amount', 'insurance_amount', 'exporter_contract_no']);
  clear('ITEM', ['quantity', 'taxable_value', 'igst_amount', 'total_package', 'hawb_no']);
  clear('DBK', ['dbk_quantity']);
  clear('SUPPORTINGDOCS', ['image_reference_number', 'document_reference_no', 'document_issue_date']);
  for (const r of next.records.SW_INFO_TYPE || []) if (['SQC', 'RDT'].includes(up(r.info_qualifier))) delete r.info_msr;
  for (const tag of ['CONTAINER', 'PACKINGLIST', 'ROTATION']) delete next.records[tag];
  return next;
}
