// Small code lists for turning names printed on an invoice into the codes a Shipping Bill
// uses. Every code found this way is a suggestion for the CHA to confirm, never a fact.

/** Customs unit quantity codes (UQC) for the unit words invoices print. */
export const UQC_WORDS = {
  PAIR: 'PRS', PAIRS: 'PRS', PRS: 'PRS', PR: 'PRS',
  PCS: 'PCS', PC: 'PCS', PIECE: 'PCS', PIECES: 'PCS',
  NOS: 'NOS', NO: 'NOS', NUMBER: 'NOS', NUMBERS: 'NOS',
  KG: 'KGS', KGS: 'KGS', KILOGRAM: 'KGS', KILOGRAMS: 'KGS', KILOS: 'KGS',
  G: 'GMS', GM: 'GMS', GMS: 'GMS', GRAM: 'GMS', GRAMS: 'GMS',
  MTR: 'MTR', MTRS: 'MTR', METER: 'MTR', METERS: 'MTR', METRE: 'MTR', METRES: 'MTR',
  SET: 'SET', SETS: 'SET', DOZ: 'DOZ', DOZEN: 'DOZ', DOZENS: 'DOZ',
  LTR: 'LTR', LTRS: 'LTR', LITRE: 'LTR', LITRES: 'LTR', LITER: 'LTR', LITERS: 'LTR',
  SQM: 'SQM', SQMTR: 'SQM', CBM: 'CBM', MT: 'MTS', MTS: 'MTS', TON: 'TON', TONS: 'TON',
  BOX: 'BOX', BOXES: 'BOX', CTN: 'CTN', CTNS: 'CTN', CARTON: 'CTN', CARTONS: 'CTN',
  BAG: 'BAG', BAGS: 'BAG', ROLL: 'ROL', ROLLS: 'ROL', UNIT: 'UNT', UNITS: 'UNT',
  BTL: 'BTL', BOTTLE: 'BTL', BOTTLES: 'BTL', YDS: 'YDS', YARD: 'YDS', YARDS: 'YDS',
};

/** Countries by ISO 3166 alpha-2 code with the names and spellings invoices use. */
export const COUNTRIES = {
  AE: ['UNITED ARAB EMIRATES', 'UAE', 'U.A.E', 'U.A.E.', 'DUBAI', 'SHARJAH', 'ABU DHABI'],
  AF: ['AFGHANISTAN'], AO: ['ANGOLA'], AR: ['ARGENTINA'], AT: ['AUSTRIA'], AU: ['AUSTRALIA'],
  BD: ['BANGLADESH'], BE: ['BELGIUM'], BH: ['BAHRAIN'], BR: ['BRAZIL'], BT: ['BHUTAN'],
  CA: ['CANADA'], CH: ['SWITZERLAND'], CL: ['CHILE'], CN: ['CHINA', 'PRC'], CO: ['COLOMBIA'],
  CZ: ['CZECH REPUBLIC', 'CZECHIA'], DE: ['GERMANY'], DK: ['DENMARK'], DZ: ['ALGERIA'],
  EG: ['EGYPT'], ES: ['SPAIN'], ET: ['ETHIOPIA'], FI: ['FINLAND'], FR: ['FRANCE'],
  GB: ['UNITED KINGDOM', 'UK', 'U.K.', 'GREAT BRITAIN', 'ENGLAND'], GH: ['GHANA'], GR: ['GREECE'],
  HK: ['HONG KONG'], HU: ['HUNGARY'], ID: ['INDONESIA'], IE: ['IRELAND'], IL: ['ISRAEL'],
  IN: ['INDIA'], IQ: ['IRAQ'], IR: ['IRAN'], IT: ['ITALY'], JO: ['JORDAN'], JP: ['JAPAN'],
  KE: ['KENYA'], KH: ['CAMBODIA'], KR: ['SOUTH KOREA', 'KOREA', 'REPUBLIC OF KOREA'], KW: ['KUWAIT'],
  LB: ['LEBANON'], LK: ['SRI LANKA'], LY: ['LIBYA'], MA: ['MOROCCO'], MG: ['MADAGASCAR'],
  MM: ['MYANMAR', 'BURMA'], MU: ['MAURITIUS'], MV: ['MALDIVES'], MX: ['MEXICO'], MY: ['MALAYSIA'],
  MZ: ['MOZAMBIQUE'], NG: ['NIGERIA'], NL: ['NETHERLANDS', 'HOLLAND'], NO: ['NORWAY'], NP: ['NEPAL'],
  NZ: ['NEW ZEALAND'], OM: ['OMAN'], PE: ['PERU'], PH: ['PHILIPPINES'], PK: ['PAKISTAN'],
  PL: ['POLAND'], PT: ['PORTUGAL'], QA: ['QATAR'], RO: ['ROMANIA'], RU: ['RUSSIA', 'RUSSIAN FEDERATION'],
  SA: ['SAUDI ARABIA', 'KSA'], SD: ['SUDAN'], SE: ['SWEDEN'], SG: ['SINGAPORE'], SN: ['SENEGAL'],
  TH: ['THAILAND'], TN: ['TUNISIA'], TR: ['TURKEY', 'TURKIYE'], TW: ['TAIWAN'], TZ: ['TANZANIA'],
  UA: ['UKRAINE'], UG: ['UGANDA'], US: ['UNITED STATES', 'USA', 'U.S.A', 'U.S.A.', 'UNITED STATES OF AMERICA', 'AMERICA'],
  UY: ['URUGUAY'], UZ: ['UZBEKISTAN'], VN: ['VIETNAM', 'VIET NAM'], YE: ['YEMEN'], ZA: ['SOUTH AFRICA'],
  ZM: ['ZAMBIA'], ZW: ['ZIMBABWE'],
};

