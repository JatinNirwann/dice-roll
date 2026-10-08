// Invoice reading, tested on fictional invoices drawn with jsPDF (test/fixtures/invoices.js).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { jsPDF } from 'jspdf';
import * as pdfjs from 'pdfjs-dist/legacy/build/pdf.mjs';
import { readPdf } from '../src/pdftext.js';
import { extractInvoice, parseInvoiceDate } from '../src/extract.js';
import { invoiceToJob, chunk } from '../src/invoice2job.js';
import { checklistModel } from '../src/checklist-pdf.js';
import { renderChaChecklistPdf } from '../src/checklist-cha.js';
import { computeJob } from '../src/compute.js';
import { validate } from '../src/validate.js';
import { GSTIN, twoColumnInvoice, tableInvoice, refInvoice } from './fixtures/invoices.js';
import { countryCode, portCode, uqcOf } from '../src/lookups.js';

const read = async (bytes) => extractInvoice(await readPdf(pdfjs, bytes));

test('two-column invoice: parties, identifiers and codes', async () => {
  const x = await read(twoColumnInvoice());
  assert.equal(x.exporter.name, 'DEMO FOOTWEAR EXPORTS');
  assert.equal(x.exporter.iec, 'PQRSX6789K');
  assert.equal(x.exporter.gstin, GSTIN);
  assert.equal(x.exporter.adCode, '0000001');
  assert.equal(x.exporter.pin, '110020');
  assert.equal(x.consignee.name, 'EXAMPLE TRADING SDN BHD');
  assert.equal(x.consignee.country, 'MY'); // printed as MALASIYA
  assert.equal(x.buyer.name, 'SAMPLE WHOLESALE TRADING LLC');
  assert.ok(!x.buyer.address.some(a => /PHONE/.test(a)));
  assert.equal(x.invoice.number, 'DF/101/26-27');
  assert.equal(x.invoice.date, '2026-09-30');
  assert.equal(x.invoice.currency, 'USD');
  assert.equal(x.invoice.terms, 'FOB');
  assert.equal(x.invoice.paymentNature, 'DA');
  assert.equal(x.invoice.paymentDays, '120');
  assert.equal(x.shipment.loadingPort.name, 'TUGHLAQABAD');
  assert.equal(x.shipment.loadingPort.code, 'INTKD6');
  assert.equal(x.shipment.dischargePort.code, 'MYPKG');
  assert.equal(x.shipment.countryOfFinalDestination, 'MY');
  assert.equal(x.provenance['shipment.loadingPort.code'], 'suggested');
});

test('two-column invoice: packages, weights, item, totals and implied rate', async () => {
  const x = await read(twoColumnInvoice());
  assert.deepEqual([x.shipment.packages, x.shipment.packageKind, x.shipment.packageNumbers], ['60', 'BOX', '125 TO 184']);
  assert.deepEqual([x.shipment.netWeight, x.shipment.grossWeight, x.shipment.weightUnit], ['1767.00', '1829.00', 'KGS']);
  assert.equal(x.items.length, 1);
  assert.deepEqual(x.items[0], {
    description: 'MENS SYNTHETIC SHOES', hsn: '64041990', quantity: '2400', unitWord: 'PAIR', unit: 'PRS',
    unitPrice: '27.25', amount: '65400.00', amountInr: '6229350.00', igstAmount: '1121283.00',
  });
  assert.deepEqual(x.totals, { amount: '65400.00', amountInr: '6229350.00', igstAmount: '1121283.00' });
  assert.equal(x.igstRate, '18');
  assert.equal(x.exchangeRate, '95.25');
  assert.equal(x.provenance.exchangeRate, 'suggested');
});

