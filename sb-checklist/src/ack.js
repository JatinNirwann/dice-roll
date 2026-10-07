// Parser for the reply files ICEGATE sends back after a Shipping Bill is filed:
//   .ack   CHCAE02 positive acknowledgement (SB number assigned)
//   .nak   CHCAE02 negative acknowledgement (rejected, with reasons)
//   .qry   CHCAE03 query raised by Customs
//   .grack CHCAE06 goods registration acknowledgement
// Layouts follow "ICES 1.5 CHA-Customs Message Exchange - Exports, Message Format v3.5".

export const FS = '\x1d';

const SIGNATURE_RE = /<START-SIGNATURE>([\s\S]*?)<\/START-SIGNATURE>/;
const CERT_RE = /<START-CERTIFICATE>([\s\S]*?)<\/START-CERTIFICATE>/;
const SIGNER_RE = /<SIGNER-VERSION>([\s\S]*?)<\/SIGNER-VERSION>/;

/** DDMMYYYY or YYYYMMDD -> ISO yyyy-mm-dd; returns null when the value is not a plausible date. */
export function parseDate(s) {
  if (!/^\d{8}$/.test(s || '')) return null;
  const tryIso = (y, m, d) => {
    const dt = new Date(Date.UTC(+y, +m - 1, +d));
    return dt.getUTCFullYear() === +y && dt.getUTCMonth() === +m - 1 && dt.getUTCDate() === +d
      ? `${y}-${m}-${d}` : null;
  };
  // Prefer YYYYMMDD when the first four digits look like a year.
  if (/^(19|20)\d\d/.test(s)) {
    const iso = tryIso(s.slice(0, 4), s.slice(4, 6), s.slice(6, 8));
    if (iso) return iso;
  }
  return tryIso(s.slice(4, 8), s.slice(2, 4), s.slice(0, 2));
}

function parseHeader(fields) {
  // HREC^]ZZ^]<sender>^]ZZ^]<receiver>^]<version>^]<T|P>^]^]<message id>^]<control no>^]<date>^]<time>
  const [, , sender, , receiver, version, mode, , messageId, controlNo, date, time] = fields;
  return {
    sender, receiver, version, mode,
    production: mode === 'P',
    messageId, controlNo,
    date: parseDate(date),
    time: time && /^\d{4}$/.test(time) ? `${time.slice(0, 2)}:${time.slice(2)}` : time || null,
  };
}

/**
 * Split a CHCAE02 body record into its fields. The spec lists a CHA/IEC code after the
 * custom house code, but live replies have been seen without it, so locate the job date
 * (the first 8-digit date) and work outward from there.
 */
function splitAckRecord(fields) {
  const dateIdx = fields.findIndex((f, i) => i >= 2 && parseDate(f));
  if (dateIdx < 0) return null;
  return {
    customHouse: fields[0],
    chaOrIec: dateIdx >= 3 ? fields[1] : null,
    jobNo: fields[dateIdx - 1],
    jobDate: parseDate(fields[dateIdx]),
    rest: fields.slice(dateIdx + 1),
  };
}

function splitReasons(text) {
  return (text || '').split(';').map(s => s.trim()).filter(Boolean);
}

/** Pull CN / validity out of the base64 DER certificate without a crypto library. */
export function describeCertificate(b64) {
  let bytes;
  try {
    const bin = typeof atob === 'function' ? atob(b64.replace(/\s+/g, '')) : Buffer.from(b64, 'base64').toString('binary');
    bytes = Uint8Array.from(bin, c => c.charCodeAt(0));
  } catch {
    return null;
  }
  const read = (pos) => {
    const tag = bytes[pos];
    let len = bytes[pos + 1];
    let hdr = 2;
    if (len & 0x80) {
      const n = len & 0x7f;
      len = 0;
      for (let i = 0; i < n; i++) len = (len << 8) | bytes[pos + 2 + i];
      hdr += n;
    }
    return { tag, start: pos + hdr, end: pos + hdr + len };
  };
  const children = (node) => {
    const out = [];
    for (let p = node.start; p < node.end;) { const c = read(p); out.push(c); p = c.end; }
    return out;
  };
  const text = (node) => String.fromCharCode(...bytes.slice(node.start, node.end));
  const oid = (node) => Array.from(bytes.slice(node.start, node.end)).join('.');
  const CN = '85.4.3'; // 2.5.4.3 encoded as bytes 0x55 0x04 0x03
  const O = '85.4.10';
  const nameOf = (nameNode) => {
    const out = {};
    for (const rdn of children(nameNode)) {
      for (const atv of children(rdn)) {
        const [type, value] = children(atv);
        const key = oid(type);
        if (key === CN) out.cn = text(value);
        if (key === O) out.o = text(value);
      }
    }
    return out;
  };
  const utc = (node) => {
    const s = text(node);
    const m = node.tag === 0x17 ? s.match(/^(\d\d)(\d\d)(\d\d)/) : s.match(/^(\d{4})(\d\d)(\d\d)/);
    if (!m) return null;
    const y = m[1].length === 2 ? (+m[1] >= 50 ? '19' : '20') + m[1] : m[1];
    return `${y}-${m[2]}-${m[3]}`;
  };
  try {
    const cert = read(0);
    const tbs = children(cert)[0];
    let parts = children(tbs);
    if (parts[0].tag === 0xa0) parts = parts.slice(1); // explicit version
    const [, , issuer, validity, subject] = parts;
    const [from, to] = children(validity);
    return { subject: nameOf(subject), issuer: nameOf(issuer), validFrom: utc(from), validTo: utc(to) };
  } catch {
    return null;
  }
}