/** Indian customs locations and common foreign ports, by printed name. */
export const PORTS = {
  // Indian customs stations (sea 1, air 4, ICD 6)
  INNSA1: ['NHAVA SHEVA', 'JNPT', 'JAWAHARLAL NEHRU PORT'], INBOM1: ['MUMBAI SEA', 'BOMBAY SEA', 'MUMBAI PORT'],
  INMUN1: ['MUNDRA'], INMAA1: ['CHENNAI SEA', 'MADRAS SEA', 'CHENNAI PORT'], INCCU1: ['KOLKATA SEA', 'CALCUTTA SEA', 'KOLKATA PORT'],
  INPAV1: ['PIPAVAV'], INCOK1: ['COCHIN', 'KOCHI'], INVTZ1: ['VISAKHAPATNAM', 'VIZAG'], INTUT1: ['TUTICORIN', 'THOOTHUKUDI'],
  INIXY1: ['KANDLA'], INHZA1: ['HAZIRA'], INKAT1: ['KATTUPALLI'], INENR1: ['ENNORE', 'KAMARAJAR'],
  INDEL4: ['DELHI AIR', 'NEW DELHI AIR', 'IGI AIRPORT', 'DELHI AIRPORT', 'ACC NEW DELHI'], INBOM4: ['MUMBAI AIR', 'MUMBAI AIRPORT', 'SAHAR'],
  INMAA4: ['CHENNAI AIR', 'CHENNAI AIRPORT'], INBLR4: ['BANGALORE AIR', 'BENGALURU AIR', 'BANGALORE AIRPORT', 'BENGALURU AIRPORT'],
  INCCU4: ['KOLKATA AIR', 'KOLKATA AIRPORT'], INHYD4: ['HYDERABAD AIR', 'HYDERABAD AIRPORT'],
  INTKD6: ['TUGHLAKABAD', 'TUGHLAQABAD', 'ICD TKD', 'ICD TUGHLAKABAD', 'TKD'], INPPG6: ['PATPARGANJ', 'ICD PATPARGANJ', 'ICD PPG'],
  // foreign ports (UN/LOCODE)
  MYPKG: ['PORT KELANG', 'PORT KLANG', 'KLANG'], AEJEA: ['JEBEL ALI'], AEDXB: ['DUBAI'], SGSIN: ['SINGAPORE'],
  LKCMB: ['COLOMBO'], BDCGP: ['CHITTAGONG', 'CHATTOGRAM'], SAJED: ['JEDDAH'], SADMM: ['DAMMAM'], QAHMD: ['HAMAD'],
  OMSLL: ['SALALAH'], KWSAA: ['SHUWAIKH'], HKHKG: ['HONG KONG'], CNSHA: ['SHANGHAI'], CNNGB: ['NINGBO'],
  KRPUS: ['BUSAN'], JPTYO: ['TOKYO'], JPYOK: ['YOKOHAMA'], THLCH: ['LAEM CHABANG'], VNSGN: ['HO CHI MINH', 'SAIGON'],
  IDJKT: ['JAKARTA'], PHMNL: ['MANILA'], NLRTM: ['ROTTERDAM'], BEANR: ['ANTWERP'], DEHAM: ['HAMBURG'],
  GBFXT: ['FELIXSTOWE'], GBLGP: ['LONDON GATEWAY'], FRLEH: ['LE HAVRE'], ESVLC: ['VALENCIA'], ITGOA: ['GENOA', 'GENOVA'],
  TRMER: ['MERSIN'], EGPSD: ['PORT SAID'], KEMBA: ['MOMBASA'], TZDAR: ['DAR ES SALAAM'], ZADUR: ['DURBAN'],
  NGAPP: ['APAPA', 'LAGOS'], USNYC: ['NEW YORK'], USLAX: ['LOS ANGELES'], USLGB: ['LONG BEACH'], USHOU: ['HOUSTON'],
  USSAV: ['SAVANNAH'], CAVAN: ['VANCOUVER'], CATOR: ['TORONTO'], AUSYD: ['SYDNEY'], AUMEL: ['MELBOURNE'],
  BRSSZ: ['SANTOS'], MXZLO: ['MANZANILLO'],
};

