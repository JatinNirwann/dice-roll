// Invoice -> checklist PDF. Drop export invoices (PDF); each is read automatically by rules
// (no AI, nothing leaves the browser), shown for review, and turned into a checklist PDF for
// the CHA to confirm.

import * as pdfjs from 'pdfjs-dist/legacy/build/pdf.mjs';
import * as pdfWorker from 'pdfjs-dist/legacy/build/pdf.worker.mjs';
import { jsPDF } from 'jspdf';
import { readPdf } from '../src/pdftext.js';
import { extractInvoice } from '../src/extract.js';
import { invoiceToJob, prepareImportedJob, suggestDerived, suggestRates } from '../src/invoice2job.js';
import { drawbackOptions, ROSCTL_SCHEMES } from '../src/rates.js';
import { learn, applyMemory, forget } from '../src/memory.js';
import { checklistModel } from '../src/checklist-pdf.js';
import { renderChaChecklistPdf } from '../src/checklist-cha.js';
import { OPTIONS, DISTRICTS, meaningOf } from '../src/choices.js';
import { computeJob } from '../src/compute.js';
import { normalizeJob } from '../src/job.js';
import { inr } from '../src/format.js';
import { h, saveFile, debounce, toast, store, hosted } from './dom.js';

// pdf.js runs its parser on the page itself: no separate worker file to load.
globalThis.pdfjsWorker = pdfWorker;

const KEY = 'sb-checklist:invoices:v1';
const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const up = (v) => String(v ?? '').trim().toUpperCase();

let state = load();
let busy = false;

function load() {
  try {
    const raw = JSON.parse(store.get(KEY) || 'null');
    if (raw && Array.isArray(raw.invoices)) {
      raw.invoices = raw.invoices.map(x => ({ ...x, job: normalizeJob(x.job) }));
      return { settings: { ...defaultSettings(), ...raw.settings, rates: { ...defaultSettings().rates, ...raw.settings?.rates } }, invoices: raw.invoices, selected: raw.selected ?? null, profiles: raw.profiles || {} };
    }
  } catch { /* start fresh */ }
  return { settings: defaultSettings(), invoices: [], selected: null, profiles: {} };
}
function defaultSettings() {
  return { preparedBy: '', nextJobNo: '', chaLicence: '', defaultMarks: '', defaultEndUse: '', rates: { USD: '', EUR: '', GBP: '', AED: '' } };
}
const save = debounce(() => store.set(KEY, JSON.stringify(state)), 300);
const current = () => state.invoices.find(x => x.id === state.selected) || null;

// ---------------------------------------------------------------------------------
// reading invoices

async function importFiles(files) {
  if (busy) return;
  busy = true;
  const list = [...files].filter(f => /\.pdf$/i.test(f.name) || f.type === 'application/pdf');
  if (!list.length) { toast('Choose PDF invoices'); busy = false; return; }
  for (const file of list) {
    setStatus(`Reading ${file.name}…`);
    try {
      const pdf = await readPdf(pdfjs, new Uint8Array(await file.arrayBuffer()));
      const data = extractInvoice(pdf);
      const jobNo = state.settings.nextJobNo;
      const job = invoiceToJob(data, { jobNo, cbName: state.settings.preparedBy, fileName: file.name });
      if (!pdf.hasText) job.extra.invoice.notes.push('This PDF has no text layer (it is a scanned image), so nothing could be read automatically. Type the details, or ask the exporter for the PDF from their billing software.');
      prepareImportedJob(job, state.settings, state.profiles);
      const invNo = job.records.INVOICE[0].invoice_no;
      if (invNo && state.invoices.some(x => x.job.records.INVOICE?.[0]?.invoice_no === invNo)) toast(`Invoice ${invNo} was already imported; added again.`);
      const id = `${Date.now().toString(36)}${Math.random().toString(36).slice(2, 6)}`;
      state.invoices.push({ id, fileName: file.name, job });
      state.selected = id;
      if (/^\d+$/.test(jobNo)) state.settings.nextJobNo = String(Number(jobNo) + 1);
    } catch (e) {
      toast(`Could not read ${file.name}: ${e?.message || e}`);
    }
  }
  busy = false;
  save();
  render();
}

