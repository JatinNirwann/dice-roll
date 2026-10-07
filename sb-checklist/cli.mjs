#!/usr/bin/env node
// Command-line use, e.g. from a script or another system:
//   node cli.mjs make  job.json [--out DIR] [--force]   write <job><year>.sb and the checklist
//   node cli.mjs check job.json                          list problems only
//   node cli.mjs reply 5132026.nak                       explain an ICEGATE reply

import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { join, basename } from 'node:path';
import { normalizeJob } from './src/job.js';
import { buildFlatFile } from './src/flatfile.js';
import { validate, summarize } from './src/validate.js';
import { renderChecklist } from './src/checklist.js';
import { parseReply } from './src/ack.js';

const [cmd, file, ...rest] = process.argv.slice(2);
const flag = (name) => rest.includes(name);
const opt = (name) => { const i = rest.indexOf(name); return i >= 0 ? rest[i + 1] : undefined; };

function printIssues(issues) {
  for (const i of issues) {
    const where = `${i.table}${i.index !== null && i.index !== undefined ? `#${i.index + 1}` : ''}${i.field ? `.${i.field}` : ''}`;
    console.log(`${i.severity.toUpperCase().padEnd(7)} ${where.padEnd(34)} ${i.message}`);
  }
  const s = summarize(issues);
  console.log(`\n${s.errors} error(s), ${s.warnings} warning(s)`);
  return s;
}

if (cmd === 'make' || cmd === 'check') {
  if (!file) { console.error(`usage: cli.mjs ${cmd} job.json`); process.exit(2); }
  const job = normalizeJob(readFileSync(file, 'utf8'));
  const now = new Date();
  const issues = validate(job, { today: now });
  const s = printIssues(issues);
  if (cmd === 'check') process.exit(s.errors ? 1 : 0);
  if (s.errors && !flag('--force')) {
    console.error('Not writing the .sb file because of the errors above (use --force to write it anyway).');
    process.exit(1);
  }
  const dir = opt('--out') || '.';
  mkdirSync(dir, { recursive: true });
  const flat = buildFlatFile(job, { now });
  writeFileSync(join(dir, flat.fileName), flat.text, 'latin1');
  const checklist = `checklist-${flat.fileName.replace(/\.sb$/, '')}.html`;
  writeFileSync(join(dir, checklist), renderChecklist(job, { now, issues }));
  console.log(`wrote ${join(dir, flat.fileName)} and ${join(dir, checklist)}`);
} else if (cmd === 'reply') {
  if (!file) { console.error('usage: cli.mjs reply <file>'); process.exit(2); }
  const r = parseReply(readFileSync(file, 'latin1'), basename(file));
  console.log(JSON.stringify(r, null, 2));
} else {
  console.log('usage:\n  node cli.mjs make  job.json [--out DIR] [--force]\n  node cli.mjs check job.json\n  node cli.mjs reply <file.ack|.nak|.qry>');
  process.exit(cmd ? 2 : 0);
}
