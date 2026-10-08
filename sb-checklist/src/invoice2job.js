// Turns what extract.js read from an invoice into a job (the same shape the rest of the tool
// uses), and records where each value came from: job.extra.provenance["SB.iec"] = "invoice"
// (printed on the invoice), "suggested" (worked out from it, for the CHA to confirm). Fields
// with neither are missing and are listed on the checklist for the CHA to fill in.

import { emptyJob } from './job.js';
import { STANDARD_CURRENCIES, portName } from './lookups.js';
import { suggestedDrawback, drawbackEntry, rosctlFor, rodtepFor, sameUnit, ROSCTL_SCHEMES } from './rates.js';
import { applyMemory } from './memory.js';
import { mul, div, cmp, round } from './format.js';

/** Split text into pieces of at most `n` characters at word boundaries. */
export function chunk(text, n) {
  const words = String(text ?? '').replace(/\s+/g, ' ').trim().split(' ').filter(Boolean);
  const out = [];
  let cur = '';
  for (const w of words) {
    if (!cur) cur = w.slice(0, n);
    else if ((`${cur} ${w}`).length <= n) cur = `${cur} ${w}`;
    else { out.push(cur); cur = w.slice(0, n); }
  }
  if (cur) out.push(cur);
  return out;
}

/** Address lines packed into fields of `n` characters (`count` fields). */
function packAddress(lines, n, count) {
  const out = [];
  for (const line of lines) {
    const pieces = chunk(line.replace(/,\s*$/, ''), n);
    for (const p of pieces) {
      if (out.length && (`${out[out.length - 1]}, ${p}`).length <= n) out[out.length - 1] = `${out[out.length - 1]}, ${p}`;
      else out.push(p);
    }
  }
  return out.slice(0, count);
}