// ---------------------------------------------------------------------------------
// field access by path: "settings.jobNo", "SB.iec", "INVOICE.invoice_no", "EXCHANGE.rate"

function provKey(path) {
  const [t, f] = path.split('.');
  if (t === 'settings' || t === 'extra') return path;
  if (t === 'SB') return `SB.${f}`;
  return `${t}.0.${f}`;
}
function getRec(job, t) {
  if (t === 'settings') return job.settings;
  if (t === 'extra') return job.extra;
  job.records[t] ||= [];
  if (!job.records[t][0]) job.records[t][0] = t === 'INVOICE' ? { invoice_sr_no: '1' } : t === 'EXCHANGE' ? { currency_code: job.records.INVOICE?.[0]?.invoice_currency || '', is_standard_currency: 'Y' } : {};
  return job.records[t][0];
}

function badge(job, key, value) {
  const how = job.extra?.provenance?.[key];
  if (blank(value)) return h('span', { class: 'src missing', title: 'Not on the invoice: fill in or leave for the CHA' }, 'missing');
  if (how === 'invoice') return h('span', { class: 'src inv', title: 'Read from the invoice' }, 'invoice');
  if (how === 'suggested') return h('span', { class: 'src sug', title: 'Worked out from the invoice: confirm' }, 'suggested');
  if (how === 'remembered') return h('span', { class: 'src rem', title: 'Filled in from an earlier job for this exporter' }, 'remembered');
  return h('span', { class: 'src ent', title: 'Entered by you' }, 'entered');
}

const refreshers = new Map(); // provenance key -> refresh the input's value and badge

function input(job, rec, field, key, opts = {}) {
  const id = `q-${key.replace(/[^\w]/g, '_')}`;
  const value = rec[field] ?? '';
  const holder = h('span');
  const refresh = () => holder.replaceChildren(badge(job, key, rec[field]));
  const onChange = (e) => {
    rec[field] = e.target.value;
    (job.extra.provenance ||= {})[key] = 'entered';
    if (opts.onChange) opts.onChange(e.target.value);
    if (opts.derives) {
      suggestDerived(job);
      for (const [k, fn] of refreshers) if (/\.pmv$/.test(k)) fn();
    }
    refresh();
    changed();
  };
  let el;
  const suggest = typeof opts.suggest === 'function' ? opts.suggest(job) : opts.suggest;
  if (suggest?.length) {
    // free text with the usual codes offered; the meaning of the code typed shows below
    const listId = `${id}-list`;
    const meaningEl = h('div', { class: 'hint' });
    const showMeaning = () => { meaningEl.textContent = meaningOf(suggest, rec[field]) || (opts.hint || ''); };
    el = h('input', { id, type: 'text', value, list: listId, class: 'code', autocomplete: 'off', spellcheck: 'false',
      onInput: (e) => { onChange(e); showMeaning(); }, onChange: opts.commit || null });
    showMeaning();
    refresh();
    refreshers.set(key, () => { el.value = rec[field] ?? ''; refresh(); showMeaning(); });
    return h('div', { class: `field${opts.wide ? ' wide' : ''}` }, h('label', { for: id }, opts.label, holder), el,
      h('datalist', { id: listId }, suggest.map(o => h('option', { value: o.code }, `${o.code} · ${o.meaning}`))), meaningEl);
  }
  if (opts.options) {
    el = h('select', { id, onChange }, h('option', { value: '' }, ''), opts.options.map(a => h('option', { value: a.code }, a.meaning ? `${a.code} · ${a.meaning}` : a.code)));
    if (value && !opts.options.some(a => a.code === value)) el.append(h('option', { value }, value));
    el.value = value;
  } else {
    el = h('input', { id, type: opts.type || 'text', value, class: opts.code ? 'code' : null, inputmode: opts.num ? 'decimal' : null, autocomplete: 'off', spellcheck: 'false', onInput: onChange, onChange: opts.commit || null, placeholder: opts.placeholder || null });
  }
  refresh();
  refreshers.set(key, () => { el.value = rec[field] ?? ''; refresh(); });
  return h('div', { class: `field${opts.wide ? ' wide' : ''}` }, h('label', { for: id }, opts.label, holder), el, opts.hint ? h('div', { class: 'hint' }, opts.hint) : null);
}

