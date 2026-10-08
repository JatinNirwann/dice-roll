// Remembers what was filled in for an exporter, so the next invoice from the same exporter
// arrives with those answers already in place. Values are kept per IEC (exporter-level
// answers such as AD code or exporter class) and per IEC + HSN (product answers such as the
// scheme code or drawback serial). Only values typed in by a person are learnt, never values
// read or worked out from an invoice.
//
// profiles = { "<IEC>": { exporter: { "SB.ad_code": "0000001", ... },
//                         hsn: { "62045290": { "ITEM.scheme_code": "60", "DBK.dbk_serial_no": "62040301B", ... } } } }

export const EXPORTER_FIELDS = [
  'SB.ad_code', 'SB.exporter_class', 'SB.exporter_type', 'SB.branch_sr_no', 'SB.state_of_origin',
  'SB.nature_of_cargo', 'SB.marks_and_numbers', 'SB.cha_license_no',
  'INVOICE.nature_of_payment', 'INVOICE.payment_period_days', 'INVOICE.add_freight', 'INVOICE.nature_of_contract',
  'extra.districtOfOrigin',
];
export const PRODUCT_FIELDS = [
  'ITEM.scheme_code', 'ITEM.end_use', 'ITEM.reward_item', 'ITEM.igst_payment_status', 'ITEM.unit_of_measurement',
  'DBK.dbk_serial_no', 'extra.dbkRate', 'extra.dbkPercent', 'extra.rodtepPercent', 'extra.rodtepRate', 'extra.igstRate',
  'extra.rosctlState', 'extra.rosctlStateCap', 'extra.rosctlCentral', 'extra.rosctlCentralCap',
];

const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const up = (v) => String(v ?? '').trim().toUpperCase();
const itemKey = (it) => `${Number(it.invoice_sr_no)}/${Number(it.item_sr_no)}`;

/** Provenance key used by the app for a field of the job (matches invoice2job / quick.js). */
export function provKeyOf(field, n, it) {
  const [t, f] = field.split('.');
  if (t === 'SB') return `SB.${f}`;
  if (t === 'INVOICE') return `INVOICE.0.${f}`;
  if (t === 'extra' && !it) return `extra.${f}`;
  if (t === 'ITEM') return `ITEM.${n}.${f}`;
  if (t === 'DBK') return `DBK.${itemKey(it)}.${f}`;
  return `extra.items.${itemKey(it)}.${f}`;
}

function getValue(job, field, it) {
  const [t, f] = field.split('.');
  if (t === 'SB') return job.records.SB?.[0]?.[f];
  if (t === 'INVOICE') return job.records.INVOICE?.[0]?.[f];
  if (t === 'extra' && !it) return job.extra?.[f];
  if (t === 'ITEM') return it[f];
  if (t === 'DBK') return (job.records.DBK || []).find(d => itemKey(d) === itemKey(it))?.[f];
  return job.extra?.items?.[itemKey(it)]?.[f];
}

function setValue(job, field, value, it) {
  const [t, f] = field.split('.');
  if (t === 'SB') { (job.records.SB ||= [{}])[0][f] = value; return; }
  if (t === 'INVOICE') { (job.records.INVOICE ||= [{ invoice_sr_no: '1' }])[0][f] = value; return; }
  if (t === 'extra' && !it) { (job.extra ||= {})[f] = value; return; }
  if (t === 'ITEM') {
    it[f] = value;
    if (f === 'unit_of_measurement') it.unit_of_rate = value;
    return;
  }
  if (t === 'DBK') {
    const rows = (job.records.DBK ||= []);
    let d = rows.find(x => itemKey(x) === itemKey(it));
    if (!d) { d = { invoice_sr_no: it.invoice_sr_no, item_sr_no: it.item_sr_no, dbk_quantity: it.quantity || '' }; rows.push(d); }
    d[f] = value;
    return;
  }
  (((job.extra ||= {}).items ||= {})[itemKey(it)] ||= {})[f] = value;
}

/** Store the values a person entered in this job under its exporter's IEC. Returns profiles. */
export function learn(profiles, job) {
  const iec = up(job.records.SB?.[0]?.iec);
  if (!iec) return profiles;
  const prov = job.extra?.provenance || {};
  const p = (profiles[iec] ||= { exporter: {}, hsn: {} });
  for (const field of EXPORTER_FIELDS) {
    const v = getValue(job, field);
    if (prov[provKeyOf(field)] === 'entered') {
      if (blank(v)) delete p.exporter[field]; else p.exporter[field] = String(v);
    }
  }
  (job.records.ITEM || []).forEach((it, n) => {
    const hsn = String(it.ritc_code || '').trim();
    if (!/^\d{8}$/.test(hsn)) return;
    const h = (p.hsn[hsn] ||= {});
    for (const field of PRODUCT_FIELDS) {
      const v = getValue(job, field, it);
      if (prov[provKeyOf(field, n, it)] === 'entered') {
        if (blank(v)) delete h[field]; else h[field] = String(v);
      }
    }
  });
  return profiles;
}

/**
 * Fill blank (or merely suggested) fields of a job from what was learnt for its exporter.
 * Marks each filled field "remembered". Returns how many fields were filled.
 */
export function applyMemory(profiles, job) {
  const iec = up(job.records.SB?.[0]?.iec);
  const p = iec && profiles[iec];
  if (!p) return 0;
  const prov = ((job.extra ||= {}).provenance ||= {});
  let n = 0;
  const fill = (field, value, key, it) => {
    const cur = getValue(job, field, it);
    if (!blank(cur) && prov[key] !== 'suggested') return;
    setValue(job, field, value, it);
    prov[key] = 'remembered';
    n++;
  };
  for (const [field, value] of Object.entries(p.exporter || {})) fill(field, value, provKeyOf(field));
  (job.records.ITEM || []).forEach((it, i) => {
    const h = p.hsn?.[String(it.ritc_code || '').trim()];
    if (!h) return;
    for (const [field, value] of Object.entries(h)) fill(field, value, provKeyOf(field, i, it), it);
  });
  return n;
}

export function forget(profiles, iec) {
  delete profiles[up(iec)];
  return profiles;
}
