// Renders the Shipping Bill checklist as a self-contained, printable HTML document
// (A4 landscape), laid out like the checklists Customs Brokers send exporters for approval.

import { TABLES } from './spec/cache01.js';
import { tableByTag, AUTO_ROLES, buildFlatFile, formatOf, FORMAT_DEFAULTS } from './flatfile.js';
import { computeJob } from './compute.js';
import { validate, summarize } from './validate.js';
import { toYmd, ymdToDisplay, inr } from './format.js';

const esc = (v) => String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const blank = (v) => v === undefined || v === null || String(v).trim() === '';
const up = (v) => String(v ?? '').trim().toUpperCase();
const date = (v) => ymdToDisplay(toYmd(v)) || esc(v);
const money = (v) => (blank(v) ? '' : inr(v));
const qty = (v) => (blank(v) ? '' : esc(String(v)));

/** CRC-32 of the flat file text, so a printed checklist can be matched to the exact file. */
export function crc32(text) {
  let c, crc = 0xffffffff;
  for (let i = 0; i < text.length; i++) {
    c = (crc ^ text.charCodeAt(i)) & 0xff;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    crc = (crc >>> 8) ^ c;
  }
  return ((crc ^ 0xffffffff) >>> 0).toString(16).toUpperCase().padStart(8, '0');
}

const codeMeaning = (tag, id, v) => {
  const f = tableByTag[tag]?.fields.find(x => x.id === id);
  const hit = f?.allowed?.find(a => a.code.toUpperCase() === up(v));
  return hit ? `${esc(up(v))} <span class="muted">${esc(hit.meaning)}</span>` : esc(v);
};

function kv(rows) {
  const cells = rows.filter(([, v]) => !blank(v)).map(([k, v]) => `<dt>${esc(k)}</dt><dd>${v}</dd>`).join('');
  return `<dl class="kv">${cells}</dl>`;
}

/** Generic table for child records: every non-automatic field that has a value in any row. */
function genericTable(tag, rows, { skip = [] } = {}) {
  const table = tableByTag[tag];
  const fields = table.fields.filter(f => !AUTO_ROLES.has(f.role) && !skip.includes(f.id) && rows.some(r => !blank(r[f.id])));
  if (!fields.length) return '';
  const head = fields.map(f => `<th>${esc(f.name)}</th>`).join('');
  const body = rows.map(r => `<tr>${fields.map(f => `<td>${f.type === 'Date' ? date(r[f.id]) : esc(r[f.id])}</td>`).join('')}</tr>`).join('');
  return `<table class="grid"><thead><tr>${head}</tr></thead><tbody>${body}</tbody></table>`;
}

