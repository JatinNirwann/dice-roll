// Invoice reading, tested on fictional invoices drawn with jsPDF in two different layouts.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { jsPDF } from 'jspdf';
import { autoTable } from 'jspdf-autotable';
import * as pdfjs from 'pdfjs-dist/legacy/build/pdf.mjs';
import { readPdf } from '../src/pdftext.js';
import { extractInvoice, parseInvoiceDate } from '../src/extract.js';
import { invoiceToJob, chunk } from '../src/invoice2job.js';
import { checklistModel, renderChecklistPdf } from '../src/checklist-pdf.js';
import { validate } from '../src/validate.js';
import { gstinCheckChar } from '../src/rules.js';
import { countryCode, portCode, uqcOf } from '../src/lookups.js';

const GSTIN = `07PQRSX6789K1Z${gstinCheckChar('07PQRSX6789K1Z')}`;

/** Two-column commercial invoice laid out like many Indian exporters' billing software. */
function twoColumnInvoice() {
  const d = new jsPDF({ unit: 'pt', format: 'a4' });
  d.setFont('helvetica', 'normal'); d.setFontSize(9);
  const t = (s, x, y) => d.text(s, x, y);
  t('COMMERCIAL TAX INVOICE', 230, 40);
  t('Exporter :', 30, 60); t('Invoice No. & Date :', 300, 60); t("Exporter's Ref:", 470, 60);
  t('DEMO FOOTWEAR EXPORTS', 30, 72); t('DF/101/26-27 DATED- 30/09/2026', 300, 72); t('IEC NO - PQRSX6789K', 470, 72);
  t('PLOT 12, SAMPLE INDUSTRIAL AREA,', 30, 84); t(`GSTIN- ${GSTIN}`, 300, 84);
  t('OKHLA PHASE II,', 30, 96); t('AD CODE- 0000001-2900009', 300, 96);
  t('NEW DELHI, 110020. INDIA', 30, 108);
  t('Consignee :', 30, 130); t('Buyer Other than Consignee: (NOTIFY PARTY)', 300, 130);
  t('EXAMPLE TRADING SDN BHD', 30, 142);
  t('ADRESS- NO 1 JALAN CONTOH 4,', 30, 154); t('SAMPLE WHOLESALE TRADING LLC', 300, 154);
  t('KLANG 41200,', 30, 166); t('OFFICE 4, EXAMPLE PARK', 300, 166);
  t('MALASIYA.', 30, 178); t('DUBAI, U.A.E.', 300, 178);
  t('PHONE- +971000000000', 300, 190);
  t('Port of Loading', 40, 212); t('Place of Receipt', 170, 212);
  t('TUGHLAQABAD', 38, 224); t('TUGHLAQABAD, DELHI', 160, 224);
  t('Pre-Carriage by', 140, 244); t('Country of Origin', 300, 244); t('Country of Final Destination', 420, 244);
  t('BY SEA', 152, 256); t('INDIA', 318, 256); t('MALASIYA', 450, 256);
  t('Final Destination', 130, 276); t('Payments Terms & Conditions :-', 300, 276);
  t('PORT KLANG, MALASIYA', 120, 288); t('FOB DA 120 DAYS, ( PART PAYMENT ALLOWED )', 360, 288);
  t('Port of Discharge', 130, 300);
  t('PORT KLANG, MALASIYA', 120, 312);
  t('QUANTITY', 300, 336); t('RATE', 360, 336); t('TOTAL', 420, 336); t('TOTAL', 480, 336); t('TOTAL', 540, 336);
  t('CRTN/', 40, 346); t('DESCRIPTION OF GOODS', 130, 352); t('IGST@18%', 530, 352);
  t('BOXES', 40, 360); t('PAIR', 300, 360); t('PER PAIR.', 352, 360); t('USD', 422, 360); t('AMT INR.', 476, 360);
  t('MENS SYNTHETIC SHOES', 130, 380);
  t('125 TO 184', 40, 392); t('2400', 300, 392); t('$ 27.25', 350, 392); t('$ 65,400.00', 410, 392); t('Rs 6,229,350.00', 466, 392); t('Rs 1,121,283.00', 530, 392);
  t('(HSN 64041990)', 140, 404);
  t('Total BOX. 60', 30, 430); t('Total PAIR. 2400', 30, 442);
  t('TOTAL NT.Wt. 1767.00 KGS', 30, 454); t('TOTAL GROSS.Wt. 1829.00 KGS', 30, 466);
  t('TOTAL', 130, 486); t('2400', 300, 486); t('$ 65,400.00', 410, 486); t('Rs 6,229,350.00', 466, 486); t('Rs 1,121,283.00', 530, 486);
  t('Amount Chargeable (In Words)', 30, 506); t('US DOLLARS SIXTY FIVE THOUSAND FOUR HUNDRED ONLY.', 30, 518);
  t('Declaration :-', 30, 560); t('We declare that this Invoice shows the actual price of the goods.', 30, 572);
  return new Uint8Array(d.output('arraybuffer'));
}

