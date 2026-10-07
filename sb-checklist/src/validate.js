// Checks a job before the Customs Broker sees it. Three layers:
//   1. field rules from the spec (mandatory, type, length, code lists),
//   2. cross-record rules stated in the spec notes (exchange per currency, scheme tables, ...),
//   3. consistency checks on the values a CB checklist shows (FOB in INR vs taxable value, ...).
// Every issue is { severity: 'error'|'warning'|'info', table, index, field, message }.

import { TABLES } from './spec/cache01.js';
import { tableByTag, fieldValue, formatOf, AUTO_ROLES } from './flatfile.js';
import { sanitize, toYmd, cmp, sub } from './format.js';
import {
  checkGstin, checkPan, checkIec, checkCbLicence, checkPortCode, checkCountry, checkCurrency,
  checkRitc, checkIrn, siteMode, panOfGstin, PAN_RE,
} from './rules.js';
import { schemeNeeds, JOB_WORK_NOTIFICATION_SCHEMES, NFEI_SCHEME } from './schemes.js';
import { computeJob } from './compute.js';
import { checkContainerNo } from './container.js';

// Code lists the spec says come from an open directory: an unknown value is only a warning.
const OPEN_LISTS = new Set([
  'SW_INFO_TYPE.info_type', 'SW_INFO_TYPE.info_qualifier', 'SW_CTRL.control_type_code',
  'SW_CTRL.control_result_code', 'STATEMENT.statement_code', 'CONTAINER.seal_type_indicator',
]);

const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const recs = (job, tag) => job.records?.[tag] || [];
const key = (inv, item) => `${Number(inv)}/${Number(item)}`;

/**
 * Requirement code that applies to a field of a record. Usually the spec's Final column; the
 * EOU table has separate columns for Seal Type A and S, and STUFF fields are left empty when
 * the cargo is not factory stuffed or the location is an air cargo station.
 */
function requirementOf(table, field, record, job, mode) {
  if (table.tag === 'EOU') {
    const seal = String(job.records?.SB?.[0]?.seal_type ?? '').trim().toUpperCase();
    const m = (seal === 'A' || seal === 'S') && (field.finalNote || '').match(new RegExp(`Seal Type ${seal}: ([A-Z])`));
    if (m) return m[1];
  }
  if (table.tag === 'STUFF') {
    if (mode === 'air') return 'O';
    if (field.id === 'sample_accompanied' && String(record.factory_stuffed ?? '').trim().toUpperCase() === 'N') return 'O';
  }
  return field.final;
}