/**
 * Parse a reply file. `name` (optional) is the file name; its extension decides the kind
 * when the header does not.
 */
export function parseReply(content, name = '') {
  const text = String(content).replace(/^﻿/, '');
  const signature = text.match(SIGNATURE_RE)?.[1]?.trim() || null;
  const certificate = text.match(CERT_RE)?.[1]?.trim() || null;
  const signerVersion = text.match(SIGNER_RE)?.[1]?.trim() || null;

  const lines = text.split(/\r?\n/).filter(l => l.trim() && !l.startsWith('<'));
  const headerLine = lines.find(l => l.startsWith('HREC'));
  const trailerLine = lines.find(l => l.startsWith('TREC'));
  const body = lines.filter(l => l !== headerLine && l !== trailerLine).map(l => l.split(FS));

  const header = headerLine ? parseHeader(headerLine.split(FS)) : null;
  const trailerControlNo = trailerLine ? trailerLine.split(FS)[1] : null;
  const ext = (name.match(/\.([a-z]+)$/i)?.[1] || '').toLowerCase();

  let kind = 'unknown';
  if (ext === 'ack' || ext === 'nak' || ext === 'qry' || ext === 'grack') kind = ext;
  else if (header?.messageId === 'CHCAE03') kind = 'qry';
  else if (header?.messageId === 'CHCAE06') kind = 'grack';
  else if (header?.messageId === 'CHCAE02') {
    // .ack bodies carry an SB number + date after the job date; .nak bodies carry free text.
    const first = body[0] && splitAckRecord(body[0]);
    kind = first && first.rest.length >= 2 && /^\d{1,7}$/.test(first.rest[0]) && parseDate(first.rest[1]) ? 'ack' : 'nak';
  }

  const records = [];
  for (const f of body) {
    if (kind === 'ack' || kind === 'nak') {
      const r = splitAckRecord(f);
      if (!r) { records.push({ raw: f }); continue; }
      const { rest, ...base } = r;
      if (kind === 'ack') {
        records.push({ ...base, sbNo: rest[0] || null, sbDate: parseDate(rest[1]), sbType: rest[2] || null });
      } else {
        records.push({ ...base, reasons: splitReasons(rest.join(' ')) });
      }
    } else if (kind === 'qry') {
      const [, customHouse, sbNo, sbDate, iec, chaCode, queryNo, queryDate, ...q] = f;
      records.push({ customHouse, sbNo, sbDate: parseDate(sbDate), iec, chaCode, queryNo, queryDate: parseDate(queryDate), query: q.join(' ').trim() });
    } else if (kind === 'grack') {
      const [customHouse, sbNo, sbDate, ...reasons] = f;
      records.push({ customHouse, sbNo, sbDate: parseDate(sbDate), reasons: splitReasons(reasons.join(' ')) });
    } else {
      records.push({ raw: f });
    }
  }

  const warnings = [];
  if (!header) warnings.push('No HREC header line found.');
  if (!trailerLine) warnings.push('No TREC trailer line found.');
  if (header && trailerControlNo && header.controlNo !== trailerControlNo) {
    warnings.push(`Header control number ${header.controlNo} does not match trailer ${trailerControlNo}.`);
  }

  return {
    kind, header, trailerControlNo, records, warnings,
    signed: Boolean(signature),
    signerVersion,
    certificate: certificate ? describeCertificate(certificate) : null,
    explanations: explainReasons(records.flatMap(r => r.reasons || [])),
  };
}

// Plain-language help for rejection reasons. Each entry is grounded in a rule from the
// message-format spec or the eSANCHIT procedure, not guessed from error codes.
const EXPLAIN = [
  {
    test: /IRN|image reference|supporting doc/i,
    title: 'eSANCHIT supporting document did not match',
    help: 'The IRN quoted in the supporting-documents table must exist on eSANCHIT and must have been uploaded by the ICEGATE ID given in that same row. Log in to ICEGATE with that ID and confirm the IRN is listed under your uploads. If another ID uploaded it, either put that ID in the row or re-upload under the filing ID and use the new IRN.',
  },
  {
    test: /\bIEC\b|IE ?code|importer exporter code/i,
    title: 'IEC problem',
    help: 'ICES accepts a Shipping Bill only after the IEC details have been received from DGFT. Check that the IEC is correct, active and updated on DGFT, and that the branch serial number matches the IEC branch.',
  },
  {
    test: /GSTN|GSTIN/i,
    title: 'GSTIN problem',
    help: 'When GSTN Type is GSN, the PAN inside the GSTIN must be the same as the PAN of the IEC. GSG and GSD may be used only with the generic Government / Diplomat IECs.',
  },
  {
    test: /currency|exchange/i,
    title: 'Currency / exchange-rate problem',
    help: 'Use codes from the Customs currency directory. The EXCHANGE table needs one row per currency used in the SB. For non-standard currencies, Unit in Rs, Rate and Effective Date are mandatory.',
  },
  {
    test: /port/i,
    title: 'Port code problem',
    help: 'Port of loading, port of discharge and port of final destination must be 6-character codes from the Customs port directory.',
  },
  {
    test: /RITC|ITC ?HS|CTH|tariff/i,
    title: 'Tariff item (RITC) problem',
    help: 'RITC / ITC-HS must be a valid 8-digit code in the current tariff, and the scheme code must allow it.',
  },
];

export function explainReasons(reasons) {
  const out = [];
  for (const reason of reasons) {
    const hit = EXPLAIN.find(e => e.test.test(reason));
    if (hit) out.push({ reason, title: hit.title, help: hit.help });
  }
  return out;
}
