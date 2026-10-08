"""Parse DGFT RoDTEP schedules and change lists (pdftotext -layout output) into rows:
tariff item (8 digits), description, UQC, rate (% of FOB / 'NIL'), fixed (INR per UQC), cap
(INR per UQC), omitted flag. Works word by word; a word's column and the gap before it tell
the columns apart."""
import re, sys, json

UQC = {'kg', 'u', 'm2', 'm3', 'm', 'l', 'pa', 'mt', 'c/k', '1000u', 'g', 'tu', 'kwh', '1000kwh', 'carat', 'kl', 'ton', 'tonne'}
START = re.compile(r'^\s*(?:(\d{1,5})\s+)?(\d{8})(\s|$)')
PCT = re.compile(r'^(\d+(?:\.\d+)?)%/?$')
NUM = re.compile(r'^\d+(?:\.\d+)?$')
HEADER = re.compile(r'Appendix 4R|RoDTEP|Tariff Item|Description of Goods|^\s*`?\(1\)|UQC\)|FOB|^\s*Entry\s*$|Annexure|Notified on|Changes in Tariff|^\s*Sr\.?\s|^\s*No\.?\s*$|^\s*\.\s|Recommend|Updated list|For (DTA|AA)|with effect|First Schedule|Changed w\.e\.f|^\s*\(#\)|^\s*\)\s*$|Rate as|^\s*Item\s', re.I)

def words(line):
    out, prev_end = [], 0
    for m in re.finditer(r'\S+', line):
        out.append({'w': m.group(0), 'col': m.start(), 'gap': m.start() - prev_end})
        prev_end = m.end()
    return out

def parse(text):
    rows, cur = [], None
    def flush():
        if not cur: return
        rate = fixed = cap = uqc = None
        desc, omitted = [], False
        for li, line in enumerate(cur['lines']):
            ws = words(line)
            if li == 0:  # drop the entry number and the tariff item themselves (first two words)
                lead = [cur['no'], cur['item']] if cur['no'] else [cur['item']]
                while lead and ws and ws[0]['w'] == lead[0]: ws.pop(0); lead.pop(0)
            seen_rate = False
            last = None  # what the previous word was taken as
            i = 0
            while i < len(ws):
                w, col, gap = ws[i]['w'], ws[i]['col'], ws[i]['gap']
                nxt = ws[i + 1]['w'] if i + 1 < len(ws) else None
                lw = w.lower()
                # a value starts a column: after a gap of 2+ spaces, or first on a line far right
                column = (gap >= 2 and (i > 0 or (li == 0 and col > 40))) or (i == 0 and col > 60) or last == 'uqc'
                if lw == 'omitted': omitted = True; last = 'omitted'
                elif PCT.match(w) and column:
                    rate = rate or PCT.match(w).group(1); seen_rate = True; last = 'rate'
                elif NUM.match(w) and nxt == '%' and column:
                    rate = rate or w; seen_rate = True; i += 1; last = 'rate'
                elif w.upper() == 'NIL' and column:
                    rate = rate or 'NIL'; seen_rate = True; last = 'rate'
                elif w in ('Rs.', 'Rs') and nxt and NUM.match(nxt) and column:
                    fixed = fixed or nxt; seen_rate = True; i += 1; last = 'rate'
                elif re.match(r'^Rs\.?\d+(?:\.\d+)?$', w) and column:
                    fixed = fixed or re.sub(r'^Rs\.?', '', w); seen_rate = True; last = 'rate'
                elif lw in UQC and (column or last in ('rate', 'cap')):
                    uqc = uqc or w; last = 'uqc'
                elif w == '-' and seen_rate:
                    last = 'cap'
                elif NUM.match(w) and ((seen_rate and column) or col > 95):
                    cap = cap or w; last = 'cap'
                else:
                    desc.append(w); last = 'desc'
                i += 1
        rows.append({'item': cur['item'], 'desc': ' '.join(desc), 'uqc': uqc, 'rate': rate, 'fixed': fixed, 'cap': cap, 'omitted': omitted and not (rate or fixed)})
    for line in text.split('\n'):
        m = START.match(line)
        if m:
            flush()
            cur = {'no': m.group(1), 'item': m.group(2), 'lines': [line]}
        elif cur is not None:
            if not line.strip() or HEADER.search(line): continue
            if len(cur['lines']) < 10: cur['lines'].append(line)
    flush()
    return rows

def annexures(text, letters):
    """Keep only the parts of a change list under the given annexure letters."""
    out, keep = [], letters is None
    for line in text.split('\n'):
        m = re.match(r'^\s*Annexure-([A-Z])\s*$', line)
        if m: keep = letters is None or m.group(1) in letters
        if keep: out.append(line)
    return '\n'.join(out)

if __name__ == '__main__':
    rows = parse(open(sys.argv[1], encoding='utf-8').read())
    json.dump(rows, open(sys.argv[2], 'w'), indent=0)
    print(len(rows), 'rows;', sum(1 for r in rows if r['rate'] or r['fixed']), 'with rate;', sum(1 for r in rows if r['cap']), 'with cap;', sum(1 for r in rows if r['uqc']), 'with uqc')
