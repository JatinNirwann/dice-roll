// ISO 6346 container numbers: 3-letter owner code, category letter (U, J or Z),
// 6-digit serial and a check digit computed from the first ten characters.

const LETTER_VALUES = (() => {
  const out = {};
  let v = 10;
  for (const ch of 'ABCDEFGHIJKLMNOPQRSTUVWXYZ') {
    if (v % 11 === 0) v++; // values that are multiples of 11 are skipped
    out[ch] = v++;
  }
  return out;
})();

export function containerCheckDigit(first10) {
  let sum = 0;
  for (let i = 0; i < 10; i++) {
    const ch = first10[i];
    const val = /\d/.test(ch) ? Number(ch) : LETTER_VALUES[ch];
    if (val === undefined) return null;
    sum += val * 2 ** i;
  }
  return (sum % 11) % 10;
}

export function checkContainerNo(v) {
  if (!/^[A-Z]{3}[UJZ]\d{7}$/.test(v)) return 'Container number should be 4 letters (owner + U/J/Z) and 7 digits, e.g. MSKU1234565.';
  const expected = containerCheckDigit(v.slice(0, 10));
  return expected === Number(v[10]) ? null : `Container number check digit should be ${expected}. Check for a typo.`;
}