test('table invoice: other labels, CFR and L/C, two items, euro', async () => {
  const x = await read(tableInvoice());
  assert.equal(x.invoice.number, 'EXP-2026-0042');
  assert.equal(x.invoice.date, '2026-09-15');
  assert.equal(x.invoice.currency, 'EUR');
  assert.equal(x.invoice.terms, 'CF');
  assert.equal(x.invoice.termsRaw, 'CFR');
  assert.equal(x.provenance['invoice.terms'], 'suggested');
  assert.equal(x.invoice.paymentNature, 'LC');
  assert.equal(x.invoice.paymentDays, '60');
  assert.equal(x.exporter.name, 'SAMPLE TEXTILES PRIVATE LIMITED');
  assert.equal(x.exporter.iec, 'ABCDE1234F');
  assert.equal(x.exporter.adCode, '6390005');
  assert.equal(x.exporter.state, 'TAMIL NADU');
  assert.equal(x.consignee.name, 'MUSTER HANDEL GMBH');
  assert.equal(x.consignee.country, 'DE');
  assert.equal(x.shipment.loadingPort.code, 'INNSA1');
  assert.equal(x.shipment.dischargePort.code, 'DEHAM');
  assert.deepEqual(x.items.map(i => [i.description, i.hsn, i.quantity, i.unit, i.unitPrice, i.amount]), [
    ['COTTON KNITTED T-SHIRTS', '61091000', '1200', 'PCS', '3.50', '4200.00'],
    ['COTTON KNITTED SHORTS', '61034200', '800', 'PCS', '4.25', '3400.00'],
  ]);
  assert.equal(x.totals.amount, '7600.00');
  assert.deepEqual([x.shipment.packages, x.shipment.netWeight, x.shipment.grossWeight], ['25', '520.5', '586']);
  assert.equal(x.exchangeRate, null); // no INR total on this invoice
});

test('reference-style invoice: IEC beside the invoice no., packet count, destination port', async () => {
  const x = await read(refInvoice());
  assert.equal(x.invoice.number, 'SAH-007/2026-27');
  assert.equal(x.invoice.date, '2026-09-29');
  assert.equal(x.exporter.iec, '0500000001');
  assert.equal(x.exporter.name, 'SAMPLE APPAREL HOUSE');
  assert.equal(x.buyer.name, 'Sample Wholesalers L.L.C');
  assert.ok(!x.buyer.address.some(a => /Mob/.test(a)));
  assert.equal(x.consignee.country, 'AE');
  assert.deepEqual([x.shipment.packages, x.shipment.packageKind, x.shipment.packageNumbers], ['40', 'PKT', '1 TO 40']);
  assert.deepEqual([x.shipment.loadingPort.code, x.shipment.dischargePort.code, x.shipment.finalDestination.code], ['INTKD6', 'AEJEA', 'AEJEA']);
  assert.deepEqual(x.items.map(i => [i.description, i.hsn, i.quantity, i.unit, i.unitPrice, i.amount]), [
    ['100% Cotton Ladies Tops', '62064000', '1200', 'PCS', '6.50', '7800.00'],
    ['COTTON LADIES TROUSERS', '62046200', '800', 'PCS', '9.25', '7400.00'],
  ]);
  assert.equal(x.totals.amount, '15200.00');
  assert.deepEqual([x.shipment.grossWeight, x.shipment.netWeight], ['612.40', '598.10']);
  assert.equal(x.exchangeRate, null);
});

