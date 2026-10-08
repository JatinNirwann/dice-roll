"""Consolidate DGFT Appendix 4R (DTA) with its later tariff-item changes into one table."""
import re, sys, json, importlib.util
spec = importlib.util.spec_from_file_location('p4r', sys.argv[1]); p4r = importlib.util.module_from_spec(spec); spec.loader.exec_module(p4r)
d = sys.argv[2]
read = lambda p: open(f'{d}/{p}', encoding='utf-8').read()
table = {r['item']: r for r in p4r.parse(read('app4r-2024.txt'))}
log = [f'Appendix 4R w.e.f. 10.10.2024: {len(table)} rows']
CHANGES = [
    ('Notification 39/2024-25 (w.e.f. 10.10.2024)', 'n39-annex.txt', {'A'}),
    ('Notification 10/2025-26 (w.e.f. 01.05.2025)', 'changes-2025.txt', {'A'}),
    ('Notification 15/2026-27 (w.e.f. 01.05.2026)', 'changes-2026.txt', {'A', 'C', 'D'}),
]
for name, path, letters in CHANGES:
    rows = p4r.parse(p4r.annexures(read(path), letters))
    om = ad = ch = 0
    for r in rows:
        if r['omitted']:
            if table.pop(r['item'], None): om += 1
            else: print('WARN omitted but not present', name, r['item'], file=sys.stderr)
            continue
        if not (r['rate'] or r['fixed']):
            print('WARN no rate', name, r, file=sys.stderr); continue
        if r['item'] in table: ch += 1
        else: ad += 1
        table[r['item']] = r
    log.append(f'{name}: {len(rows)} rows, {om} omitted, {ad} added, {ch} replaced')
print('\n'.join(log)); print('final rows', len(table))
out = {k: [v['rate'] or '', v['cap'] or '', (v['uqc'] or '').lower(), v['fixed'] or ''] for k, v in sorted(table.items())}
json.dump(out, open(sys.argv[3], 'w'), separators=(',', ':'))
