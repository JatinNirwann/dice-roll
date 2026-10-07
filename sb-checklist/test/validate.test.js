import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { validate, summarize } from '../src/validate.js';
import { normalizeJob } from '../src/job.js';
import { checkContainerNo, containerCheckDigit } from '../src/container.js';

const sample = () => normalizeJob(readFileSync(new URL('../examples/sample-job.json', import.meta.url), 'utf8'));
const find = (issues, re, sev) => issues.find(i => re.test(i.message) && (!sev || i.severity === sev));

test('the example job is clean', () => {
  assert.deepEqual(validate(sample()), []);
});

test('missing mandatory fields are errors', () => {
  const job = sample();
  delete job.records.ITEM[0].ritc_code;
  job.records.SB[0].consignee_name = '  ';
  const issues = validate(job);
  assert.ok(find(issues, /RITC Code.*mandatory/, 'error'));
  assert.ok(find(issues, /Consignee name is mandatory/, 'error'));
});

test('codes outside the spec lists are errors', () => {
  const job = sample();
  job.records.INVOICE[0].nature_of_contract = 'EXW';
  assert.ok(find(validate(job), /Nature of contract "EXW" is not one of the codes/, 'error'));
});

test('length and number format follow the field definition', () => {
  const job = sample();
  job.records.SB[0].consignee_name = 'X'.repeat(36);
  job.records.SB[0].total_packages = '60.5';
  const issues = validate(job);
  assert.ok(find(issues, /longer than 35/));
  assert.ok(find(issues, /whole number/));
});

test('settings are checked', () => {
  const job = sample();
  job.settings.jobNo = '1,361';
  job.settings.customHouse = 'TKD';
  job.settings.filerId = '';
  const issues = validate(job);
  assert.ok(find(issues, /Job number should be 1 to 7 digits/));
  assert.ok(find(issues, /Customs location code should be 6 characters/));
  assert.ok(find(issues, /Enter the ICEGATE ID/));
});

test('GSTIN must carry the IEC PAN for GSN', () => {
  const job = sample();
  job.records.SB[0].iec = 'ABCDE1234F';
  assert.ok(find(validate(job), /PAN inside the GSTIN \(PQRSX6789K\) must match/));
});

test('CIF needs freight and insurance; amounts need currencies', () => {
  const job = sample();
  Object.assign(job.records.INVOICE[0], { nature_of_contract: 'CIF', commission_amount: '10' });
  const issues = validate(job);
  assert.ok(find(issues, /Freight is mandatory for CIF/));
  assert.ok(find(issues, /Insurance is mandatory for CIF/));
  assert.ok(issues.some(i => i.field === 'commission_currency'));
});

test('exchange rows must cover the currencies used', () => {
  const job = sample();
  job.records.INVOICE[0].freight_currency = 'EUR';
  job.records.INVOICE[0].freight_amount = '100';
  assert.ok(find(validate(job), /Add an exchange-rate row for EUR/));
});

test('scheme 19 needs a drawback row; NFEI cannot mix', () => {
  const job = sample();
  job.records.DBK = [];
  assert.ok(find(validate(job), /Scheme 19 needs DBK details/));
  job.records.ITEM.push({ ...job.records.ITEM[0], item_sr_no: '2', scheme_code: '99' });
  assert.ok(find(validate(job), /NFEI items \(scheme 99\)/));
});

test('drawback serial ending in A needs a DB statement', () => {
  const job = sample();
  job.records.DBK[0].dbk_serial_no = '640402A';
  assert.ok(find(validate(job), /DB001, DB002 or DB003/));
  job.records.STATEMENT = [{ invoice_sr_no: '1', item_sr_no: '1', statement_type: 'DEC', statement_code: 'DB001', statement_text: 'X' }];
  assert.ok(!find(validate(job), /DB001, DB002 or DB003/));
});

test('eSANCHIT IRN uploaded under another ID is flagged (the "Invalid IRN No/ICEGATE ID" rejection)', () => {
  const job = sample();
  job.records.SUPPORTINGDOCS[0].icegate_id = 'SOMEONEELSE';
  const w = find(validate(job), /uploaded on eSANCHIT by SOMEONEELSE/, 'warning');
  assert.ok(w);
  assert.match(w.message, /Invalid IRN No\/ICEGATE ID/);
});

test('IRN must be 16 digits', () => {
  const job = sample();
  job.records.SUPPORTINGDOCS[0].image_reference_number = '20261003';
  assert.ok(find(validate(job), /exactly 16 digits/, 'error'));
});

