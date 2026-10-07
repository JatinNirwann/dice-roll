// How the spec's fields are grouped on screen. Any field not listed here still appears,
// in an "Other details" group, so a new spec version never hides a field.

export const SB_GROUPS = [
  { title: 'Filing and exporter', fields: ['cha_license_no', 'iec', 'branch_sr_no', 'gstn_type', 'gstn_id', 'exporter_type', 'exporter_class', 'state_of_origin', 'ad_code', 'epz_code'] },
  { title: 'Exporter name and address', hint: 'Needed only for exporters without a DGFT IEC; ICES takes it from DGFT otherwise. Fill it anyway if you want it printed on the checklist.', fields: ['exporter_name', 'exporter_address1', 'exporter_address2', 'exporter_city', 'exporter_state', 'exporter_pin'] },
  { title: 'Consignee', fields: ['consignee_name', 'consignee_address1', 'consignee_address2', 'consignee_address3', 'consignee_address4', 'consignee_country'] },
  { title: 'Ports and countries', fields: ['port_of_loading', 'port_of_discharge', 'country_of_discharge', 'port_of_final_destination', 'country_of_final_destination'] },
  { title: 'Cargo', hint: 'These Annexure C details may also be given later at goods registration.', fields: ['nature_of_cargo', 'total_packages', 'loose_packets', 'no_of_containers', 'gross_weight', 'net_weight', 'unit_of_measurement', 'seal_type', 'mawb_no', 'hawb_no', 'marks_and_numbers'] },
  { title: 'NFEI and RBI waiver', collapsed: true, fields: ['nfei_category', 'rbi_waiver_no', 'rbi_waiver_date'] },
];

export const INVOICE_GROUPS = [
  { title: 'Invoice', fields: ['invoice_no', 'invoice_date', 'invoice_currency', 'nature_of_contract', 'add_freight', 'nature_of_payment', 'payment_period_days', 'terms_place', 'exporter_contract_no'] },
  { title: 'Buyer', fields: ['buyer_name', 'buyer_address1', 'buyer_address2', 'buyer_address3', 'buyer_address4'] },
  { title: 'Freight, insurance and deductions', collapsed: 'auto', fields: ['freight_currency', 'freight_amount', 'insurance_rate', 'insurance_currency', 'insurance_amount', 'commission_rate', 'commission_currency', 'commission_amount', 'discount_rate', 'discount_currency', 'discount_amount', 'other_deductions_rate', 'other_deductions_currency', 'other_deductions_amount', 'packing_charges'] },
  { title: 'Third party and AEO', collapsed: 'auto', fields: ['third_party_name', 'third_party_address1', 'third_party_address2', 'third_party_city', 'third_party_country_subdivision', 'third_party_country_code', 'third_party_pin', 'aeo_code', 'aeo_country', 'aeo_role'] },
];

export const ITEM_GROUPS = [
  { title: 'Goods', fields: ['ritc_code', 'description_1', 'description_2', 'description_3', 'scheme_code', 'end_use'] },
  { title: 'Quantity and price', fields: ['quantity', 'unit_of_measurement', 'unit_price', 'unit_of_rate', 'no_of_units', 'pmv', 'total_package', 'hawb_no'] },
  { title: 'Tax and benefits', fields: ['igst_payment_status', 'taxable_value', 'igst_amount', 'reward_item', 'third_party', 'accessory_status', 'job_work_notification_no'] },
  { title: 'Manufacturer and origin', collapsed: 'auto', fields: ['manufacturer_code_type', 'manufacturer_code', 'manufacturer_address1', 'manufacturer_address2', 'manufacturer_city', 'manufacturer_country_subdivision', 'manufacturer_pin', 'manufacturer_country', 'source_state', 'transit_country'] },
];

export const DOC_GROUPS = [
  { title: 'Document', fields: ['invoice_sr_no', 'item_sr_no', 'image_reference_number', 'icegate_id', 'document_type_code', 'document_reference_no', 'document_issue_date', 'document_expiry_date', 'place_of_issue', 'file_type'] },
  { title: 'Issued by', fields: ['document_issue_party_name', 'document_issuing_party_code', 'document_issuing_party_name_address1', 'document_issuing_party_name_address2', 'document_issuing_party_name_city', 'document_issuing_party_name_pin'] },
  { title: 'Beneficiary', fields: ['document_beneficiary_party_name', 'document_beneficiary_party_code', 'document_beneficiary_party_name_address1', 'document_beneficiary_party_name_address2', 'document_beneficiary_party_name_city', 'document_beneficiary_party_name_pin'] },
];

/** Item-level tables offered under each item, in the order shown. */
export const ITEM_CHILD_TABLES = [
  'DBK', 'ITEMRAWMTRL', 'SW_INFO_TYPE', 'STATEMENT', 'THIRDPARTY', 'ITEMACCESS', 'CESS', 'LICENCE',
  'DEPB', 'DEPBPARENT', 'DFIA', 'JOBWORK', 'AR4', 'SW_CONST', 'SW_PROD', 'SW_CTRL', 'REEXPORT',
];

/** Shipment-level tables on the "Containers and packing" screen; single = one record at most. */
export const SB_CHILD_TABLES = [
  { tag: 'CONTAINER', single: false },
  { tag: 'STUFF', single: true },
  { tag: 'PACKINGLIST', single: false },
  { tag: 'ROTATION', single: true },
  { tag: 'EOU', single: true },
];

/** Plain-language names for tables, used in headings and menus. */
export const TABLE_LABELS = {
  SB: 'Exporter and shipment', INVOICE: 'Invoice', EXCHANGE: 'Exchange rates', ITEM: 'Item',
  ITEMACCESS: 'Accessories', THIRDPARTY: 'Third-party manufacturer', CESS: 'Export cess', DBK: 'Drawback',
  ITEMRAWMTRL: 'Drawback raw materials', DEPB: 'DEPB', DEPBPARENT: 'DEPB parent items', LICENCE: 'Licence (Advance / EPCG)',
  DFIA: 'DFIA', JOBWORK: 'Job work (import BE details)', AR4: 'AR4 certificates', PACKINGLIST: 'Packing list',
  ROTATION: 'Rotation', EOU: 'EOU / factory sealing', STUFF: 'Factory stuffing', CONTAINER: 'Containers',
  SW_INFO_TYPE: 'Single Window information', SW_CONST: 'Constituents (drug NOC)', SW_PROD: 'Production batches',
  SW_CTRL: 'Inspection / control', STATEMENT: 'Statements and declarations', SUPPORTINGDOCS: 'eSANCHIT documents',
  REEXPORT: 'Re-export (import BE details)', SETTINGS: 'Job',
};

/** Which screen shows a table, for jumping from an issue to the field. */
export const SCREEN_OF = {
  SETTINGS: 'job', SB: 'shipment', INVOICE: 'invoices', EXCHANGE: 'invoices', ITEM: 'invoices',
  SUPPORTINGDOCS: 'docs', CONTAINER: 'packing', STUFF: 'packing', PACKINGLIST: 'packing', ROTATION: 'packing', EOU: 'packing',
};