const norm = (s) => String(s ?? '').toUpperCase().replace(/[^A-Z0-9 ]+/g, ' ').replace(/\s+/g, ' ').trim();

function editDistance(a, b) {
  const d = Array.from({ length: a.length + 1 }, (_, i) => [i]);
  for (let j = 1; j <= b.length; j++) d[0][j] = j;
  for (let i = 1; i <= a.length; i++) {
    for (let j = 1; j <= b.length; j++) {
      d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    }
  }
  return d[a.length][b.length];
}

/**
 * Find a code by name in a { CODE: [names] } list: exact name, a name contained in the text
 * as whole words, or (for names of 6+ letters) a spelling within two letters (MALASIYA).
 */
function lookup(list, text) {
  const t = norm(text);
  if (!t) return null;
  if (list[t]) return t;
  let best = null;
  for (const [code, names] of Object.entries(list)) {
    for (const name of names.map(norm)) {
      if (t === name) return code;
      if (` ${t} `.includes(` ${name} `) && (!best || name.length > best.len)) best = { code, len: name.length };
    }
  }
  if (best) return best.code;
  for (const word of t.split(' ').concat([t])) {
    for (const [code, names] of Object.entries(list)) {
      for (const name of names.map(norm)) {
        if (name.length >= 6 && Math.abs(name.length - word.length) <= 2 && editDistance(word, name) <= 2) return code;
      }
    }
  }
  return null;
}

export const countryCode = (text) => lookup(COUNTRIES, text);
export const portCode = (text) => lookup(PORTS, text);
export const uqcOf = (word) => UQC_WORDS[norm(word).replace(/\s/g, '')] || null;

/**
 * The name a checklist prints for a port code, as the customs port list spells it: Indian
 * customs stations in capitals (TUGHLAKABAD), foreign ports in title case (Jebel Ali).
 */
export function portName(code) {
  const c = String(code ?? '').trim().toUpperCase();
  const name = PORTS[c]?.[0];
  if (!name) return null;
  return c.startsWith('IN') ? name : name.toLowerCase().replace(/\b[a-z]/g, (ch) => ch.toUpperCase());
}

/** Currencies the Finance Ministry notifies rates for ("standard" in ICES); others are non-standard. */
export const STANDARD_CURRENCIES = new Set(['USD', 'EUR', 'GBP', 'JPY', 'CHF', 'AUD', 'CAD', 'SGD', 'AED', 'SAR', 'HKD', 'CNY', 'NZD', 'SEK', 'DKK', 'NOK', 'KWD', 'QAR', 'ZAR', 'TRY', 'KRW', 'BHD']);

/** GST state codes, for the state name shown on a checklist. */
export const GST_STATES = {
  '01': 'JAMMU AND KASHMIR', '02': 'HIMACHAL PRADESH', '03': 'PUNJAB', '04': 'CHANDIGARH', '05': 'UTTARAKHAND',
  '06': 'HARYANA', '07': 'DELHI', '08': 'RAJASTHAN', '09': 'UTTAR PRADESH', 10: 'BIHAR', 11: 'SIKKIM',
  12: 'ARUNACHAL PRADESH', 13: 'NAGALAND', 14: 'MANIPUR', 15: 'MIZORAM', 16: 'TRIPURA', 17: 'MEGHALAYA',
  18: 'ASSAM', 19: 'WEST BENGAL', 20: 'JHARKHAND', 21: 'ODISHA', 22: 'CHHATTISGARH', 23: 'MADHYA PRADESH',
  24: 'GUJARAT', 26: 'DADRA AND NAGAR HAVELI AND DAMAN AND DIU', 27: 'MAHARASHTRA', 29: 'KARNATAKA', 30: 'GOA',
  31: 'LAKSHADWEEP', 32: 'KERALA', 33: 'TAMIL NADU', 34: 'PUDUCHERRY', 35: 'ANDAMAN AND NICOBAR ISLANDS',
  36: 'TELANGANA', 37: 'ANDHRA PRADESH', 38: 'LADAKH',
};
