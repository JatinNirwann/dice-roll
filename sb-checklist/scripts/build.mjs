// Bundles the apps into self-contained files that work when opened straight from disk
// (double-click) with no server and no internet connection.
//
//   npm run build

import { build } from 'esbuild';
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';

const root = new URL('..', import.meta.url);
async function bundle(entry) {
  const out = await build({
    entryPoints: [new URL(entry, root).pathname],
    bundle: true,
    format: 'iife',
    target: ['es2020'],
    minify: true,
    legalComments: 'none',
    write: false,
    loader: { '.json': 'json' },
    // jsPDF loads these only for HTML/SVG import, which the app never uses.
    external: ['html2canvas', 'dompurify', 'canvg', 'core-js'],
    logLevel: 'error',
  });
  return out.outputFiles[0].text.replace(/<\/script/gi, '<\\/script');
}
const css = readFileSync(new URL('app/styles.css', root), 'utf8');

const page = (title, js) => `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>${title}</title>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Archivo:wght@600;700;800&family=IBM+Plex+Mono:wght@400;600&family=IBM+Plex+Sans:wght@400;500;600;700&display=swap">
<style>
${css}
</style>
</head>
<body>
<div id="app"><p style="padding:24px">Loading…</p></div>
<noscript><p style="padding:24px">This tool needs JavaScript enabled.</p></noscript>
<script>
${js}
</script>
</body>
</html>
`;

mkdirSync(new URL('dist/', root), { recursive: true });
// The invoice-to-checklist tool is the main page; the full Shipping Bill (.sb) editor is kept
// as a second page for later use.
const outputs = [
  ['dist/sb-checklist.html', 'SB Checklist', 'app/quick.js'],
  ['dist/sb-editor.html', 'SB Editor', 'app/main.js'],
];
const built = {};
for (const [file, title, entry] of outputs) {
  built[file] = page(title, await bundle(entry));
  writeFileSync(new URL(file, root), built[file]);
  console.log(`${file} ${(built[file].length / 1024).toFixed(0)} KB`);
}

// `--hosted <file>` also writes the main page's body for the claude.ai artifact host, which
// supplies its own doctype/head/body wrapper.
const at = process.argv.indexOf('--hosted');
if (at > 0 && process.argv[at + 1]) {
  const html = built['dist/sb-checklist.html'];
  const body = html.slice(html.indexOf('<title>'), html.indexOf('</head>')) + html.slice(html.indexOf('<body>') + 6, html.lastIndexOf('</body>'));
  writeFileSync(process.argv[at + 1], body);
  console.log(`${process.argv[at + 1]} (hosted variant)`);
}
