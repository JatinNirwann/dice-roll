// Benefit rates looked up by HSN from the official schedules, so drawback, RoSCTL and RoDTEP
// rates and caps need not be typed in. The tables in ./data are read from:
//   drawback.json  Drawback All Industry Rates, Notification 77/2023-Customs (N.T.) of 20.10.2023
//                  (e-Gazette copy), checked line by line against a second copy of the schedule.
//                  Tariff item -> [description, unit, rate, cap per unit in INR].
//   rosctl.json    RoSCTL, Ministry of Textiles notification 14/26/2016-IT (Vol.II) of 08.03.2019,
//                  Schedule 1 (State) and 2 (Central), continued unchanged since. Drawback tariff
//                  item -> [state %, state cap, central %, central cap, unit].
//   rodtep.json    RoDTEP, DGFT Appendix 4R (DTA) w.e.f. 10.10.2024 with the tariff-item changes of
//                  Notifications 39/2024-25, 10/2025-26 and 15/2026-27 (w.e.f. 01.05.2026).
//                  HSN (8 digits) -> [% of FOB or 'NIL', cap per UQC, UQC, fixed INR per UQC].
// scripts/rates/README.md says how they were made and how to refresh them.

import DRAWBACK from './data/drawback.json' with { type: 'json' };
import ROSCTL from './data/rosctl.json' with { type: 'json' };
import RODTEP from './data/rodtep.json' with { type: 'json' };

export const RATE_SOURCES = {
  drawback: 'Drawback: All Industry Rates, Notification 77/2023-Customs (N.T.) of 20.10.2023 (chapter 71 jewellery rates change often and are not filled in)',
  rosctl: 'RoSCTL: Ministry of Textiles notification of 08.03.2019, Schedules 1 and 2 (rates continued; scheme extended to 31.12.2026)',
  rodtep: 'RoDTEP: DGFT Appendix 4R (DTA units) with changes up to Notification 15/2026-27 (w.e.f. 01.05.2026); the 50% cut of February 2026 was withdrawn by Notification 66/2025-26, and Notification 41/2026-27 continues these rates to 31.12.2026',
};

const up = (v) => String(v ?? '').trim().toUpperCase();
const digits = (v) => String(v ?? '').replace(/\D/g, '');

/** Units in the schedules, as the customs unit codes (UQC) an invoice line uses. */
const UNIT_UQC = { piece: ['PCS', 'NOS', 'UNT'], pair: ['PRS'], kg: ['KGS'], 'sq. mtrs.': ['SQM'], mt: ['MTS', 'TON'], gms: ['GMS'], u: ['PCS', 'NOS', 'UNT'], pa: ['PRS'], m: ['MTR'], m2: ['SQM'], m3: ['CBM'], l: ['LTR'] };
/** Whether a per-unit cap in `unit` can be applied to a quantity in `uqc`. */
export function sameUnit(unit, uqc) {
  const u = String(unit || '').trim().toLowerCase().replace(/\.$/, '');
  const list = UNIT_UQC[u] || UNIT_UQC[`${u}.`];
  return Boolean(list && list.includes(up(uqc)));
}

const KEYS = Object.keys(DRAWBACK);
/** Headings and sub-headings that are split into lines of their own. */
const HAS_PARTS = new Set(KEYS.flatMap(k => [k.slice(0, 4), k.slice(0, 6)].filter(p => p !== k && p.length < k.length)));

const pct = (r) => { const m = String(r || '').match(/^(\d+(?:\.\d+)?)\s*%$/); return m ? m[1] : null; };
const isNil = (r) => /^nil$/i.test(String(r || '').trim());

/** A drawback schedule entry with the heading and sub-heading it sits under. */
export function drawbackEntry(item) {
  const key = digits(item);
  const e = DRAWBACK[key];
  if (!e) return null;
  const [desc, unit, rate, cap] = e;
  const context = [];
  if (key.length >= 6 && DRAWBACK[key.slice(0, 4)]) context.push(DRAWBACK[key.slice(0, 4)][0]);
  if (key.length === 8 && DRAWBACK[key.slice(0, 6)]) context.push(DRAWBACK[key.slice(0, 6)][0]);
  const percent = pct(rate);
  return {
    item: key, serial: `${key}B`, description: desc, context, unit, rate, cap,
    percent: percent ?? (isNil(rate) ? '0' : null),
    special: !percent && !isNil(rate) && Boolean(rate),   // e.g. "₹20" per MT, jewellery per gram
    text: [...context.slice(-1), desc].join(': '),
  };
}

