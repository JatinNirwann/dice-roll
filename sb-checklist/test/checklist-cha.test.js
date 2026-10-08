// The checklist laid out like a CB's own Shipping Bill checklist, and the defaults that fill it.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { jsPDF } from 'jspdf';
import * as pdfjs from 'pdfjs-dist/legacy/build/pdf.mjs';
import { readPdf } from '../src/pdftext.js';
import { extractInvoice } from '../src/extract.js';
import { invoiceToJob, prepareImportedJob, suggestDefaults, REWARD_MARKS } from '../src/invoice2job.js';
import { chaChecklistModel, renderChaChecklistPdf, singleWindowRows } from '../src/checklist-cha.js';
import { portName } from '../src/lookups.js';
import { twoColumnInvoice, refInvoice } from './fixtures/invoices.js';

const read = async (bytes) => extractInvoice(await readPdf(pdfjs, bytes));
const NOW = new Date(2026, 8, 30, 11, 12, 40);

/** The reference invoice as a CHA would finish it: rate, AD code, class, payment, drawback. */
async function finishedRefJob() {
  const job = invoiceToJob(await read(refInvoice()), { jobNo: '1325', jobDate: '2026-09-30', cbName: 'DEMO CUSTOMS BROKERS', fileName: 'ref.pdf' });
  prepareImportedJob(job, { chaLicence: 'ABCDE1234FCH001', rates: { USD: '95.10' } }, {});
  Object.assign(job.records.SB[0], { ad_code: '0000001', exporter_class: 'F' });
  Object.assign(job.records.INVOICE[0], { nature_of_payment: 'DA', payment_period_days: '180' });
  job.extra.districtOfOrigin = '81';
  job.records.DBK = job.records.ITEM.map(it => ({ invoice_sr_no: '1', item_sr_no: it.item_sr_no, dbk_serial_no: '62040301B', dbk_quantity: it.quantity }));
  job.records.ITEM.forEach((it, n) => { job.extra.items[`1/${n + 1}`] = { dbkPercent: '3', rodtepPercent: '6.05' }; });
  return job;
}

test('defaults CHAs use are suggested, never overwriting a value', async () => {
  const job = invoiceToJob(await read(refInvoice()), { jobNo: '9' });
  job.records.ITEM[1].end_use = 'GNX100';
  suggestDefaults(job);
  const sb = job.records.SB[0];
  const prov = job.extra.provenance;
  assert.equal(sb.nature_of_cargo, 'C'); // ICD Tughlakabad: containerised
  assert.deepEqual(job.records.ITEM.map(i => [i.scheme_code, i.end_use, i.reward_item, i.igst_payment_status]),
    [['60', 'GNX200', 'Y', 'LUT'], ['60', 'GNX100', 'Y', 'LUT']]); // chapter 62 apparel: drawback and RoSCTL
  assert.equal(sb.marks_and_numbers, REWARD_MARKS);
  assert.equal(prov['ITEM.0.scheme_code'], 'suggested');
  assert.equal(prov['ITEM.1.end_use'], undefined);

  const shoes = invoiceToJob(await read(twoColumnInvoice()), { jobNo: '10' });
  shoes.settings.customHouse = 'INDEL4';
  suggestDefaults(shoes);
  assert.equal(shoes.records.SB[0].nature_of_cargo, 'P'); // air: packaged
  assert.equal(shoes.records.ITEM[0].scheme_code, '19'); // footwear: drawback
  assert.equal(shoes.records.ITEM[0].igst_payment_status, 'P'); // the invoice shows IGST
});

test('port names as the customs port list spells them', () => {
  assert.equal(portName('INTKD6'), 'TUGHLAKABAD');
  assert.equal(portName('aejea'), 'Jebel Ali');
  assert.equal(portName('MYPKG'), 'Port Kelang');
  assert.equal(portName('XXXXX'), null);
});

