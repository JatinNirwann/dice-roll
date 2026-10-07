import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  normalizeJob, emptyJob, renumber, removeInvoice, removeItem, addInvoice, addItem, syncExchange,
  addStandardSwRows, invoiceAsDocument, fillIgstFromFob, nextJobFrom,
} from '../src/job.js';
import { computeJob } from '../src/compute.js';
import { renderChecklist, crc32 } from '../src/checklist.js';
import { validate } from '../src/validate.js';
import { TABLES } from '../src/spec/cache01.js';

const sample = () => normalizeJob(readFileSync(new URL('../examples/sample-job.json', import.meta.url), 'utf8'));

test('computed checklist figures match a CB checklist for the same numbers', () => {
  const c = computeJob(sample());
  const [inv] = c.invoices;
  assert.equal(inv.valueFc, '65400.00');
  assert.equal(inv.fobInr, '6229350.00');
  assert.equal(inv.dbkInr, '345120.00');     // 2400 PRS x 143.8
  assert.equal(inv.rodtepInr, '74752.20');   // 1.2% of FOB
  assert.equal(c.items[0].igstExpected, '1121283.00');
});

test('FOB deducts freight and insurance included in the price, spread over items', () => {
  const job = sample();
  Object.assign(job.records.INVOICE[0], { nature_of_contract: 'CIF', add_freight: 'B', freight_currency: 'USD', freight_amount: '400', insurance_currency: 'USD', insurance_amount: '100' });
  job.records.ITEM.push({ ...job.records.ITEM[0], item_sr_no: '2', quantity: '1000' });
  const c = computeJob(job);
  const inv = c.invoices[0];
  assert.equal(inv.valueFc, '92650.00');
  assert.equal(inv.fobInr, '8777287.50'); // (92650 - 500) x 95.25
  assert.equal(inv.fobExact, false);
  assert.equal(c.items.reduce((a, i) => a + Number(i.fobInr), 0).toFixed(2), '8777287.50');
});

test('drawback takes the lower of percentage and per-unit cap', () => {
  const job = sample();
  job.extra.items['1/1'] = { dbkPercent: '10', dbkRate: '143.8' };
  assert.equal(computeJob(job).items[0].dbkInr, '345120.00'); // 10% = 622935 > cap 345120
});

test('exchange unit divides the rate (JPY per 100)', () => {
  const job = sample();
  Object.assign(job.records.EXCHANGE[0], { unit_in_rs: '100', rate: '9525' });
  assert.equal(computeJob(job).rates.USD, '95.25000000');
});

test('removing an invoice renumbers invoices, items and children', () => {
  const job = sample();
  addInvoice(job);
  const second = job.records.ITEM.find(i => i.invoice_sr_no === '2');
  Object.assign(second, { ritc_code: '64041990', quantity: '5' });
  job.records.DBK.push({ invoice_sr_no: '2', item_sr_no: '1', dbk_serial_no: 'SECOND' });
  removeInvoice(job, 1);
  assert.equal(job.records.INVOICE.length, 1);
  assert.equal(job.records.INVOICE[0].invoice_sr_no, '1');
  assert.deepEqual(job.records.ITEM.map(i => `${i.invoice_sr_no}/${i.item_sr_no}`), ['1/1']);
  assert.equal(job.records.ITEM[0].quantity, '5');
  assert.deepEqual(job.records.DBK.map(d => `${d.invoice_sr_no}/${d.item_sr_no}:${d.dbk_serial_no}`), ['1/1:SECOND']);
  assert.ok(!job.records.SW_INFO_TYPE.length);
});

test('removing an item renumbers the rest and moves extras', () => {
  const job = sample();
  addItem(job, 1);
  job.extra.items['1/2'] = { igstRate: '12' };
  job.records.SW_INFO_TYPE.push({ invoice_sr_no: '1', item_sr_no: '2', info_type: 'CHR', info_qualifier: 'SQC' });
  removeItem(job, 1, 1);
  assert.deepEqual(job.records.ITEM.map(i => i.item_sr_no), ['1']);
  assert.deepEqual(job.extra.items, { '1/1': { igstRate: '12' } });
  assert.equal(job.records.SW_INFO_TYPE.length, 1);
  assert.equal(job.records.SW_INFO_TYPE[0].item_sr_no, '1');
});

