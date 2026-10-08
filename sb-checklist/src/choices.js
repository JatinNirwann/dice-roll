// The fields of the CB's Shipping Bill checklist that a draft made from an invoice leaves blank
// or fills by suggestion, under the labels the checklist itself prints, with the options each
// coded field takes and what every option means. One list drives the "to fill or confirm" page
// of the checklist PDF and the choices offered in the app, so both say the same thing.

import { GST_STATES, COUNTRIES, portName } from './lookups.js';
import { drawbackOptions, drawbackEntry } from './rates.js';
import DISTRICT_LIST from './data/districts.json' with { type: 'json' };

const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const up = (v) => String(v ?? '').trim().toUpperCase();
const keyOf = (r) => `${Number(r.invoice_sr_no)}/${Number(r.item_sr_no)}`;

/** Options of the coded fields on the checklist, with what each code means. */
export const OPTIONS = {
  gstnType: [
    { code: 'GSN', meaning: 'GSTIN of a normal registered person (most exporters)' },
    { code: 'GSG', meaning: 'GSTIN of a government entity' },
    { code: 'GSD', meaning: 'GSTIN (UIN) of a diplomatic mission' },
    { code: 'PAN', meaning: 'PAN given instead of a GSTIN (not GST-registered)' },
  ],
  exporterClass: [
    { code: 'R', meaning: 'Merchant exporter: buys the goods and exports them' },
    { code: 'F', meaning: 'Manufacturer exporter: makes the goods it exports' },
  ],
  natureOfCargo: [
    { code: 'C', meaning: 'Containerised: goes in a container (FCL or LCL)' },
    { code: 'CP', meaning: 'Containerised and packaged: part in containers, part as loose packages' },
    { code: 'P', meaning: 'Packaged, not in a container (the only choice at air cargo)' },
    { code: 'LB', meaning: 'Liquid bulk' },
    { code: 'DB', meaning: 'Dry bulk' },
  ],
  natureOfContract: [
    { code: 'FOB', meaning: 'Free on board: price does not include freight or insurance' },
    { code: 'CF', meaning: 'Cost and freight (CFR, C&F): price includes freight' },
    { code: 'CI', meaning: 'Cost and insurance: price includes insurance' },
    { code: 'CIF', meaning: 'Cost, insurance and freight: price includes both' },
  ],
  addFreight: [
    { code: 'N', meaning: 'Unit price includes neither freight nor insurance (FOB prices)' },
    { code: 'F', meaning: 'Unit price includes freight' },
    { code: 'I', meaning: 'Unit price includes insurance' },
    { code: 'B', meaning: 'Unit price includes both freight and insurance' },
  ],
  natureOfPayment: [
    { code: 'DA', meaning: 'Documents against acceptance: buyer pays later, after the payment period' },
    { code: 'DP', meaning: 'Documents against payment: buyer pays to get the documents' },
    { code: 'LC', meaning: 'Letter of credit: buyer\'s bank guarantees payment' },
    { code: 'AP', meaning: 'Advance payment: paid before shipment' },
    { code: 'NA', meaning: 'Not applicable (e.g. free samples, no payment)' },
  ],
  // ICEGATE scheme code master ("Scheme code for various export promotion schemes"): the
  // codes used on ordinary commercial exports. RoDTEP has no scheme code: it is claimed on the
  // Single Window RDT row.
  scheme: [
    { code: '00', meaning: 'Free shipping bill (paid in foreign exchange): no export benefit claimed' },
    { code: '19', meaning: 'Drawback only, at the All Industry Rate' },
    { code: '60', meaning: 'Drawback and RoSCTL: apparel and made-ups (chapters 61-63)' },
    { code: '61', meaning: 'EPCG, drawback and RoSCTL (apparel and made-ups)' },
    { code: '64', meaning: 'Drawback, Special Advance Authorisation (4.04A) and RoSCTL (lower rates, serial with D)' },
    { code: '03', meaning: 'Advance Authorisation: export obligation, no drawback' },
    { code: '41', meaning: 'Drawback and Advance Authorisation' },
    { code: '43', meaning: 'Drawback and zero-duty EPCG export obligation' },
    { code: '21', meaning: 'Export by an EOU / SEZ / EHTP / STP unit' },
    { code: '98', meaning: 'Free shipping bill paid in Indian rupees' },
    { code: '99', meaning: 'NFEI: no foreign exchange involved (free samples, gifts, replacements)' },
  ],
  rewardItem: [
    { code: 'Y', meaning: 'Reward availed on this item' },
    { code: 'N', meaning: 'Reward not availed' },
  ],
  // JNCH Public Notice 80/2017 (end-use codes, same list as for imports): the general ones
  endUse: [
    { code: 'GNX100', meaning: 'For consumer use under commercial distribution: the buyer sells on, wholesale or retail' },
    { code: 'GNX200', meaning: 'For commercial assembly or processing: the buyer makes things with it or uses it (actual user)' },
    { code: 'GNX600', meaning: 'For repair or refurbishing (defective or second-hand goods)' },
    { code: 'GNX650', meaning: 'For recycling or recovery' },
    { code: 'GNX700', meaning: 'For public display or exhibition' },
    { code: 'GNX810', meaning: 'For research and development (other than biomedical)' },
  ],
  igstPayment: [
    { code: 'LUT', meaning: 'Exported under LUT or bond: no IGST paid' },
    { code: 'P', meaning: 'IGST paid on export (refund claimed)' },
    { code: 'NA', meaning: 'Not applicable' },
  ],
  // JNCH Public Notice 22/2020, Annexure A: export under a trade agreement, or not
  ept: [
    { code: 'NCPTI', meaning: 'Preferential trade benefit not claimed at the importing country (no FTA certificate of origin)' },
    { code: 'CECAMY', meaning: 'India-Malaysia CECA: the buyer claims the agreement duty rate' },
    { code: 'CEPASEA', meaning: 'India-ASEAN agreement: the buyer claims the agreement duty rate' },
    { code: 'CEPASG', meaning: 'India-Singapore CECA' },
    { code: 'CEPAJP', meaning: 'India-Japan CEPA' },
    { code: 'CEPAKR', meaning: 'India-Korea CEPA' },
    { code: 'FTA0SA', meaning: 'SAFTA (South Asian Free Trade Area)' },
    { code: 'PTAAPTA', meaning: 'Asia Pacific Trade Agreement (APTA)' },
  ],
  rdt: [
    { code: 'RODTEPY', meaning: 'RoDTEP claimed on this item (cannot be changed after the EGM)' },
    { code: 'RODTEPN', meaning: 'RoDTEP not claimed' },
  ],
};

