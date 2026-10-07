import { test } from 'node:test';
import assert from 'node:assert/strict';
import { sanitize, toYmd, round, mul, add, sub, percentOf, cmp, formatNumber, inr } from '../src/format.js';
import { checkGstin, gstinCheckChar, checkIec, checkCbLicence, checkPortCode, checkIrn, checkRitc, siteMode, panOfGstin } from '../src/rules.js';

test('sanitize removes separators, line breaks and non-ASCII', () => {
  assert.equal(sanitize('A\x1dB\r\nC'), 'A B C');
  assert.equal(sanitize('₹ 6,229,350.00'), 'INR 6,229,350.00');
  assert.equal(sanitize('Café ‘quoted’'), "Cafe 'quoted'");
  assert.equal(sanitize(null), '');
});

test('toYmd accepts the common date spellings and rejects impossible dates', () => {
  assert.equal(toYmd('2026-09-30'), '20260930');
  assert.equal(toYmd('30/9/2026'), '20260930');
  assert.equal(toYmd('20260930'), '20260930');
  assert.equal(toYmd('31/02/2026'), null);
  assert.equal(toYmd('Sep 30'), null);
});

test('INR conversion rounds half-up exactly (no float drift)', () => {
  assert.equal(mul(2, '69814.50', '95.25'), '6649831.13'); // 6649831.125
  assert.equal(mul(2, '72103.50', '95.25'), '6867858.38'); // 6867858.375
  assert.equal(mul(2, '65400', '95.25'), '6229350.00');
  assert.equal(percentOf(2, '6867858.38', '18'), '1236214.51');
  assert.equal(mul(2, '0.1', '0.2'), '0.02');
  assert.equal(round('2.675', 2), '2.68');
  assert.equal(round('-2.675', 2), '-2.68');
});

test('add/sub/cmp', () => {
  assert.equal(add(2, '1.005', '2', null, ''), '3.01');
  assert.equal(sub(2, '6867858.38', '6867858.37'), '0.01');
  assert.equal(cmp('1.10', '1.1'), 0);
  assert.equal(cmp('2', '10'), -1);
});

test('formatNumber follows N(p,s) lengths', () => {
  assert.deepEqual(formatNumber('1829.0000', 13, 3), { text: '1829' });
  assert.deepEqual(formatNumber('27.25', 15, 5), { text: '27.25' });
  assert.deepEqual(formatNumber('60', 8), { text: '60' });
  assert.deepEqual(formatNumber('60.0', 8), { text: '60' });
  assert.match(formatNumber('60.5', 8).error, /whole number/);
  assert.match(formatNumber('1.2345', 8, 3).error, /decimal places/);
  assert.match(formatNumber('12345678', 7).error, /too large/);
  assert.match(formatNumber('abc', 7).error, /not a number/);
  assert.deepEqual(formatNumber('1,767.5', 13, 3), { text: '1767.5' });
});

test('inr groups digits the Indian way', () => {
  assert.equal(inr('6229350'), '62,29,350.00');
  assert.equal(inr('1121283.5'), '11,21,283.50');
  assert.equal(inr('999'), '999.00');
});

test('identifier checks', () => {
  // Fictional GSTIN built with the published check-digit algorithm.
  const g = `07ABCDE1234F1Z${gstinCheckChar('07ABCDE1234F1Z')}`;
  assert.equal(checkGstin(g), null);
  assert.match(checkGstin(g.slice(0, 14) + (g[14] === 'A' ? 'B' : 'A')), /check character/);
  assert.equal(panOfGstin(g), 'ABCDE1234F');
  assert.equal(checkIec('ABCDE1234F'), null);
  assert.ok(checkIec('ABC'));
  assert.equal(checkCbLicence('ABCDE1234FCH001'), null);
  assert.equal(checkCbLicence('SELFSUBMITCH001'), null);
  assert.ok(checkCbLicence('ABCDE1234F'));
  assert.equal(checkPortCode('INTKD6'), null);
  assert.equal(checkPortCode('MYPKG'), null);
  assert.ok(checkPortCode('PORT KLANG'));
  assert.equal(checkIrn('2026100100000001'), null);
  assert.ok(checkIrn('20261001'));
  assert.equal(checkRitc('64041990'), null);
  assert.ok(checkRitc('640419'));
  assert.equal(siteMode('INDEL4'), 'air');
  assert.equal(siteMode('INNSA1'), 'sea');
  assert.equal(siteMode('INTKD6'), 'icd');
});
