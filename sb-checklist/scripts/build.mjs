// Bundles the app into one self-contained file, dist/sb-checklist.html, that works when
// opened straight from disk (double-click) with no server and no internet connection.
//
//   npm run build

import { build } from 'esbuild';
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';

const root = new URL('..', import.meta.url);
const out = await build({
  entryPoints: [new URL('app/main.js', root).pathname],
  bundle: true,
  format: 'iife',
  target: ['es2020'],
  minify: true,
  legalComments: 'none',
  write: false,
  loader: { '.json': 'json' },
});
const js = out.outputFiles[0].text.replace(/<\/script/gi, '<\\/script');
const css = readFileSync(new URL('app/styles.css', root), 'utf8');

const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>SB Checklist</title>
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
writeFileSync(new URL('dist/sb-checklist.html', root), html);
console.log(`dist/sb-checklist.html ${(html.length / 1024).toFixed(0)} KB`);

// `--hosted <file>` also writes the page body for the claude.ai artifact host, which supplies
// its own doctype/head/body wrapper.
const at = process.argv.indexOf('--hosted');
if (at > 0 && process.argv[at + 1]) {
  const body = html.slice(html.indexOf('<title>'), html.indexOf('</head>')) + html.slice(html.indexOf('<body>') + 6, html.lastIndexOf('</body>'));
  writeFileSync(process.argv[at + 1], body);
  console.log(`${process.argv[at + 1]} (hosted variant)`);
}