/** District of origin (Single Window DOO) codes by state code: the customs list of State and
 * District codes (JNCH Public Notice 22/2020, Annexure A). */
export const DISTRICTS = Object.fromEntries(Object.entries(DISTRICT_LIST).map(([state, list]) => [state, list.map(([code, name]) => ({ code, meaning: name }))]));

/** Plain meanings of the abbreviations and codes printed on the checklist. */
export const GLOSSARY = [];

/** "3.0%, max INR 48.6 per PCS" */
function rateText(rate, cap, unit) {
  const r = blank(rate) || rate === '%' ? '' : String(rate);
  const c = blank(cap) ? '' : `max INR ${cap} per ${String(unit || 'unit').toLowerCase().replace(/\.$/, '')}`;
  return [r, c].filter(Boolean).join(', ') || 'rate not given';
}

/** Meaning of `code` among `options`, or ''. */
export const meaningOf = (options, code) => options?.find(o => o.code === up(code))?.meaning || '';

/**
 * The checklist fields still to fill in (blank) or to confirm (suggested from the invoice), in
 * the order the checklist prints them. Item questions asked of several items become one row
 * ("Items 2, 3: Scheme"). Each row: { section, label, status: 'fill'|'confirm', value, options,
 * note }.
 */
export function checklistFields(job) {
  const sb = job.records.SB?.[0] || {};
  const inv = job.records.INVOICE?.[0] || {};
  const cur = up(inv.invoice_currency);
  const ex = (job.records.EXCHANGE || []).find(e => up(e.currency_code) === cur) || job.records.EXCHANGE?.[0] || {};
  const prov = job.extra?.provenance || {};
  const names = job.extra?.names || {};
  const rows = [];
  const add = (section, label, value, provKey, { options = null, note = '', always = false } = {}) => {
    const status = blank(value) ? 'fill' : prov[provKey] === 'suggested' || always ? 'confirm' : null;
    if (status) rows.push({ section, label, status, value: blank(value) ? '' : String(value), options, note });
  };
  const port = (code) => (blank(code) ? '' : `${names[up(code)] || portName(code) || ''} (${up(code)})`.trim());
  const country = (code) => (blank(code) ? '' : `${COUNTRIES[up(code)]?.[0] || up(code)} (${up(code)})`);
  const state = blank(sb.state_of_origin) ? '' : String(sb.state_of_origin).trim().padStart(2, '0');

  add('Exporter details', 'Branch Code', sb.branch_sr_no, 'SB.branch_sr_no', { note: 'IEC branch serial number: 0 for the main office.' });
  add('Exporter details', 'GSN (GSTIN type)', sb.gstn_type, 'SB.gstn_type', { options: OPTIONS.gstnType });
  add('Marks & Nos', 'Marks & Nos', sb.marks_and_numbers, 'SB.marks_and_numbers', { note: 'Text CHAs use when RoDTEP / RoSCTL is claimed.' });
  add('Shipment', 'Port of Loading', port(sb.port_of_loading), 'SB.port_of_loading', { note: 'Code looked up from the port name on the invoice.' });
  add('Shipment', 'State', state && `${GST_STATES[state] || ''} (${state})`.trim(), 'SB.state_of_origin', { note: 'From the first two digits of the GSTIN.' });
  add('Shipment', 'Country of Dest.', country(sb.country_of_final_destination), 'SB.country_of_final_destination');
  add('Shipment', 'Port of Dest.', port(sb.port_of_final_destination), 'SB.port_of_final_destination');
  add('Shipment', 'Country of Disch.', country(sb.country_of_discharge), 'SB.country_of_discharge');
  add('Shipment', 'Port of Discharge', port(sb.port_of_discharge), 'SB.port_of_discharge');
  add('Shipment', 'AD Code', sb.ad_code, 'SB.ad_code', { note: 'Bank branch code (7 digits) where export money comes in; must be registered at this port.' });
  add('Shipment', 'Merchant/Manufacturer R/F', sb.exporter_class, 'SB.exporter_class', { options: OPTIONS.exporterClass });
  add('Shipment', 'Total Pkgs.', sb.total_packages, 'SB.total_packages');
  add('Shipment', 'Net Wt.', sb.net_weight, 'SB.net_weight');
  add('Shipment', 'Gross Wt.', sb.gross_weight, 'SB.gross_weight');
  add('Shipment', 'Nature of Cargo', sb.nature_of_cargo, 'SB.nature_of_cargo', { options: OPTIONS.natureOfCargo });
  add('Invoice details', 'Inv. No.', inv.invoice_no, 'INVOICE.0.invoice_no');
  add('Invoice details', 'Inv Date', inv.invoice_date, 'INVOICE.0.invoice_date');
  add('Invoice details', 'Nature of Contract', inv.nature_of_contract, 'INVOICE.0.nature_of_contract', { options: OPTIONS.natureOfContract });
  add('Invoice details', 'Inv Curr', inv.invoice_currency, 'INVOICE.0.invoice_currency');
  add('Invoice details', 'Add Freight', inv.add_freight, 'INVOICE.0.add_freight', { options: OPTIONS.addFreight });
  add('Invoice details', 'Nature Of (payment)', inv.nature_of_payment, 'INVOICE.0.nature_of_payment', { options: OPTIONS.natureOfPayment });
  add('Invoice details', 'Payment Prd', inv.payment_period_days, 'INVOICE.0.payment_period_days', { note: 'Days the buyer has to pay, e.g. 180 for DA 180 days.' });
  if (cur !== 'INR') {
    add('Invoice details', 'Exchange Rate', ex.rate, 'EXCHANGE.0.rate', {
      note: prov['EXCHANGE.0.rate'] === 'suggested' ? 'Worked out from the invoice\'s INR and foreign totals; use the customs notified rate.' : `Customs notified rate for 1 ${cur || 'unit of the invoice currency'} (export), for the date of filing.`,
    });
  }

  // item questions, merged across items
  const itemRows = [];
  const items = job.records.ITEM || [];
  items.forEach((it, n) => {
    const k = keyOf(it);
    const addItem = (label, value, provKey, opts = {}) => {
      const status = blank(value) ? 'fill' : prov[provKey] === 'suggested' ? 'confirm' : null;
      if (status) itemRows.push({ sr: it.item_sr_no, section: 'Items', label, status, value: blank(value) ? '' : String(value), options: opts.options || null, note: opts.note || '' });
    };
    addItem('RITC', it.ritc_code, `ITEM.${n}.ritc_code`, { note: '8-digit ITC-HS code.' });
    addItem('Quantity', it.quantity, `ITEM.${n}.quantity`);
    addItem('Unit', it.unit_of_measurement, `ITEM.${n}.unit_of_measurement`, { note: 'Unit code for the unit printed on the invoice (PCS, PRS, KGS...).' });
    addItem('Unit Price', it.unit_price, `ITEM.${n}.unit_price`);
    addItem('Scheme', it.scheme_code, `ITEM.${n}.scheme_code`, { options: OPTIONS.scheme, note: blank(it.scheme_code) ? '' : 'Suggested from the HSN chapter: 60 for apparel and made-ups (chapters 61-63), else 19.' });
    addItem('REWARD ITEM', it.reward_item, `ITEM.${n}.reward_item`, { options: OPTIONS.rewardItem });
    addItem('PMV(INR)', it.pmv, `ITEM.${n}.pmv`, { note: 'Present market value of one unit in India; CHAs usually put unit price x exchange rate.' });
    addItem('End use', it.end_use, `ITEM.${n}.end_use`, { options: OPTIONS.endUse });
    addItem('IGST Payment', it.igst_payment_status, `ITEM.${n}.igst_payment_status`, {
      options: OPTIONS.igstPayment,
      note: blank(it.igst_payment_status) ? '' : up(it.igst_payment_status) === 'LUT' ? 'The invoice shows no IGST.' : 'The invoice shows IGST.',
    });
    const dbk = (job.records.DBK || []).find(d => keyOf(d) === k);
    const scheme = String(it.scheme_code || '').trim().padStart(2, '0');
    const x = job.extra?.items?.[k] || {};
    const xp = (f) => `extra.items.${k}.${f}`;
    const desc = [it.description_1, it.description_2, it.description_3].join(' ');
    if (blank(it.scheme_code) || ['19', '60'].includes(scheme) || dbk) {
      // the schedule lines this item can fall under, each with what it covers and its rate
      const lines = drawbackOptions(it.ritc_code, desc).slice(0, 6);
      const serial = up(dbk?.dbk_serial_no);
      if (serial && !lines.some(o => o.serial === serial)) {
        const e = drawbackEntry(serial.replace(/[A-Z]+$/, ''));
        if (e) lines.unshift({ ...e, serial });
      }
      addItem('DrawBack (serial no.)', serial, `DBK.${k}.dbk_serial_no`, {
        options: lines.length ? lines.map(o => ({ code: o.serial, meaning: `${o.text} - ${rateText(o.rate, o.cap, o.unit)}` })) : null,
        note: lines.length ? 'Drawback schedule line, with "B" for the normal rate.' : 'Drawback schedule serial no. for this item, e.g. 62040301B.',
      });
      const rateKey = !blank(x.dbkPercent) ? xp('dbkPercent') : xp('dbkRate');
      addItem('DrawBack (rate)', blank(x.dbkPercent) && blank(x.dbkRate) ? '' : rateText(blank(x.dbkPercent) ? '' : `${x.dbkPercent}%`, x.dbkRate, it.unit_of_measurement), rateKey, {
        note: blank(x.dbkPercent) && blank(x.dbkRate) ? 'Rate from the drawback schedule: % of FOB and / or a cap in INR per unit.' : 'From the drawback schedule line; the lower of the % and the cap applies.',
      });
    }
    // the ROSCTL value under invoice details: RoSCTL for scheme 60, RoDTEP for other claims
    const rosctl = !blank(x.rosctlState) || !blank(x.rosctlCentral);
    if (rosctl) {
      addItem('ROSCTL (rate)', `State ${rateText(`${x.rosctlState}%`, x.rosctlStateCap, it.unit_of_measurement)} + Central ${rateText(`${x.rosctlCentral}%`, x.rosctlCentralCap, it.unit_of_measurement)}`, xp('rosctlState'), {
        note: 'RoSCTL schedules 1 (State) and 2 (Central); each part up to its own cap.',
      });
    } else if (!blank(x.rodtepPercent) || !blank(x.rodtepRate)) {
      addItem('ROSCTL (rate)', `RoDTEP ${rateText(blank(x.rodtepPercent) ? '' : `${x.rodtepPercent}%`, x.rodtepRate, it.unit_of_measurement)}`, !blank(x.rodtepPercent) ? xp('rodtepPercent') : xp('rodtepRate'), {
        note: 'RoDTEP rate from Appendix 4R for this HSN.',
      });
    } else if (scheme === '60' || up(it.reward_item) === 'Y') {
      addItem('ROSCTL (rate)', '', '', { note: scheme === '60' ? 'RoSCTL rate (% of FOB) for this item.' : ['61', '62', '63'].includes(String(it.ritc_code || '').slice(0, 2)) ? 'Apparel and made-ups get RoSCTL (scheme 60), not RoDTEP.' : 'RoDTEP rate for this item; this HSN is not in Appendix 4R.' });
    }
  });
  const merged = new Map();
  for (const r of itemRows) {
    const key = `${r.label}|${r.status}|${r.value}|${r.note}|${(r.options || []).map(o => o.code).join(',')}`;
    if (!merged.has(key)) merged.set(key, { ...r, items: [] });
    merged.get(key).items.push(r.sr);
  }
  for (const r of merged.values()) {
    const who = items.length === 1 ? `Item ${r.items[0]}` : r.items.length === items.length ? 'All items' : `Item${r.items.length > 1 ? 's' : ''} ${r.items.join(', ')}`;
    const { sr, items: srs, ...row } = r;
    rows.push({ ...row, label: `${who}: ${r.label}`, items: srs });
  }

  if (!(job.records.SUPPORTINGDOCS || []).some(d => !blank(d.image_reference_number))) {
    add('Supporting Document', 'IRN No', '', '', { note: 'Image reference number from eSANCHIT once the invoice (document type 331000) is uploaded.' });
  }
  const sw = job.records.SW_INFO_TYPE || [];
  if (!sw.some(r => up(r.info_qualifier) === 'DOO' && !blank(r.info_code))) {
    add('Single Window', 'DOO (district of origin)', job.extra?.districtOfOrigin, 'extra.districtOfOrigin', {
      options: DISTRICTS[state]?.length <= 16 ? DISTRICTS[state] : null,
      note: DISTRICTS[state]?.length > 16 ? `District code where the goods were made or grown (${DISTRICTS[state].length} districts in this state; the app lists them).` : 'District code where the goods were made or grown.',
    });
  }
  if (!sw.length && items.length) {
    add('Single Window', 'EPT', 'NCPTI', '', { options: OPTIONS.ept, always: true });
  }
  return rows;
}
