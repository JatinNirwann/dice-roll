"""Turn the gazette rows of the drawback (AIR) schedule into a table keyed by tariff item, with
the heading / sub-heading descriptions each item sits under, and cross-check every rate and cap
against an independent copy of the schedule (AEPC's Word version, read line by line)."""
import json, re, sys
rows_path, aepc_txt, out_path = sys.argv[1:4]
rows = [r for r in json.load(open(rows_path)) if 'cells' in r]
ITEM = re.compile(r'^(\d{4}|\d{6}|\d{8})$')
# attach description fragments that landed in a row of their own
clean, prev_page = [], None
pending = ''
for r in rows:
    item, desc, unit, rate, cap = r['cells']
    if item in ('Tariff Item', '(1)'): prev_page = r['page']; continue
    if not ITEM.match(item):
        if not item and desc and not (unit or rate or cap):
            # a fragment starting in lower case continues the previous cell (often across a page
            # break); one starting in capitals is the first line of the next item's cell
            dangling = clean and re.search(r'\b(of|and|or|the|with|for|in|by|to|than|not)\s*$|,$', clean[-1]['desc'], re.I)
            if clean and not pending and (re.match(r'^[a-z(]', desc) or (r['page'] != prev_page and dangling)):
                clean[-1]['desc'] += ' ' + desc
            else:
                pending = (pending + ' ' + desc).strip()
        elif not item and (rate or cap) and clean:   # rate text split over rows (chapter 71)
            clean[-1]['rate'] += ' ' + rate
        prev_page = r['page']
        continue
    clean.append({'item': item, 'desc': (pending + ' ' + desc).strip(), 'unit': unit, 'rate': rate, 'cap': cap})
    pending = ''
    prev_page = r['page']
# the last items of the schedule share page 256 with the start of the special table: read
# them from that page's text (description lines go to the nearest item line)
if len(sys.argv) > 4:
    lines = open(sys.argv[4], encoding='utf-8').read().split('\n')
    lines = lines[:next(i for i, l in enumerate(lines) if re.match(r'^\s*Table\s*$', l))]
    idx = [(i, re.match(r'^\s{0,4}(\d{4})\s', l)) for i, l in enumerate(lines)]
    idx = [(i, m.group(1)) for i, m in idx if m]
    for n, (i, item) in enumerate(idx):
        if any(e['item'] == item for e in clean): continue
        lo = (idx[n - 1][0] + i) // 2 + 1 if n else max(0, i - 3)
        hi = (i + idx[n + 1][0]) // 2 + 1 if n + 1 < len(idx) else i + 4
        part = [l for l in lines[lo:hi] if 'CHAPTER' not in l and 'WORKS OF ART' not in l]
        desc = ' '.join(re.sub(r'^\s{0,4}\d{4}\s', '', l)[:72].strip() for l in part)
        rate = re.search(r'(\d+(?:\.\d+)?%|Nil)\s*$', lines[i]).group(1)
        clean.append({'item': item, 'desc': re.sub(r'\s+', ' ', desc).strip(), 'unit': '', 'rate': rate, 'cap': ''})
by = {}
for e in clean:
    if e['item'] in by: print('DUP', e['item'], file=sys.stderr)
    by[e['item']] = e
# context: the heading (4 digits) and sub-heading (6 digits) each item belongs to
for e in clean:
    ctx = []
    if len(e['item']) >= 6 and e['item'][:4] in by: ctx.append(by[e['item'][:4]]['desc'])
    if len(e['item']) == 8 and e['item'][:6] in by: ctx.append(by[e['item'][:6]]['desc'])
    e['context'] = ctx
# cross-check against the AEPC copy: item lines carry unit, rate and cap on the same line
aepc = {}
lines = open(aepc_txt, encoding='utf-8').read().split('\n')
start = next(i for i, l in enumerate(lines) if 'CHAPTER – 1' in l)
end = next(i for i, l in enumerate(lines) if i > start and re.match(r'^\s*Table\s*$', l))
for l in lines[start:end]:
    m = re.match(r'^\s{0,3}(\d{4}|\d{6}|\d{8})(?:\s+(.*))?$', l)
    if not m: continue
    tail = m.group(2) or ''
    rate = re.findall(r'(\d+(?:\.\d+)?%|\bNil\b|\bNIL\b)', tail)
    nums = re.findall(r'(?<![\w.%])(\d+(?:\.\d+)?)(?![\w.%])', tail.split(rate[-1])[-1] if rate else '')
    aepc[m.group(1)] = {'rate': rate[-1] if rate else '', 'cap': nums[-1] if nums else ''}
norm = lambda s: re.sub(r'\s+', '', (s or '')).lower().replace('nil', 'nil')
mism, missing = [], []
for e in clean:
    a = aepc.get(e['item'])
    if a is None: missing.append(e['item']); continue
    if (e['rate'] and re.fullmatch(r'[\d.]+%|Nil|NIL', e['rate']) and norm(a['rate']) != norm(e['rate'])) or (re.fullmatch(r'[\d.]+', e['cap'] or '') and a['cap'] != e['cap']):
        mism.append((e['item'], e['rate'], e['cap'], a))
print('items', len(clean), 'with a rate', sum(1 for e in clean if e['rate']), '| not in AEPC copy', len(missing), missing[:10], '| AEPC items not in gazette', len(set(aepc) - set(by)))
print('rate/cap disagreements', len(mism))
for x in mism[:25]: print('  ', x)
json.dump(clean, open(out_path, 'w'), ensure_ascii=False)