test('taxable value one paisa away from FOB in INR is flagged', () => {
  const job = sample();
  job.records.ITEM[0].quantity = '2646';
  job.records.ITEM[0].taxable_value = '6867858.37'; // FOB 72103.50 x 95.25 = 6867858.375 -> .38
  job.records.ITEM[0].igst_amount = '1236214.51';
  const w = find(validate(job), /Taxable value 6867858.37 differs from the item's FOB in INR 6867858.38 by -0.01/);
  assert.ok(w);
  job.records.ITEM[0].taxable_value = '6867858.38';
  assert.ok(!find(validate(job), /Taxable value/));
});

test('IGST amount is compared with taxable value x rate when a rate is given', () => {
  const job = sample();
  job.records.ITEM[0].igst_amount = '1121283.50';
  assert.ok(find(validate(job), /IGST amount 1121283.50 differs from taxable value x 18% = 1121283.00/));
});

test('standard Single Window rows are expected per item', () => {
  const job = sample();
  job.records.SW_INFO_TYPE = job.records.SW_INFO_TYPE.filter(r => r.info_qualifier !== 'DOO');
  assert.ok(find(validate(job), /District of Origin/));
  job.records.ITEM[0].reward_item = 'N';
  assert.ok(find(validate(job), /RoDTEP is claimed \(RODTEPY\) but reward item is N/));
});

test('records pointing at missing items are errors', () => {
  const job = sample();
  job.records.DBK[0].item_sr_no = '7';
  assert.ok(find(validate(job), /Refers to item 7 of invoice 1/));
});

test('air locations: only packaged cargo, no containers', () => {
  const job = sample();
  job.settings.customHouse = 'INDEL4';
  const issues = validate(job);
  assert.ok(find(issues, /only nature of cargo P/));
  assert.ok(find(issues, /Containers are not declared at air cargo locations/));
});

test('ISO 6346 container check digit', () => {
  assert.equal(containerCheckDigit('CSQU305438'), 3); // published worked example
  assert.equal(checkContainerNo('CSQU3054383'), null);
  assert.match(checkContainerNo('CSQU3054384'), /check digit should be 3/);
  const job = sample();
  job.records.CONTAINER[0].container_no = 'MSKU1234567';
  assert.ok(find(validate(job), /check digit/));
});

test('summarize counts by severity', () => {
  assert.deepEqual(summarize([{ severity: 'error' }, { severity: 'warning' }, { severity: 'warning' }, { severity: 'info' }]), { errors: 1, warnings: 2, infos: 1 });
});

test('review fixes: conditional STUFF/EOU requirements', () => {
  const job = sample();
  job.records.STUFF = [{ factory_stuffed: 'N' }];
  assert.ok(!validate(job).some(i => i.field === 'sample_accompanied' && i.severity === 'error'));
  job.records.SB[0].seal_type = 'S';
  job.records.STUFF = [{ factory_stuffed: 'Y', sample_accompanied: 'N' }];
  job.records.EOU = [{ commissionerate: 'DELHI', division: 'I', range: 'II', seal_no: 'S1', sample_forwarded: 'N' }];
  job.records.CONTAINER[0].seal_date = '2026-10-05';
  const eouErrors = validate(job).filter(i => i.table === 'EOU' && i.severity === 'error');
  assert.deepEqual(eouErrors, []);
});

test('review fixes: duplicates, scheme code, third party, inverse rules', () => {
  const job = sample();
  job.records.EXCHANGE.push({ currency_code: 'USD', rate: '95', is_standard_currency: 'Y' });
  job.records.SW_INFO_TYPE[1].serial_no = '1';
  job.records.SW_INFO_TYPE[0].serial_no = '1';
  job.records.ITEM[0].third_party = 'Y';
  const issues = validate(job);
  assert.ok(find(issues, /USD has more than one exchange-rate row/));
  assert.ok(find(issues, /Serial number 1 is used twice/));
  assert.ok(find(issues, /Third-party export/));
  const j2 = sample();
  j2.records.ITEM[0].igst_payment_status = 'LUT';
  assert.ok(find(validate(j2), /only given when IGST is paid/));
  const j3 = sample();
  j3.records.ITEM[0].scheme_code = '123';
  assert.ok(find(validate(j3), /Scheme code should be 2 characters/));
  const j4 = sample();
  j4.records.INVOICE[0].payment_period_days = '180';
  assert.ok(find(validate(j4), /180 days/, 'warning'));
});

test('scheme 60 (drawback and RoSCTL) needs drawback rows', () => {
  const job = sample();
  job.records.ITEM[0].scheme_code = '60';
  assert.ok(!find(validate(job), /not in the spec's scheme checklist/));
  job.records.DBK = [];
  assert.ok(find(validate(job), /Scheme 60 needs DBK details/));
});