export function invoiceToJob(data, { jobNo = '', jobDate, cbName = '', filerId = '', fileName = '', today = new Date() } = {}) {
  const job = emptyJob(today);
  const prov = {};
  const p = data.provenance || {};
  const from = (path, fallback = 'invoice') => p[path] || fallback;
  // Shipping Bill text is in capitals, as CHAs write it.
  const put = (rec, field, value, provKey, how) => {
    if (value === null || value === undefined || value === '') return;
    rec[field] = String(value).toUpperCase();
    prov[provKey] = how;
  };
  const caps = (lines) => (lines || []).map(l => String(l).toUpperCase());

  Object.assign(job.settings, { jobNo: String(jobNo || ''), cbName, filerId });
  if (jobDate) job.settings.jobDate = jobDate;
  const loading = data.shipment?.loadingPort;
  if (loading?.code?.startsWith('IN')) { job.settings.customHouse = loading.code; prov['settings.customHouse'] = 'suggested'; }

  // ---- exporter, consignee, shipment ---------------------------------------------------
  const sb = {};
  const e = data.exporter || {};
  put(sb, 'exporter_name', e.name?.slice(0, 50), 'SB.exporter_name', from('exporter.name'));
  const ea = packAddress(e.address || [], 35, 2);
  ea.forEach((a, i) => put(sb, `exporter_address${i + 1}`, a, `SB.exporter_address${i + 1}`, from('exporter.address')));
  put(sb, 'exporter_city', e.city, 'SB.exporter_city', from('exporter.city', 'suggested'));
  put(sb, 'exporter_state', e.state?.slice(0, 25), 'SB.exporter_state', from('exporter.state', 'suggested'));
  put(sb, 'exporter_pin', e.pin, 'SB.exporter_pin', from('exporter.pin'));
  put(sb, 'iec', e.iec, 'SB.iec', from('exporter.iec'));
  put(sb, 'ad_code', e.adCode, 'SB.ad_code', from('exporter.adCode'));
  if (e.gstin) {
    put(sb, 'gstn_type', 'GSN', 'SB.gstn_type', 'suggested');
    put(sb, 'gstn_id', e.gstin, 'SB.gstn_id', from('exporter.gstin'));
    put(sb, 'state_of_origin', e.gstin.slice(0, 2), 'SB.state_of_origin', 'suggested');
  }
  put(sb, 'branch_sr_no', '0', 'SB.branch_sr_no', 'suggested');
  put(sb, 'exporter_type', 'P', 'SB.exporter_type', 'suggested');

  const c = data.consignee || {};
  put(sb, 'consignee_name', c.name?.slice(0, 35), 'SB.consignee_name', from('consignee.name'));
  packAddress(c.address || [], 35, 4).forEach((a, i) => put(sb, `consignee_address${i + 1}`, a, `SB.consignee_address${i + 1}`, from('consignee.address')));
  const s = data.shipment || {};
  put(sb, 'consignee_country', c.country || s.countryOfFinalDestination, 'SB.consignee_country', 'suggested');
  put(sb, 'port_of_loading', loading?.code, 'SB.port_of_loading', 'suggested');
  put(sb, 'port_of_discharge', s.dischargePort?.code, 'SB.port_of_discharge', 'suggested');
  put(sb, 'country_of_discharge', s.dischargePort?.country || s.countryOfFinalDestination, 'SB.country_of_discharge', 'suggested');
  put(sb, 'port_of_final_destination', s.finalDestination?.code, 'SB.port_of_final_destination', 'suggested');
  put(sb, 'country_of_final_destination', s.countryOfFinalDestination || s.finalDestination?.country, 'SB.country_of_final_destination', 'suggested');
  put(sb, 'total_packages', s.packages, 'SB.total_packages', from('shipment.packages'));
  put(sb, 'gross_weight', s.grossWeight, 'SB.gross_weight', from('shipment.grossWeight'));
  put(sb, 'net_weight', s.netWeight, 'SB.net_weight', from('shipment.netWeight'));
  put(sb, 'unit_of_measurement', s.weightUnit, 'SB.unit_of_measurement', from('shipment.weightUnit', 'suggested'));
  job.records.SB = [sb];

  // ---- invoice and exchange rate --------------------------------------------------------------
  const iv = data.invoice || {};
  const inv = { invoice_sr_no: '1' };
  put(inv, 'invoice_no', iv.number?.slice(0, 17), 'INVOICE.0.invoice_no', from('invoice.number'));
  put(inv, 'invoice_date', iv.date, 'INVOICE.0.invoice_date', from('invoice.date'));
  put(inv, 'invoice_currency', iv.currency, 'INVOICE.0.invoice_currency', from('invoice.currency'));
  put(inv, 'nature_of_contract', iv.terms, 'INVOICE.0.nature_of_contract', from('invoice.terms'));
  if (iv.terms) put(inv, 'add_freight', { FOB: 'N', CIF: 'B', CF: 'F', CI: 'I' }[iv.terms], 'INVOICE.0.add_freight', 'suggested');
  const b = data.buyer?.name ? data.buyer : c;
  const bp = data.buyer?.name ? 'buyer' : 'consignee';
  put(inv, 'buyer_name', b.name?.slice(0, 35), 'INVOICE.0.buyer_name', from(`${bp}.name`));
  packAddress(b.address || [], 35, 4).forEach((a, i) => put(inv, `buyer_address${i + 1}`, a, `INVOICE.0.buyer_address${i + 1}`, from(`${bp}.address`)));
  put(inv, 'nature_of_payment', iv.paymentNature, 'INVOICE.0.nature_of_payment', from('invoice.paymentNature'));
  put(inv, 'payment_period_days', iv.paymentDays, 'INVOICE.0.payment_period_days', from('invoice.paymentDays'));
  job.records.INVOICE = [inv];

  job.records.EXCHANGE = [];
  if (iv.currency && iv.currency !== 'INR') {
    const ex = { currency_code: iv.currency, is_standard_currency: STANDARD_CURRENCIES.has(iv.currency) ? 'Y' : 'N' };
    prov['EXCHANGE.0.is_standard_currency'] = 'suggested';
    put(ex, 'rate', data.exchangeRate, 'EXCHANGE.0.rate', from('exchangeRate', 'suggested'));
    job.records.EXCHANGE = [ex];
  }

  // ---- items ------------------------------------------------------------------------------------
  job.records.ITEM = [];
  job.extra.items = {};
  (data.items || []).forEach((it, n) => {
    const r = { invoice_sr_no: '1', item_sr_no: String(n + 1), no_of_units: '1' };
    const pp = (k) => from(`items.${n}.${k}`);
    put(r, 'ritc_code', it.hsn, `ITEM.${n}.ritc_code`, pp('hsn'));
    chunk(it.description, 40).slice(0, 3).forEach((d, i) => put(r, `description_${i + 1}`, d, `ITEM.${n}.description_${i + 1}`, pp('description')));
    put(r, 'quantity', it.quantity, `ITEM.${n}.quantity`, pp('quantity'));
    put(r, 'unit_of_measurement', it.unit, `ITEM.${n}.unit_of_measurement`, from(`items.${n}.unit`, 'suggested'));
    put(r, 'unit_price', it.unitPrice, `ITEM.${n}.unit_price`, pp('unitPrice'));
    put(r, 'unit_of_rate', it.unit, `ITEM.${n}.unit_of_rate`, from(`items.${n}.unit`, 'suggested'));
    if (it.igstAmount) {
      put(r, 'igst_payment_status', 'P', `ITEM.${n}.igst_payment_status`, 'suggested');
      put(r, 'taxable_value', it.amountInr, `ITEM.${n}.taxable_value`, pp('amountInr'));
      put(r, 'igst_amount', it.igstAmount, `ITEM.${n}.igst_amount`, pp('igstAmount'));
    }
    job.records.ITEM.push(r);
    if (data.igstRate) { job.extra.items[`1/${n + 1}`] = { igstRate: data.igstRate }; prov[`extra.items.1/${n + 1}.igstRate`] = 'invoice'; }
  });

  job.extra.names = {};
  // Known codes get the name the customs port list uses ("Jebel Ali"); otherwise the first name
  // printed wins, so a final destination sharing the discharge port's code keeps the port's
  // own name rather than the city ("DUBAI UAE").
  for (const port of [loading, s.dischargePort, s.finalDestination]) {
    if (port?.code && !job.extra.names[port.code] && (portName(port.code) || port.name)) job.extra.names[port.code] = portName(port.code) || port.name;
  }
  job.extra.invoice = {
    fileName,
    exporterAddress: caps(e.address),
    consigneeAddress: caps(c.address),
    buyer: data.buyer ? { name: String(data.buyer.name || '').toUpperCase(), address: caps(data.buyer.address) } : null,
    invoiceRate: data.exchangeRate || null,
    ifsc: e.ifsc || null,
    forexAccount: e.forexAccount || null,
    packageNumbers: s.packageNumbers || null,
    packageKind: s.packageKind || null,
    termsRaw: iv.termsRaw || null,
    totals: data.totals || {},
    notes: data.notes || [],
  };
  job.extra.provenance = prov;
  return job;
}

