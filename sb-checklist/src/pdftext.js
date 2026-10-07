// Text of an invoice PDF with its layout kept: one string per printed line, words placed in
// columns by their position, like `pdftotext -layout`. Works with pdf.js in the browser and
// in Node (pass the pdf.js module in, so this file has no import of its own).

/** Group pdf.js text items into lines (top to bottom) of words (left to right). */
export function groupLines(items) {
  const words = items
    .filter(it => it.str && it.str.trim())
    .map(it => ({ str: it.str, x: it.x, y: it.y, w: it.w, h: it.h || 8 }))
    .sort((a, b) => b.y - a.y || a.x - b.x);
  const lines = [];
  for (const w of words) {
    const line = lines.find(l => Math.abs(l.y - w.y) <= Math.max(2, Math.min(l.h, w.h) * 0.45));
    if (line) { line.words.push(w); line.h = Math.max(line.h, w.h); } else lines.push({ y: w.y, h: w.h, words: [w] });
  }
  for (const l of lines) l.words.sort((a, b) => a.x - b.x);
  return lines.sort((a, b) => b.y - a.y);
}

/** Lay lines out as monospaced text so columns line up (labels above values stay aligned). */
export function layoutText(lines) {
  const all = lines.flatMap(l => l.words);
  const chars = all.reduce((n, w) => n + w.str.length, 0);
  const cw = chars ? Math.max(2, all.reduce((n, w) => n + w.w, 0) / chars) : 5;
  const minX = Math.min(...all.map(w => w.x), 0);
  return lines.map(l => {
    let out = '';
    for (const w of l.words) {
      const col = Math.round((w.x - minX) / cw);
      if (out.length && col <= out.length) out += ' ';
      else out = out.padEnd(col, ' ');
      out += w.str;
    }
    return out.replace(/\s+$/, '');
  }).join('\n');
}

/**
 * Read a PDF. Returns { pages: [{ lines, text, width, height }], text, hasText, doc }.
 * `doc` is the open pdf.js document (for rendering scanned pages to images).
 */
export async function readPdf(pdfjs, data, { maxPages = 10 } = {}) {
  const doc = await pdfjs.getDocument({ data, disableFontFace: true, useSystemFonts: false, isEvalSupported: false, verbosity: 0 }).promise;
  const pages = [];
  for (let n = 1; n <= Math.min(doc.numPages, maxPages); n++) {
    const page = await doc.getPage(n);
    const view = page.getViewport({ scale: 1 });
    const content = await page.getTextContent();
    const items = content.items.map(it => ({
      str: it.str, x: it.transform[4], y: it.transform[5], w: it.width,
      h: it.height || Math.hypot(it.transform[2], it.transform[3]),
    }));
    const lines = groupLines(items);
    pages.push({ lines, text: layoutText(lines), width: view.width, height: view.height });
  }
  const text = pages.map(p => p.text).join('\n\f\n');
  return { pages, text, hasText: text.replace(/\s/g, '').length > 40, doc, numPages: doc.numPages };
}

/** Render pages to PNG blobs (browser only), for scanned invoices that have no text layer. */
export async function renderPageImages(doc, { maxPages = 3, targetWidth = 1600 } = {}) {
  const blobs = [];
  for (let n = 1; n <= Math.min(doc.numPages, maxPages); n++) {
    const page = await doc.getPage(n);
    const base = page.getViewport({ scale: 1 });
    const viewport = page.getViewport({ scale: targetWidth / base.width });
    const canvas = document.createElement('canvas');
    canvas.width = Math.ceil(viewport.width);
    canvas.height = Math.ceil(viewport.height);
    await page.render({ canvasContext: canvas.getContext('2d'), viewport }).promise;
    blobs.push(await new Promise(resolve => canvas.toBlob(resolve, 'image/png')));
  }
  return blobs.filter(Boolean);
}
