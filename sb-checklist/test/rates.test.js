// Rates looked up from the official schedules (src/data), checked against values verified by hand
// in the gazette copies and against a CB's own checklist for the same goods.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import * as pdfjs from 'pdfjs-dist/legacy/build/pdf.mjs';
import { readPdf } from '../src/pdftext.js';
import { extractInvoice } from '../src/extract.js';
import { invoiceToJob, prepareImportedJob, suggestRates } from '../src/invoice2job.js';
import { computeJob } from '../src/compute.js';
import { drawbackEntry, drawbackOptions, suggestedDrawback, rosctlFor, rodtepFor, sameUnit } from '../src/rates.js';
import { twoColumnInvoice, refInvoice } from './fixtures/invoices.js';

const read = async (bytes) => extractInvoice(await readPdf(pdfjs, bytes));
const pick = (o, ...k) => Object.fromEntries(k.map(x => [x, o[x]]));

test('drawback schedule (Notification 77/2023-Customs (N.T.))', () => {
  assert.deepEqual(pick(drawbackEntry('62040301'), 'serial', 'unit', 'rate', 'cap', 'percent'), { serial: '62040301B', unit: 'Piece', rate: '3.0%', cap: '48.6', percent: '3.0' });
  assert.match(drawbackEntry('62040301').text, /^Dresses\/frocks, skirts, divided skirts, trousers, full pants: Of Cotton$/);
  assert.deepEqual(pick(drawbackEntry('640402'), 'unit', 'rate', 'cap'), { unit: 'Pair', rate: '6.1%', cap: '143.8' });
  assert.equal(drawbackEntry('0101').percent, '0');            // Nil
  assert.equal(drawbackEntry('711301').special, true);          // jewellery: INR per gram, not filled in
  assert.equal(drawbackEntry('99999999'), null);
  // options: only lines of the same 4-digit heading that carry a rate
  const opts = drawbackOptions('62045290', '100% COTTON LADIES SKIRT');
  assert.ok(opts.length > 20 && opts.every(o => o.item.startsWith('6204') && o.rate));
  assert.equal(opts[0].serial, '62040301B');
});

test('a drawback line is suggested only when the goods themselves match', () => {
  assert.equal(suggestedDrawback('62044290', 'COTTON LADIES LONG DRESS').serial, '62040301B');
  assert.equal(suggestedDrawback('64041990', 'MENS SYNTHETIC SHOES').serial, '640402B');
  assert.equal(suggestedDrawback('61091000', 'COTTON KNITTED T-SHIRTS').serial, '610901B');
  assert.equal(suggestedDrawback('61034200', 'COTTON KNITTED SHORTS'), null);   // trousers or "others"? the CHA chooses
  assert.equal(suggestedDrawback('62064000', '100% Cotton Ladies Tops'), null);
});

test('RoSCTL schedules 1 and 2 and RoDTEP Appendix 4R with its later changes', () => {
  assert.deepEqual(rosctlFor('62040301'), { state: '3.60', stateCap: '37.4', central: '2.45', centralCap: '25.5', unit: 'Piece' }); // 6.05%
  const madeUps = rosctlFor('630201');
  assert.equal(Number(madeUps.state) + Number(madeUps.central), 8.2);
  assert.equal(rosctlFor('630801'), null);                       // excluded from RoSCTL
  assert.deepEqual(rodtepFor('64041990'), { percent: '1.2', cap: '', uqc: 'pa', fixed: null, nil: false });
  assert.equal(rodtepFor('62045290'), null);                     // apparel: RoSCTL, not RoDTEP
  assert.deepEqual(pick(rodtepFor('29061110'), 'percent', 'cap', 'uqc'), { percent: '1.60', cap: '26.5', uqc: 'kg' }); // added by Notification 39/2024-25
  assert.equal(rodtepFor('86090000'), null);                     // omitted w.e.f. 01.05.2026
  assert.equal(rodtepFor('86090010').percent, '1.70');           // added w.e.f. 01.05.2026
  assert.equal(rodtepFor('44011110').fixed, '400');              // INR 400 per tonne
  assert.equal(rodtepFor('21069020').nil, true);
  assert.ok(sameUnit('Piece', 'PCS') && sameUnit('Pair', 'PRS') && sameUnit('pa', 'PRS') && !sameUnit('Kg', 'PCS'));
});