test('invoice to job: fields, provenance and computed values', async () => {
  const job = invoiceToJob(await read(twoColumnInvoice()), { jobNo: '101', fileName: 'inv.pdf', today: new Date(2026, 9, 7) });
  const sb = job.records.SB[0];
  assert.equal(job.settings.customHouse, 'INTKD6');
  assert.equal(sb.iec, 'PQRSX6789K');
  assert.equal(sb.state_of_origin, '07');
  assert.equal(job.records.INVOICE[0].add_freight, 'N');
  assert.equal(job.records.EXCHANGE[0].rate, '95.25');
  assert.equal(job.records.ITEM[0].taxable_value, '6229350.00');
  assert.equal(job.extra.provenance['SB.iec'], 'invoice');
  assert.equal(job.extra.provenance['SB.port_of_loading'], 'suggested');
  assert.equal(computeJob(job).invoices[0].fobInr, '6229350.00');
  const m = checklistModel(job);
  const fill = m.toConfirm.filter(r => r.status === 'fill').map(r => r.label);
  assert.ok(fill.includes('Merchant/Manufacturer R/F'));
  assert.ok(fill.includes('Item 1: Scheme'));
  assert.ok(fill.includes('IRN No'));
  assert.ok(m.toConfirm.some(r => r.label === 'Port of Loading' && r.status === 'confirm' && r.value === 'TUGHLAKABAD (INTKD6)'));
  // only fields printed on the checklist are asked about
  assert.ok(!m.toConfirm.some(r => /Exporter type|Customs station|Consignee country/.test(r.label)));
  // GSTIN, IEC and dates from the invoice pass the format checks
  assert.ok(!validate(job).some(i => ['iec', 'gstn_id', 'invoice_date'].includes(i.field)));
});

test('checklist PDF renders and carries the key values', async () => {
  const job = invoiceToJob(await read(twoColumnInvoice()), { jobNo: '101', cbName: 'DEMO FORWARDERS', fileName: 'inv.pdf' });
  const doc = renderChaChecklistPdf(jsPDF, job, { now: new Date(2026, 9, 7, 12, 0) });
  const bytes = new Uint8Array(doc.output('arraybuffer'));
  const back = await readPdf(pdfjs, bytes);
  assert.ok(back.numPages >= 2);
  for (const s of ['CHECK LIST FOR SHIPPING BILL', 'DEMO FORWARDERS', 'DF/101/26-27', '6229350.00', 'TO FILL OR CONFIRM ON THIS CHECKLIST', 'PQRSX6789K']) {
    assert.ok(back.text.includes(s), `missing ${s}`);
  }
});

test('helpers: dates, chunks, lookups', () => {
  assert.equal(parseInvoiceDate('30/9/2026'), '2026-09-30');
  assert.equal(parseInvoiceDate('15-Sep-2026'), '2026-09-15');
  assert.equal(parseInvoiceDate('1st October 2026'), '2026-10-01');
  assert.equal(parseInvoiceDate('31/02/2026'), null);
  assert.deepEqual(chunk('SAMPLE GOODS GENERAL WHOLESALE TRADING', 20), ['SAMPLE GOODS GENERAL', 'WHOLESALE TRADING']);
  assert.equal(countryCode('U.A.E.'), 'AE');
  assert.equal(countryCode('MALASIYA.'), 'MY');
  assert.equal(portCode('PORT KLANG, MALASIYA'), 'MYPKG');
  assert.equal(portCode('ICD TUGHLAKABAD'), 'INTKD6');
  assert.equal(uqcOf('Pairs'), 'PRS');
  assert.equal(uqcOf('cartons'), 'CTN');
});

test('notified rate, PMV and totals match the CHA practice (unit price x rate)', async () => {
  const { prepareImportedJob } = await import('../src/invoice2job.js');
  const job = invoiceToJob(await read(refInvoice()), { jobNo: '9' });
  prepareImportedJob(job, { rates: { USD: '95.10' } }, {});
  assert.equal(job.records.EXCHANGE[0].rate, '95.10');
  assert.equal(job.extra.provenance['EXCHANGE.0.rate'], 'entered');
  assert.deepEqual(job.records.ITEM.map(i => i.pmv), ['618.15', '879.68']); // 6.50 and 9.25 x 95.10
  assert.equal(job.extra.provenance['ITEM.0.pmv'], 'suggested');
  const c = computeJob(job);
  assert.deepEqual(c.items.map(i => i.fobInr), ['741780.00', '703740.00']);
  assert.equal(c.totals.fobInr, '1445520.00');
});