const blankV = (v) => v === undefined || v === null || String(v).trim() === '';
const up = (v) => String(v ?? '').trim().toUpperCase();

/**
 * Present market value suggested the way CHAs fill it: the unit price in INR
 * (unit price x exchange rate / number of units). Only blank or still-suggested values change.
 */
export function suggestDerived(job) {
  const prov = ((job.extra ||= {}).provenance ||= {});
  const cur = String(job.records.INVOICE?.[0]?.invoice_currency || '').toUpperCase();
  const ex = (job.records.EXCHANGE || []).find(e => String(e.currency_code || '').toUpperCase() === cur);
  const rate = cur === 'INR' ? '1' : ex?.rate;
  (job.records.ITEM || []).forEach((it, n) => {
    const key = `ITEM.${n}.pmv`;
    if (!blankV(it.pmv) && prov[key] !== 'suggested') return;
    const units = blankV(it.no_of_units) ? '1' : it.no_of_units;
    const pmv = !blankV(it.unit_price) && cmp(rate, 0) > 0 && cmp(units, 0) > 0 ? round(div(6, mul(6, it.unit_price, rate), units), 2) : null;
    if (pmv) { it.pmv = pmv; prov[key] = 'suggested'; } else if (prov[key] === 'suggested') { delete it.pmv; delete prov[key]; }
  });
  return job;
}

/**
 * Finish an imported job with what the forwarder has set up: the CHA licence, notified
 * exchange rates, answers remembered for this exporter, default marks and end use, and the
 * suggested PMV. `settings` = { chaLicence, rates: { USD: '95.10' }, defaultMarks, defaultEndUse }.
 */