test('footwear: drawback capped per pair and RoDTEP 1.2%, as the CB checklist shows them', async () => {
  const job = invoiceToJob(await read(twoColumnInvoice()), { jobNo: '1361' });
  prepareImportedJob(job, { rates: { USD: '95.25' } }, {});
  assert.equal(job.records.DBK[0].dbk_serial_no, '640402B');
  assert.deepEqual(pick(job.extra.items['1/1'], 'dbkPercent', 'dbkRate', 'rodtepPercent'), { dbkPercent: '6.1', dbkRate: '143.8', rodtepPercent: '1.2' });
  assert.equal(job.extra.provenance['extra.items.1/1.dbkRate'], 'suggested');
  const [row] = computeJob(job).items;
  assert.equal(row.dbkInr, '345120.00');      // 2400 pairs x INR 143.8 (6.1% of FOB would be more)
  assert.equal(row.dbkCapped, true);
  assert.equal(row.rodtepInr, '74752.20');    // 1.2% of FOB 62,29,350
});

test('apparel: RoSCTL in two capped parts; typed values are kept; suggestions follow changes', async () => {
  const job = invoiceToJob(await read(refInvoice()), { jobNo: '9' });
  prepareImportedJob(job, { rates: { USD: '95.10' } }, {});
  const x = job.extra.items['1/2'];  // cotton ladies trousers, 9.25 USD
  assert.deepEqual(pick(x, 'rosctlState', 'rosctlStateCap', 'rosctlCentral', 'rosctlCentralCap'), { rosctlState: '3.60', rosctlStateCap: '37.4', rosctlCentral: '2.45', rosctlCentralCap: '25.5' });
  let row = computeJob(job).items[1];
  assert.equal(row.rodtepInr, '42576.27');    // 6.05% of 7,03,740 (below the caps)
  assert.equal(row.rodtepCapped, false);
  // at 14.50 USD a piece both parts hit their caps: 800 x (37.4 + 25.5)
  job.records.ITEM[1].unit_price = '14.50';
  row = computeJob(job).items[1];
  assert.equal(row.rodtepInr, '50320.00');
  assert.equal(row.rodtepCapped, true);
  // a rate typed in stays; a suggestion is redone when the drawback line changes
  x.dbkPercent = '2.5'; job.extra.provenance['extra.items.1/2.dbkPercent'] = 'entered';
  job.records.DBK.find(d => d.item_sr_no === '2').dbk_serial_no = '62040401B';
  job.extra.provenance['DBK.1/2.dbk_serial_no'] = 'entered';
  suggestRates(job);
  assert.equal(x.dbkPercent, '2.5');
  assert.equal(x.dbkRate, '32.0');           // cap of 62040401
  assert.equal(x.rosctlStateCap, rosctlFor('62040401').stateCap);
});

test('Special Advance Authorisation schemes get no ordinary rates, only a note', async () => {
  const job = invoiceToJob(await read(refInvoice()), { jobNo: '9' });
  job.records.ITEM[1].scheme_code = '64';
  job.extra.provenance['ITEM.1.scheme_code'] = 'entered';
  prepareImportedJob(job, { rates: { USD: '95.10' } }, {});
  const x = job.extra.items['1/2'];
  assert.deepEqual([x.dbkPercent, x.rosctlState], [undefined, undefined]);
  assert.ok(job.extra.rateNotes.some(n => /Item 2: scheme 64 .*ends in D/.test(n)));
  // back to scheme 60: rates come in and the note goes
  job.records.ITEM[1].scheme_code = '60';
  suggestRates(job);
  assert.equal(job.extra.items['1/2'].rosctlState, '3.60');
  assert.ok(!job.extra.rateNotes.some(n => /scheme 64/.test(n)));
});