test('answers given for an exporter are remembered for the next invoice', async () => {
  const { prepareImportedJob } = await import('../src/invoice2job.js');
  const { learn } = await import('../src/memory.js');
  const first = invoiceToJob(await read(refInvoice()), { jobNo: '9' });
  const prov = first.extra.provenance;
  Object.assign(first.records.SB[0], { ad_code: '0000001', exporter_class: 'F', nature_of_cargo: 'C' });
  Object.assign(first.records.INVOICE[0], { nature_of_payment: 'DA', payment_period_days: '180' });
  first.extra.districtOfOrigin = '81';
  for (const k of ['SB.ad_code', 'SB.exporter_class', 'SB.nature_of_cargo', 'INVOICE.0.nature_of_payment', 'INVOICE.0.payment_period_days', 'extra.districtOfOrigin']) prov[k] = 'entered';
  Object.assign(first.records.ITEM[0], { scheme_code: '60', end_use: 'GNX200', igst_payment_status: 'LUT' });
  for (const f of ['scheme_code', 'end_use', 'igst_payment_status']) prov[`ITEM.0.${f}`] = 'entered';
  first.records.DBK = [{ invoice_sr_no: '1', item_sr_no: '1', dbk_serial_no: '62040301B' }];
  prov['DBK.1/1.dbk_serial_no'] = 'entered';
  first.extra.items['1/1'] = { dbkPercent: '3', rodtepPercent: '6.05' };
  prov['extra.items.1/1.dbkPercent'] = 'entered';
  prov['extra.items.1/1.rodtepPercent'] = 'entered';
  const profiles = learn({}, first);
  assert.equal(profiles['0500000001'].exporter['SB.exporter_class'], 'F');
  assert.equal(profiles['0500000001'].hsn['62064000']['DBK.dbk_serial_no'], '62040301B');

  const next = invoiceToJob(await read(refInvoice()), { jobNo: '10' });
  prepareImportedJob(next, { rates: { USD: '95.10' } }, profiles);
  const sb = next.records.SB[0];
  assert.deepEqual([sb.ad_code, sb.exporter_class, sb.nature_of_cargo, next.extra.districtOfOrigin], ['0000001', 'F', 'C', '81']);
  assert.deepEqual([next.records.INVOICE[0].nature_of_payment, next.records.INVOICE[0].payment_period_days], ['DA', '180']);
  const it = next.records.ITEM[0];
  assert.deepEqual([it.scheme_code, it.end_use, it.igst_payment_status], ['60', 'GNX200', 'LUT']);
  assert.equal(next.records.DBK[0].dbk_serial_no, '62040301B');
  assert.equal(next.extra.items['1/1'].dbkPercent, '3');
  assert.equal(next.extra.provenance['SB.exporter_class'], 'remembered');
  // a different HSN is not filled from memory, only suggested from its chapter (62: RoSCTL)
  assert.equal(next.extra.provenance['ITEM.1.scheme_code'], 'suggested');
  // its drawback line comes from the schedule instead, as a suggestion
  assert.equal(next.extra.provenance['DBK.1/2.dbk_serial_no'], 'suggested');
  // remembered answers no longer appear in the CHA's to-fill list
  const rows = checklistModel(next).toConfirm;
  const fill = rows.filter(r => r.status === 'fill').map(r => r.label);
  assert.ok(!fill.includes('Merchant/Manufacturer R/F'));
  assert.ok(rows.some(r => r.label === 'Item 2: DrawBack (serial no.)' && r.status === 'confirm' && r.value === '62040301B' && r.options.some(o => o.code === '62040301B' && /Dresses\/frocks, skirts.*3\.0%, max INR 48\.6 per piece/.test(o.meaning))));
  assert.ok(rows.some(r => r.label === 'Item 2: Scheme' && r.status === 'confirm' && r.value === '60'));
});

test('to-fill table groups the same question across items', async () => {
  const job = invoiceToJob(await read(refInvoice()), { jobNo: '9' });
  const labels = checklistModel(job).toConfirm.map(r => r.label);
  assert.ok(labels.includes('All items: Scheme'));
  assert.ok(!labels.some(l => /^Item 1: Scheme/.test(l)));
  assert.ok(labels.includes('DOO (district of origin)'));
});