test('checklist model: values in the CHA checklist formats', async () => {
  const m = chaChecklistModel(await finishedRefJob(), { now: NOW });
  assert.deepEqual(m.header, { cbName: 'DEMO CUSTOMS BROKERS', cbCode: 'ABCDE1234FCH001', jobNo: '1,325/2026', printDate: '30/09/2026', printTime: '11:12:40AM', fileName: 'ref.pdf' });
  assert.equal(m.shipment.portOfLoading, 'TUGHLAKABAD');
  assert.equal(m.shipment.state, 'DELHI');
  assert.deepEqual([m.shipment.portOfDest, m.shipment.portOfDestCode, m.shipment.countryOfDest], ['Jebel Ali', 'AEJEA', 'UNITED ARAB EMIRATES']);
  assert.deepEqual([m.shipment.totalPackages, m.shipment.loosePackets, m.shipment.containers, m.shipment.grossWeight, m.shipment.netWeight], ['40', '0', '0', '612.4000', '598.1000']);
  assert.deepEqual([m.invoice.no, m.invoice.date, m.invoice.value, m.invoice.fobInr, m.invoice.rate], ['SAH-007/2026-27', '29/9/2026', '15200.00', '1445520.00', '95.10']);
  assert.equal(m.invoice.dbk, '43365.60'); // 3% of FOB
  assert.equal(m.invoice.rosctl, '87453.96'); // 6.05% of FOB
  assert.deepEqual(m.invoice.charges.map(c => c.amount), ['0.00', '0.00', '0.00', '0.00', '0.00', '0.00']);
  const [one] = m.items;
  assert.deepEqual([one.sl, one.ritc, one.scheme, one.schemeName, one.reward], ['1', '62064000', '60', 'DBK AND ROSCTL', 'Y']);
  assert.deepEqual([one.quantity, one.unit, one.price, one.per, one.fobInr, one.amount, one.pmv, one.rosl], ['1200.0000', 'PCS', '6.50000', '1', '741780.00', '7800.00', '618.15', '62040301']);
  assert.deepEqual([one.endUse, one.igstStatus, one.igstAmount, one.taxable], ['GNX200', 'LUT', '0.00', '0.00']);
  assert.deepEqual(one.drawback, { serial: '62040301B', rate: '3', quantity: '1200.0000', amount: '22253.40' });
  // no supporting document until one is uploaded: the IRN is asked for instead
  assert.deepEqual(m.supporting, []);
  assert.ok(m.fields.some(r => r.label === 'IRN No' && r.status === 'fill'));
});

test('Single Window rows: the usual rows per item, RoDTEP only outside scheme 60', async () => {
  const job = await finishedRefJob();
  const sw = chaChecklistModel(job, { now: NOW }).singleWindow;
  assert.equal(sw.generated, true);
  assert.deepEqual(sw.rows.filter(r => r.temNo === '1').map(r => [r.type, r.qualifier, r.code, r.msr, r.uqc]), [
    ['ORC', 'STO', '07', '', ''], ['ORC', 'DOO', '81', '', ''], ['ORC', 'EPT', 'NCPTI', '', ''],
    ['DTY', 'GCESS', '', '0.00', 'INR'], ['CHR', 'SQC', '', '1,200.00', 'NOS'],
  ]);
  job.records.ITEM[0].scheme_code = '19';
  job.records.ITEM[0].unit_of_measurement = 'PRS';
  const rdt = singleWindowRows(job).rows.find(r => r.info_qualifier === 'RDT');
  assert.deepEqual([rdt.item_sr_no, rdt.info_code, rdt.info_msr, rdt.info_uqc], ['1', 'RODTEPY', '1200', 'PRS']);
  // rows already in the job are shown as they are
  job.records.SW_INFO_TYPE = [{ invoice_sr_no: '1', item_sr_no: '1', info_type: 'ORC', info_qualifier: 'STO', info_code: '09' }];
  const own = singleWindowRows(job).rows.filter(r => r.item_sr_no === '1');
  assert.deepEqual(own.map(r => r.info_code), ['09']);
});

