// Value formatting for the CACHE01 flat file and the checklist.
// Money is computed with exact decimal arithmetic (BigInt) so that INR conversions round the
// same way everywhere: half-up to 2 places, as on a commercial invoice.

/** Strip characters that would corrupt a flat file and map common non-ASCII to ASCII. */
export function sanitize(value) {
  if (value === null || value === undefined) return '';
  return String(value)
    .replace(/[‘’‚′]/g, "'")
    .replace(/[“”„″]/g, '"')
    .replace(/[–—−]/g, '-')
    .replace(/₹/g, 'INR ')
    .replace(/ /g, ' ')
    .normalize('NFKD').replace(/[̀-ͯ]/g, '')
    .replace(/[\x00-\x1f\x7f]+/g, ' ') // includes the ASCII 29 field separator, CR and LF
    .replace(/[^\x20-\x7e]/g, '?')
    .replace(/ {2,}/g, ' ')
    .trim();
}

/** Accepts YYYY-MM-DD, YYYYMMDD, DD/MM/YYYY or DD-MM-YYYY; returns YYYYMMDD or null. */
export function toYmd(v) {
  if (!v) return null;
  const s = String(v).trim();
  let y, m, d;
  let r;
  if ((r = s.match(/^(\d{4})-?(\d{2})-?(\d{2})$/))) [, y, m, d] = r;
  else if ((r = s.match(/^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})$/))) [, d, m, y] = r;
  else return null;
  m = m.padStart(2, '0');
  d = d.padStart(2, '0');
  const dt = new Date(Date.UTC(+y, +m - 1, +d));
  if (dt.getUTCFullYear() !== +y || dt.getUTCMonth() !== +m - 1 || dt.getUTCDate() !== +d) return null;
  return `${y}${m}${d}`;
}

export const ymdToDisplay = (ymd) => (ymd ? `${ymd.slice(6, 8)}/${ymd.slice(4, 6)}/${ymd.slice(0, 4)}` : '');

// ---- exact decimals -------------------------------------------------------

const DEC_RE = /^([+-]?)(\d*)(?:\.(\d*))?$/;

/** Parse a decimal string/number into { int: BigInt, scale } or null. Commas are ignored. */
export function parseDecimal(v) {
  if (v === null || v === undefined || v === '') return null;
  const s = (typeof v === 'number' ? numberToPlain(v) : String(v)).replace(/,/g, '').trim();
  const m = s.match(DEC_RE);
  if (!m || (m[2] === '' && (m[3] ?? '') === '')) return null;
  const frac = m[3] || '';
  const int = BigInt((m[1] === '-' ? '-' : '') + ((m[2] || '0') + frac));
  return { int, scale: frac.length };
}

function numberToPlain(n) {
  if (!Number.isFinite(n)) return 'NaN';
  // Shortest round-trip representation, expanded out of exponent form.
  const s = String(n);
  if (!/e/i.test(s)) return s;
  return n.toFixed(20).replace(/\.?0+$/, '');
}

function pow10(n) { return 10n ** BigInt(n); }

function roundScaled(int, fromScale, toScale) {
  if (toScale >= fromScale) return int * pow10(toScale - fromScale);
  const div = pow10(fromScale - toScale);
  const q = int / div;
  const r = int % div;
  const twice = (r < 0n ? -r : r) * 2n;
  if (twice >= div) return q + (int < 0n ? -1n : 1n);
  return q;
}

function scaledToString(int, scale) {
  const neg = int < 0n;
  let s = (neg ? -int : int).toString().padStart(scale + 1, '0');
  if (scale > 0) s = `${s.slice(0, -scale)}.${s.slice(-scale)}`;
  return (neg ? '-' : '') + s;
}

/** Round a decimal half-up to `places`, returning a fixed-point string (e.g. "6649831.13"). */
export function round(v, places = 2) {
  const d = parseDecimal(v);
  if (!d) return null;
  return scaledToString(roundScaled(d.int, d.scale, places), places);
}