const f = (path, label, opts = {}) => ({ path, label, ...opts });
// Labels as the CB's checklist prints them; coded fields offer their options with meanings.
const GROUPS = [
  { title: 'Job', fields: [
    f('settings.jobNo', 'Job No', { num: true }), f('settings.jobDate', 'Job date', { type: 'date', hint: 'The year is printed after the job number' }),
    f('SB.cha_license_no', 'CHA licence number', { code: true, hint: 'Printed under the CHA name at the top' }),
  ] },
  { title: 'Exporter details', fields: [
    f('SB.exporter_name', 'Exporter name', { wide: true }), f('SB.iec', 'IEC', { code: true }), f('SB.branch_sr_no', 'Branch Code', { num: true, hint: '0 for the main office' }),
    f('SB.gstn_id', 'GSTIN', { code: true }), f('SB.gstn_type', 'GSN (GSTIN type)', { options: OPTIONS.gstnType }),
    f('SB.ad_code', 'AD Code', { code: true, hint: 'Bank branch code (7 digits) registered at this port' }),
    f('SB.exporter_class', 'Merchant/Manufacturer R/F', { options: OPTIONS.exporterClass }),
    f('SB.state_of_origin', 'State (code)', { code: true, hint: 'GST state code, e.g. 07 Delhi' }),
    f('extra.districtOfOrigin', 'DOO (district of origin)', { code: true, suggest: (job) => DISTRICTS[String(job.records.SB?.[0]?.state_of_origin || '').trim().padStart(2, '0')], hint: 'District code where the goods are made (Single Window)' }),
  ] },
  { title: 'Consignee and buyer', fields: [
    f('SB.consignee_name', 'Consignee name', { wide: true }),
    f('INVOICE.buyer_name', 'Buyer name', { wide: true, hint: 'The Shipping Bill holds 35 characters; the checklist prints the full name.' }),
  ] },
  { title: 'Shipment', fields: [
    f('SB.port_of_loading', 'Port of Loading', { code: true, port: true, onChange: 'loading' }), f('SB.port_of_discharge', 'Port of Discharge', { code: true, port: true }),
    f('SB.country_of_discharge', 'Country of Disch.', { code: true }), f('SB.port_of_final_destination', 'Port of Dest.', { code: true, port: true }),
    f('SB.country_of_final_destination', 'Country of Dest.', { code: true }), f('SB.nature_of_cargo', 'Nature of Cargo', { options: OPTIONS.natureOfCargo }),
    f('SB.total_packages', 'Total Pkgs.', { num: true }), f('SB.gross_weight', 'Gross Wt. (kg)', { num: true }), f('SB.net_weight', 'Net Wt. (kg)', { num: true }),
    f('SB.marks_and_numbers', 'Marks & Nos', { wide: true }),
  ] },
  { title: 'Invoice details', fields: [
    f('INVOICE.invoice_no', 'Inv. No.', { code: true }), f('INVOICE.invoice_date', 'Inv Date', { type: 'date' }),
    f('INVOICE.invoice_currency', 'Inv Curr', { code: true, onChange: 'currency' }), f('INVOICE.nature_of_contract', 'Nature of Contract', { options: OPTIONS.natureOfContract }),
    f('INVOICE.add_freight', 'Add Freight', { options: OPTIONS.addFreight }), f('INVOICE.nature_of_payment', 'Nature Of (payment)', { options: OPTIONS.natureOfPayment }),
    f('INVOICE.payment_period_days', 'Payment Prd (days)', { num: true }), f('EXCHANGE.rate', 'Exchange Rate (INR)', { num: true, derives: true, hint: 'Notified rate for 1 unit of the invoice currency' }),
  ] },
];