test('renumber keeps links when serials have gaps', () => {
  const job = sample();
  job.records.INVOICE[0].invoice_sr_no = '5';
  for (const t of ['ITEM', 'DBK', 'SW_INFO_TYPE', 'SUPPORTINGDOCS']) for (const r of job.records[t]) r.invoice_sr_no = '5';
  renumber(job);
  assert.deepEqual(validate(job), []);
});

test('exchange rows follow the currencies used and keep typed rates', () => {
  const job = sample();
  job.records.INVOICE[0].freight_currency = 'EUR';
  syncExchange(job);
  assert.deepEqual(job.records.EXCHANGE.map(e => e.currency_code), ['USD', 'EUR']);
  job.records.INVOICE[0].freight_currency = '';
  syncExchange(job);
  assert.deepEqual(job.records.EXCHANGE.map(e => e.currency_code), ['USD']);
});

test('standard Single Window rows are added once, from item data', () => {
  const job = sample();
  job.records.SW_INFO_TYPE = [];
  assert.equal(addStandardSwRows(job, 1, 1), 6);
  assert.equal(addStandardSwRows(job, 1, 1), 0);
  const sqc = job.records.SW_INFO_TYPE.find(r => r.info_qualifier === 'SQC');
  assert.deepEqual([sqc.info_msr, sqc.info_uqc], ['2400', 'PRS']);
  assert.equal(job.records.SW_INFO_TYPE.find(r => r.info_qualifier === 'STO').info_code, '07');
  assert.equal(job.records.SW_INFO_TYPE.find(r => r.info_qualifier === 'RDT').info_code, 'RODTEPY');
});

test('invoice as document is pre-filled from invoice, exporter and consignee', () => {
  const job = sample();
  const d = invoiceAsDocument(job, 1);
  assert.equal(d.document_reference_no, 'DF/101/26-27');
  assert.equal(d.document_issue_date, '2026-09-30');
  assert.equal(d.document_issue_party_name, 'DEMO FOOTWEAR EXPORTS');
  assert.equal(d.document_beneficiary_party_name, 'EXAMPLE TRADING SDN BHD');
});

test('fill taxable value and IGST from FOB', () => {
  const job = sample();
  job.records.ITEM[0].quantity = '2562';
  assert.equal(fillIgstFromFob(job, 1, 1), true);
  assert.equal(job.records.ITEM[0].taxable_value, '6649831.13'); // 69814.50 x 95.25 = 6649831.125
  assert.equal(job.records.ITEM[0].igst_amount, '1196969.60');
});

test('next job keeps the exporter and clears per-shipment fields', () => {
  const next = nextJobFrom(sample(), new Date(2026, 9, 8));
  assert.equal(next.settings.jobNo, '102');
  assert.equal(next.settings.jobDate, '2026-10-08');
  assert.equal(next.records.SB[0].iec, 'PQRSX6789K');
  assert.equal(next.records.INVOICE[0].invoice_no, undefined);
  assert.equal(next.records.ITEM[0].quantity, undefined);
  assert.equal(next.records.ITEM[0].ritc_code, '64041990');
  assert.equal(next.records.SUPPORTINGDOCS[0].image_reference_number, undefined);
  assert.equal(next.records.CONTAINER, undefined);
});

test('normalizeJob rejects other files and drops unknown tables', () => {
  assert.throws(() => normalizeJob('{"hello":1}'), /not an sb-checklist job/);
  const j = normalizeJob({ records: { SB: [], BOGUS: [1] } });
  assert.deepEqual(Object.keys(j.records), ['SB']);
  assert.equal(emptyJob().records.INVOICE.length, 1);
});

