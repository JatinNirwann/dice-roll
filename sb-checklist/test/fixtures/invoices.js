// Fictional invoices drawn with jsPDF in three different layouts, for the reading and
// checklist tests. Every name, number and address is made up.
import { jsPDF } from 'jspdf';
import { autoTable } from 'jspdf-autotable';
import { gstinCheckChar } from '../../src/rules.js';

export const GSTIN = `07PQRSX6789K1Z${gstinCheckChar('07PQRSX6789K1Z')}`;

/** Two-column commercial invoice laid out like many Indian exporters' billing software. */
export function twoColumnInvoice() {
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
export function tableInvoice() {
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
export function refInvoice() {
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