const ITEM_FIELDS = [
  { id: 'description_1', label: 'Description', wide: true, rates: true }, { id: 'ritc_code', label: 'RITC (8 digits)', code: true, rates: true },
  { id: 'quantity', label: 'Quantity', num: true }, { id: 'unit_of_measurement', label: 'Unit', code: true, sync: 'unit_of_rate', hint: 'PCS, PRS, KGS...', rates: true },
  { id: 'unit_price', label: 'Unit Price', num: true, derives: true }, { id: 'scheme_code', label: 'Scheme', code: true, suggest: OPTIONS.scheme, rates: true },
  { id: 'end_use', label: 'End use', code: true, suggest: OPTIONS.endUse }, { id: 'pmv', label: 'PMV(INR)', num: true },
  { id: 'reward_item', label: 'REWARD ITEM', options: OPTIONS.rewardItem, rates: true }, { id: 'igst_payment_status', label: 'IGST Payment', options: OPTIONS.igstPayment, rerender: true },
  // under LUT the checklist prints 0.00 for both, so they are not asked for
  { id: 'taxable_value', label: 'Taxable Value (INR)', num: true, igstOnly: true }, { id: 'igst_amount', label: 'IGST Amount (INR)', num: true, igstOnly: true },
];

function itemCard(job, it, n) {
  const k = `${Number(it.invoice_sr_no)}/${Number(it.item_sr_no)}`;
  const extra = ((job.extra.items ||= {})[k] ||= {});
  const dbkRows = (job.records.DBK ||= []);
  let dbk = dbkRows.find(d => `${Number(d.invoice_sr_no)}/${Number(d.item_sr_no)}` === k);
  const dbkProxy = { get dbk_serial_no() { return dbk?.dbk_serial_no || ''; }, set dbk_serial_no(v) {
    if (!dbk && v) { dbk = { invoice_sr_no: it.invoice_sr_no, item_sr_no: it.item_sr_no, dbk_quantity: it.quantity || '' }; dbkRows.push(dbk); }
    if (dbk) dbk.dbk_serial_no = v;
  } };
  const lut = up(it.igst_payment_status) === 'LUT';
  const xInput = (key, label, hint) => input(job, extra, key, `extra.items.${k}.${key}`, { label, num: true, hint });
  const rosctl = ROSCTL_SCHEMES.has(String(it.scheme_code || '').trim().padStart(2, '0'));
  // drawback schedule lines for this HSN, each with what it covers and its rate
  const lines = () => drawbackOptions(it.ritc_code, [it.description_1, it.description_2, it.description_3].join(' ')).slice(0, 8)
    .map(o => ({ code: o.serial, meaning: `${o.text} · ${o.rate}${o.cap ? `, max INR ${o.cap}/${o.unit}` : ''}` }));
  // a field the rates depend on was changed and left: redo the suggested rates
  const ratesChanged = () => { suggestRates(job); suggestDerived(job); save(); queueMicrotask(render); };
  const calc = h('div', { class: 'calc' });
  liveCalcs.push(() => {
    const c = computeJob(job).items.find(i => i.key === k);
    calc.replaceChildren(...[['Value', c?.valueFc], ['FOB (INR)', c?.fobInr], ['IGST at rate', c?.igstExpected], ['DBK Val', c?.dbkInr], ['ROSCTL', c?.rodtepInr]]
      .filter(([, v]) => v).map(([l, v]) => h('span', {}, `${l} `, h('b', {}, inr(v)))));
  });
  return h('div', { class: 'record' },
    h('div', { class: 'record-head' }, h('h3', {}, `Item ${it.item_sr_no}`)), calc,
    h('div', { class: 'grid' },
      ITEM_FIELDS.filter(d => !(d.igstOnly && lut)).map(d => input(job, it, d.id, `ITEM.${n}.${d.id}`, {
        ...d,
        onChange: d.sync ? (v) => { it[d.sync] = v; } : d.rerender ? () => queueMicrotask(render) : d.rates && d.options ? ratesChanged : null,
        commit: d.rates ? ratesChanged : null,
      })),
      input(job, dbkProxy, 'dbk_serial_no', `DBK.${k}.dbk_serial_no`, { label: 'DrawBack serial no.', code: true, suggest: lines, hint: 'Drawback schedule line + B, e.g. 62040301B', commit: ratesChanged }),
      xInput('dbkPercent', 'DrawBack rate (% of FOB)'), xInput('dbkRate', 'DrawBack cap (INR per unit)'),
      ...(rosctl
        ? [xInput('rosctlState', 'ROSCTL State %', 'RoSCTL schedule 1'), xInput('rosctlStateCap', 'State cap (INR per unit)'),
          xInput('rosctlCentral', 'ROSCTL Central %', 'RoSCTL schedule 2'), xInput('rosctlCentralCap', 'Central cap (INR per unit)')]
        : [xInput('rodtepPercent', 'RoDTEP rate (% of FOB)', 'Appendix 4R; shown as ROSCTL on the checklist'), xInput('rodtepRate', 'RoDTEP cap (INR per unit)')]),
      lut ? null : xInput('igstRate', 'IGST rate %')));
}

