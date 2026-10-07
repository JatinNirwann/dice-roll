// What a checklist built from an invoice asks of the CHA: the values still to fill in, the
// values worked out from the invoice to confirm, and the checks to look at. checklistModel()
// is used by the app's counts and by the notes page of the checklist PDF (checklist-cha.js).

import { computeJob } from './compute.js';
import { validate } from './validate.js';
import { inr, cmp, sub } from './format.js';
import { checklistFields } from './choices.js';

const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const money = (v) => (blank(v) ? '' : inr(v));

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
  return { toConfirm: checklistFields(job), checks: checksOf(job, computeJob(job)) };
}