test('per-unit drawback rate prints with its unit, IGST paid shows the amounts', async () => {
  const job = invoiceToJob(await read(twoColumnInvoice()), { jobNo: '1361', jobDate: '2026-10-07' });
  prepareImportedJob(job, { rates: { USD: '95.25' } }, {});
  job.records.DBK = [{ invoice_sr_no: '1', item_sr_no: '1', dbk_serial_no: '640402B', dbk_quantity: '2400' }];
  job.extra.items['1/1'] = { ...job.extra.items['1/1'], dbkRate: '143.8', rodtepPercent: '1.2' };
  const m = chaChecklistModel(job, { now: NOW });
  const [it] = m.items;
  assert.deepEqual([it.scheme, it.schemeName, it.unit, it.rosl], ['19', 'Drawback(DBK)', 'PRS', '640402']);
  assert.deepEqual(it.drawback, { serial: '640402B', rate: '143.8 PRS 1', quantity: '2400.0000', amount: '345120.00' });
  assert.deepEqual([it.igstStatus, it.igstAmount, it.taxable], ['P', '1121283.00', '6229350.00']);
  assert.deepEqual([m.invoice.dbk, m.invoice.rosctl, m.igstTotal, m.taxableTotal], ['345120.00', '74752.20', '1,121,283.00', '6,229,350.00']);
});

test('checklist PDF: Letter pages with the CHA sections and a to-fill page', async () => {
  const doc = renderChaChecklistPdf(jsPDF, await finishedRefJob(), { now: NOW });
  const back = await readPdf(pdfjs, new Uint8Array(doc.output('arraybuffer')));
  assert.ok(back.numPages >= 3); // two checklist pages, then the to-fill page(s)
  const page = await back.doc.getPage(1);
  assert.deepEqual(page.view.map(Math.round), [0, 0, 612, 792]);
  for (const s of ['CHECK LIST FOR SHIPPING BILL', 'DEMO CUSTOMS BROKERS', '(ABCDE1234FCH001)', 'Page 1 of ', '1,325/2026',
    'EXPORTER DETAILS', 'CONSIGNEE DETAILS', 'BUYER DETAILS', 'Port of Loading', 'TUGHLAKABAD', 'Jebel Ali', 'AEJEA',
    'INVOICE DETAILS', 'SAH-007/2026-27', '1445520.00', 'DBK AND ROSCTL', 'Supporting Document', "License Detail's",
    'Single Window Details', 'NCPTI', 'TO FILL OR CONFIRM ON THIS CHECKLIST', 'IRN No', 'DRAFT FOR CHECKING']) {
    assert.ok(back.text.includes(s), `missing ${s}`);
  }
});

test('bank details printed on the invoice fill IFSC and forex account', async () => {
  const d = new jsPDF({ unit: 'pt', format: 'a4' });
  d.setFont('helvetica', 'normal'); d.setFontSize(9);
  d.text('INVOICE', 270, 40);
  d.text('Invoice No: EX-1/26-27   Date: 01/10/2026', 40, 70);
  d.text('BANK DETAILS: SAMPLE BANK, NEW DELHI', 40, 100);
  d.text('FOREX A/C NO- 123456789012   IFSC CODE- ABCD0123456', 40, 112);
  const x = await read(new Uint8Array(d.output('arraybuffer')));
  assert.deepEqual([x.exporter.ifsc, x.exporter.forexAccount], ['ABCD0123456', '123456789012']);
  const m = chaChecklistModel(invoiceToJob(x, { jobNo: '1' }), { now: NOW });
  assert.deepEqual([m.shipment.ifsc, m.shipment.forexAccount], ['ABCD0123456', '123456789012']);
});

