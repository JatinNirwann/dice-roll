"""RoSCTL rates (Ministry of Textiles notification 14/26/2016-IT (Vol.II) of 08.03.2019):
Schedule 1 (State taxes and levies) and Schedule 2 (Central levies), each a % of FOB with an
optional cap in INR per unit, keyed by the drawback-schedule tariff item."""
import re, sys, json
text = open(sys.argv[1], encoding='utf-8').read()
def part(start, end):
    a = text.index(start); b = text.index(end, a)
    return text[a:b]
ITEM = re.compile(r'^\s*(\d{4}|\d{6}|\d{8})\s{2,}(.*)$')
UNIT = re.compile(r'^(Piece|Pair|Kg|Sq\.?\s*Mtrs?\.?|Sq\.?\s*ft\.?|\d+\s*(Pcs|Set|No\.?)|Set|No\.?|MT|Gms\.?)$', re.I)
NUM = re.compile(r'^\d+(\.\d+)?$')
def parse(block):
    out = {}
    for line in block.split('\n'):
        m = ITEM.match(line)
        if not m: continue
        segs = [s.strip() for s in re.split(r'\s{2,}', m.group(2).strip()) if s.strip()]
        nums = []
        while segs and NUM.match(segs[-1]): nums.insert(0, segs.pop())
        unit = segs.pop() if segs and UNIT.match(segs[-1]) else ''
        if not nums: continue  # a heading without a rate
        rate, cap = nums[0], (nums[1] if len(nums) > 1 else '')
        if len(nums) > 2: print('WARN', line.strip(), file=sys.stderr)
        out[m.group(1)] = {'rate': rate, 'cap': cap, 'unit': unit}
    return out
state = parse(part('Schedule 1:', 'Schedule 2:'))
central = parse(part('Schedule 2:', 'Schedule 3:'))
items = sorted(set(state) | set(central))
table = {}
for k in items:
    s, c = state.get(k, {}), central.get(k, {})
    table[k] = [s.get('rate', ''), s.get('cap', ''), c.get('rate', ''), c.get('cap', ''), s.get('unit') or c.get('unit', '')]
print('state', len(state), 'central', len(central), 'items', len(table), 'only in one schedule', [k for k in items if not (k in state and k in central)][:10])
json.dump(table, open(sys.argv[2], 'w'), separators=(',', ':'))
