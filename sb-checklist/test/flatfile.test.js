import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { buildFlatFile, fileNameOf, tableByTag, FS } from '../src/flatfile.js';
import { normalizeJob } from '../src/job.js';

const sample = () => normalizeJob(readFileSync(new URL('../examples/sample-job.json', import.meta.url), 'utf8'));
const NOW = new Date(2026, 9, 7, 11, 55);
const lines = (text) => text.split('\r\n').filter(Boolean);

test('header and trailer follow the ICEGATE layout', () => {
  const { text } = buildFlatFile(sample(), { now: NOW });
  const l = lines(text);
  assert.equal(l[0], ['HREC', 'ZZ', 'DEMOCB01', 'ZZ', 'INTKD6', 'ICES1_5', 'P', '', 'CACHE01', '101', '20261007', '1155'].join(FS));
  assert.equal(l[l.length - 1], `TREC${FS}101`);
  assert.ok(text.endsWith('\r\n'));
});

test('file is named <job no><year>.sb', () => {
  assert.equal(fileNameOf(sample()), '1012026.sb');
  assert.equal(buildFlatFile(sample(), { now: NOW }).fileName, '1012026.sb');
});

test('every record carries exactly as many fields as its table defines', () => {
  const { text } = buildFlatFile(sample(), { now: NOW });
  let current = null;
  for (const line of lines(text)) {
    const start = line.match(/^<TABLE>(.+)$/);
    if (start) { current = tableByTag[start[1]]; continue; }
    if (line.startsWith('<END-') || line.startsWith('HREC') || line.startsWith('TREC')) continue;
    assert.ok(current, `record outside a section: ${line}`);
    assert.equal(line.split(FS).length, current.fields.length, `${current.tag} field count`);
  }
});

test('sections appear in spec order and are closed', () => {
  const { text } = buildFlatFile(sample(), { now: NOW });
  const tags = lines(text).filter(l => l.startsWith('<TABLE>')).map(l => l.slice(7));
  assert.deepEqual(tags, ['SB', 'INVOICE', 'EXCHANGE', 'ITEM', 'DBK', 'CONTAINER', 'SW_INFO_TYPE', 'SUPPORTINGDOCS']);
  for (const t of tags) assert.ok(text.includes(`\r\n<END-${t}>\r\n`), `missing <END-${t}>`);
});

test('automatic fields: message type F, site, job no/date, blank SB no/date', () => {
  const { text } = buildFlatFile(sample(), { now: NOW });
  const item = lines(text)[lines(text).indexOf('<TABLE>ITEM') + 1].split(FS);
  assert.deepEqual(item.slice(0, 8), ['F', 'INTKD6', '101', '20261007', '', '', '1', '1']);
});

test('values are upper-cased, dates become YYYYMMDD, numbers lose trailing zeros', () => {
  const job = sample();
  job.records.INVOICE[0].buyer_name = 'Sample Wholesale';
  job.records.INVOICE[0].invoice_date = '30/09/2026';
  job.records.SB[0].gross_weight = '1829.500';
  const { text } = buildFlatFile(job, { now: NOW });
  assert.ok(text.includes(`${FS}SAMPLE WHOLESALE${FS}`));
  assert.ok(text.includes(`${FS}20260930${FS}`));
  assert.ok(text.includes(`${FS}1829.5${FS}`));
  assert.ok(text.includes(`${FS}pdf${FS}`), 'file type keeps its case');
});

test('separator and line breaks inside values cannot break the file', () => {
  const job = sample();
  job.records.SB[0].marks_and_numbers = `LINE 1\r\nLINE 2${FS}X`;
  const { text } = buildFlatFile(job, { now: NOW });
  const sbLine = lines(text)[2];
  assert.equal(sbLine.split(FS).length, tableByTag.SB.fields.length);
  assert.ok(sbLine.includes('LINE 1 LINE 2 X'));
});

test('serial numbers are filled 1, 2, 3 per item when left blank', () => {
  const { text } = buildFlatFile(sample(), { now: NOW });
  const sw = lines(text).filter(l => l.includes(`${FS}ORC${FS}`) || l.includes(`${FS}DTY${FS}`) || l.includes(`${FS}CHR${FS}`));
  assert.deepEqual(sw.map(l => l.split(FS)[8]), ['1', '2', '3', '4', '5', '6']);
});

test('supporting document uploader defaults to the filing ICEGATE ID', () => {
  const job = sample();
  let docLine = lines(buildFlatFile(job, { now: NOW }).text).find(l => l.includes('2026100300000001'));
  assert.equal(docLine.split(FS).at(-1), 'DEMOCB01');
  job.records.SUPPORTINGDOCS[0].icegate_id = 'otherid';
  docLine = lines(buildFlatFile(job, { now: NOW }).text).find(l => l.includes('2026100300000001'));
  assert.equal(docLine.split(FS).at(-1), 'OTHERID');
});

test('layout settings: LF, no end lines, trailing separator, renamed tag', () => {
  const job = sample();
  job.settings.format = { lineEnding: 'LF', sectionEnd: '', trailingSeparator: true, tagNames: { SUPPORTINGDOCS: 'SUPPORTING_DOCS' } };
  const { text } = buildFlatFile(job, { now: NOW });
  assert.ok(!text.includes('\r'));
  assert.ok(!text.includes('<END-'));
  assert.ok(text.includes('<TABLE>SUPPORTING_DOCS\n'));
  const exch = text.split('\n')[text.split('\n').indexOf('<TABLE>EXCHANGE') + 1];
  assert.ok(exch.endsWith(FS));
  assert.equal(exch.split(FS).length, tableByTag.EXCHANGE.fields.length + 1);
});

test('amendment-only segments are never written into a fresh SB', () => {
  const job = sample();
  job.records.CARGOBACK = [{ nature_of_cargo: 'C' }];
  job.records.AMENDHISTORY = [{ reason_for_amendment: 'X' }];
  const { text } = buildFlatFile(job, { now: NOW });
  assert.ok(!text.includes('<TABLE>CARGOBACK'));
  assert.ok(!text.includes('<TABLE>AMENDHISTORY'));
});

test('unwritable values are reported, not silently dropped', () => {
  const job = sample();
  job.records.ITEM[0].quantity = '12.3456';
  const { problems } = buildFlatFile(job, { now: NOW });
  assert.equal(problems.length, 1);
  assert.equal(problems[0].field, 'quantity');
});

test('review fixes: scheme code padded, typed serials respected, long uploader reported', () => {
  const job = sample();
  job.records.ITEM[0].scheme_code = '9';
  job.records.SW_INFO_TYPE = job.records.SW_INFO_TYPE.slice(0, 3);
  job.records.SW_INFO_TYPE[0].serial_no = '2';
  job.records.SUPPORTINGDOCS[0].icegate_id = 'X'.repeat(20);
  const { text, problems } = buildFlatFile(job, { now: NOW });
  const item = lines(text)[lines(text).indexOf('<TABLE>ITEM') + 1].split(FS);
  assert.equal(item[8], '09');
  const sw = lines(text).filter(l => /\x1d(ORC)\x1d/.test(l)).map(l => l.split(FS)[8]);
  assert.deepEqual(sw.sort(), ['1', '2', '3']);
  assert.ok(problems.some(p => p.field === 'icegate_id'));
});