// ---------------------------------------------------------------------------------
// screens

const app = document.getElementById('app');
const liveCalcs = [];
let statusEl;
function setStatus(t) { if (statusEl) statusEl.textContent = t; }

function settingsPanel() {
  const st = state.settings;
  const set = (k, label, hint) => {
    const id = `s-${k}`;
    return h('div', { class: 'field' }, h('label', { for: id }, label), h('input', { id, type: 'text', value: st[k] || '', class: k === 'chaLicence' ? 'code' : null, onInput: (e) => { st[k] = e.target.value; save(); } }), hint ? h('div', { class: 'hint' }, hint) : null);
  };
  const rate = (cur) => {
    const id = `s-rate-${cur}`;
    return h('div', { class: 'field' }, h('label', { for: id }, `${cur} rate (INR)`),
      h('input', { id, type: 'text', inputmode: 'decimal', value: st.rates[cur] || '', onInput: (e) => { st.rates[cur] = e.target.value.trim(); save(); } }));
  };
  return h('details', { class: 'child', open: !state.invoices.length || null },
    h('summary', {}, 'Your details (kept for every invoice)'),
    h('div', { class: 'grid' },
      set('preparedBy', 'CHA name', 'Printed at the top of the checklist, as on the CHA\'s own checklist.'),
      set('nextJobNo', 'Next job number', 'Each imported invoice takes the next number.'),
      set('chaLicence', 'CHA licence number (optional)', 'Printed under the name, e.g. ABCDE1234FCH001'),
      set('defaultEndUse', 'Default end use (optional)', 'Used when nothing is remembered, e.g. GNX200'),
      h('div', { class: 'field wide' }, h('label', { for: 's-defaultMarks' }, 'Default marks & numbers (optional)'),
        h('textarea', { id: 's-defaultMarks', rows: 2, onInput: (e) => { st.defaultMarks = e.target.value; save(); } }, st.defaultMarks || ''))),
    h('div', { class: 'group-title' }, 'Notified exchange rates'),
    h('p', { class: 'hint' }, 'Customs rates for export (CBIC notification). Update them when new rates are notified; new invoices use them instead of the rate worked out from the invoice.'),
    h('div', { class: 'grid' }, Object.keys(st.rates).map(rate)));
}

function dropZone() {
  const inputEl = h('input', { id: 'invoice-files', type: 'file', accept: 'application/pdf,.pdf', multiple: true, hidden: true, onChange: (e) => { importFiles(e.target.files); e.target.value = ''; } });
  const compact = state.invoices.length > 0;
  const zone = h('div', { class: `dropzone${compact ? ' compact' : ' big'}`,
    onDragover: (e) => { e.preventDefault(); zone.classList.add('over'); },
    onDragleave: () => zone.classList.remove('over'),
    onDrop: (e) => { e.preventDefault(); zone.classList.remove('over'); importFiles(e.dataTransfer.files); } },
  h('p', { class: 'drop-title' }, compact ? 'Add more invoices' : 'Drop export invoices (PDF) here'),
  h('p', { class: 'hint' }, 'Read automatically on this computer. Nothing is uploaded.'),
  h('label', { for: 'invoice-files', class: `btn${compact ? '' : ' primary'}` }, 'Choose invoice PDFs'), inputEl);
  statusEl = h('p', { class: 'hint', role: 'status' });
  return h('section', { class: 'panel' }, zone, statusEl);
}

