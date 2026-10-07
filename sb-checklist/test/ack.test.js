import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { parseReply, parseDate } from '../src/ack.js';

const fixture = (name) => readFileSync(new URL(`./fixtures/${name}`, import.meta.url), 'latin1');

test('parseDate handles both ICEGATE date orders', () => {
  assert.equal(parseDate('20261003'), '2026-10-03');
  assert.equal(parseDate('03102026'), '2026-10-03');
  assert.equal(parseDate('31022026'), null);
  assert.equal(parseDate('513'), null);
});

test('negative acknowledgement without CHA code (layout seen in live replies)', () => {
  const r = parseReply(fixture('5132026.nak'), '5132026.nak');
  assert.equal(r.kind, 'nak');
  assert.equal(r.header.sender, 'INDEL4');
  assert.equal(r.header.receiver, 'DEMOUSER');
  assert.equal(r.header.messageId, 'CHCAE02');
  assert.equal(r.header.production, true);
  assert.equal(r.header.date, '2026-10-03');
  assert.equal(r.header.time, '16:12');
  assert.equal(r.trailerControlNo, '10000001');
  assert.deepEqual(r.warnings, []);
  assert.equal(r.records.length, 1);
  const [rec] = r.records;
  assert.equal(rec.customHouse, 'INDEL4');
  assert.equal(rec.chaOrIec, null);
  assert.equal(rec.jobNo, '513');
  assert.equal(rec.jobDate, '2026-10-03');
  assert.deepEqual(rec.reasons, ['Invalid IRN No/ICEGATE ID 2026100100000001/DEMOUSER in supporting document']);
  assert.equal(r.explanations[0].title, 'eSANCHIT supporting document did not match');
  assert.equal(r.signed, true);
  assert.equal(r.signerVersion, 'V-NCODE_01.05.2013');
  assert.equal(r.certificate.subject.cn, 'TEST ICEGATE SIGNER');
  assert.equal(r.certificate.issuer.o, 'TEST ISSUER CA');
  assert.match(r.certificate.validTo, /^\d{4}-\d\d-\d\d$/);
});

test('kind is detected from content when the file name is unknown', () => {
  assert.equal(parseReply(fixture('5132026.nak')).kind, 'nak');
  assert.equal(parseReply(fixture('5142026.ack')).kind, 'ack');
});

test('positive acknowledgement with CHA code gives SB number and date', () => {
  const r = parseReply(fixture('5142026.ack'), '5142026.ack');
  assert.equal(r.kind, 'ack');
  const [rec] = r.records;
  assert.equal(rec.chaOrIec, 'DEMOCB0001');
  assert.equal(rec.jobNo, '514');
  assert.equal(rec.sbNo, '1234567');
  assert.equal(rec.sbDate, '2026-10-04');
  assert.equal(rec.sbType, 'P');
});

test('positive acknowledgement in the live layout (no CHA code, SB date as YYYYMMDD)', () => {
  const r = parseReply(fixture('5122026.ack'));
  assert.equal(r.kind, 'ack');
  const [rec] = r.records;
  assert.equal(rec.chaOrIec, null);
  assert.equal(rec.jobNo, '512');
  assert.equal(rec.jobDate, '2026-10-03');
  assert.equal(rec.sbNo, '7000001');
  assert.equal(rec.sbDate, '2026-10-03');
  assert.equal(rec.sbType, null);
});

test('header/trailer control mismatch is reported', () => {
  const text = fixture('5142026.ack').replace('TREC\x1d10000002', 'TREC\x1d99');
  assert.match(parseReply(text).warnings.join(), /does not match trailer/);
});

test('CRLF line endings are accepted', () => {
  const r = parseReply(fixture('5132026.nak').replace(/\n/g, '\r\n'), 'x.nak');
  assert.equal(r.records[0].jobNo, '513');
});
