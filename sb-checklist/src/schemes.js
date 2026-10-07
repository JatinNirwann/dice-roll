// "Checklist for data preparations under different schemes" (spec v3.5, pages 58-59):
// which supporting tables an item needs for its scheme code.
//   Y = table required, O = may be needed depending on the DBK/DEPB head,
//   B = only brand-rate drawback (DBK head 9801) applies.
// Column positions were recovered from the PDF's word coordinates.

export const SCHEME_TABLES = {
  '00': {},
  '01': { LICENCE: 'Y' }, '02': { LICENCE: 'Y' }, '03': { LICENCE: 'Y' }, '04': { LICENCE: 'Y' },
  '05': { LICENCE: 'Y' },
  '06': { DEPB: 'Y', DEPBPARENT: 'O' },
  '08': { LICENCE: 'Y' }, '09': { LICENCE: 'Y' }, '11': { LICENCE: 'Y' }, '12': { LICENCE: 'Y' },
  '18': { DFIA: 'Y' },
  '19': { DBK: 'Y', ITEMRAWMTRL: 'O' },
  '20': { JOBWORK: 'Y' },
  '21': {},
  '41': { LICENCE: 'Y', DBK: 'Y', ITEMRAWMTRL: 'O' },
  '42': { DFIA: 'Y', DBK: 'Y', ITEMRAWMTRL: 'O' },
  '43': { LICENCE: 'Y', DBK: 'Y', ITEMRAWMTRL: 'O' },
  '44': { LICENCE: 'Y', DBK: 'Y', ITEMRAWMTRL: 'O' },
  '46': { DEPB: 'Y', DEPBPARENT: 'O', DBK: 'B' },
  '47': { DBK: 'B', JOBWORK: 'Y' },
  '48': { LICENCE: 'Y', DBK: 'B' },
  '49': { DBK: 'Y', ITEMRAWMTRL: 'O' },
  '50': { LICENCE: 'Y' },
  '51': { DFIA: 'Y', LICENCE: 'Y' },
  '52': { LICENCE: 'Y', JOBWORK: 'Y' },
  '53': { LICENCE: 'Y' },
  '54': { LICENCE: 'Y' },
  '55': { LICENCE: 'Y', DEPB: 'Y', DEPBPARENT: 'O' },
  '71': { LICENCE: 'Y', DBK: 'Y', ITEMRAWMTRL: 'O' },
  '72': { DFIA: 'Y', LICENCE: 'Y', DBK: 'Y', ITEMRAWMTRL: 'O' },
  '73': { LICENCE: 'Y', DBK: 'B', JOBWORK: 'Y' },
  '74': { LICENCE: 'Y', DBK: 'B' },
  '75': { LICENCE: 'Y', DEPB: 'Y', DEPBPARENT: 'O', DBK: 'B' },
  // Not in the v3.5 table: "DBK AND ROSCTL" (drawback with the RoSCTL rebate for garments),
  // used on CHA checklists with a drawback serial for every item.
  '60': { DBK: 'Y', ITEMRAWMTRL: 'O' },
  '99': {},
};

/** Scheme codes for which ITEM "Job Work Notification No." is mandatory (ITEM notes). */
export const JOB_WORK_NOTIFICATION_SCHEMES = new Set(['20', '47', '73']);

/** Scheme 99 is NFEI (no foreign exchange involved) and cannot be mixed with other schemes. */
export const NFEI_SCHEME = '99';

export const schemeNeeds = (scheme) => SCHEME_TABLES[String(scheme || '').padStart(2, '0')] || null;
