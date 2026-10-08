// Values a CB checklist shows that are not themselves fields of the flat file: item and
// invoice values, FOB, INR conversions, and estimates of drawback, RoDTEP and IGST.
// ICES computes the official figures; these are for the CB and exporter to cross-check.
//
// Checklist-only inputs live in job.extra.items["<invoice sr>/<item sr>"]:
//   { igstRate, dbkPercent, dbkRate, rodtepPercent, rodtepRate,       (rates per unit are INR caps)
//     rosctlState, rosctlStateCap, rosctlCentral, rosctlCentralCap }  (RoSCTL: two parts, each capped)

import { mul, add, sub, div, round, percentOf, cmp } from './format.js';

const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const up = (v) => String(v ?? '').trim().toUpperCase();
const num = (v) => (blank(v) ? null : String(v).replace(/,/g, '').trim());

/** INR for one unit of each currency, from the EXCHANGE rows (Rate / Unit, unit defaults to 1). */
export function ratesOf(job) {
  const rates = { INR: '1' };
  for (const e of job.records?.EXCHANGE || []) {
    const cur = up(e.currency_code);
    // A rate that is missing, not a number or not positive gives no rate (and a warning later).
    if (!cur || !(cmp(num(e.rate), 0) > 0)) continue;
    const u = num(e.unit_in_rs);
    const rate = blank(u) || cmp(u, 0) === 0 ? num(e.rate) : div(8, num(e.rate), u);
    if (rate) rates[cur] = rate;
  }
  return rates;
}


const toInr = (amount, cur, rates) => (blank(amount) || !rates[up(cur)] ? null : mul(2, num(amount), rates[up(cur)]));

/** Lower of a percentage of FOB and a per-unit cap, as drawback and RoDTEP schedules work. */
function benefit(fobInr, qty, percent, perUnit) {
  // With a percentage rate the cap alone is not the benefit; without FOB it is unknown.
  if (!blank(percent) && !fobInr) return null;
  const byPct = !blank(percent) && fobInr ? percentOf(2, fobInr, num(percent)) : null;
  const byQty = !blank(perUnit) && !blank(qty) ? mul(2, num(qty), num(perUnit)) : null;
  if (byPct && byQty) return cmp(byPct, byQty) <= 0 ? byPct : byQty;
  return byPct || byQty;
}