/** A plain single-column invoice with a table, CFR terms, euro prices and two items. */
function tableInvoice() {
  const d = new jsPDF({ unit: 'pt', format: 'a4' });
  d.setFont('helvetica', 'normal'); d.setFontSize(10);
  const t = (s, x, y) => d.text(s, x, y);
  t('INVOICE', 270, 40);
  t('Invoice No: EXP-2026-0042', 40, 70); t('Date: 15-Sep-2026', 380, 70);
  t('Exporter:', 40, 95);
  t('SAMPLE TEXTILES PRIVATE LIMITED', 40, 108);
  t('12 MILL ROAD, TIRUPUR', 40, 120);
  t('TAMIL NADU 641601, INDIA', 40, 132);
  t('IEC Code: ABCDE1234F   GSTIN: 33ABCDE1234F1Z' + gstinCheckChar('33ABCDE1234F1Z') + '   AD Code: 6390005', 40, 146);
  t('Consignee:', 40, 170);
  t('MUSTER HANDEL GMBH', 40, 183);
  t('BEISPIELSTRASSE 5', 40, 195);
  t('20095 HAMBURG, GERMANY', 40, 207);
  t('Port of Loading: NHAVA SHEVA', 40, 232);
  t('Port of Discharge: HAMBURG', 300, 232);
  t('Terms of Delivery: CFR HAMBURG', 40, 247);
  t('Payment Terms: L/C 60 DAYS', 300, 247);
  autoTable(d, {
    startY: 262, theme: 'grid', styles: { fontSize: 9 },
    head: [['Sl No', 'Description of Goods', 'HSN Code', 'Qty', 'Unit', 'Rate EUR', 'Amount EUR']],
    body: [
      ['1', 'COTTON KNITTED T-SHIRTS', '61091000', '1,200', 'PCS', '3.50', '4,200.00'],
      ['2', 'COTTON KNITTED SHORTS', '61034200', '800', 'PCS', '4.25', '3,400.00'],
      ['', 'TOTAL', '', '2,000', '', '', '7,600.00'],
    ],
  });
  const y = d.lastAutoTable.finalY + 20;
  t('Total Cartons: 25', 40, y);
  t('Net Weight: 520.5 Kgs', 40, y + 13);
  t('Gross Weight: 586 Kgs', 40, y + 26);
  return new Uint8Array(d.output('arraybuffer'));
}

