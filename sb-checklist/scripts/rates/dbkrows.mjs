// Read the drawback schedule tables of the e-Gazette PDF row by row, using the cell boxes the
// PDF draws: row bands from the first-column cells, columns from the vertical borders.
// usage: node dbkrows.mjs <pdf> <firstPage> <lastPage> <out.json>
import { readFileSync, writeFileSync } from 'node:fs';
const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs');
const [file, first, last, out] = process.argv.slice(2);
const doc = await pdfjs.getDocument({ data: new Uint8Array(readFileSync(file)), verbosity: 0 }).promise;
const OPS = pdfjs.OPS;
const rows = [];
for (let p = Number(first); p <= Number(last); p++) {
  const page = await doc.getPage(p);
  const H = page.view[3];
  const tc = await page.getTextContent();
  // a page where the special-advance "Table" starts: keep only what is above its heading
  const tableHead = tc.items.find(t => t.str.trim() === 'Table');
  const cut = tableHead ? H - tableHead.transform[5] - 12 : Infinity;
  const ops = await page.getOperatorList();
  const rects = [];
  for (let i = 0; i < ops.fnArray.length; i++) {
    if (ops.fnArray[i] !== OPS.constructPath) continue;
    const [op, , mm] = ops.argsArray[i];
    if (!mm) continue;
    const [x0, y0, x1, y1] = Array.from(mm);
    if (H - y0 > cut) continue;
    rects.push({ x0, x1, top: H - y1, bottom: H - y0 });
  }
  // vertical borders: thin and tall
  const vx = [...new Set(rects.filter(r => r.x1 - r.x0 < 0.8 && r.bottom - r.top > 3).map(r => Math.round((r.x0 + r.x1) / 2)))].sort((a, b) => a - b);
  // merge borders closer than 3pt
  const cols = vx.filter((x, i) => i === 0 || x - vx[i - 1] > 3);
  if (cols.length < 6) { rows.push({ page: p, note: `columns ${cols.join(',')}` }); continue; }
  // row bands: cells of the first column (between the first two borders), taller than 3pt
  const [c0, c1] = cols;
  const bands = [];
  for (const r of rects) {
    if (Math.abs(r.x0 - c0) < 2.5 && Math.abs(r.x1 - c1) < 2.5 && r.bottom - r.top > 3) {
      if (!bands.some(b => Math.abs(b.top - r.top) < 0.5 && Math.abs(b.bottom - r.bottom) < 0.5)) bands.push({ top: r.top, bottom: r.bottom });
    }
  }
  bands.sort((a, b) => a.top - b.top);
  const cells = bands.map(() => [[], [], [], [], []]);
  for (const t of tc.items) {
    if (!t.str.trim()) continue;
    const x = t.transform[4], y = H - t.transform[5];
    const bi = bands.findIndex(b => y > b.top - 0.5 && y <= b.bottom + 2);
    if (bi < 0) continue;
    let ci = cols.findIndex((cx, i) => i < cols.length - 1 && x >= cx - 1 && x < cols[i + 1] - 1);
    if (ci < 0 || ci > 4) continue;
    cells[bi][ci].push({ x, y, w: t.width, s: t.str });
  }
  bands.forEach((b, i) => {
    // words in reading order; a space wherever the next word starts past the end of the last
    const text = cells[i].map(c => c.sort((a, b) => (Math.abs(a.y - b.y) > 1 ? a.y - b.y : a.x - b.x))
      .reduce((acc, t, j, arr) => {
        const prev = arr[j - 1];
        const gap = !prev || Math.abs(t.y - prev.y) > 1 || t.x > prev.x + prev.w + 0.8;
        return acc + (j && gap ? ' ' : '') + t.s;
      }, '')
      .replace(/\s+/g, ' ').trim());
    if (text.some(Boolean)) rows.push({ page: p, cells: text });
  });
}
writeFileSync(out, JSON.stringify(rows));
console.log('rows', rows.length);