// words that tell schedule lines apart; an invoice line that lacks them should not match them
const DISTINCT = ['BLEND', 'SPANDEX', 'LYCRA', 'ELASTANE', 'WOOL', 'SILK', 'MAN MADE', 'COATED', 'POLYURETHANE', 'LEATHER', 'KNITTED', 'CROCHETED', 'BABIES', 'SPORTS', 'SUIT', 'JACKET'];
// material and wearer words: they narrow the line down but do not say what the goods are
const GENERIC = new Set(['COTTON', 'MAN MADE', 'WOOL', 'SILK', 'WOMEN', 'MEN', 'GIRL', 'BOY', 'BLEND', 'FIBRE', 'FIBRES', 'TEXTILE', 'OTHER', 'OTHERS']);
const SYNONYMS = { LADIES: 'WOMEN', LADY: 'WOMEN', WOMENS: 'WOMEN', MENS: 'MEN', GENTS: 'MEN', BOYS: 'BOY', GIRLS: 'GIRL', POLYESTER: 'MAN MADE', SYNTHETIC: 'SYNTHETIC', NYLON: 'MAN MADE', VISCOSE: 'MAN MADE', RAYON: 'MAN MADE', MMF: 'MAN MADE', ACRYLIC: 'MAN MADE', FROCK: 'DRESS', GOWN: 'DRESS', PANT: 'TROUSER', PANTS: 'TROUSER', JEANS: 'TROUSER', SHOE: 'SHOE', SNEAKERS: 'SHOE', TSHIRT: 'T-SHIRT', TEE: 'T-SHIRT', HOSIERY: 'KNITTED' };
function stem(w) {
  if (/SS$/.test(w)) return w;
  if (/IES$/.test(w)) return w.replace(/IES$/, 'Y');
  if (/(SS|X|Z|CH|SH)ES$/.test(w)) return w.slice(0, -2);
  return w.replace(/S$/, '');
}
function words(text) {
  return up(text).replace(/[^A-Z0-9% -]+/g, ' ').split(/\s+/).filter(w => w.length >= 3 && !/^\d+%?$/.test(w)).map(w => SYNONYMS[w] || w);
}

/**
 * Drawback schedule lines an item can fall under: every rated line of its 4-digit heading (the
 * schedule matches the tariff only at that level), best match with the invoice description
 * first. Each option: { item, serial ("62040301B"), text, unit, rate, cap, score }.
 */
export function drawbackOptions(hsn, description = '') {
  const h = digits(hsn).slice(0, 4);
  if (h.length < 4) return [];
  const inv = words(description);
  const invText = ` ${inv.join(' ')} `;
  // when a heading is split only by material (no sub-headings), the heading itself names the goods
  const headingStems = new Set(words(DRAWBACK[h]?.[0] || '').map(stem));
  const headingHit = inv.some(w => !GENERIC.has(w) && headingStems.has(stem(w)));
  const bySubheading = KEYS.some(k => k.length === 8 && k.startsWith(h));
  const out = [];
  for (const key of KEYS) {
    if (!key.startsWith(h) || HAS_PARTS.has(key)) continue;   // only the lines that carry a rate
    const e = drawbackEntry(key);
    if (!e.rate) continue;
    // the 4-digit heading is the same for every option, so only the sub-heading and line count
    const optText = ` ${words([...e.context.slice(key.length === 8 ? 1 : e.context.length), e.description].join(' ')).join(' ')} `;
    const optStems = new Set(optText.trim().split(' ').map(stem));
    let score = 0, typeHit = false;
    for (const w of new Set(inv)) {
      if (!(optStems.has(stem(w)) || (w.includes(' ') && optText.includes(` ${w} `)))) continue;
      score += w === 'COTTON' || w === 'MAN MADE' ? 2 : 1;
      if (!GENERIC.has(w)) typeHit = true;
    }
    for (const d of DISTINCT) if (optText.includes(` ${d}`) && !invText.includes(` ${d}`)) score -= 2;
    if (/\bOTHERS?\b/.test(up([e.description, ...e.context.slice(1)].join(' ')))) score -= 0.5; // "Others" only when nothing fits better
    out.push({ ...e, score, typeHit: typeHit || (!bySubheading && headingHit) });
  }
  return out.sort((a, b) => b.score - a.score || a.item.localeCompare(b.item));
}

/**
 * The drawback line to suggest for an item: the best match, only when it matched the kind of
 * goods (not just the material) and nothing else scored as well. Otherwise null: the options
 * are offered for the CHA to choose from.
 */
export function suggestedDrawback(hsn, description) {
  const [best, next] = drawbackOptions(hsn, description);
  if (!best) return null;
  if (!next) return best;
  return best.typeHit && best.score > next.score ? best : null;
}

/** RoSCTL rates for a drawback tariff item (apparel and made-ups, chapters 61 to 63). */
export function rosctlFor(item) {
  const r = ROSCTL[digits(item)];
  if (!r) return null;
  const [state, stateCap, central, centralCap, unit] = r;
  return { state, stateCap, central, centralCap, unit };
}

/** RoDTEP rate for an 8-digit HSN, or null when the item is not in Appendix 4R. */
export function rodtepFor(hsn) {
  const r = RODTEP[digits(hsn)];
  if (!r) return null;
  const [rate, cap, uqc, fixed] = r;
  return { percent: rate === 'NIL' ? '0' : rate || null, cap, uqc, fixed: fixed || null, nil: rate === 'NIL' };
}

/** The scheme codes under which RoSCTL is claimed (with drawback). */
export const ROSCTL_SCHEMES = new Set(['60', '61', '64', '65']);