/** Exact product of decimals, rounded half-up to `places`. */
export function mul(places, ...values) {
  let int = 1n;
  let scale = 0;
  for (const v of values) {
    const d = parseDecimal(v);
    if (!d) return null;
    int *= d.int;
    scale += d.scale;
  }
  return scaledToString(roundScaled(int, scale, places), places);
}

/** Exact sum of decimals, rounded half-up to `places`. Empty values count as zero. */
export function add(places, ...values) {
  const ds = values.map(parseDecimal).filter(Boolean);
  const scale = Math.max(0, ...ds.map(d => d.scale));
  const int = ds.reduce((acc, d) => acc + d.int * pow10(scale - d.scale), 0n);
  return scaledToString(roundScaled(int, scale, places), places);
}

/** a / b, rounded half-up to `places`; null when b is zero or either is not a number. */
export function div(places, a, b) {
  const da = parseDecimal(a), db = parseDecimal(b);
  if (!da || !db || db.int === 0n) return null;
  let n = da.int * pow10(db.scale + places);
  let d = db.int * pow10(da.scale);
  if (d < 0n) { n = -n; d = -d; }
  let q = n / d;
  const r = n % d;
  if ((r < 0n ? -r : r) * 2n >= d) q += n < 0n ? -1n : 1n;
  return scaledToString(q, places);
}

/** a - b, rounded half-up to `places`. */
export function sub(places, a, b) {
  const db = parseDecimal(b);
  return add(places, a, db ? scaledToString(-db.int, db.scale) : null);
}

/** a * pct / 100, rounded half-up to `places` (one rounding, from the exact product). */
export function percentOf(places, a, pct) {
  return mul(places, a, pct, '0.01');
}

/** Compare two decimals: -1, 0, 1 (null when either is not a number). */
export function cmp(a, b) {
  if (!parseDecimal(a) || !parseDecimal(b)) return null;
  const d = parseDecimal(sub(10, a, b));
  if (!d) return null;
  return d.int === 0n ? 0 : d.int < 0n ? -1 : 1;
}

/**
 * Format a numeric value for a field of type N with `length` total digits and `decimals`
 * places. Returns { text } or { error }. Trailing zeros after the point are dropped.
 */
export function formatNumber(v, length, decimals) {
  const d = parseDecimal(v);
  if (!d) return { error: 'not a number' };
  const places = decimals ?? 0;
  const rounded = roundScaled(d.int, d.scale, places);
  if (d.scale > places && rounded * pow10(d.scale - places) !== d.int) {
    return { error: places ? `more than ${places} decimal places` : 'must be a whole number' };
  }
  let text = scaledToString(rounded, places);
  if (places > 0) text = text.replace(/\.?0+$/, '');
  // Oracle-style N(p,s): p digits in total, s of them after the point.
  const intDigits = text.replace(/^-/, '').split('.')[0].replace(/^0+(?=\d)/, '').length;
  if (length && intDigits > length - places) {
    return { error: `too large (max ${length - places} digits before the decimal point)` };
  }
  return { text };
}

/** Indian-style grouping for display (12,34,567.89). */
export function inr(v, places = 2) {
  const r = round(v, places);
  if (r === null) return '';
  const [i, f] = r.replace('-', '').split('.');
  const last3 = i.slice(-3);
  const rest = i.slice(0, -3).replace(/\B(?=(\d{2})+(?!\d))/g, ',');
  return (r.startsWith('-') ? '-' : '') + (rest ? `${rest},${last3}` : last3) + (f ? `.${f}` : '');
}

/** International grouping for foreign-currency amounts (153,392.65). */
export function fc(v, places = 2) {
  const r = round(v, places);
  if (r === null) return '';
  const [i, f] = r.replace('-', '').split('.');
  return (r.startsWith('-') ? '-' : '') + i.replace(/\B(?=(\d{3})+(?!\d))/g, ',') + (f ? `.${f}` : '');
}