function invoiceList() {
  if (!state.invoices.length) return null;
  return h('nav', { class: 'rail', 'aria-label': 'Imported invoices' },
    state.invoices.map(x => {
      const inv = x.job.records.INVOICE?.[0] || {};
      const counts = statusCounts(x.job);
      return h('button', { type: 'button', 'aria-current': x.id === state.selected ? 'true' : null, onClick: () => { state.selected = x.id; save(); render(); } },
        h('span', {}, h('b', {}, `Job ${x.job.settings.jobNo || '—'}`), h('br'), h('span', { class: 'muted mono' }, inv.invoice_no || x.fileName)),
        counts.fill ? h('span', { class: 'count bad', title: 'to fill' }, counts.fill) : null);
    }));
}

function statusCounts(job) {
  const m = checklistModel(job);
  return { fill: m.toConfirm.filter(r => r.status === 'fill').length, confirm: m.toConfirm.filter(r => r.status === 'confirm').length, checks: m.checks.length };
}

function reviewPanel(entry) {
  const job = entry.job;
  liveCalcs.length = 0;
  refreshers.clear();
  const names = (job.extra.names ||= {});
  const groups = GROUPS.map(g => h('div', {},
    h('div', { class: 'group-title' }, g.title),
    h('div', { class: 'grid' }, g.fields.flatMap(d => {
      const [t, field] = d.path.split('.');
      const rec = getRec(job, t);
      const opts = { ...d };
      if (d.onChange === 'currency') opts.onChange = (v) => { getRec(job, 'EXCHANGE').currency_code = up(v); };
      // for an Indian port the port of loading is also the customs station the job is filed at
      else if (d.onChange === 'loading') opts.onChange = (v) => { if (/^IN[A-Z0-9]{4}$/.test(up(v))) { job.settings.customHouse = up(v); (job.extra.provenance ||= {})['settings.customHouse'] = 'entered'; } };
      else delete opts.onChange;
      const el = input(job, rec, field, provKey(d.path), opts);
      if (!d.port) return [el];
      const code = up(rec[field]);
      return [el, h('div', { class: 'field' }, h('label', { for: `pn-${field}` }, 'Port name on checklist'),
        h('input', { id: `pn-${field}`, type: 'text', value: code ? names[code] || '' : '', onInput: (e) => { const c = up(rec[field]); if (c) { names[c] = e.target.value; changed(); } } }))];
    }))));
  const items = (job.records.ITEM || []).map((it, n) => itemCard(job, it, n));
  const notes = job.extra.invoice?.notes || [];
  return h('section', { class: 'panel' },
    h('div', { class: 'panel-head' },
      h('h2', {}, `Job ${job.settings.jobNo || '—'}`, h('span', { class: 'muted' }, ` · ${entry.fileName}`)),
      h('div', { class: 'actions' },
        h('button', { class: 'btn primary', type: 'button', onClick: () => downloadPdf(entry) }, 'Download checklist PDF'),
        state.profiles[up(job.records.SB?.[0]?.iec)] ? h('button', { class: 'btn', type: 'button', title: 'Fill blank fields with answers given on earlier jobs for this exporter', onClick: () => { const n = applyMemory(state.profiles, job); suggestDerived(job); save(); render(); toast(n ? `Filled ${n} field(s) from earlier jobs` : 'Nothing new to fill'); } }, 'Fill from remembered answers') : null,
        state.profiles[up(job.records.SB?.[0]?.iec)] ? h('button', { class: 'btn', type: 'button', title: 'Stop pre-filling this exporter\'s answers on new invoices', onClick: () => { forget(state.profiles, job.records.SB[0].iec); save(); render(); toast('Forgot the remembered answers for this exporter'); } }, 'Forget exporter answers') : null,
        h('button', { class: 'btn danger', type: 'button', onClick: () => removeEntry(entry) }, 'Remove'))),
    h('p', { class: 'lede' }, 'Check what was read. ', h('span', { class: 'src inv' }, 'invoice'), ' = printed on the invoice, ',
      h('span', { class: 'src sug' }, 'suggested'), ' = worked out (code from a name, rate from totals), ',
      h('span', { class: 'src missing' }, 'missing'), ' = not on the invoice. Missing items are listed on the PDF for the CHA to fill.'),
    needsBox(entry),
    notes.length ? h('ul', { class: 'issues' }, notes.map(n => h('li', { class: 'warning' }, h('span', { class: 'sev warning' }, 'note'), h('div', {}, n)))) : null,
    groups,
    h('div', { class: 'group-title' }, 'Items'),
    items.length ? h('div', { class: 'records' }, items) : h('p', { class: 'hint' }, 'No item lines were found. Check the invoice is a text PDF; you can still download the checklist and fill items in by hand.'),
    h('div', { class: 'group-title' }, 'Checklist preview'),
    h('div', { id: 'preview', class: 'preview-pages' }));
}