/** Header labels with values beside and below, an IEC on the invoice-number line, no INR totals. */
function refInvoice() {
  const d = new jsPDF({ unit: 'pt', format: 'a4' });
  d.setFont('helvetica', 'normal'); d.setFontSize(8);
  const t = (s, x, y) => d.text(s, x, y);
  t('INVOICE', 285, 40);
  t('EXPORTER', 52, 52); t(`GSTIN NO. ${GSTIN}`, 296, 52); t("Exporter's Ref.IEC", 457, 52);
  t('SAMPLE APPAREL HOUSE', 52, 61); t('Invoice no & date', 296, 61); t('IEC-0500000001', 457, 61);
  t('B-12, SAMPLE NAGAR', 52, 70); t('SAH-007/2026-27 DT-29-09-2026', 296, 70);
  t('NEW DELHI-110024', 52, 79); t('INDIA', 52, 88);
  t('CONSIGNEE', 52, 110); t('Buyer (If Other Than Consignee)', 296, 110);
  t('EXAMPLE GENERAL TRADING FZE', 52, 119); t('Sample Wholesalers L.L.C', 296, 119);
  t('FREE ZONE BUILDING C1', 52, 128); t('Office 4, Example Tower', 296, 128);
  t('SHARJAH UAE', 52, 137); t('Mob- +971000000000', 296, 137);
  t('Pre carriage by', 52, 160); t('Place or receipt by pre carrier', 145, 160); t('Country of final destination', 457, 160);
  t('BY ROAD', 52, 169); t('NEW DELHI', 145, 169); t('DUBAI UAE', 457, 169);
  t('Vessel/Voy', 52, 185); t('Port of loading', 145, 185);
  t('ICD TKD', 145, 194);
  t('Port of discharge', 52, 210); t('Final destination', 145, 210);
  t('JABEL ALI', 52, 219); t('DUBAI UAE', 145, 219);
  t('Marks&nos/No.&kind of pkgs', 60, 240); t('Description of goods', 180, 240); t('HSN CODE', 300, 240); t('QTY.', 360, 240); t('UNIT', 410, 240); t('USD', 470, 240); t('FOB USD', 530, 240);
  t('PKT NO. 40.', 70, 250); t('PKGS NO. 1 TO 40', 180, 250);
  t('SR. No', 120, 262);
  t('1', 128, 271); t('100% Cotton Ladies Tops', 150, 271); t('62064000', 300, 271); t('1200', 360, 271); t('PCS', 410, 271); t('$', 450, 271); t('6.50', 480, 271); t('$', 510, 271); t('7,800.00', 540, 271);
  t('2', 128, 280); t('COTTON LADIES TROUSERS', 150, 280); t('62046200', 300, 280); t('800', 360, 280); t('PCS', 410, 280); t('$', 450, 280); t('9.25', 480, 280); t('$', 510, 280); t('7,400.00', 540, 280);
  t('40', 70, 310); t('2,000.00', 360, 310); t('15,200.00', 530, 310);
  t('GROSS WEIGHT :    612.40   KGS', 52, 320); t('NET WEIGHT:    598.10   KGS', 52, 329);
  return new Uint8Array(d.output('arraybuffer'));
}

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
  const m = checklistModel(job, { now: new Date(2026, 9, 7, 12, 0) });
  assert.ok(m.values.some(([k, v]) => k === 'FOB value (INR)' && v === '62,29,350.00'));
  const fill = m.toConfirm.filter(r => r.status === 'fill').map(r => r.label);
  assert.ok(fill.includes('Exporter class (merchant / manufacturer)'));
  assert.ok(fill.includes('Item 1: scheme code'));
  assert.ok(fill.includes('eSANCHIT IRN of the invoice'));
  assert.ok(m.toConfirm.some(r => r.label === 'Port of loading code' && r.status === 'confirm'));
  // GSTIN, IEC and dates from the invoice pass the format checks
  assert.ok(!validate(job).some(i => ['iec', 'gstn_id', 'invoice_date'].includes(i.field)));
});

test('checklist PDF renders and carries the key values', async () => {
  const job = invoiceToJob(await read(twoColumnInvoice()), { jobNo: '101', cbName: 'DEMO FORWARDERS', fileName: 'inv.pdf' });
  const doc = renderChecklistPdf(jsPDF, autoTable, job, { now: new Date(2026, 9, 7, 12, 0) });
  const bytes = new Uint8Array(doc.output('arraybuffer'));
  const back = await readPdf(pdfjs, bytes);
  assert.ok(back.numPages >= 1);
  for (const s of ['CHECKLIST FOR SHIPPING BILL', 'DEMO FORWARDERS', 'DF/101/26-27', '62,29,350.00', 'To fill (not on the invoice)', 'Please confirm (worked out from the invoice)', 'PQRSX6789K']) {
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
  const { computeJob } = await import('../src/compute.js');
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
  assert.equal(next.records.ITEM[1].scheme_code, undefined); // a different HSN is not guessed
  // remembered answers no longer appear in the CHA's to-fill list
  const fill = checklistModel(next).toConfirm.filter(r => r.status === 'fill').map(r => r.label);
  assert.ok(!fill.includes('Exporter class (merchant / manufacturer)'));
  assert.ok(fill.includes('Item 2: scheme code'));
});

test('to-fill table groups the same question across items', async () => {
  const job = invoiceToJob(await read(refInvoice()), { jobNo: '9' });
  const labels = checklistModel(job).toConfirm.map(r => r.label);
  assert.ok(labels.includes('All items: scheme code'));
  assert.ok(!labels.some(l => /^Item 1: scheme code/.test(l)));
  assert.ok(labels.includes('District of origin'));
});
