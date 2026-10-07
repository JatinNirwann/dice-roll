// Builds the CACHE01 Shipping Bill flat file (.sb) from a job.
//
// File layout (spec "General Guidelines"):
//   HREC^]ZZ^]<filer ICEGATE ID>^]ZZ^]<custom house>^]ICES1_5^]<P|T>^]^]CACHE01^]<control no>^]<YYYYMMDD>^]<HHMM>
//   <TABLE>SB
//   F^]<site>^]<job no>^]<job date>^]...           one line per record, every field present
//   <END-SB>                                        section close: see FORMAT_DEFAULTS
//   ...
//   TREC^]<control no>
// Field separator ASCII 29, record separator newline, dates YYYYMMDD.

import { TABLES } from './spec/cache01.js';
import { sanitize, toYmd, formatNumber } from './format.js';

export const FS = '\x1d';

/**
 * Details the published spec leaves open. The defaults follow the closest documented
 * example (the CACHE05 template uses <NAME> ... <END-NAME> sections); confirm them against
 * an .sb file your Customs Broker's software has filed successfully.
 */
export const FORMAT_DEFAULTS = {
  sectionStart: '<TABLE>{TAG}',
  sectionEnd: '<END-{TAG}>',
  trailingSeparator: false,
  emitEmptySections: false,
  lineEnding: 'CRLF',
  uppercase: true,
  tagNames: {},
};

export const tableByTag = Object.fromEntries(TABLES.map(t => [t.tag, t]));

/** Fields whose case is kept as typed even when everything else is upper-cased. */
const KEEP_CASE = new Set(['SUPPORTINGDOCS.file_type']);

/** Field roles the generator fills from the job settings; the user never types these. */
export const AUTO_ROLES = new Set(['msgType', 'site', 'jobNo', 'jobDate', 'sbNo', 'sbDate', 'amend']);
export const freshTables = TABLES.filter(t => t.fresh);

export function formatOf(job) {
  return { ...FORMAT_DEFAULTS, ...(job.settings?.format || {}) };
}

export function fileNameOf(job) {
  const s = job.settings || {};
  const year = (toYmd(s.jobDate) || '').slice(0, 4);
  return `${String(s.jobNo || 'job').replace(/\D/g, '') || 'job'}${year}.sb`;
}

/** The value written for one field of one record, before joining. Returns { text, error }. */
export function fieldValue(table, field, record, job, fmt = formatOf(job)) {
  const s = job.settings || {};
  switch (field.role) {
    case 'msgType': return { text: 'F' };
    case 'site': return { text: sanitize(s.customHouse).toUpperCase() };
    case 'jobNo': return { text: String(s.jobNo ?? '').trim() };
    case 'jobDate': return { text: toYmd(s.jobDate) || '' };
    case 'sbNo': case 'sbDate': case 'amend': return { text: '' };
    case 'uploader': {
      const v = (sanitize(record[field.id]) || sanitize(s.filerId)).toUpperCase();
      if (field.length && v.length > field.length) return { text: v.slice(0, field.length), error: `longer than ${field.length} characters` };
      return { text: v };
    }
    default: break;
  }
  const raw = record[field.id];
  if (raw === undefined || raw === null || String(raw).trim() === '') return { text: '' };
  if (field.type === 'Date') {
    const ymd = toYmd(raw);
    return ymd ? { text: ymd } : { text: '', error: 'not a valid date' };
  }
  if (field.type === 'N') {
    const r = formatNumber(raw, field.length, field.decimals);
    return r.error ? { text: '', error: r.error } : { text: r.text };
  }
  let text = sanitize(raw);
  // Scheme codes are two characters in the Customs directory: "6" means "06".
  if (table.tag === 'ITEM' && field.id === 'scheme_code' && /^\d$/.test(text)) text = `0${text}`;
  if (fmt.uppercase && !KEEP_CASE.has(`${table.tag}.${field.id}`)) text = text.toUpperCase();
  if (field.length && text.length > field.length) {
    return { text: text.slice(0, field.length), error: `longer than ${field.length} characters` };
  }
  return { text };
}

/** Records of a table in file order (invoice, then item, then sequence). */
export function orderedRecords(job, tag) {
  const table = tableByTag[tag];
  const recs = [...(job.records?.[tag] || [])];
  const key = (f) => table.fields.find(x => x.role === f)?.id;
  const inv = key('invSr'), item = key('itemSr'), seq = key('seq');
  const n = (v) => (v === undefined || v === '' ? Infinity : Number(v));
  if (inv || item) {
    recs.sort((a, b) => (inv ? n(a[inv]) - n(b[inv]) : 0) || (item ? n(a[item]) - n(b[item]) : 0) || (seq ? n(a[seq]) - n(b[seq]) : 0));
  }
  return recs;
}

/**
 * Build the flat file. `now` (a Date) stamps the header; pass it in tests for stable output.
 * Returns { text, fileName, problems } where problems are values that could not be written.
 */
export function buildFlatFile(job, { now = new Date() } = {}) {
  const s = job.settings || {};
  const fmt = formatOf(job);
  const eol = fmt.lineEnding === 'LF' ? '\n' : '\r\n';
  const problems = [];
  const lines = [];

  const pad = (n) => String(n).padStart(2, '0');
  const date = `${now.getFullYear()}${pad(now.getMonth() + 1)}${pad(now.getDate())}`;
  const time = `${pad(now.getHours())}${pad(now.getMinutes())}`;
  const control = String(s.controlNo || s.jobNo || '').trim();
  lines.push(['HREC', 'ZZ', sanitize(s.filerId).toUpperCase(), 'ZZ', sanitize(s.customHouse).toUpperCase(),
    'ICES1_5', s.mode === 'T' ? 'T' : 'P', '', 'CACHE01', control, date, time].join(FS));

  for (const table of freshTables) {
    const records = orderedRecords(job, table.tag);
    if (!records.length && !fmt.emitEmptySections) continue;
    const name = fmt.tagNames[table.tag] || table.tag;
    lines.push(fmt.sectionStart.replace('{TAG}', name));
    // Blank serial numbers (SRNO) get the next number not already typed for that invoice/item.
    const seqField = table.fields.find(f => f.role === 'seq');
    const used = new Map();
    const groupOf = (r) => `${Number(r.invoice_sr_no)}/${Number(r.item_sr_no)}`;
    if (seqField) {
      for (const r of records) {
        if (String(r[seqField.id] ?? '').trim() === '') continue;
        if (!used.has(groupOf(r))) used.set(groupOf(r), new Set());
        used.get(groupOf(r)).add(Number(r[seqField.id]));
      }
    }
    records.forEach((record, index) => {
      let rec = record;
      if (seqField && String(record[seqField.id] ?? '').trim() === '') {
        if (!used.has(groupOf(record))) used.set(groupOf(record), new Set());
        const taken = used.get(groupOf(record));
        let n = 1;
        while (taken.has(n)) n++;
        taken.add(n);
        rec = { ...record, [seqField.id]: n };
      }
      const values = table.fields.map(field => {
        const v = fieldValue(table, field, rec, job, fmt);
        if (v.error) problems.push({ table: table.tag, index, field: field.id, message: v.error });
        return v.text;
      });
      lines.push(values.join(FS) + (fmt.trailingSeparator ? FS : ''));
    });
    if (fmt.sectionEnd) lines.push(fmt.sectionEnd.replace('{TAG}', name));
  }

  lines.push(['TREC', control].join(FS));
  return { text: lines.join(eol) + eol, fileName: fileNameOf(job), problems };
}