/** The two things the checklist cannot do without, asked for right on the invoice. */
function needsBox(entry) {
  const job = entry.job;
  const cur = up(job.records.INVOICE?.[0]?.invoice_currency);
  const ex = (job.records.EXCHANGE || []).find(e => up(e.currency_code) === cur);
  const needRate = cur && cur !== 'INR' && blank(ex?.rate);
  const needJob = blank(job.settings.jobNo);
  if (!needRate && !needJob) return null;
  const parts = [];
  if (needJob) {
    const id = 'need-job';
    parts.push(h('div', { class: 'field' }, h('label', { for: id }, 'Job number'),
      h('input', { id, type: 'text', inputmode: 'numeric', placeholder: 'e.g. 1325' })));
  }
  if (needRate) {
    const id = 'need-rate';
    parts.push(h('div', { class: 'field' }, h('label', { for: id }, `${cur} exchange rate (INR)`),
      h('input', { id, type: 'text', inputmode: 'decimal', placeholder: 'notified rate, e.g. 95.10' })),
    h('label', { class: 'check' }, h('input', { id: 'need-rate-all', type: 'checkbox', checked: true }), ` Use for every ${cur} invoice`));
  }
  const apply = () => {
    const jobNo = document.getElementById('need-job')?.value.trim();
    const rate = document.getElementById('need-rate')?.value.trim();
    if (needJob && jobNo) {
      job.settings.jobNo = jobNo;
      (job.extra.provenance ||= {})['settings.jobNo'] = 'entered';
      if (/^\d+$/.test(jobNo) && blank(state.settings.nextJobNo)) state.settings.nextJobNo = String(Number(jobNo) + 1);
    }
    if (needRate && rate) {
      const targets = document.getElementById('need-rate-all')?.checked ? state.invoices.map(x => x.job) : [job];
      if (document.getElementById('need-rate-all')?.checked) state.settings.rates[cur] = rate;
      for (const j of targets) {
        if (up(j.records.INVOICE?.[0]?.invoice_currency) !== cur) continue;
        const prov = (j.extra.provenance ||= {});
        let e = (j.records.EXCHANGE ||= []).find(x => up(x.currency_code) === cur);
        if (!e) { e = { currency_code: cur, is_standard_currency: 'Y' }; j.records.EXCHANGE.push(e); }
        if (j === job || blank(e.rate) || prov['EXCHANGE.0.rate'] === 'suggested') { e.rate = rate; prov['EXCHANGE.0.rate'] = 'entered'; suggestDerived(j); }
      }
    }
    save();
    render();
  };
  return h('div', { class: 'needs' },
    h('p', { class: 'needs-title' }, needRate ? `Enter the ${cur} rate to get FOB in INR, PMV, drawback and RoDTEP on the checklist.` : 'Give this job a number.'),
    h('div', { class: 'grid' }, parts),
    h('div', { class: 'actions' }, h('button', { class: 'btn primary', type: 'button', onClick: apply }, 'Apply')));
}