export function prepareImportedJob(job, settings = {}, profiles = {}) {
  const prov = ((job.extra ||= {}).provenance ||= {});
  const sb = job.records.SB[0];
  if (settings.chaLicence && blankV(sb.cha_license_no)) { sb.cha_license_no = String(settings.chaLicence).toUpperCase(); prov['SB.cha_license_no'] = 'entered'; }
  const cur = String(job.records.INVOICE?.[0]?.invoice_currency || '').toUpperCase();
  const notified = settings.rates?.[cur];
  if (cur && cur !== 'INR' && !blankV(notified)) {
    const ex = job.records.EXCHANGE[0] || (job.records.EXCHANGE[0] = { currency_code: cur, is_standard_currency: STANDARD_CURRENCIES.has(cur) ? 'Y' : 'N' });
    const fromInvoice = job.extra.invoice?.invoiceRate;
    ex.rate = String(notified).trim();
    prov['EXCHANGE.0.rate'] = 'entered';
    if (fromInvoice && cmp(fromInvoice, ex.rate) !== 0) {
      job.extra.invoice.notes.push(`The invoice's INR values use ${fromInvoice} per ${cur}; the notified rate entered is ${ex.rate}. INR values on this checklist use ${ex.rate}.`);
    }
  }
  applyMemory(profiles, job);
  if (settings.defaultMarks && blankV(sb.marks_and_numbers)) { sb.marks_and_numbers = String(settings.defaultMarks).toUpperCase(); prov['SB.marks_and_numbers'] = 'entered'; }
  (job.records.ITEM || []).forEach((it, n) => {
    if (settings.defaultEndUse && blankV(it.end_use)) { it.end_use = String(settings.defaultEndUse).toUpperCase(); prov[`ITEM.${n}.end_use`] = 'entered'; }
  });
  suggestDefaults(job);
  suggestRates(job);
  return suggestDerived(job);
}

/** Marks & numbers text CHAs put on RoDTEP / RoSCTL claims. */
export const REWARD_MARKS = 'WE INTEND TO CLAIM REWARDS UNDER THE REMISSION OF DUTIES AND TAXES ON EXPORTED PRODUCTS(RoDTEP/RoSCTL)SCHEME';

/**
 * Values CHAs fill the same way on almost every export, offered as suggestions (marked for
 * confirmation) so the checklist has fewer blanks: nature of cargo from the customs station
 * (sea/ICD containerised, air packaged), scheme by HSN chapter, end use GNX200, reward claimed,
 * LUT when the invoice shows no IGST, and the RoDTEP marks text. Never overwrites a value
 * already present.
 */
export function suggestDefaults(job) {
  const prov = ((job.extra ||= {}).provenance ||= {});
  const sb = (job.records.SB ||= [{}])[0];
  const suggest = (rec, field, value, key) => { if (blankV(rec[field]) && !blankV(value)) { rec[field] = value; prov[key] = 'suggested'; } };
  const site = String(job.settings?.customHouse || sb.port_of_loading || '').toUpperCase();
  const mode = { 1: 'sea', 4: 'air', 6: 'icd' }[site.slice(-1)];
  if (mode) suggest(sb, 'nature_of_cargo', mode === 'air' ? 'P' : 'C', 'SB.nature_of_cargo');
  (job.records.ITEM || []).forEach((it, n) => {
    // RoSCTL covers apparel and made-ups (chapters 61-63), claimed with drawback as scheme 60;
    // other goods usually claim drawback (19).
    const chapter = String(it.ritc_code || '').trim().slice(0, 2);
    if (/^\d{8}$/.test(String(it.ritc_code || '').trim())) suggest(it, 'scheme_code', ['61', '62', '63'].includes(chapter) ? '60' : '19', `ITEM.${n}.scheme_code`);
    suggest(it, 'end_use', 'GNX200', `ITEM.${n}.end_use`);
    suggest(it, 'reward_item', 'Y', `ITEM.${n}.reward_item`);
    if (blankV(it.igst_amount) && blankV(it.taxable_value)) suggest(it, 'igst_payment_status', 'LUT', `ITEM.${n}.igst_payment_status`);
  });
  if ((job.records.ITEM || []).some(it => String(it.reward_item).toUpperCase() === 'Y')) suggest(sb, 'marks_and_numbers', REWARD_MARKS, 'SB.marks_and_numbers');
  return job;
}

const keyOf = (r) => `${Number(r.invoice_sr_no)}/${Number(r.item_sr_no)}`;

/**
 * Benefit rates from the official schedules (see rates.js), as suggestions for the CHA to
 * confirm: the drawback line for the item's HSN and description, its rate and per-unit cap;
 * RoSCTL for schemes 60/61/64/65; RoDTEP (Appendix 4R) when a reward is claimed on other goods.
 * A value typed in or remembered is never replaced; a suggestion is redone when what it was
 * worked out from changes (HSN, description, scheme, drawback serial).
 */