export function validate(job, { today = new Date() } = {}) {
  const issues = [];
  const add = (severity, table, index, field, message) => issues.push({ severity, table, index, field, message });
  const s = job.settings || {};
  const fmt = formatOf(job);
  const mode = siteMode(s.customHouse);

  // ---- settings -------------------------------------------------------------
  if (blank(s.filerId)) add('error', 'SETTINGS', null, 'filerId', 'Enter the ICEGATE ID that will file this Shipping Bill.');
  else if (String(s.filerId).length > 15) add('error', 'SETTINGS', null, 'filerId', 'ICEGATE ID is at most 15 characters.');
  if (blank(s.customHouse)) add('error', 'SETTINGS', null, 'customHouse', 'Enter the customs location code where the SB is filed (e.g. INTKD6, INNSA1).');
  else if (checkPortCode(String(s.customHouse).toUpperCase()) || String(s.customHouse).length !== 6) add('error', 'SETTINGS', null, 'customHouse', 'Customs location code should be 6 characters, e.g. INTKD6.');
  if (!/^\d{1,7}$/.test(String(s.jobNo ?? '').trim())) add('error', 'SETTINGS', null, 'jobNo', 'Job number should be 1 to 7 digits (no commas or year).');
  else if (String(Number(s.jobNo)).length > 4) add('warning', 'SETTINGS', null, 'jobNo', 'The message format limits the file name (<job number><year>) to 8 characters, so job numbers above 9999 make a longer name. Confirm with the CHA.');
  const jobYmd = toYmd(s.jobDate);
  if (!jobYmd) add('error', 'SETTINGS', null, 'jobDate', 'Enter a valid job date.');
  if (s.mode === 'T') add('info', 'SETTINGS', null, 'mode', 'File is marked as a TEST message (T). Switch to Production (P) before the CB files it.');

  // ---- field rules ------------------------------------------------------------
  for (const table of TABLES) {
    const rows = recs(job, table.tag);
    if (!rows.length) continue;
    if (!table.fresh) {
      add('warning', table.tag, null, null, `${table.tag} is only used for amendments/short shipment and will not be written into a fresh Shipping Bill.`);
      continue;
    }
    const seqField = table.fields.find(f => f.role === 'seq');
    if (seqField) {
      const seen = new Set();
      rows.forEach((r, index) => {
        if (blank(r[seqField.id])) return;
        const k = `${Number(r.invoice_sr_no)}/${Number(r.item_sr_no)}/${Number(r[seqField.id])}`;
        if (seen.has(k)) add('error', table.tag, index, seqField.id, `Serial number ${r[seqField.id]} is used twice for the same item.`);
        seen.add(k);
      });
    }
    rows.forEach((record, index) => {
      for (const field of table.fields) {
        if (AUTO_ROLES.has(field.role)) continue; // filled from the job settings
        const raw = record[field.id];
        // Uploader ID defaults to the filing ID and serial numbers are numbered automatically.
        const final = requirementOf(table, field, record, job, mode);
        const required = (final === 'M' || final === 'K') && field.role !== 'uploader' && field.role !== 'seq';
        if (blank(raw)) {
          if (required) add('error', table.tag, index, field.id, `${field.name} is mandatory.`);
          continue;
        }
        const v = fieldValue(table, field, record, job, fmt);
        if (v.error) { add('error', table.tag, index, field.id, `${field.name}: ${v.error}.`); continue; }
        if (field.type === 'C' && sanitize(raw) !== String(raw).trim()) {
          add('warning', table.tag, index, field.id, `${field.name} contains characters ICEGATE cannot take; it will be sent as "${v.text}".`);
        }
        if (field.allowed && !field.allowed.some(a => a.code.toUpperCase() === v.text.toUpperCase())) {
          const list = field.allowed.map(a => a.code).join(', ');
          const sev = OPEN_LISTS.has(`${table.tag}.${field.id}`) ? 'warning' : 'error';
          add(sev, table.tag, index, field.id, `${field.name} "${v.text}" is not one of the codes in the spec (${list}).`);
        }
      }
    });
  }

  // ---- SB main ----------------------------------------------------------------
  const sbRows = recs(job, 'SB');
  if (sbRows.length !== 1) add('error', 'SB', null, null, sbRows.length ? 'There must be exactly one SB main record.' : 'Fill in the exporter and shipment details.');
  const sb = sbRows[0] || {};
  const up = (v) => String(v ?? '').trim().toUpperCase();
  const at = (field, sev, msg) => add(sev, 'SB', 0, field, msg);
  if (sbRows.length) {
    let m;
    if (!blank(sb.cha_license_no) && (m = checkCbLicence(up(sb.cha_license_no)))) at('cha_license_no', 'warning', m);
    if (!blank(sb.iec) && (m = checkIec(up(sb.iec)))) at('iec', 'error', m);
    for (const f of ['port_of_loading', 'port_of_discharge', 'port_of_final_destination']) {
      if (!blank(sb[f]) && (m = checkPortCode(up(sb[f])))) at(f, 'error', m);
    }
    if (!blank(sb.port_of_loading) && !up(sb.port_of_loading).startsWith('IN')) at('port_of_loading', 'warning', 'Port of loading is normally an Indian location code (starting with IN).');
    for (const f of ['consignee_country', 'country_of_final_destination', 'country_of_discharge']) {
      if (!blank(sb[f]) && (m = checkCountry(up(sb[f])))) at(f, 'error', m);
    }
    const gt = up(sb.gstn_type), gid = up(sb.gstn_id);
    if (gid) {
      if (gt === 'GSG' || gt === 'GSD') {
        // Government (TAN-based) GSTINs and diplomats' UINs use other patterns; only warn.
        if (!/^[0-9A-Z]{15}$/.test(gid)) at('gstn_id', 'warning', 'Government GSTIN / UIN is normally 15 letters and digits.');
      } else if (gt === 'GSN') {
        if ((m = checkGstin(gid))) at('gstn_id', 'error', m);
        else if (gt === 'GSN' && PAN_RE.test(up(sb.iec)) && panOfGstin(gid) !== up(sb.iec)) {
          at('gstn_id', 'error', `The PAN inside the GSTIN (${panOfGstin(gid)}) must match the IEC/PAN (${up(sb.iec)}).`);
        }
      } else if (gt === 'PAN' && (m = checkPan(gid))) at('gstn_id', 'error', m);
      else if (gt === 'PSP' && gid.length !== 9) at('gstn_id', 'error', 'Passport number should be 9 characters.');
      else if (gt === 'ADH' && !/^\d{12}$/.test(gid)) at('gstn_id', 'error', 'Aadhaar number should be 12 digits.');
    }
    // Nature of cargo matrix (Annexure C parameters are optional at SB stage, so warnings).
    const noc = up(sb.nature_of_cargo);
    const given = (f) => !blank(sb[f]) && Number(String(sb[f]).replace(/,/g, '')) !== 0;
    const expect = {
      C: { total_packages: true, loose_packets: false, no_of_containers: true },
      CP: { total_packages: true, loose_packets: true, no_of_containers: true },
      P: { total_packages: true, loose_packets: false, no_of_containers: false },
      LB: { total_packages: false, loose_packets: false, no_of_containers: false },
      DB: { total_packages: false, loose_packets: false, no_of_containers: false },
    }[noc];
    const labels = { total_packages: 'Total number of packages', loose_packets: 'Number of loose packets', no_of_containers: 'Number of containers' };
    if (expect) {
      for (const [f, want] of Object.entries(expect)) {
        if (want && !given(f)) at(f, 'warning', `${labels[f]} is expected when nature of cargo is ${noc}.`);
        if (!want && given(f)) at(f, 'warning', `${labels[f]} should be left blank when nature of cargo is ${noc}.`);
      }
    }
    if (mode === 'air') {
      if (noc && noc !== 'P') at('nature_of_cargo', 'error', 'At air cargo locations only nature of cargo P (packaged) is valid.');
      if (given('loose_packets') || given('no_of_containers')) at('no_of_containers', 'warning', 'Loose packets and containers apply to sea and ICD locations only.');
    } else if (mode !== 'unknown' && (!blank(sb.mawb_no) || !blank(sb.hawb_no))) {
      at('mawb_no', 'warning', 'MAWB/HAWB numbers apply to air cargo locations only.');
    }
    if (up(sb.seal_type) === 'S' && noc && !['C', 'CP', 'P'].includes(noc)) at('seal_type', 'error', 'Self-sealing (S) is allowed only for nature of cargo C, CP or P.');
    if (['A', 'S'].includes(up(sb.seal_type)) && !recs(job, 'EOU').length) at('seal_type', 'warning', `Seal type ${up(sb.seal_type)} needs the EOU / factory sealing details.`);
    if (!blank(sb.gross_weight) && !blank(sb.net_weight) && cmp(sb.gross_weight, sb.net_weight) < 0) at('gross_weight', 'warning', 'Gross weight is less than net weight.');
    if ((!blank(sb.gross_weight) || !blank(sb.net_weight)) && blank(sb.unit_of_measurement)) at('unit_of_measurement', 'warning', 'Give the unit (e.g. KGS) for the weights.');
  }

  // ---- invoices ---------------------------------------------------------------
  const invoices = recs(job, 'INVOICE');
  const items = recs(job, 'ITEM');
  if (!invoices.length) add('error', 'INVOICE', null, null, 'Add at least one invoice.');
  const invSrs = new Map();
  invoices.forEach((inv, i) => {
    const sr = Number(inv.invoice_sr_no);
    if (!Number.isInteger(sr) || sr < 1) add('error', 'INVOICE', i, 'invoice_sr_no', 'Invoice serial number should be 1, 2, 3, ...');
    else if (invSrs.has(sr)) add('error', 'INVOICE', i, 'invoice_sr_no', `Invoice serial ${sr} is used twice.`);
    invSrs.set(sr, inv);
    const at2 = (field, sev, msg) => add(sev, 'INVOICE', i, field, msg);
    const d = toYmd(inv.invoice_date);
    if (d && jobYmd) {
      if (d > jobYmd) at2('invoice_date', 'warning', 'Invoice date is after the job date.');
      const yearBefore = `${Number(jobYmd.slice(0, 4)) - 1}${jobYmd.slice(4)}`;
      if (d < yearBefore) at2('invoice_date', 'error', 'Invoice date should be within one year.');
    }
    const terms = up(inv.nature_of_contract);
    const hasFreight = !blank(inv.freight_amount);
    const hasIns = !blank(inv.insurance_amount) || !blank(inv.insurance_rate);
    if ((terms === 'CIF' || terms === 'CF') && !hasFreight) at2('freight_amount', 'error', `Freight is mandatory for ${terms} invoices.`);
    if ((terms === 'CIF' || terms === 'CI') && !hasIns) at2('insurance_amount', 'error', `Insurance is mandatory for ${terms} invoices.`);
    if (terms === 'CF' && hasIns) at2('insurance_amount', 'warning', 'Insurance should be left blank for CF invoices.');
    if (terms === 'CI' && hasFreight) at2('freight_amount', 'warning', 'Freight should be left blank for CI invoices.');
    for (const [amt, cur] of [['freight_amount', 'freight_currency'], ['insurance_amount', 'insurance_currency'], ['commission_amount', 'commission_currency'], ['discount_amount', 'discount_currency'], ['other_deductions_amount', 'other_deductions_currency']]) {
      if (!blank(inv[amt]) && blank(inv[cur])) at2(cur, 'error', 'Give the currency for this amount.');
    }
    for (const f of ['invoice_currency', 'freight_currency', 'insurance_currency', 'commission_currency', 'discount_currency', 'other_deductions_currency']) {
      let m;
      if (!blank(inv[f]) && (m = checkCurrency(up(inv[f])))) at2(f, 'error', m);
    }
    if (!blank(inv.payment_period_days)) {
      const n = Number(inv.payment_period_days);
      if (!Number.isInteger(n) || n < 0) at2('payment_period_days', 'error', 'Payment period should be a whole number of days.');
      else if (n >= 180) at2('payment_period_days', 'warning', `Payment period is ${n} days; the message format says it should be less than 180. Confirm with the CHA.`);
    }
    if (!items.some(it => Number(it.invoice_sr_no) === sr)) at2('invoice_no', 'error', 'This invoice has no items.');
  });

  // ---- exchange ---------------------------------------------------------------
  const used = new Set();
  for (const inv of invoices) {
    for (const f of ['invoice_currency', 'freight_currency', 'insurance_currency', 'commission_currency', 'discount_currency', 'other_deductions_currency']) {
      if (!blank(inv[f]) && up(inv[f]) !== 'INR') used.add(up(inv[f]));
    }
  }
  const exch = recs(job, 'EXCHANGE');
  const exchCurs = new Map(exch.map((e, i) => [up(e.currency_code), i]));
  for (const c of used) if (!exchCurs.has(c)) add('error', 'EXCHANGE', null, null, `Add an exchange-rate row for ${c} (one row per currency used).`);
  const seenCur = new Set();
  exch.forEach((e, i) => {
    const c = up(e.currency_code);
    if (c && seenCur.has(c)) add('error', 'EXCHANGE', i, 'currency_code', `${c} has more than one exchange-rate row.`);
    seenCur.add(c);
    if (!blank(e.rate) && !(cmp(e.rate, 0) > 0)) add('error', 'EXCHANGE', i, 'rate', 'Exchange rate should be more than zero.');
    if (c && !used.has(c)) add('warning', 'EXCHANGE', i, 'currency_code', `${c} is not used by any invoice.`);
    if (up(e.is_standard_currency) === 'N') {
      for (const f of ['unit_in_rs', 'rate', 'effective_date']) {
        if (blank(e[f])) add('error', 'EXCHANGE', i, f, 'Mandatory for non-standard currencies.');
      }
    }
  });

  // ---- items ------------------------------------------------------------------
  const itemKeys = new Map();
  const schemes = new Set();
  items.forEach((it, i) => {
    const at3 = (field, sev, msg) => add(sev, 'ITEM', i, field, msg);
    const inv = Number(it.invoice_sr_no), sr = Number(it.item_sr_no);
    if (!invSrs.has(inv)) at3('invoice_sr_no', 'error', `Item refers to invoice ${it.invoice_sr_no ?? '?'}, which does not exist.`);
    if (!Number.isInteger(sr) || sr < 1) at3('item_sr_no', 'error', 'Item serial number should be 1, 2, 3, ... within its invoice.');
    const k = key(inv, sr);
    if (itemKeys.has(k)) at3('item_sr_no', 'error', `Item ${sr} of invoice ${inv} is entered twice.`);
    itemKeys.set(k, it);
    let m;
    if (!blank(it.ritc_code) && (m = checkRitc(up(it.ritc_code)))) at3('ritc_code', 'error', m);
    const scheme = String(it.scheme_code ?? '').trim().padStart(2, '0');
    if (!blank(it.scheme_code)) {
      schemes.add(scheme);
      if (!schemeNeeds(scheme)) at3('scheme_code', 'warning', `Scheme code ${scheme} is not in the spec's scheme checklist; confirm it with the CB.`);
      if (JOB_WORK_NOTIFICATION_SCHEMES.has(scheme) && blank(it.job_work_notification_no)) at3('job_work_notification_no', 'error', `Job work notification number is mandatory for scheme ${scheme}.`);
    }
    const qc = cmp(it.quantity, 0), pc = cmp(it.unit_price, 0);
    if (qc !== null && qc <= 0) at3('quantity', 'error', 'Quantity should be more than zero.');
    if (pc !== null && pc <= 0) at3('unit_price', 'warning', 'Unit price is zero; check the value.');
    if (!blank(it.scheme_code) && !/^[0-9A-Z]{2}$/.test(up(it.scheme_code)) && !/^\d$/.test(up(it.scheme_code))) at3('scheme_code', 'error', 'Scheme code should be 2 characters, e.g. 00, 19, 99.');
    if (['LUT', 'NA'].includes(up(it.igst_payment_status)) && (!blank(it.taxable_value) || !blank(it.igst_amount))) {
      at3('taxable_value', 'warning', `Taxable value and IGST amount are only given when IGST is paid (status P), not ${up(it.igst_payment_status)}.`);
    }
    const tpRows = (job.records?.THIRDPARTY || []).filter(t => key(t.invoice_sr_no, t.item_sr_no) === k);
    if (up(it.third_party) === 'Y' && !tpRows.length && !['LICENCE', 'JOBWORK'].some(t => schemeNeeds(String(it.scheme_code ?? '').trim().padStart(2, '0'))?.[t])) {
      at3('third_party', 'warning', 'Third-party export: give the manufacturer\'s IEC and GSTIN (third-party manufacturer details).');
    }
    if (up(it.third_party) !== 'Y' && tpRows.length) at3('third_party', 'warning', 'Third-party manufacturer details are entered but the item is not marked as a third-party export.');
    if (!blank(it.unit_of_measurement) && !blank(it.unit_of_rate) && up(it.unit_of_measurement) !== up(it.unit_of_rate)) {
      at3('unit_of_rate', 'info', `Quantity is in ${up(it.unit_of_measurement)} but the price is per ${up(it.unit_of_rate)}; the checklist value assumes 1 ${up(it.unit_of_rate)} = 1 ${up(it.unit_of_measurement)}.`);
    }
    if (up(it.igst_payment_status) === 'P') {
      if (blank(it.taxable_value)) at3('taxable_value', 'error', 'Taxable value is needed when IGST is paid (status P).');
      if (blank(it.igst_amount)) at3('igst_amount', 'error', 'IGST amount is needed when IGST is paid (status P).');
    }
  });
  if (schemes.has(NFEI_SCHEME) && schemes.size > 1) add('error', 'ITEM', null, 'scheme_code', 'NFEI items (scheme 99) cannot be in the same Shipping Bill as items under other schemes.');
  const allNfei = schemes.size === 1 && schemes.has(NFEI_SCHEME);
  if (sbRows.length) {
    if (allNfei && blank(sb.nfei_category)) at('nfei_category', 'error', 'Category of NFEI SB is mandatory when all items are scheme 99.');
    const fobTotal = allNfei ? computeJob(job).totals.fobInr : null;
    if (fobTotal && cmp(fobTotal, 25000) > 0 && (blank(sb.rbi_waiver_no) || blank(sb.rbi_waiver_date))) {
      at('rbi_waiver_no', 'warning', 'RBI waiver number and date are needed on an NFEI Shipping Bill with FOB over Rs 25,000.');
    }
    // AD code is mandatory except on NFEI Shipping Bills; drop the generic error there.
    if (allNfei) {
      const idx = issues.findIndex(x => x.table === 'SB' && x.field === 'ad_code' && /mandatory/.test(x.message));
      if (idx >= 0) issues.splice(idx, 1);
    }
  }

  // Every child record must point at a real invoice/item.
  for (const table of TABLES) {
    if (!table.fresh || table.level === 'sb' || table.tag === 'INVOICE' || table.tag === 'ITEM') continue;
    const invF = table.fields.find(f => f.role === 'invSr')?.id;
    const itemF = table.fields.find(f => f.role === 'itemSr')?.id;
    recs(job, table.tag).forEach((r, i) => {
      if (table.level === 'item' && !itemKeys.has(key(r[invF], r[itemF]))) {
        add('error', table.tag, i, itemF, `Refers to item ${r[itemF] ?? '?'} of invoice ${r[invF] ?? '?'}, which does not exist.`);
      } else if (table.level === 'invoice' && !invSrs.has(Number(r[invF]))) {
        add('error', table.tag, i, invF, `Refers to invoice ${r[invF] ?? '?'}, which does not exist.`);
      }
    });
  }

  // Scheme-driven tables (spec "checklist for data preparation under different schemes").
  const childrenOf = (tag, it) => recs(job, tag).filter(r => key(r.invoice_sr_no, r.item_sr_no) === key(it.invoice_sr_no, it.item_sr_no));
  items.forEach((it, i) => {
    const needs = schemeNeeds(String(it.scheme_code ?? '').trim().padStart(2, '0'));
    if (!needs) return;
    for (const [tag, how] of Object.entries(needs)) {
      if ((how === 'Y' || how === 'B') && !childrenOf(tag, it).length) {
        add('error', 'ITEM', i, 'scheme_code', `Scheme ${it.scheme_code} needs ${tag} details for this item.`);
      }
    }
    if (needs.DBK === 'B') {
      for (const d of childrenOf('DBK', it)) {
        if (!up(d.dbk_serial_no).startsWith('9801')) add('warning', 'ITEM', i, 'scheme_code', `Scheme ${it.scheme_code} allows only brand-rate drawback (DBK head 9801), but ${up(d.dbk_serial_no)} is entered.`);
      }
    }
    // DBK serials ending in A or C need a DB001/DB002/DB003 statement for the item.
    const dbkAC = childrenOf('DBK', it).some(d => /[AC]$/.test(up(d.dbk_serial_no)));
    if (dbkAC && !childrenOf('STATEMENT', it).some(st => /^DB00[123]$/.test(up(st.statement_code)))) {
      add('error', 'ITEM', i, 'scheme_code', 'A drawback serial ending in A or C needs a statement with code DB001, DB002 or DB003 for this item.');
    }
    // Single Window rows CBs add for every export item.
    const sw = childrenOf('SW_INFO_TYPE', it);
    const hasQ = (q) => sw.some(r => up(r.info_qualifier) === q);
    if (!hasQ('STO')) add('warning', 'ITEM', i, null, 'Add the State of Origin row (Single Window: ORC / STO).');
    if (!hasQ('DOO')) add('warning', 'ITEM', i, null, 'Add the District of Origin row (Single Window: ORC / DOO).');
    const rdt = sw.find(r => up(r.info_qualifier) === 'RDT');
    if (!rdt) add('warning', 'ITEM', i, null, 'Declare the RoDTEP claim (Single Window: DTY / RDT with RODTEPY or RODTEPN).');
    else if (up(it.reward_item) === 'Y' && up(rdt.info_code) === 'RODTEPN') add('warning', 'ITEM', i, 'reward_item', 'Reward item is Y but the RoDTEP row says RODTEPN.');
    else if (up(it.reward_item) === 'N' && up(rdt.info_code) === 'RODTEPY') add('warning', 'ITEM', i, 'reward_item', 'RoDTEP is claimed (RODTEPY) but reward item is N.');
  });

  // ---- Single Window info --------------------------------------------------------
  recs(job, 'SW_INFO_TYPE').forEach((r, i) => {
    if (!blank(r.info_msr) && blank(r.info_uqc)) add('error', 'SW_INFO_TYPE', i, 'info_uqc', 'Give the unit when a measure is entered.');
    if (['DTAG', 'SEZG'].includes(up(r.info_qualifier))) {
      const m = checkGstin(up(r.info_code));
      if (m) add('error', 'SW_INFO_TYPE', i, 'info_code', m);
    }
  });

  // ---- statements ------------------------------------------------------------------
  recs(job, 'STATEMENT').forEach((r, i) => {
    if (up(r.statement_type) === 'REM' && blank(r.statement_text)) add('error', 'STATEMENT', i, 'statement_text', 'Statement text is mandatory for remarks (REM).');
  });

  // ---- supporting documents (eSANCHIT) -------------------------------------------
  const docs = recs(job, 'SUPPORTINGDOCS');
  const filer = up(s.filerId);
  const irns = new Map();
  docs.forEach((d, i) => {
    let m;
    const irn = String(d.image_reference_number ?? '').trim();
    if (irn && (m = checkIrn(irn))) add('error', 'SUPPORTINGDOCS', i, 'image_reference_number', m);
    if (irn && irns.has(irn)) add('warning', 'SUPPORTINGDOCS', i, 'image_reference_number', `IRN ${irn} is listed twice.`);
    irns.set(irn, i);
    const uploader = up(d.icegate_id) || filer;
    if (filer && uploader !== filer) {
      add('warning', 'SUPPORTINGDOCS', i, 'icegate_id', `This IRN must have been uploaded on eSANCHIT by ${uploader}, not the filing ID ${filer}. ICEGATE rejects the SB ("Invalid IRN No/ICEGATE ID") if the pair does not match.`);
    }
    if (blank(d.document_type_code)) add('warning', 'SUPPORTINGDOCS', i, 'document_type_code', 'Give the eSANCHIT document type code (it is mandatory in the Bill of Entry format and CBs fill it for SBs too).');
    if (!blank(d.document_expiry_date) && !blank(d.document_issue_date) && toYmd(d.document_expiry_date) < toYmd(d.document_issue_date)) {
      add('error', 'SUPPORTINGDOCS', i, 'document_expiry_date', 'Expiry date is before the issue date.');
    }
  });
  for (const inv of invoices) {
    const no = up(inv.invoice_no);
    if (no && !docs.some(d => up(d.document_reference_no) === no)) {
      add('warning', 'SUPPORTINGDOCS', null, null, `No eSANCHIT document quotes invoice ${no} as its reference number. The commercial invoice is normally uploaded and its IRN listed here.`);
    }
  }
  if (!docs.length) add('warning', 'SUPPORTINGDOCS', null, null, 'No supporting documents. CBs normally list the eSANCHIT IRN of at least the invoice.');

  // ---- containers / stuffing ------------------------------------------------------
  const factoryStuffed = recs(job, 'STUFF').some(r => up(r.factory_stuffed) === 'Y');
  const seenCont = new Set();
  recs(job, 'CONTAINER').forEach((c, i) => {
    if (mode === 'air') add('error', 'CONTAINER', i, 'container_no', 'Containers are not declared at air cargo locations.');
    if (!blank(c.container_no) && seenCont.has(up(c.container_no))) add('error', 'CONTAINER', i, 'container_no', `Container ${up(c.container_no)} is listed twice.`);
    seenCont.add(up(c.container_no));
    if (factoryStuffed && (blank(c.excise_seal_no) || blank(c.seal_date))) add('warning', 'CONTAINER', i, 'excise_seal_no', 'Factory-stuffed containers need the seal number and seal date.');
    const m = checkContainerNo(up(c.container_no));
    if (!blank(c.container_no) && m) add('warning', 'CONTAINER', i, 'container_no', m);
  });
  recs(job, 'STUFF').forEach((r, i) => {
    if (up(r.factory_stuffed) === 'N' && !blank(r.sample_accompanied)) add('warning', 'STUFF', i, 'sample_accompanied', 'Leave "sample accompanied" blank when the cargo is not factory stuffed.');
    if (mode === 'air') add('warning', 'STUFF', i, 'factory_stuffed', 'Factory stuffing details apply to sea and ICD locations only.');
  });
  if (recs(job, 'ROTATION').length && mode !== 'sea' && mode !== 'unknown') add('warning', 'ROTATION', 0, null, 'Rotation details apply to sea customs stations only.');

  // ---- values the checklist shows -------------------------------------------------
  const totals = computeJob(job);
  for (const row of totals.items) {
    const i = items.indexOf(row.record);
    if (up(row.record.igst_payment_status) !== 'P') continue;
    if (row.fobInr && !blank(row.record.taxable_value)) {
      const diff = sub(2, row.record.taxable_value, row.fobInr);
      if (cmp(diff, 0) !== 0 && row.fobExact) {
        add('warning', 'ITEM', i, 'taxable_value', `Taxable value ${row.record.taxable_value} differs from the item's FOB in INR ${row.fobInr} by ${diff}. Check it matches the GST invoice: IGST refunds are matched against it.`);
      }
    }
    if (row.igstExpected && !blank(row.record.igst_amount) && cmp(row.igstExpected, row.record.igst_amount) !== 0) {
      add('warning', 'ITEM', i, 'igst_amount', `IGST amount ${row.record.igst_amount} differs from taxable value x ${row.igstRate}% = ${row.igstExpected}.`);
    }
  }
  for (const w of totals.warnings) add('warning', w.table, w.index, w.field, w.message);

  return issues;
}

export function summarize(issues) {
  return {
    errors: issues.filter(i => i.severity === 'error').length,
    warnings: issues.filter(i => i.severity === 'warning').length,
    infos: issues.filter(i => i.severity === 'info').length,
  };
}

export { tableByTag };
