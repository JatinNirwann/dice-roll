// Shipping Bill checklist app: one job in memory, autosaved to this browser, edited through
// screens generated from the spec. Everything runs locally; nothing is sent anywhere.

import { TABLES, SPEC_VERSION } from '../src/spec/cache01.js';
import { tableByTag, AUTO_ROLES, buildFlatFile, formatOf, FORMAT_DEFAULTS, FS } from '../src/flatfile.js';
import { validate, summarize } from '../src/validate.js';
import { computeJob } from '../src/compute.js';
import { renderChecklist } from '../src/checklist.js';
import { parseReply } from '../src/ack.js';
import { inr, ymdToDisplay, toYmd } from '../src/format.js';
import { schemeNeeds } from '../src/schemes.js';
import {
  emptyJob, normalizeJob, renumber, removeInvoice, removeItem, addInvoice, addItem, syncExchange,
  addStandardSwRows, invoiceAsDocument, fillIgstFromFob, nextJobFrom,
} from '../src/job.js';
import { h, saveFile as saveRaw, debounce, toast, store, hosted } from './dom.js';
import {
  SB_GROUPS, INVOICE_GROUPS, ITEM_GROUPS, DOC_GROUPS, ITEM_CHILD_TABLES, SB_CHILD_TABLES, TABLE_LABELS, SCREEN_OF,
} from './layout.js';
import SAMPLE from '../examples/sample-job.json';

const DRAFT_KEY = 'sb-checklist:draft';

/** Save a file and tell the person what happened (the hosted viewer may rename or decline it). */
async function saveFile(name, text, type) {
  const r = await saveRaw(name, text, type);
  if (!r.saved) toast(r.code === 'declined' ? 'Not saved' : 'Saving files is not available here. Open the downloaded app file instead.');
  else if (r.filename !== name) toast(`Saved as ${r.filename}. Rename it to ${name} before giving it to your CB.`);
}
const SCREEN_KEY = 'sb-checklist:screen';
const SCREENS = [
  { id: 'job', label: 'Job' },
  { id: 'shipment', label: 'Exporter and shipment' },
  { id: 'invoices', label: 'Invoices and items' },
  { id: 'docs', label: 'eSANCHIT documents' },
  { id: 'packing', label: 'Containers and packing' },
  { id: 'review', label: 'Check and export' },
  { id: 'reply', label: 'Read ICEGATE reply' },
];

let job = loadDraft();
let screen = store.get(SCREEN_KEY) || 'job';
if (!SCREENS.some(s => s.id === screen)) screen = 'job';
let issues = [];
let lastReply = null;
const fieldEls = new Map(); // "TABLE|index|field" -> field wrapper element
const liveCalcs = [];       // functions that refresh computed figures in place

function loadDraft() {
  const raw = store.get(DRAFT_KEY);
  if (raw) { try { return normalizeJob(raw); } catch { /* fall through to example */ } }
  return normalizeJob(SAMPLE);
}

const saveDraft = debounce(() => store.set(DRAFT_KEY, JSON.stringify(job)), 300);
const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const up = (v) => String(v ?? '').trim().toUpperCase();

// ---------------------------------------------------------------------------------
// fields

function typeHint(f) {
  if (f.type === 'Date') return 'date';
  if (f.type === 'N') return `N ${f.length ?? ''}${f.decimals ? `,${f.decimals}` : ''}`;
  return `C ${f.length ?? ''}`;
}

function fieldTitle(f) {
  return [f.finalNote, f.notes].filter(Boolean).join('\n\n');
}

/** One input bound to record[field.id]. `opts.options` overrides a select's choices. */
function fieldInput(tag, index, record, f, opts = {}) {
  const id = `f-${tag}-${index}-${f.id}`;
  const required = (f.final === 'M' || f.final === 'K') && f.role !== 'uploader' && f.role !== 'seq';
  const label = h('label', { for: id, title: fieldTitle(f) || null, class: opts.compact ? 'sr-only' : null },
    opts.label || f.name, required ? h('span', { class: 'req', 'aria-hidden': 'true' }, '*') : null,
    h('span', { class: 'len' }, typeHint(f)));
  const onInput = (e) => {
    record[f.id] = e.target.value;
    if (opts.onChange) opts.onChange(e.target.value);
    changed();
  };
  let input;
  const choices = opts.options || f.allowed;
  if (choices) {
    input = h('select', { id, onChange: onInput },
      h('option', { value: '' }, ''),
      choices.map(a => h('option', { value: a.code }, a.meaning ? `${a.code} · ${a.meaning}` : a.code)));
    const cur = String(record[f.id] ?? '');
    if (cur && !choices.some(a => a.code === cur)) input.append(h('option', { value: cur }, `${cur} (not in list)`));
    input.value = cur;
  } else if (f.type === 'Date') {
    input = h('input', { id, type: 'date', value: toIso(record[f.id]), onInput: (e) => { record[f.id] = e.target.value; changed(); } });
  } else if (f.type === 'C' && (f.length || 0) > 120) {
    input = h('textarea', { id, maxlength: f.length, rows: 2, onInput, spellcheck: 'false' });
    input.value = record[f.id] ?? '';
  } else {
    const isCode = f.type === 'C' && (f.length || 0) <= 20 && f.id !== 'file_type';
    input = h('input', {
      id, type: 'text', value: record[f.id] ?? '', onInput,
      class: isCode ? 'code' : null,
      inputmode: f.type === 'N' ? 'decimal' : null,
      maxlength: f.type === 'C' && f.length ? f.length : null,
      placeholder: opts.placeholder || (f.role === 'seq' ? 'auto' : null), autocomplete: 'off', spellcheck: 'false',
    });
  }
  const wrap = h('div', { class: `field${opts.compact ? ' cell' : opts.wide || (f.length || 0) > 70 ? ' wide' : ''}` }, label, input, h('div', { class: 'msg' }));
  if (opts.hint) wrap.append(h('div', { class: 'hint' }, opts.hint));
  fieldEls.set(`${tag}|${index}|${f.id}`, wrap);
  return wrap;
}