export function suggestRates(job) {
  const prov = ((job.extra ||= {}).provenance ||= {});
  const extras = (job.extra.items ||= {});
  const free = (key, value) => blankV(value) || prov[key] === 'suggested';
  const notes = [];   // redone on every run, so a note goes away once its cause does
  (job.records.ITEM || []).forEach((it, n) => {
    const k = keyOf(it);
    const x = (extras[k] ||= {});
    const xKey = (f) => `extra.items.${k}.${f}`;
    const setX = (f, v) => {
      if (!free(xKey(f), x[f])) return;
      if (blankV(v)) { if (prov[xKey(f)] === 'suggested') { delete x[f]; delete prov[xKey(f)]; } return; }
      x[f] = String(v); prov[xKey(f)] = 'suggested';
    };
    const hsn = String(it.ritc_code || '').trim();
    const scheme = String(it.scheme_code || '').trim().padStart(2, '0');
    const uqc = it.unit_of_measurement;
    const rows = (job.records.DBK ||= []);
    let dbk = rows.find(d => keyOf(d) === k);
    const serialKey = `DBK.${k}.dbk_serial_no`;
    const wantsDbk = blankV(it.scheme_code) || ['19', '60', '61', '40', '41', '43', '44', '47', '49', '71', '73', '74', '79', '80', '81'].includes(scheme);
    // Special Advance Authorisation (4.04A): its own drawback table, serials ending in D and
    // lower RoSCTL rates, which this tool does not have
    const specialAA = ['62', '63', '64', '65'].includes(scheme);
    if (specialAA) notes.push(`Item ${it.item_sr_no}: scheme ${scheme} is under Special Advance Authorisation; its drawback serial ends in D and the lower drawback and RoSCTL rates apply. Enter them from the schedule's Table and RoSCTL Schedules 3 and 4.`);

    // drawback line
    if (wantsDbk && /^\d{8}$/.test(hsn) && free(serialKey, dbk?.dbk_serial_no)) {
      const pick = suggestedDrawback(hsn, [it.description_1, it.description_2, it.description_3].join(' '));
      if (pick) {
        if (!dbk) { dbk = { invoice_sr_no: it.invoice_sr_no, item_sr_no: it.item_sr_no }; rows.push(dbk); }
        dbk.dbk_serial_no = pick.serial;
        if (blankV(dbk.dbk_quantity)) dbk.dbk_quantity = it.quantity || '';
        prov[serialKey] = 'suggested';
      } else if (dbk && prov[serialKey] === 'suggested') {
        delete dbk.dbk_serial_no; delete prov[serialKey];
      }
    }
    const entry = dbk?.dbk_serial_no && !specialAA ? drawbackEntry(String(dbk.dbk_serial_no).replace(/[A-Z]+$/i, '')) : null;
    if (entry && !entry.special) {
      setX('dbkPercent', entry.percent);
      const capFits = entry.cap && sameUnit(entry.unit, uqc);
      setX('dbkRate', capFits ? entry.cap : '');
      if (entry.cap && !capFits) notes.push(`Item ${it.item_sr_no}: the drawback cap of INR ${entry.cap} per ${entry.unit} is not applied because the quantity is in ${up(uqc) || 'another unit'}; check the drawback amount.`);
    }

    // RoSCTL (apparel and made-ups) or RoDTEP
    const rs = ROSCTL_SCHEMES.has(scheme) && entry ? rosctlFor(entry.item) : null;
    const fits = rs && sameUnit(rs.unit, uqc);
    setX('rosctlState', rs?.state); setX('rosctlStateCap', fits ? rs.stateCap : '');
    setX('rosctlCentral', rs?.central); setX('rosctlCentralCap', fits ? rs.centralCap : '');
    const chapter = hsn.slice(0, 2);
    const rd = !rs && up(it.reward_item) === 'Y' && !ROSCTL_SCHEMES.has(scheme) && !['61', '62', '63'].includes(chapter) ? rodtepFor(hsn) : null;
    if (rd?.fixed) {
      setX('rodtepPercent', ''); setX('rodtepRate', sameUnit(rd.uqc, uqc) ? rd.fixed : '');
    } else {
      setX('rodtepPercent', rd?.percent);
      setX('rodtepRate', rd?.cap && sameUnit(rd.uqc, uqc) ? rd.cap : '');
    }
  });
  job.extra.rateNotes = notes;
  return job;
}