test('checklist escapes user text and carries the file checksum', () => {
  const job = sample();
  job.records.SB[0].consignee_name = '<script>alert(1)</script>';
  const html = renderChecklist(job, { now: new Date(2026, 9, 7, 11, 55) });
  assert.ok(!html.includes('<script>alert(1)'));
  assert.ok(html.includes('&lt;script&gt;'));
  assert.match(html, /CRC-32 <b class="mono">[0-9A-F]{8}<\/b>/);
  assert.equal(crc32('123456789'), 'CBF43926');
});

test('spec module: 32 parts, contiguous fields, every link resolvable', () => {
  assert.equal(TABLES.length, 32);
  for (const t of TABLES) {
    t.fields.forEach((f, i) => assert.equal(f.sr, i + 1, `${t.tag} field order`));
    if (t.level === 'item') assert.ok(t.fields.some(f => f.role === 'itemSr') && t.fields.some(f => f.role === 'invSr'), t.tag);
  }
  const ids = (tag) => TABLES.find(t => t.tag === tag).fields.map(f => f.id);
  // field ids the code relies on
  for (const [tag, f] of [['SB', 'iec'], ['SB', 'gstn_id'], ['SB', 'nature_of_cargo'], ['INVOICE', 'invoice_no'], ['INVOICE', 'add_freight'],
    ['EXCHANGE', 'rate'], ['EXCHANGE', 'unit_in_rs'], ['ITEM', 'taxable_value'], ['ITEM', 'reward_item'], ['DBK', 'dbk_serial_no'],
    ['SW_INFO_TYPE', 'info_qualifier'], ['STATEMENT', 'statement_code'], ['SUPPORTINGDOCS', 'image_reference_number'],
    ['SUPPORTINGDOCS', 'icegate_id'], ['SUPPORTINGDOCS', 'document_issue_party_name'], ['SUPPORTINGDOCS', 'document_beneficiary_party_name'],
    ['CONTAINER', 'container_no'], ['STUFF', 'sample_accompanied']]) {
    assert.ok(ids(tag).includes(f), `${tag}.${f}`);
  }
});

test('every segment of a fresh SB can be edited somewhere in the app', async () => {
  const { ITEM_CHILD_TABLES, SB_CHILD_TABLES } = await import('../app/layout.js');
  const onScreen = new Set(['SB', 'INVOICE', 'EXCHANGE', 'ITEM', 'SUPPORTINGDOCS', ...ITEM_CHILD_TABLES, ...SB_CHILD_TABLES.map(t => t.tag)]);
  const fresh = TABLES.filter(t => t.fresh).map(t => t.tag);
  assert.deepEqual(fresh.filter(t => !onScreen.has(t)), []);
  assert.equal(fresh.length, 27);
});

test('review fixes: add_freight decides deductions; unknown currency and zero rate', () => {
  const job = sample();
  Object.assign(job.records.INVOICE[0], { nature_of_contract: 'CIF', add_freight: 'N', freight_currency: 'USD', freight_amount: '400', insurance_currency: 'USD', insurance_amount: '100' });
  assert.equal(computeJob(job).invoices[0].fobInr, '6229350.00');
  job.records.INVOICE[0].add_freight = 'B';
  job.records.INVOICE[0].freight_currency = 'EUR';
  const c = computeJob(job);
  assert.equal(c.invoices[0].fobInr, null);
  assert.ok(c.warnings.some(w => /No exchange rate for EUR/.test(w.message)));
  const z = sample();
  z.records.EXCHANGE[0].rate = '0';
  assert.equal(computeJob(z).invoices[0].valueInr, null);
});

test('review fixes: percentOf rounds once; benefit without FOB', async () => {
  const { percentOf, cmp } = await import('../src/format.js');
  assert.equal(percentOf(2, '100.05', '0.5'), '0.50'); // 0.50025
  assert.equal(percentOf(2, '6867858.38', '18'), '1236214.51');
  assert.equal(cmp('abc', 1), null);
  const job = sample();
  job.records.EXCHANGE = [];
  job.extra.items['1/1'] = { rodtepPercent: '1.2', rodtepRate: '5' };
  assert.equal(computeJob(job).items[0].rodtepInr, null);
});