function toIso(v) {
  const ymd = toYmd(v);
  return ymd ? `${ymd.slice(0, 4)}-${ymd.slice(4, 6)}-${ymd.slice(6, 8)}` : '';
}

/** Editable (non-automatic) fields of a table, minus links supplied by the context. */
function editableFields(tag, { keepLinks = false } = {}) {
  return tableByTag[tag].fields.filter(f => !AUTO_ROLES.has(f.role) && (keepLinks || (f.role !== 'invSr' && f.role !== 'itemSr')));
}

function groupedForm(tag, index, record, groups, fieldOpts = {}) {
  const all = editableFields(tag, { keepLinks: tag === 'SUPPORTINGDOCS' });
  const byId = Object.fromEntries(all.map(f => [f.id, f]));
  const used = new Set();
  const blocks = groups.map(g => {
    const fields = g.fields.map(id => byId[id]).filter(Boolean);
    fields.forEach(f => used.add(f.id));
    if (!fields.length) return null;
    const grid = h('div', { class: 'grid' }, fields.map(f => fieldInput(tag, index, record, f, fieldOpts[f.id] || {})));
    const hasData = fields.some(f => !blank(record[f.id]));
    const collapsed = g.collapsed === true || (g.collapsed === 'auto' && !hasData);
    if (collapsed) {
      return h('details', { class: 'child' }, h('summary', {}, g.title), g.hint ? h('p', { class: 'lede' }, g.hint) : null, grid);
    }
    return h('div', {}, h('div', { class: 'group-title' }, g.title), g.hint ? h('p', { class: 'hint' }, g.hint) : null, grid);
  });
  const rest = all.filter(f => !used.has(f.id));
  if (rest.length) {
    blocks.push(h('details', { class: 'child' }, h('summary', {}, 'Other details'),
      h('div', { class: 'grid' }, rest.map(f => fieldInput(tag, index, record, f, fieldOpts[f.id] || {})))));
  }
  return blocks;
}