test('to-fill page: only checklist fields, coded ones with their options and meanings', async () => {
  const { checklistFields, OPTIONS, meaningOf } = await import('../src/choices.js');
  const job = invoiceToJob(await read(refInvoice()), { jobNo: '9' });
  prepareImportedJob(job, {}, {});
  const rows = checklistFields(job);
  const by = (label) => rows.find(r => r.label === label);
  // labels are the checklist's own, nothing the checklist does not print
  const CHECKLIST_LABELS = /^(Branch Code|GSN \(GSTIN type\)|Marks & Nos|Port of Loading|State|Country of Dest\.|Port of Dest\.|Country of Disch\.|Port of Discharge|AD Code|Merchant\/Manufacturer R\/F|Total Pkgs\.|Net Wt\.|Gross Wt\.|Nature of Cargo|Inv\. No\.|Inv Date|Nature of Contract|Inv Curr|Add Freight|Nature Of \(payment\)|Payment Prd|Exchange Rate|IRN No|DOO \(district of origin\)|EPT|(All items|Items? [\d, ]+): (RITC|Quantity|Unit|Unit Price|Scheme|REWARD ITEM|PMV\(INR\)|End use|IGST Payment|DrawBack \(serial no\.\)|DrawBack \(rate\)|ROSCTL \(rate\)))$/;
  for (const r of rows) assert.match(r.label, CHECKLIST_LABELS);
  assert.deepEqual([by('AD Code').status, by('Merchant/Manufacturer R/F').status, by('Exchange Rate').status], ['fill', 'fill', 'fill']);
  assert.deepEqual(by('Merchant/Manufacturer R/F').options.map(o => o.code), ['R', 'F']);
  assert.deepEqual([by('Nature of Cargo').status, by('Nature of Cargo').value], ['confirm', 'C']);
  assert.equal(by('Nature of Cargo').options, OPTIONS.natureOfCargo);
  assert.deepEqual([by('All items: Scheme').value, by('All items: IGST Payment').value], ['60', 'LUT']);
  // "tops" matches no drawback line by itself: its line and rates are left to choose
  assert.deepEqual([by('Item 1: DrawBack (serial no.)').status, by('Item 1: ROSCTL (rate)').status], ['fill', 'fill']);
  assert.ok(by('Item 1: DrawBack (serial no.)').options.some(o => o.code === '620601B'));
  // trousers: the schedule line, its drawback rate and RoSCTL with their caps
  assert.deepEqual([by('Item 2: DrawBack (serial no.)').value, by('Item 2: DrawBack (rate)').value, by('Item 2: ROSCTL (rate)').value],
    ['62040301B', '3.0%, max INR 48.6 per pcs', 'State 3.60%, max INR 37.4 per pcs + Central 2.45%, max INR 25.5 per pcs']);
  assert.equal(by('IRN No').status, 'fill');
  assert.equal(by('EPT').value, 'NCPTI');
  assert.equal(meaningOf(OPTIONS.natureOfPayment, 'da'), OPTIONS.natureOfPayment.find(o => o.code === 'DA').meaning);
  // district of origin: the customs list for the exporter's state (07 Delhi: 81 North East, 83 South)
  assert.equal(by('DOO (district of origin)').options.length, 11);
  assert.deepEqual(['81', '83'].map(c => meaningOf(by('DOO (district of origin)').options, c)), ['North East', 'South']);
});

test('to-fill page lists each option of a coded field with its meaning', async () => {
  const doc = renderChaChecklistPdf(jsPDF, await finishedRefJob(), { now: NOW });
  const back = await readPdf(pdfjs, new Uint8Array(doc.output('arraybuffer')));
  for (const s of ['TO FILL OR CONFIRM ON THIS CHECKLIST', 'Nature of Cargo', 'Containerised: goes in a container', 'Packaged, not in a container', 'IRN No']) {
    assert.ok(back.text.includes(s), `missing ${s}`);
  }
});