export function renderChecklist(job, { now = new Date(), issues } = {}) {
  const s = job.settings || {};
  const names = job.extra?.names || {};
  const named = (code) => (blank(code) ? '' : `${esc(names[up(code)] || '')} <b>${esc(up(code))}</b>`.trim());
  const recs = (tag) => job.records?.[tag] || [];
  const sb = recs('SB')[0] || {};
  const calc = computeJob(job);
  const found = issues || validate(job, { today: now });
  const sum = summarize(found);
  const flat = buildFlatFile(job, { now });
  const fmt = formatOf(job);
  const jobYear = (toYmd(s.jobDate) || '').slice(0, 4);
  const stamp = `${String(now.getDate()).padStart(2, '0')}/${String(now.getMonth() + 1).padStart(2, '0')}/${now.getFullYear()} ${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}`;
  const itemKey = (r) => `${Number(r.invoice_sr_no)}/${Number(r.item_sr_no)}`;

  // ---- invoices & items ----------------------------------------------------------
  const invoiceBlocks = calc.invoices.map(inv => {
    const r = inv.record;
    const charges = [
      ['Freight', '', r.freight_currency, r.freight_amount],
      ['Insurance', r.insurance_rate, r.insurance_currency, r.insurance_amount],
      ['Commission', r.commission_rate, r.commission_currency, r.commission_amount],
      ['Discount', r.discount_rate, r.discount_currency, r.discount_amount],
      ['Other deductions', r.other_deductions_rate, r.other_deductions_currency, r.other_deductions_amount],
      ['Packing charges', '', r.invoice_currency, r.packing_charges],
    ].filter(([, rate, , amt]) => !blank(rate) || !blank(amt));
    const chargeTable = charges.length
      ? `<table class="grid narrow"><thead><tr><th></th><th>Rate %</th><th>Cur</th><th class="r">Amount</th></tr></thead><tbody>${charges.map(([k, rate, cur, amt]) => `<tr><td>${k}</td><td>${esc(rate)}</td><td>${esc(up(cur))}</td><td class="r">${esc(amt)}</td></tr>`).join('')}</tbody></table>`
      : '<p class="muted">No freight, insurance, commission or deductions declared.</p>';

    const itemRows = inv.items.map(row => {
      const it = row.record;
      const k = itemKey(it);
      const dbk = recs('DBK').filter(d => itemKey(d) === k);
      const desc = [it.description_1, it.description_2, it.description_3].filter(x => !blank(x)).map(esc).join('<br>');
      const children = TABLES
        .filter(t => t.fresh && t.level === 'item' && !['ITEM', 'DBK', 'SUPPORTINGDOCS', 'SW_INFO_TYPE'].includes(t.tag))
        .map(t => {
          const rows = recs(t.tag).filter(x => itemKey(x) === k);
          return rows.length ? `<div class="child"><div class="child-title">${esc(t.description || t.tag)} <span class="tag">${esc(t.tag)}</span></div>${genericTable(t.tag, rows, { skip: ['invoice_sr_no', 'item_sr_no'] })}</div>` : '';
        }).join('');
      return `
        <tr class="item">
          <td>${esc(it.item_sr_no)}</td>
          <td><b>${esc(it.ritc_code)}</b><br><span class="muted">Scheme ${esc(it.scheme_code)}</span></td>
          <td>${desc}${blank(it.end_use) ? '' : `<br><span class="muted">End use ${esc(it.end_use)}</span>`}</td>
          <td class="r">${qty(it.quantity)} ${esc(up(it.unit_of_measurement))}</td>
          <td class="r">${esc(it.unit_price)} / ${esc(it.no_of_units || 1)} ${esc(up(it.unit_of_rate))}</td>
          <td class="r">${money(row.valueFc)}</td>
          <td class="r">${money(row.fobInr)}${row.fobExact === false && row.fobInr ? '<br><span class="muted">est.</span>' : ''}</td>
          <td class="r">${money(it.pmv)}</td>
          <td>${esc(up(it.igst_payment_status))}${blank(it.taxable_value) ? '' : `<br><span class="muted">Taxable</span> ${money(it.taxable_value)}`}${blank(it.igst_amount) ? '' : `<br><span class="muted">IGST</span> ${money(it.igst_amount)}`}${row.igstRate ? `<br><span class="muted">@ ${esc(row.igstRate)}%</span>` : ''}</td>
          <td>${dbk.map(d => `${esc(up(d.dbk_serial_no))}${blank(d.dbk_quantity) ? '' : ` × ${esc(d.dbk_quantity)}`}`).join('<br>')}${row.dbkInr ? `<br><b>${money(row.dbkInr)}</b>` : ''}</td>
          <td>${esc(up(it.reward_item))}${row.rodtepInr ? `<br><b>${money(row.rodtepInr)}</b>` : ''}</td>
          <td>${esc(up(it.third_party))}</td>
        </tr>
        ${children ? `<tr class="sub"><td></td><td colspan="11">${children}</td></tr>` : ''}`;
    }).join('');

    return `
    <section class="block invoice">
      <h2>Invoice ${esc(r.invoice_sr_no)} · ${esc(r.invoice_no)} <span class="muted">dated ${date(r.invoice_date)}</span></h2>
      <div class="cols3">
        ${kv([
          ['Currency', esc(up(r.invoice_currency))],
          ['Nature of contract', esc(up(r.nature_of_contract))],
          ['Unit price includes', codeMeaning('INVOICE', 'add_freight', r.add_freight)],
          ['Exchange rate', inv.rate ? `1 ${esc(inv.currency)} = ₹ ${esc(inv.rate)}` : '<span class="bad">not entered</span>'],
          ['Nature of payment', codeMeaning('INVOICE', 'nature_of_payment', r.nature_of_payment)],
          ['Payment period', blank(r.payment_period_days) ? '' : `${esc(r.payment_period_days)} days`],
          ['Contract no.', esc(r.exporter_contract_no)],
          ['Terms place', esc(r.terms_place)],
        ])}
        ${kv([
          ['Invoice value', inv.valueFc ? `${esc(inv.currency)} ${money(inv.valueFc)}` : ''],
          ['FOB value', inv.fobFc ? `${esc(inv.currency)} ${money(inv.fobFc)}${inv.fobExact ? '' : ' <span class="muted">est.</span>'}` : ''],
          ['Invoice value (INR)', money(inv.valueInr)],
          ['FOB value (INR)', inv.fobInr ? `<b>${money(inv.fobInr)}</b>` : ''],
          ['Drawback (INR)', money(inv.dbkInr)],
          ['RoDTEP (INR, est.)', money(inv.rodtepInr)],
          ['IGST (INR)', money(inv.igstInr)],
        ])}
        <div>
          <div class="label">Buyer</div>
          <div class="addr">${[r.buyer_name, r.buyer_address1, r.buyer_address2, r.buyer_address3, r.buyer_address4].filter(x => !blank(x)).map(esc).join('<br>')}</div>
          ${blank(r.third_party_name) ? '' : `<div class="label">Third party</div><div class="addr">${[r.third_party_name, r.third_party_address1, r.third_party_address2, r.third_party_city, up(r.third_party_country_code)].filter(x => !blank(x)).map(esc).join('<br>')}</div>`}
          ${blank(r.aeo_code) ? '' : `<div class="label">AEO</div><div>${esc(r.aeo_code)} ${esc(up(r.aeo_country))} ${esc(up(r.aeo_role))}</div>`}
        </div>
      </div>
      ${chargeTable}
      <table class="grid items">
        <thead><tr><th>Sl</th><th>RITC / Scheme</th><th>Description</th><th class="r">Quantity</th><th class="r">Unit price</th><th class="r">Value (${esc(inv.currency)})</th><th class="r">FOB (INR)</th><th class="r">PMV (INR)</th><th>IGST</th><th>Drawback</th><th>Reward</th><th>3rd party</th></tr></thead>
        <tbody>${itemRows || '<tr><td colspan="12" class="bad">No items</td></tr>'}</tbody>
      </table>
    </section>`;
  }).join('');

  // ---- supporting documents ---------------------------------------------------------
  const filer = up(s.filerId);
  const docs = recs('SUPPORTINGDOCS');
  const docRows = docs.map(d => {
    const by = up(d.icegate_id) || filer;
    return `<tr>
      <td>${esc(d.invoice_sr_no)}/${esc(d.item_sr_no)}</td>
      <td class="mono"><b>${esc(d.image_reference_number)}</b></td>
      <td>${esc(d.document_type_code)}</td>
      <td>${esc(d.document_reference_no)}</td>
      <td>${date(d.document_issue_date)}${blank(d.document_expiry_date) ? '' : `<br><span class="muted">exp.</span> ${date(d.document_expiry_date)}`}</td>
      <td>${esc(d.document_issue_party_name)}</td>
      <td>${esc(d.document_beneficiary_party_name)}</td>
      <td class="mono ${by !== filer ? 'bad' : ''}">${esc(by)}</td>
    </tr>`;
  }).join('');

  // ---- Single Window ----------------------------------------------------------------
  const sw = recs('SW_INFO_TYPE');
  const swRows = sw.map(r => `<tr><td>${esc(r.invoice_sr_no)}/${esc(r.item_sr_no)}</td><td>${esc(up(r.info_type))}</td><td>${esc(up(r.info_qualifier))}</td><td>${esc(r.info_code)}</td><td>${esc(r.info_text)}</td><td class="r">${esc(r.info_msr)}</td><td>${esc(up(r.info_uqc))}</td></tr>`).join('');

  // ---- shipment-level extra tables ----------------------------------------------------
  const sbLevel = TABLES.filter(t => t.fresh && t.level === 'sb' && !['SB', 'EXCHANGE'].includes(t.tag))
    .map(t => (recs(t.tag).length ? `<div class="child"><div class="child-title">${esc(t.description || t.tag)} <span class="tag">${esc(t.tag)}</span></div>${genericTable(t.tag, recs(t.tag))}</div>` : ''))
    .join('');

  // ---- CB check points ------------------------------------------------------------------
  const checks = [
    ...docs.map(d => `IRN <b class="mono">${esc(d.image_reference_number)}</b> (${esc(d.document_reference_no || 'document')}) is listed on eSANCHIT under ICEGATE ID <b class="mono">${esc(up(d.icegate_id) || filer)}</b>.`),
    `IEC <b class="mono">${esc(up(sb.iec))}</b> and GSTIN <b class="mono">${esc(up(sb.gstn_id))}</b> are active, and AD code <b class="mono">${esc(sb.ad_code)}</b> is registered at ${esc(up(s.customHouse))}.`,
    ...calc.invoices.filter(i => i.rate).map(i => `Exchange rate for ${esc(i.currency)} (₹ ${esc(i.rate)}) is the notified rate for the date of filing.`),
    ...calc.items.filter(i => i.dbkInr || i.rodtepInr).map(i => `Drawback / RoDTEP rates used for item ${esc(i.key)} match the current schedules.`),
    `Flat-file layout settings match what ICEGATE accepts from your software: sections end with <span class="mono">${esc(fmt.sectionEnd || '(nothing)')}</span>, ${fmt.trailingSeparator ? 'each field is terminated by a separator' : 'fields are separated (no trailing separator)'}, ${fmt.lineEnding} line endings.`,
  ];
  const layoutChanged = Object.keys(FORMAT_DEFAULTS).some(k => JSON.stringify(fmt[k]) !== JSON.stringify(FORMAT_DEFAULTS[k]));

  const issueRows = found.map(i => `<li class="${i.severity}"><b>${i.severity.toUpperCase()}</b> <span class="mono muted">${esc(i.table)}${i.index !== null && i.index !== undefined ? ` #${i.index + 1}` : ''}${i.field ? ` · ${esc(i.field)}` : ''}</span> ${esc(i.message)}</li>`).join('');

  const exporterAddr = [sb.exporter_name, sb.exporter_address1, sb.exporter_address2, [sb.exporter_city, sb.exporter_state, sb.exporter_pin].filter(x => !blank(x)).join(', ')].filter(x => !blank(x)).map(esc).join('<br>');
  const consigneeAddr = [sb.consignee_name, sb.consignee_address1, sb.consignee_address2, sb.consignee_address3, sb.consignee_address4, up(sb.consignee_country)].filter(x => !blank(x)).map(esc).join('<br>');

  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Checklist ${esc(s.jobNo)}/${esc(jobYear)}</title>
<style>
  @page { size: A4 landscape; margin: 10mm; }
  * { box-sizing: border-box; }
  body { margin: 0; padding: 16px; font: 11px/1.4 "IBM Plex Sans", Arial, sans-serif; color: #111; background: #fff; }
  h1 { font-size: 16px; margin: 0; letter-spacing: 0.04em; }
  h2 { font-size: 12.5px; margin: 0 0 6px; padding-bottom: 3px; border-bottom: 1.5px solid #111; }
  .mono, .tag { font-family: "IBM Plex Mono", Consolas, monospace; }
  .muted { color: #666; font-weight: 400; }
  .bad { color: #b3261e; font-weight: 700; }
  .r { text-align: right; font-variant-numeric: tabular-nums; }
  header { display: grid; grid-template-columns: 1fr auto; gap: 4px 24px; border: 1.5px solid #111; padding: 8px 10px; margin-bottom: 10px; }
  header .meta { text-align: right; }
  .banner { padding: 6px 10px; margin-bottom: 10px; border: 1.5px dashed #111; font-weight: 700; }
  .banner.bad { border-color: #b3261e; color: #b3261e; }
  .block { margin-bottom: 12px; break-inside: avoid-page; }
  .cols3 { display: grid; grid-template-columns: 1fr 1fr 1fr; gap: 12px; margin-bottom: 6px; }
  .cols2 { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
  .kv { display: grid; grid-template-columns: max-content 1fr; gap: 1px 10px; margin: 0; }
  .kv dt { color: #555; } .kv dd { margin: 0; font-weight: 600; }
  .label { color: #555; margin-top: 4px; } .addr { font-weight: 600; }
  table.grid { width: 100%; border-collapse: collapse; margin: 4px 0; }
  table.grid th, table.grid td { border: 1px solid #999; padding: 3px 5px; vertical-align: top; text-align: left; }
  table.grid th { background: #eee; font-size: 10px; }
  table.grid.narrow { width: auto; min-width: 45%; }
  tr.item td { border-top: 1.5px solid #111; }
  tr.sub td { border-top: 0; background: #fafafa; }
  .child { margin: 2px 0 4px; } .child-title { font-weight: 700; font-size: 10px; }
  .child .tag { font-weight: 400; color: #666; font-size: 9px; }
  ul.checks { list-style: none; padding: 0; margin: 0; columns: 2; column-gap: 24px; }
  ul.checks li { break-inside: avoid; padding: 2px 0 2px 18px; position: relative; }
  ul.checks li::before { content: ""; position: absolute; left: 0; top: 4px; width: 10px; height: 10px; border: 1px solid #111; }
  ul.issues { margin: 0; padding-left: 16px; } ul.issues li.error b { color: #b3261e; } ul.issues li.warning b { color: #8a5300; }
  .decl { display: grid; grid-template-columns: 1fr 1fr; gap: 24px; margin-top: 8px; }
  .sign { border-top: 1px solid #111; padding-top: 4px; margin-top: 36px; }
  footer { margin-top: 10px; color: #666; font-size: 9.5px; display: flex; justify-content: space-between; gap: 12px; flex-wrap: wrap; }
  @media print { body { padding: 0; } }
</style></head><body>
<header>
  <div>
    <h1>CHECKLIST FOR SHIPPING BILL</h1>
    <div>${esc(s.cbName || '')}${blank(sb.cha_license_no) ? '' : ` <span class="mono">(${esc(up(sb.cha_license_no))})</span>`}</div>
  </div>
  <div class="meta">
    <div>Job No: <b class="mono">${esc(s.jobNo)}/${esc(jobYear)}</b> · Job date ${date(s.jobDate)}</div>
    <div>Customs station: <b class="mono">${esc(up(s.customHouse))}</b> · Filing ID <span class="mono">${esc(filer)}</span>${s.mode === 'T' ? ' · <span class="bad">TEST</span>' : ''}</div>
    <div>Prepared: ${esc(stamp)} · SB No - Date: ________________</div>
  </div>
</header>
<div class="banner ${sum.errors ? 'bad' : ''}">${sum.errors ? `NOT READY: ${sum.errors} error(s) and ${sum.warnings} warning(s) listed at the end must be fixed before filing.` : `Draft for CB review. ${sum.warnings ? `${sum.warnings} warning(s) listed at the end.` : 'No problems found by the automatic checks.'}`}</div>

<section class="block cols3">
  <div>
    <h2>Exporter</h2>
    ${kv([['IEC', `<b class="mono">${esc(up(sb.iec))}</b> · Branch ${esc(sb.branch_sr_no)}`], ['GSTN', `${esc(up(sb.gstn_type))} <span class="mono">${esc(up(sb.gstn_id))}</span>`]])}
    <div class="addr">${exporterAddr || '<span class="muted">Name and address as registered with DGFT</span>'}</div>
    ${kv([
      ['Type / class', `${codeMeaning('SB', 'exporter_type', sb.exporter_type)} · ${codeMeaning('SB', 'exporter_class', sb.exporter_class)}`],
      ['State of origin', esc(sb.state_of_origin)],
      ['AD code', `<span class="mono">${esc(sb.ad_code)}</span>`],
      ['NFEI category', esc(sb.nfei_category)],
      ['RBI waiver', blank(sb.rbi_waiver_no) ? '' : `${esc(sb.rbi_waiver_no)} dt ${date(sb.rbi_waiver_date)}`],
    ])}
  </div>
  <div>
    <h2>Consignee</h2>
    <div class="addr">${consigneeAddr}</div>
  </div>
  <div>
    <h2>Shipment</h2>
    ${kv([
      ['Port of loading', named(sb.port_of_loading)],
      ['Port of discharge', `${named(sb.port_of_discharge)} · ${esc(up(sb.country_of_discharge))}`],
      ['Final destination', `${named(sb.port_of_final_destination)} · ${esc(up(sb.country_of_final_destination))}`],
      ['Nature of cargo', codeMeaning('SB', 'nature_of_cargo', sb.nature_of_cargo)],
      ['Packages', [sb.total_packages && `${esc(sb.total_packages)} total`, sb.loose_packets && `${esc(sb.loose_packets)} loose`, sb.no_of_containers && `${esc(sb.no_of_containers)} container(s)`].filter(Boolean).join(' · ')],
      ['Gross / net weight', blank(sb.gross_weight) && blank(sb.net_weight) ? '' : `${esc(sb.gross_weight)} / ${esc(sb.net_weight)} ${esc(up(sb.unit_of_measurement))}`],
      ['Seal type', codeMeaning('SB', 'seal_type', sb.seal_type)],
      ['MAWB / HAWB', [sb.mawb_no, sb.hawb_no].filter(x => !blank(x)).map(esc).join(' / ')],
      ['Marks & numbers', esc(sb.marks_and_numbers)],
    ])}
  </div>
</section>

${invoiceBlocks}

<section class="block">
  <h2>Totals</h2>
  ${kv([['FOB value (INR)', `<b>${money(calc.totals.fobInr)}</b>`], ['Drawback (INR)', money(calc.totals.dbkInr)], ['RoDTEP (INR, est.)', money(calc.totals.rodtepInr)], ['IGST paid (INR)', money(calc.totals.igstInr)]])}
</section>

${sbLevel ? `<section class="block"><h2>Packing, containers and stuffing</h2>${sbLevel}</section>` : ''}

<section class="block">
  <h2>Supporting documents (eSANCHIT)</h2>
  ${docs.length ? `<table class="grid"><thead><tr><th>Inv/Item</th><th>IRN</th><th>Doc type</th><th>Reference no.</th><th>Issue date</th><th>Issuing party</th><th>Beneficiary</th><th>Uploaded by (ICEGATE ID)</th></tr></thead><tbody>${docRows}</tbody></table>` : '<p class="bad">No supporting documents listed.</p>'}
</section>

${sw.length ? `<section class="block"><h2>Single Window details</h2><table class="grid"><thead><tr><th>Inv/Item</th><th>Type</th><th>Qualifier</th><th>Code</th><th>Text</th><th class="r">Measure</th><th>UQC</th></tr></thead><tbody>${swRows}</tbody></table></section>` : ''}

<section class="block">
  <h2>Points for the Customs Broker to verify</h2>
  <ul class="checks">${checks.map(c => `<li>${c}</li>`).join('')}</ul>
  ${layoutChanged ? '' : '<p class="muted">The flat-file layout uses this tool\'s defaults, which have not yet been compared with a file your software filed successfully.</p>'}
</section>

<section class="block">
  <h2>Automatic checks</h2>
  ${found.length ? `<ul class="issues">${issueRows}</ul>` : '<p>No problems found.</p>'}
</section>

<section class="block">
  <h2>Declaration</h2>
  <p>I/We undertake to abide by the provisions of the Foreign Exchange Management Act, 1999, as amended from time to time, including realisation or repatriation of foreign exchange to or from India.</p>
  <p>I/We hereby declare that the particulars given herein are true and correct.</p>
  <div class="decl"><div class="sign">Exporter: signature, name and date</div><div class="sign">Customs Broker: signature, name and date</div></div>
</section>

<footer>
  <span>Flat file <b class="mono">${esc(flat.fileName)}</b> · ${flat.text.length.toLocaleString('en-IN')} bytes · CRC-32 <b class="mono">${crc32(flat.text)}</b></span>
  <span>Prepared with sb-checklist against ICEGATE CHA-Customs Export message format v3.5. ICES computes the final FOB and benefits.</span>
</footer>
</body></html>`;
}
