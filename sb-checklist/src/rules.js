// Format checks for Indian customs / tax identifiers used on a Shipping Bill.
// Each returns null when the value is acceptable, or a short message explaining the problem.

const GST_CHARS = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';

/** GSTIN check character (mod-36 scheme published by GSTN). */
export function gstinCheckChar(first14) {
  let sum = 0;
  for (let i = 0; i < 14; i++) {
    const v = GST_CHARS.indexOf(first14[i]);
    if (v < 0) return null;
    const p = v * (i % 2 === 0 ? 1 : 2);
    sum += Math.floor(p / 36) + (p % 36);
  }
  return GST_CHARS[(36 - (sum % 36)) % 36];
}

export const PAN_RE = /^[A-Z]{5}\d{4}[A-Z]$/;

export function checkPan(v) {
  return PAN_RE.test(v) ? null : 'PAN should be 5 letters, 4 digits, 1 letter (e.g. ABCDE1234F).';
}

export function checkGstin(v) {
  if (!/^\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/.test(v)) {
    return 'GSTIN should be 15 characters: 2-digit state code, PAN, entity number, Z, check character.';
  }
  const expected = gstinCheckChar(v.slice(0, 14));
  return expected === v[14] ? null : `GSTIN check character is wrong (expected ${expected}). Check for a typo.`;
}

/** IEC is 10 characters; since 2018 it is normally the PAN, older IECs are 10 digits. */
export function checkIec(v) {
  return /^[A-Z0-9]{10}$/.test(v) ? null : 'IEC should be 10 letters/digits (normally the PAN).';
}

/** Customs Broker licence code, e.g. ABCDE1234FCH001, or SELFSUBMITCH001 for exporter self-filing. */
export function checkCbLicence(v) {
  if (v === 'SELFSUBMITCH001') return null;
  return /^[A-Z]{5}\d{4}[A-Z]CH\d{3}$/.test(v)
    ? null
    : 'CB licence code is usually the PAN followed by CH and 3 digits (e.g. ABCDE1234FCH001), or SELFSUBMITCH001 when the exporter files directly.';
}

/** Customs location / port code: 2-letter country + 3 or 4 characters (INTKD6, INNSA1, MYPKG). */
export function checkPortCode(v) {
  return /^[A-Z]{2}[A-Z0-9]{3,4}$/.test(v) ? null : 'Port code should be a country code plus 3-4 characters (e.g. INNSA1, MYPKG).';
}

export function checkCountry(v) {
  return /^[A-Z]{2}$/.test(v) ? null : 'Country code should be 2 letters (ISO), e.g. AE, MY, US.';
}

export function checkCurrency(v) {
  return /^[A-Z]{3}$/.test(v) ? null : 'Currency code should be 3 letters, e.g. USD, EUR, INR.';
}

export function checkRitc(v) {
  return /^\d{8}$/.test(v) ? null : 'RITC / ITC-HS code should be exactly 8 digits.';
}

/** eSANCHIT Image Reference Number: 16 digits (the first 8 are normally the upload date). */
export function checkIrn(v) {
  return /^\d{16}$/.test(v) ? null : 'eSANCHIT IRN should be exactly 16 digits.';
}

/**
 * Transport mode implied by an Indian customs location code's last character.
 * 1 = sea port, 4 = air cargo, 6 = ICD. Anything else is left as unknown.
 */
export function siteMode(code) {
  const last = (code || '').slice(-1);
  return { 1: 'sea', 4: 'air', 6: 'icd' }[last] || 'unknown';
}

/** PAN embedded in a GSTIN (characters 3-12). */
export const panOfGstin = (gstin) => (gstin || '').slice(2, 12);