/** Generic editor for child records of an item, invoice or the shipment. */
function childTable(tag, rows, makeNew, { title, single = false, extraButtons = [] } = {}) {
  const table = tableByTag[tag];
  const all = job.records[tag] || [];
  const fields = editableFields(tag);
  const remove = (r) => h('button', { class: 'btn small danger', type: 'button', onClick: () => { all.splice(all.indexOf(r), 1); changed(true); } }, 'Remove');
  let body;
  if (fields.length <= 8) {
    // Few fields: one spreadsheet-style row per record.
    body = rows.length ? h('div', { class: 'table-wrap' }, h('table', { class: 'plain edit' },
      h('thead', {}, h('tr', {}, fields.map(f => h('th', { title: fieldTitle(f) || null }, f.name, (f.final === 'M' || f.final === 'K') && f.role !== 'seq' ? h('span', { class: 'req' }, ' *') : null)), h('th', {}, ''))),
      h('tbody', {}, rows.map(r => h('tr', {}, fields.map(f => h('td', {}, fieldInput(tag, all.indexOf(r), r, f, { compact: true }))), h('td', {}, remove(r))))))) : h('div');
  } else {
    body = h('div', { class: 'records' });
    rows.forEach((r) => {
      body.append(h('div', { class: 'record' },
        h('div', { class: 'record-head' }, h('span', { class: 'tag' }, `${tag}${rows.length > 1 ? ` #${rows.indexOf(r) + 1}` : ''}`), remove(r)),
        h('div', { class: 'grid' }, fields.map(f => fieldInput(tag, all.indexOf(r), r, f)))));
    });
  }
  const canAdd = !single || rows.length === 0;
  return h('details', { class: 'child', open: rows.length > 0 || null, dataset: { table: tag } },
    h('summary', {}, title || TABLE_LABELS[tag] || table.description, h('span', { class: 'tag' }, `${tag} · ${rows.length}`)),
    body,
    h('div', { class: 'actions' },
      canAdd ? h('button', { class: 'btn small', type: 'button', onClick: () => { (job.records[tag] ||= []).push(makeNew()); changed(true); } }, `Add ${single ? '' : 'a '}${(TABLE_LABELS[tag] || tag).toLowerCase()} record`) : null,
      extraButtons));
}

// ---------------------------------------------------------------------------------
// screens

function screenJob() {
  const s = job.settings;
  const fmt = formatOf(job);
  const setting = (key, label, attrs = {}, hint) => {
    const id = `s-${key}`;
    const input = attrs.options
      ? h('select', { id, onChange: (e) => { s[key] = e.target.value; changed(); } }, attrs.options.map(([v, t]) => h('option', { value: v }, t)))
      : h('input', { id, type: attrs.type || 'text', value: s[key] ?? '', class: attrs.code ? 'code' : null, placeholder: attrs.placeholder || null, autocomplete: 'off', onInput: (e) => { s[key] = e.target.value; changed(); } });
    if (attrs.options) input.value = s[key] ?? attrs.options[0][0];
    const wrap = h('div', { class: 'field' }, h('label', { for: id }, label), input, h('div', { class: 'msg' }), hint ? h('div', { class: 'hint' }, hint) : null);
    fieldEls.set(`SETTINGS|null|${key}`, wrap);
    return wrap;
  };
  const fmtSetting = (key, label, options, hint) => {
    const id = `fmt-${key}`;
    const sel = h('select', { id, onChange: (e) => {
      s.format = { ...(s.format || {}) };
      const v = options.find(o => String(o[0]) === e.target.value)[0];
      if (JSON.stringify(v) === JSON.stringify(FORMAT_DEFAULTS[key])) delete s.format[key]; else s.format[key] = v;
      changed();
    } }, options.map(([v, t]) => h('option', { value: String(v) }, t)));
    sel.value = String(fmt[key]);
    return h('div', { class: 'field' }, h('label', { for: id }, label), sel, hint ? h('div', { class: 'hint' }, hint) : null);
  };
  const fileInput = h('input', { type: 'file', accept: '.json,application/json', hidden: true, onChange: async (e) => {
    const file = e.target.files[0];
    if (!file) return;
    try { job = normalizeJob(await file.text()); changed(true); toast(`Opened ${file.name}`); } catch (err) { toast(err.message); }
    e.target.value = '';
  } });
  return h('section', { class: 'panel' },
    h('div', { class: 'panel-head' }, h('h2', {}, 'Job'),
      h('div', { class: 'actions' },
        h('button', { class: 'btn', type: 'button', onClick: () => { job = nextJobFrom(job); changed(true); toast('Started the next job for the same exporter. Per-shipment fields are cleared.'); } }, 'Next job, same exporter'),
        h('button', { class: 'btn', type: 'button', onClick: () => { job = emptyJob(); changed(true); toast('Started a blank job'); } }, 'Blank job'),
        h('button', { class: 'btn', type: 'button', onClick: () => fileInput.click() }, 'Open job file'),
        h('button', { class: 'btn', type: 'button', onClick: () => saveFile(`job-${s.jobNo || 'draft'}.json`, JSON.stringify(job, null, 1), 'application/json') }, 'Save job file'),
        h('button', { class: 'btn', type: 'button', onClick: () => { job = normalizeJob(SAMPLE); changed(true); toast('Loaded the example job'); } }, 'Load example'),
        fileInput)),
    h('p', { class: 'lede' }, 'Enter the job details, then work down the screens on the left. Your draft is kept in this browser as you type; use "Save job file" to keep a copy or send it to your Customs Broker.'),
    h('div', { class: 'grid' },
      setting('filerId', 'ICEGATE ID that will file', { code: true, placeholder: 'e.g. ABCD1234' }, 'Usually your Customs Broker\'s ID. It goes in the file header and is the default "uploaded by" ID for eSANCHIT documents.'),
      setting('cbName', 'Customs Broker name (for the checklist)'),
      setting('customHouse', 'Customs station code', { code: true, placeholder: 'INTKD6' }, 'Where the SB is filed: e.g. INTKD6 (ICD Tughlakabad), INNSA1 (Nhava Sheva), INDEL4 (Delhi Air Cargo).'),
      setting('jobNo', 'Job number', { placeholder: '1361' }, 'Digits only, up to 7. The file is named <job number><year>.sb.'),
      setting('jobDate', 'Job date', { type: 'date' }),
      setting('mode', 'Message mode', { options: [['P', 'P · Production'], ['T', 'T · Test']] }),
      setting('controlNo', 'Control number (optional)', { placeholder: 'defaults to job number' })),
    h('details', { class: 'child' },
      h('summary', {}, 'File layout settings'),
      h('p', { class: 'lede' }, 'The published message format leaves these details open. The defaults follow the closest documented example. Compare a .sb file your CB\'s software filed successfully and match it here; the checklist notes whether they have been changed.'),
      h('div', { class: 'grid' },
        fmtSetting('sectionEnd', 'Section end line', [['<END-{TAG}>', '<END-SB>, <END-INVOICE>, ...'], ['<END-TABLE>', '<END-TABLE>'], ['', 'No end line']]),
        fmtSetting('trailingSeparator', 'Separator after last field', [[false, 'No (fields separated)'], [true, 'Yes (every field terminated)']]),
        fmtSetting('lineEnding', 'Line endings', [['CRLF', 'CRLF (Windows)'], ['LF', 'LF (Unix)']]),
        fmtSetting('emitEmptySections', 'Empty sections', [[false, 'Leave out'], [true, 'Write start and end lines']]),
        fmtSetting('uppercase', 'Text case', [[true, 'Convert to CAPITALS'], [false, 'Keep as typed']]))),
  );
}

function screenShipment() {
  const sb = (job.records.SB ||= [{}])[0];
  const names = (job.extra.names ||= {});
  const portName = (field) => {
    const code = up(sb[field]);
    const id = `pn-${field}`;
    return h('div', { class: 'field' },
      h('label', { for: id }, `Name for ${code || 'this port'} on the checklist`),
      h('input', { id, type: 'text', value: code ? names[code] || '' : '', disabled: !code || null, onInput: (e) => { if (code) { names[code] = e.target.value; changed(); } } }));
  };
  return h('section', { class: 'panel' },
    h('div', { class: 'panel-head' }, h('h2', {}, 'Exporter and shipment'), h('span', { class: 'tag mono' }, '<TABLE>SB')),
    groupedForm('SB', 0, sb, SB_GROUPS, {
      gstn_id: { hint: 'For GSN, the PAN inside the GSTIN must be the IEC.' },
      state_of_origin: { hint: 'State code, e.g. 07 for Delhi. One SB per state of origin.' },
      cha_license_no: { hint: 'SELFSUBMITCH001 when the exporter files directly.' },
    }),
    h('details', { class: 'child' }, h('summary', {}, 'Port names to print on the checklist'),
      h('div', { class: 'grid' }, portName('port_of_loading'), portName('port_of_discharge'), portName('port_of_final_destination'))));
}

function calcLine(fn) {
  const el = h('div', { class: 'calc' });
  const refresh = () => { el.replaceChildren(...fn()); };
  refresh();
  liveCalcs.push(refresh);
  return el;
}
const figure = (label, value) => (value ? h('span', {}, `${label} `, h('b', {}, value)) : null);

function screenInvoices() {
  syncExchange(job);
  const invoices = job.records.INVOICE || [];
  const exch = job.records.EXCHANGE || [];
  const exchBlock = h('div', { class: 'panel' },
    h('div', { class: 'panel-head' }, h('h2', {}, 'Exchange rates'), h('span', { class: 'tag mono' }, '<TABLE>EXCHANGE')),
    h('p', { class: 'lede' }, 'One row per foreign currency used in the invoices, added automatically. Enter the notified rate so the checklist can show INR values. For non-standard currencies the unit, rate and effective date are mandatory.'),
    exch.length ? exch.map(r => h('div', { class: 'grid' }, editableFields('EXCHANGE').map(f => fieldInput('EXCHANGE', exch.indexOf(r), r, f, {
      unit_in_rs: { label: 'Unit (e.g. 1, or 100 for JPY)' }, rate: { label: 'Rate in INR for that unit' },
    }[f.id] || {})))) : h('p', { class: 'hint' }, 'Enter an invoice currency to add its row.'));

  const calc = () => computeJob(job);
  const invBlocks = invoices.map((inv, ii) => {
    const sr = Number(inv.invoice_sr_no);
    const items = (job.records.ITEM || []).filter(i => Number(i.invoice_sr_no) === sr);
    const itemBlocks = items.map(it => itemBlock(it, calc));
    return h('div', { class: 'panel', id: `invoice-${sr}` },
      h('div', { class: 'panel-head' },
        h('h2', {}, `Invoice ${sr}`, inv.invoice_no ? h('span', { class: 'mono' }, ` · ${inv.invoice_no}`) : null),
        h('div', { class: 'actions' },
          invoices.length > 1 ? h('button', { class: 'btn small danger', type: 'button', onClick: () => { removeInvoice(job, sr); changed(true); } }, 'Remove invoice') : null)),
      calcLine(() => {
        const c = calc().invoices.find(x => x.sr === sr);
        if (!c) return [];
        return [figure('Value', c.valueFc && `${c.currency} ${inr(c.valueFc)}`), figure('FOB (INR)', c.fobInr && `${inr(c.fobInr)}${c.fobExact ? '' : ' est.'}`),
          figure('Drawback', c.dbkInr && inr(c.dbkInr)), figure('RoDTEP est.', c.rodtepInr && inr(c.rodtepInr)), figure('IGST', c.igstInr && inr(c.igstInr))].filter(Boolean);
      }),
      groupedForm('INVOICE', ii, inv, INVOICE_GROUPS, {
        invoice_currency: { onChange: () => { syncExchange(job); refreshSoon(); } },
        freight_currency: { onChange: () => { syncExchange(job); refreshSoon(); } },
        insurance_currency: { onChange: () => { syncExchange(job); refreshSoon(); } },
        payment_period_days: { hint: 'Days; the spec says less than 180.' },
      }),
      h('div', { class: 'group-title' }, `Items in invoice ${sr}`),
      h('div', { class: 'records' }, itemBlocks),
      h('div', { class: 'actions' }, h('button', { class: 'btn', type: 'button', onClick: () => { addItem(job, sr); changed(true); } }, 'Add item')));
  });

  return h('div', { class: 'records' }, exchBlock, invBlocks,
    h('div', { class: 'actions' }, h('button', { class: 'btn primary', type: 'button', onClick: () => { addInvoice(job); changed(true); } }, 'Add invoice')));
}

function itemBlock(it, calc) {
  const all = job.records.ITEM;
  const index = all.indexOf(it);
  const inv = Number(it.invoice_sr_no), sr = Number(it.item_sr_no);
  const key = `${inv}/${sr}`;
  const extra = ((job.extra.items ||= {})[key] ||= {});
  const mine = (tag) => (job.records[tag] || []).filter(r => Number(r.invoice_sr_no) === inv && Number(r.item_sr_no) === sr);
  const needs = schemeNeeds(String(it.scheme_code ?? '').trim().padStart(2, '0')) || {};
  const shown = ITEM_CHILD_TABLES.filter(t => mine(t).length || needs[t] === 'Y' || needs[t] === 'B' || t === 'SW_INFO_TYPE');
  const hidden = ITEM_CHILD_TABLES.filter(t => !shown.includes(t));
  const newChild = (tag) => () => {
    const r = { invoice_sr_no: String(inv), item_sr_no: String(sr) };
    if (tag === 'DBK') r.dbk_quantity = it.quantity || '';
    return r;
  };
  const extraInput = (k, label, hint) => {
    const id = `x-${key}-${k}`;
    return h('div', { class: 'field' }, h('label', { for: id }, label),
      h('input', { id, type: 'text', inputmode: 'decimal', value: extra[k] || '', onInput: (e) => { extra[k] = e.target.value; changed(); } }),
      hint ? h('div', { class: 'hint' }, hint) : null);
  };
  const addSelect = hidden.length ? h('select', { class: 'btn small', 'aria-label': 'Add more details for this item', onChange: (e) => {
    const tag = e.target.value;
    if (!tag) return;
    (job.records[tag] ||= []).push(newChild(tag)());
    changed(true);
  } }, h('option', { value: '' }, 'Add more details…'), hidden.map(t => h('option', { value: t }, TABLE_LABELS[t] || t))) : null;

  return h('div', { class: 'record', id: `item-${inv}-${sr}` },
    h('div', { class: 'record-head' },
      h('h3', {}, `Item ${sr}`, it.description_1 ? h('span', { class: 'muted' }, ` · ${it.description_1}`) : null),
      h('div', { class: 'actions' },
        h('button', { class: 'btn small', type: 'button', title: 'Taxable value = FOB in INR; IGST = taxable value x IGST rate below', onClick: () => { if (fillIgstFromFob(job, inv, sr)) { changed(true); toast('Taxable value and IGST filled from FOB'); } else toast('Enter quantity, price and the exchange rate first'); } }, 'Fill taxable value and IGST'),
        (job.records.ITEM.filter(x => Number(x.invoice_sr_no) === inv).length > 1)
          ? h('button', { class: 'btn small danger', type: 'button', onClick: () => { removeItem(job, inv, sr); changed(true); } }, 'Remove item') : null)),
    calcLine(() => {
      const c = calc().items.find(x => x.key === key);
      if (!c) return [];
      return [figure('Value', c.valueFc && inr(c.valueFc)), figure('FOB (INR)', c.fobInr && `${inr(c.fobInr)}${c.fobExact ? '' : ' est.'}`),
        figure('IGST at rate', c.igstExpected && inr(c.igstExpected)), figure('Drawback', c.dbkInr && inr(c.dbkInr)), figure('RoDTEP est.', c.rodtepInr && inr(c.rodtepInr))].filter(Boolean);
    }),
    groupedForm('ITEM', index, it, ITEM_GROUPS, {
      scheme_code: { hint: 'e.g. 19 drawback, 00 free shipping bill, 99 NFEI.' },
      end_use: { hint: 'End-use code, e.g. GNX200.' },
      unit_price: { hint: 'Price per "No. of units" of the unit of rate.' },
    }),
    h('details', { class: 'child' }, h('summary', {}, 'Rates for checklist estimates (not sent to ICEGATE)'),
      h('div', { class: 'grid' },
        extraInput('igstRate', 'IGST rate %'),
        extraInput('dbkRate', 'Drawback rate, INR per unit', 'From the DBK schedule (e.g. 143.8 per pair).'),
        extraInput('dbkPercent', 'Drawback rate % of FOB'),
        extraInput('rodtepPercent', 'RoDTEP rate % of FOB'),
        extraInput('rodtepRate', 'RoDTEP cap, INR per unit'))),
    h('div', { class: 'children' },
      shown.map(tag => childTable(tag, mine(tag), newChild(tag), {
        extraButtons: tag === 'SW_INFO_TYPE' ? [h('button', { class: 'btn small', type: 'button', onClick: () => { const n = addStandardSwRows(job, inv, sr); changed(true); toast(n ? `Added ${n} standard row(s)` : 'Standard rows are already there'); } }, 'Add standard rows (STO, DOO, EPT, GCESS, SQC, RDT)')] : [],
      })),
      addSelect));
}

function screenDocs() {
  const docs = (job.records.SUPPORTINGDOCS ||= []);
  const invOptions = (job.records.INVOICE || []).map(i => ({ code: String(i.invoice_sr_no), meaning: i.invoice_no || '' }));
  const filer = up(job.settings.filerId);
  return h('div', { class: 'records' },
    h('section', { class: 'panel' },
      h('div', { class: 'panel-head' }, h('h2', {}, 'eSANCHIT documents'), h('span', { class: 'tag mono' }, '<TABLE>SUPPORTINGDOCS')),
      h('p', { class: 'lede' }, `Every document uploaded on eSANCHIT gets an IRN (16 digits). ICEGATE checks each IRN against the ICEGATE ID that uploaded it: if the pair does not match, the Shipping Bill comes back with "Invalid IRN No/ICEGATE ID". Leave "ICEGATE ID" blank when the filing ID${filer ? ` (${filer})` : ''} uploaded the document.`),
      h('div', { class: 'actions' },
        (job.records.INVOICE || []).map(i => h('button', { class: 'btn', type: 'button', onClick: () => { invoiceAsDocument(job, i.invoice_sr_no); changed(true); toast('Added. Enter the IRN and document type code.'); } }, `Add invoice ${i.invoice_no || i.invoice_sr_no} as a document`)),
        h('button', { class: 'btn', type: 'button', onClick: () => { docs.push({ invoice_sr_no: '1', item_sr_no: '1', file_type: 'pdf' }); changed(true); } }, 'Add other document'))),
    docs.map((d, i) => {
      const itemOptions = (job.records.ITEM || []).filter(x => Number(x.invoice_sr_no) === Number(d.invoice_sr_no)).map(x => ({ code: String(x.item_sr_no), meaning: x.description_1 || '' }));
      return h('section', { class: 'panel' },
        h('div', { class: 'panel-head' }, h('h3', {}, `Document ${i + 1}`, d.document_reference_no ? h('span', { class: 'muted' }, ` · ${d.document_reference_no}`) : null),
          h('button', { class: 'btn small danger', type: 'button', onClick: () => { docs.splice(i, 1); changed(true); } }, 'Remove')),
        groupedForm('SUPPORTINGDOCS', i, d, DOC_GROUPS, {
          invoice_sr_no: { options: invOptions, label: 'Invoice', onChange: () => refreshSoon() },
          item_sr_no: { options: itemOptions, label: 'Item' },
          icegate_id: { label: 'Uploaded by ICEGATE ID', placeholder: filer || 'same as filing ID' },
          document_type_code: { hint: 'From the eSANCHIT document type list; 331000 is what CB checklists commonly show for the commercial invoice. Confirm with your CB.' },
          file_type: { hint: 'Usually pdf.' },
        }));
    }));
}

function screenPacking() {
  const sbRow = job.records.SB?.[0] || {};
  return h('section', { class: 'panel' },
    h('div', { class: 'panel-head' }, h('h2', {}, 'Containers and packing')),
    h('p', { class: 'lede' }, 'Containers, factory stuffing and packing details for sea and ICD locations; EOU details when the cargo is sealed at the factory. These are optional at the Shipping Bill stage and can also be given at goods registration.'),
    SB_CHILD_TABLES.map(({ tag, single }) => childTable(tag, job.records[tag] || [], () => ({}), { single })),
    sbRow.nature_of_cargo ? null : h('p', { class: 'hint' }, 'Tip: set the nature of cargo on the Exporter and shipment screen.'));
}

function screenReview() {
  const now = new Date();
  const sum = summarize(issues);
  const flat = buildFlatFile(job, { now });
  const html = renderChecklist(job, { now, issues });
  const frame = h('iframe', { class: 'preview', title: 'Checklist preview', srcdoc: html });
  const visible = flat.text.split(/\r?\n/).filter(Boolean).map(line => {
    const parts = line.split(FS);
    const isTag = line.startsWith('<');
    return h('div', { class: isTag ? 'tag' : null }, parts.flatMap((p, i) => (i ? [h('span', { class: 'gs' }, '␝'), p] : [p])));
  });
  const blocked = sum.errors > 0;
  const download = () => {
    if (blocked) { toast(`Fix the ${sum.errors} error(s) first`); return; }
    saveFile(flat.fileName, flat.text, 'application/octet-stream');
  };
  const print = () => {
    const f = h('iframe', { style: 'position:fixed;width:0;height:0;border:0', srcdoc: html });
    f.onload = () => { f.contentWindow.focus(); f.contentWindow.print(); setTimeout(() => f.remove(), 1000); };
    document.body.append(f);
  };
  return h('div', { class: 'records' },
    h('section', { class: 'panel' },
      h('div', { class: 'panel-head' }, h('h2', {}, 'Check and export'),
        h('div', { class: 'actions' },
          h('button', { class: 'btn primary', type: 'button', onClick: download, disabled: blocked || null, title: blocked ? 'Fix the errors below first' : null }, `Download ${flat.fileName}`),
          hosted ? null : h('button', { class: 'btn', type: 'button', onClick: print }, 'Print checklist'),
          h('button', { class: 'btn', type: 'button', onClick: () => saveFile(`checklist-${job.settings.jobNo || 'draft'}.html`, html, 'text/html') }, 'Save checklist (.html)'),
          h('button', { class: 'btn', type: 'button', onClick: () => saveFile(`job-${job.settings.jobNo || 'draft'}.json`, JSON.stringify(job, null, 1), 'application/json') }, 'Save job file'))),
      h('p', { class: 'lede' }, blocked
        ? `${sum.errors} error(s) must be fixed before the .sb file can be downloaded. Warnings are for you and the CB to look at.`
        : 'Send the checklist to the exporter for approval and the .sb file with it to your Customs Broker, who signs it with their DSC and uploads it to ICEGATE.'),
      hosted ? h('p', { class: 'hint' }, 'In this hosted view, save the checklist as .html and print it from your browser. The .sb file is saved with .txt added; rename it before use.') : null,
      issueList()),
    h('section', { class: 'panel' }, h('div', { class: 'panel-head' }, h('h2', {}, 'Checklist preview')), frame),
    h('section', { class: 'panel' },
      h('div', { class: 'panel-head' }, h('h2', {}, `Flat file ${flat.fileName}`), h('span', { class: 'hint' }, `${flat.text.length} bytes · ␝ marks the ASCII 29 field separator`)),
      h('div', { class: 'flatfile', tabindex: '0' }, visible)));
}

function issueList() {
  if (!issues.length) return h('p', { class: 'chip ok' }, 'No problems found');
  const order = { error: 0, warning: 1, info: 2 };
  return h('ul', { class: 'issues' }, [...issues].sort((a, b) => order[a.severity] - order[b.severity]).map(i => h('li', { class: i.severity },
    h('span', { class: `sev ${i.severity}` }, i.severity),
    h('div', {},
      h('div', {}, i.message),
      h('div', { class: 'where' }, `${TABLE_LABELS[i.table] || i.table}${i.index !== null && i.index !== undefined ? ` #${i.index + 1}` : ''}${i.field ? ` · ${i.field}` : ''} `,
        h('button', { class: 'link', type: 'button', onClick: () => goTo(i) }, 'Show'))))));
}

function screenReply() {
  const out = h('div', { class: 'reply' });
  const show = (text, name) => {
    lastReply = { text, name };
    const r = parseReply(text, name);
    const rec = r.records[0] || {};
    const verdict = r.kind === 'ack' ? h('div', { class: 'verdict ok' }, `Accepted · SB ${rec.sbNo || '?'} dated ${ymdToDisplay((rec.sbDate || '').replace(/-/g, ''))}`)
      : r.kind === 'nak' ? h('div', { class: 'verdict bad' }, 'Rejected by ICEGATE')
        : r.kind === 'qry' ? h('div', { class: 'verdict bad' }, 'Query raised by Customs') : h('div', { class: 'verdict' }, 'Reply read');
    const dl = (pairs) => h('dl', { class: 'kv' }, pairs.filter(([, v]) => v).flatMap(([k, v]) => [h('dt', {}, k), h('dd', {}, v)]));
    out.replaceChildren(
      verdict,
      dl([['File', name], ['Message', r.header && `${r.header.messageId} · ${r.header.production ? 'production' : 'test'}`], ['From', r.header?.sender], ['To', r.header?.receiver],
        ['Sent', r.header && `${ymdToDisplay((r.header.date || '').replace(/-/g, ''))} ${r.header.time || ''}`], ['Job', rec.jobNo && `${rec.jobNo} dated ${ymdToDisplay((rec.jobDate || '').replace(/-/g, ''))}`],
        ['Signed by', r.certificate?.subject?.cn && `${r.certificate.subject.cn} (valid to ${r.certificate.validTo})`]]),
      ...r.records.flatMap(x => (x.reasons || []).map(reason => h('p', { class: 'chip bad' }, reason))),
      ...(r.records.filter(x => x.query).map(x => h('p', {}, `Query ${x.queryNo}: ${x.query}`))),
      ...r.explanations.map(e => h('div', { class: 'panel' }, h('h3', {}, e.title), h('p', { class: 'lede' }, e.help))),
      ...r.warnings.map(w => h('p', { class: 'hint' }, w)));
  };
  const read = async (file) => show(new TextDecoder('latin1').decode(await file.arrayBuffer()), file.name);
  const input = h('input', { id: 'reply-file', type: 'file', accept: '.ack,.nak,.qry,.grack,.txt', onChange: (e) => e.target.files[0] && read(e.target.files[0]) });
  const zone = h('div', { class: 'dropzone',
    onDragover: (e) => { e.preventDefault(); zone.classList.add('over'); },
    onDragleave: () => zone.classList.remove('over'),
    onDrop: (e) => { e.preventDefault(); zone.classList.remove('over'); const f = e.dataTransfer.files[0]; if (f) read(f); } },
  h('p', {}, 'Drop an .ack, .nak or .qry file here, or '), h('label', { for: 'reply-file', class: 'btn' }, 'choose a file'), input);
  if (lastReply) show(lastReply.text, lastReply.name);
  return h('section', { class: 'panel' },
    h('div', { class: 'panel-head' }, h('h2', {}, 'Read ICEGATE reply')),
    h('p', { class: 'lede' }, 'After filing, ICEGATE sends a .ack (SB number given) or .nak (rejected, with reasons). Open it here to see what it says in plain words.'),
    zone, out);
}

// ---------------------------------------------------------------------------------
// shell

const app = document.getElementById('app');
let refreshTimer;
function refreshSoon() { clearTimeout(refreshTimer); refreshTimer = setTimeout(render, 50); }

function render() {
  fieldEls.clear();
  liveCalcs.length = 0;
  issues = validate(job);
  const scrollY = window.scrollY;
  const active = document.activeElement?.id;
  const body = {
    job: screenJob, shipment: screenShipment, invoices: screenInvoices, docs: screenDocs,
    packing: screenPacking, review: screenReview, reply: screenReply,
  }[screen]();
  app.replaceChildren(topbar(), h('div', { class: 'shell' }, rail(), h('main', { id: 'main' }, body)));
  paintIssues();
  window.scrollTo(0, scrollY);
  if (active) document.getElementById(active)?.focus();
}

function topbar() {
  const sum = summarize(issues);
  const s = job.settings;
  return h('header', { class: 'topbar' },
    h('div', { class: 'brand' }, h('h1', {}, 'SB Checklist'), h('span', { class: 'job' }, `Job ${s.jobNo || '—'}${s.jobDate ? `/${s.jobDate.slice(0, 4)}` : ''} · ${up(s.customHouse) || 'no station'}`)),
    h('div', { class: 'spacer' }),
    h('div', { class: 'chips', id: 'chips' }, chips(sum)));
}

function chips(sum) {
  return [
    h('span', { class: `chip ${sum.errors ? 'bad' : 'ok'}` }, sum.errors ? `${sum.errors} error${sum.errors > 1 ? 's' : ''}` : 'No errors'),
    sum.warnings ? h('span', { class: 'chip warn' }, `${sum.warnings} warning${sum.warnings > 1 ? 's' : ''}`) : null,
  ];
}

function rail() {
  const counts = {};
  for (const i of issues) {
    const sc = SCREEN_OF[i.table] || (tableByTag[i.table]?.level === 'item' ? 'invoices' : 'packing');
    counts[sc] ||= { error: 0, warning: 0 };
    if (i.severity in counts[sc]) counts[sc][i.severity]++;
  }
  return h('nav', { class: 'rail', 'aria-label': 'Screens' }, SCREENS.map(sc => {
    const c = counts[sc.id];
    const badge = c?.error ? h('span', { class: 'count bad' }, c.error) : c?.warning ? h('span', { class: 'count warn' }, c.warning) : null;
    return h('button', { type: 'button', 'aria-current': sc.id === screen ? 'true' : null, onClick: () => { screen = sc.id; store.set(SCREEN_KEY, screen); render(); window.scrollTo(0, 0); } }, sc.label, badge);
  }));
}

function paintIssues() {
  for (const el of fieldEls.values()) { el.classList.remove('has-bad', 'has-warn'); const m = el.querySelector('.msg'); if (m) m.textContent = ''; }
  for (const i of issues) {
    if (i.severity === 'info') continue;
    const el = fieldEls.get(`${i.table}|${i.index}|${i.field}`);
    if (!el) continue;
    if (i.severity === 'error') el.classList.add('has-bad'); else if (!el.classList.contains('has-bad')) el.classList.add('has-warn');
    const m = el.querySelector('.msg');
    if (m && !m.textContent) m.textContent = i.message;
  }
}

const revalidate = debounce(() => {
  issues = validate(job);
  paintIssues();
  liveCalcs.forEach(f => f());
  document.getElementById('chips')?.replaceChildren(...chips(summarize(issues)).filter(Boolean));
  const railEl = document.querySelector('.rail');
  if (railEl) railEl.replaceWith(rail());
}, 250);

/** Called on every edit. `structural` re-renders the screen (records added or removed). */
function changed(structural = false) {
  saveDraft();
  if (structural) { renumber(job); render(); } else revalidate();
}

function goTo(issue) {
  screen = SCREEN_OF[issue.table] || (tableByTag[issue.table]?.level === 'item' ? 'invoices' : 'packing');
  store.set(SCREEN_KEY, screen);
  render();
  let el = fieldEls.get(`${issue.table}|${issue.index}|${issue.field}`);
  if (!el && issue.table !== 'SETTINGS') {
    const rec = job.records[issue.table]?.[issue.index];
    if (rec && rec.invoice_sr_no) el = document.getElementById(rec.item_sr_no ? `item-${Number(rec.invoice_sr_no)}-${Number(rec.item_sr_no)}` : `invoice-${Number(rec.invoice_sr_no)}`);
    el ||= document.querySelector(`[data-table="${issue.table}"]`);
  }
  if (el) {
    el.closest('details')?.setAttribute('open', '');
    el.scrollIntoView({ block: 'center' });
    el.querySelector('input,select,textarea')?.focus();
  }
}

document.title = 'SB Checklist';
document.documentElement.dataset.spec = SPEC_VERSION;
render();