export function computeJob(job) {
  const rates = ratesOf(job);
  const extra = job.extra?.items || {};
  const warnings = [];
  const invoices = (job.records?.INVOICE || []).map((inv) => ({ record: inv, sr: Number(inv.invoice_sr_no), items: [] }));
  const bySr = new Map(invoices.map(i => [i.sr, i]));
  const items = [];

  (job.records?.ITEM || []).forEach((it, index) => {
    const q = num(it.quantity), p = num(it.unit_price);
    const units = blank(it.no_of_units) ? '1' : num(it.no_of_units);
    let valueFc = null;
    if (q && p && cmp(units, 0) !== 0) valueFc = div(2, mul(8, q, p), units);
    const row = { record: it, index, key: `${Number(it.invoice_sr_no)}/${Number(it.item_sr_no)}`, valueFc };
    items.push(row);
    bySr.get(Number(it.invoice_sr_no))?.items.push(row);
  });

  for (const inv of invoices) {
    const r = inv.record;
    const cur = up(r.invoice_currency);
    inv.currency = cur;
    inv.rate = rates[cur] || null;
    inv.valueFc = inv.items.length ? add(2, ...inv.items.map(i => i.valueFc || '0')) : null;
    inv.valueInr = inv.valueFc && inv.rate ? mul(2, inv.valueFc, inv.rate) : null;
    if (cur && !inv.rate) warnings.push({ table: 'EXCHANGE', index: null, field: null, message: `No exchange rate entered for ${cur}; INR values on the checklist are left blank.` });

    // Deductions from invoice value to reach FOB, all in INR. "Add freight" (whether the unit
    // price includes freight/insurance) decides when it is given; else the contract terms do.
    const af = up(r.add_freight);
    const nc = up(r.nature_of_contract);
    const freightIncluded = af ? af === 'B' || af === 'F' : ['CIF', 'CF'].includes(nc);
    const insuranceIncluded = af ? af === 'B' || af === 'I' : ['CIF', 'CI'].includes(nc);
    let unknown = false; // an amount was entered that cannot be converted to INR
    const amountInr = (amtF, curF) => {
      const v = toInr(r[amtF], r[curF] || cur, rates);
      if (v === null) {
        unknown = true;
        warnings.push({ table: 'INVOICE', index: invoices.indexOf(inv), field: curF, message: `No exchange rate for ${up(r[curF] || cur) || 'this currency'}; FOB cannot be worked out.` });
      }
      return v;
    };
    const pctOrAmt = (rateF, amtF, curF, base) => (!blank(r[amtF]) ? amountInr(amtF, curF)
      : !blank(r[rateF]) && base ? percentOf(2, base, num(r[rateF])) : null);
    inv.freightInr = freightIncluded && !blank(r.freight_amount) ? amountInr('freight_amount', 'freight_currency') : null;
    inv.insuranceInr = insuranceIncluded ? pctOrAmt('insurance_rate', 'insurance_amount', 'insurance_currency', inv.valueInr) : null;
    inv.commissionInr = pctOrAmt('commission_rate', 'commission_amount', 'commission_currency', inv.valueInr);
    // "Discount on FOB (in %)": the percentage applies to the value net of freight and insurance.
    const fobBase = inv.valueInr ? sub(2, inv.valueInr, add(2, inv.freightInr, inv.insuranceInr)) : null;
    inv.discountInr = pctOrAmt('discount_rate', 'discount_amount', 'discount_currency', fobBase);
    inv.otherInr = pctOrAmt('other_deductions_rate', 'other_deductions_amount', 'other_deductions_currency', inv.valueInr);
    const deductions = [inv.freightInr, inv.insuranceInr, inv.commissionInr, inv.discountInr, inv.otherInr].filter(Boolean);
    inv.fobExact = !unknown && deductions.every(d => cmp(d, 0) === 0);
    inv.fobInr = inv.valueInr && !unknown ? sub(2, inv.valueInr, add(2, ...deductions)) : null;
    inv.fobFc = inv.fobInr && inv.rate ? div(2, inv.fobInr, inv.rate) : null;
    if (inv.fobExact && inv.valueFc && inv.rate) inv.fobFc = inv.valueFc;

    // Spread FOB over items by value; with no deductions each item is converted on its own,
    // which is how a commercial invoice states INR line values.
    let allocated = '0';
    inv.items.forEach((row, n) => {
      row.rate = inv.rate;
      row.fobExact = inv.fobExact;
      if (!row.valueFc || !inv.rate) return;
      if (inv.fobExact) row.fobInr = mul(2, row.valueFc, inv.rate);
      else if (inv.fobInr && inv.valueFc && cmp(inv.valueFc, 0) !== 0) {
        row.fobInr = n === inv.items.length - 1 ? sub(2, inv.fobInr, allocated)
          : div(2, mul(8, inv.fobInr, row.valueFc), inv.valueFc);
        allocated = add(2, allocated, row.fobInr);
      }
    });
    inv.dbkInr = null;
    inv.rodtepInr = null;
  }

  for (const row of items) {
    const x = extra[row.key] || {};
    row.igstRate = num(x.igstRate);
    const taxable = num(row.record.taxable_value) || row.fobInr;
    row.igstExpected = row.igstRate && taxable ? percentOf(2, taxable, row.igstRate) : null;
    const dbkQty = (job.records?.DBK || []).find(d => `${Number(d.invoice_sr_no)}/${Number(d.item_sr_no)}` === row.key)?.dbk_quantity;
    row.dbkInr = benefit(row.fobInr, dbkQty || row.record.quantity, x.dbkPercent, x.dbkRate);
    // what the cap changed: the % of FOB alone, to show when a per-unit cap is what applies
    row.dbkUncapped = !blank(x.dbkPercent) && row.fobInr ? percentOf(2, row.fobInr, num(x.dbkPercent)) : null;
    row.dbkCapped = Boolean(row.dbkInr && row.dbkUncapped && cmp(row.dbkInr, row.dbkUncapped) < 0);
    const q = row.record.quantity;
    if (!blank(x.rosctlState) || !blank(x.rosctlCentral)) {
      // RoSCTL: the State and the Central part each at its rate, up to its own cap, then added
      const st = benefit(row.fobInr, q, x.rosctlState, x.rosctlStateCap);
      const ce = benefit(row.fobInr, q, x.rosctlCentral, x.rosctlCentralCap);
      row.rodtepInr = st || ce ? add(2, st || '0', ce || '0') : null;
      row.rodtepUncapped = row.fobInr ? percentOf(2, row.fobInr, add(4, num(x.rosctlState) || '0', num(x.rosctlCentral) || '0')) : null;
    } else {
      row.rodtepInr = benefit(row.fobInr, q, x.rodtepPercent, x.rodtepRate);
      row.rodtepUncapped = !blank(x.rodtepPercent) && row.fobInr ? percentOf(2, row.fobInr, num(x.rodtepPercent)) : null;
    }
    row.rodtepCapped = Boolean(row.rodtepInr && row.rodtepUncapped && cmp(row.rodtepInr, row.rodtepUncapped) < 0);
  }
  for (const inv of invoices) {
    const sum = (k) => (inv.items.some(i => i[k]) ? add(2, ...inv.items.map(i => i[k] || '0')) : null);
    inv.dbkInr = sum('dbkInr');
    inv.rodtepInr = sum('rodtepInr');
    inv.igstInr = inv.items.some(i => !blank(i.record.igst_amount)) ? add(2, ...inv.items.map(i => num(i.record.igst_amount) || '0')) : null;
  }

  const total = (k) => (invoices.some(i => i[k]) ? add(2, ...invoices.map(i => i[k] || '0')) : null);
  return {
    rates, invoices, items, warnings,
    totals: { fobInr: total('fobInr'), valueInr: total('valueInr'), dbkInr: total('dbkInr'), rodtepInr: total('rodtepInr'), igstInr: total('igstInr') },
  };
}
