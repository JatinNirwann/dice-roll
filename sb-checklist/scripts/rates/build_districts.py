"""District of origin (Single Window DOO) codes by state, from the customs list of State and
District codes (JNCH Public Notice 22/2020, Annexure A, an Excel file)."""
import sys, json, collections, openpyxl
wb = openpyxl.load_workbook(sys.argv[1], read_only=True, data_only=True)
rows = list(wb.worksheets[0].iter_rows(values_only=True))
assert rows[0][1] == 'State Code' and rows[0][3] == 'District Code', rows[0]
out = collections.OrderedDict()
title = lambda s: ' '.join(w.capitalize() if w.isalpha() or w.isupper() or w.islower() else w for w in str(s).split()).replace(' And ', ' and ')
for r in rows[1:]:
    if not r or r[1] is None or r[3] is None: continue
    out.setdefault(f'{int(r[1]):02d}', []).append([str(int(r[3])), title(r[4])])
json.dump(out, open(sys.argv[2], 'w'), ensure_ascii=False, separators=(',', ':'))
print('states', len(out), 'districts', sum(len(v) for v in out.values()), 'Delhi', out.get('07'))