function removeEntry(entry) {
  state.invoices = state.invoices.filter(x => x !== entry);
  state.selected = state.invoices[state.invoices.length - 1]?.id ?? null;
  save();
  render();
}

function buildPdf(entry) {
  // The name at the top is whatever is set now, not what was set when the invoice was read.
  if (!blank(state.settings.preparedBy)) entry.job.settings.cbName = state.settings.preparedBy;
  return renderChaChecklistPdf(jsPDF, entry.job, { now: new Date() });
}

async function downloadPdf(entry) {
  const doc = buildPdf(entry);
  const inv = entry.job.records.INVOICE?.[0]?.invoice_no;
  const name = `Checklist ${entry.job.settings.jobNo || ''} ${inv ? inv.replace(/[^\w-]+/g, '-') : entry.fileName.replace(/\.pdf$/i, '')}`.trim().replace(/\s+/g, '_') + '.pdf';
  const r = await saveFile(name, doc.output('blob'), 'application/pdf');
  if (!r.saved && r.code !== 'declined') toast('Saving is not available here.');
}

let previewTimer;
function schedulePreview(entry) {
  clearTimeout(previewTimer);
  previewTimer = setTimeout(async () => {
    const box = document.getElementById('preview');
    if (!box || current() !== entry) return;
    try {
      const data = new Uint8Array(buildPdf(entry).output('arraybuffer'));
      const pdf = await pdfjs.getDocument({ data, isEvalSupported: false, verbosity: 0 }).promise;
      const canvases = [];
      for (let p = 1; p <= pdf.numPages; p++) {
        const page = await pdf.getPage(p);
        const width = Math.min(box.clientWidth || 900, 1100);
        const vp = page.getViewport({ scale: (width / page.getViewport({ scale: 1 }).width) * (window.devicePixelRatio || 1) });
        const c = h('canvas', { width: Math.ceil(vp.width), height: Math.ceil(vp.height), 'aria-label': `Checklist page ${p}` });
        c.style.width = '100%';
        await page.render({ canvasContext: c.getContext('2d'), viewport: vp }).promise;
        canvases.push(c);
      }
      if (current() === entry) box.replaceChildren(...canvases);
    } catch (e) {
      box.replaceChildren(h('p', { class: 'hint' }, `Preview not available (${e?.message || e}). The PDF download still works.`));
    }
  }, 350);
}

const changed = debounce(() => {
  const entry0 = current();
  if (entry0) learn(state.profiles, entry0.job);
  save();
  liveCalcs.forEach(fn => fn());
  const entry = current();
  if (entry) schedulePreview(entry);
  document.querySelector('.rail')?.replaceWith(invoiceList() || h('nav', { class: 'rail' }));
}, 250);

function render() {
  const entry = current();
  const scrollY = window.scrollY;
  const head = h('header', { class: 'topbar' },
    h('div', { class: 'brand' }, h('h1', {}, 'SB Checklist'), h('span', { class: 'job' }, 'Invoice to checklist PDF')),
    h('div', { class: 'spacer' }),
    state.invoices.length ? h('span', { class: 'chip' }, `${state.invoices.length} invoice${state.invoices.length > 1 ? 's' : ''}`) : null);
  const main = h('main', { id: 'main' }, settingsPanel(), dropZone(), entry ? reviewPanel(entry) : null);
  app.replaceChildren(head, h('div', { class: `shell${state.invoices.length ? '' : ' single'}` }, invoiceList(), main));
  liveCalcs.forEach(fn => fn());
  if (entry) schedulePreview(entry);
  window.scrollTo(0, scrollY);
}

document.title = 'SB Checklist';
render();
if (hosted) document.documentElement.dataset.hosted = '1';
