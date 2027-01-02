'use strict';
const fs = require('fs');
const path = require('path');
const { spawn } = require('child_process');
const ROOT = __dirname;
const catalog = JSON.parse(fs.readFileSync(path.join(ROOT, 'catalog.json'), 'utf8')).items;
const outDir = path.join(ROOT, 'raw_results');
fs.mkdirSync(outDir, { recursive: true });
const slugs = catalog.map(x => x.slug);
const filterArg = process.argv[2] || '';
let list = filterArg ? slugs.filter(s => s.includes(filterArg)) : slugs;
const CONC = Number(process.argv[3] || 8);
const TIMEOUT_MS = Number(process.argv[4] || 130000);
let next = 0, running = 0, done = 0;
const active = new Map();
function startOne(slug) {
  return new Promise(resolve => {
    const out = path.join(outDir, slug + '.json');
    const child = spawn(process.execPath, [path.join(ROOT, 'worker.js'), ROOT, slug, 'full'], { cwd: ROOT, stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '', stderr = '';
    child.stdout.on('data', d => { stdout += d.toString(); if (stdout.length > 8 * 1024 * 1024) child.kill('SIGKILL'); });
    child.stderr.on('data', d => { stderr += d.toString(); });
    const started = Date.now();
    const timer = setTimeout(() => {
      try { child.kill('SIGKILL'); } catch (_) {}
    }, TIMEOUT_MS);
    child.on('close', code => {
      clearTimeout(timer);
      let parsed = null;
      try { parsed = JSON.parse(stdout); } catch (_) {}
      if (!parsed) parsed = { slug, mode: 'full', stages: { load: { ok: false, error: { message: `worker crashed/timeout code=${code} ${stderr.slice(-500)}` } } }, fatalWorker: true, stdoutTail: stdout.slice(-1000) };
      parsed.workerCode = code;
      parsed.workerMs = Date.now() - started;
      parsed.stderrTail = stderr.slice(-500);
      fs.writeFileSync(out, JSON.stringify(parsed));
      done++; running--;
      const st = parsed.stages || {};
      const summary = ['load','home','category','detail','playback','playbackProbe','cover'].map(k => {
        const v = st[k]; if (!v) return `${k}:—`;
        if (v.skipped) return `${k}:skip`;
        if (v.ok === null) return `${k}:null`;
        return `${k}:${v.ok ? 'OK' : 'X'}`;
      }).join(' ');
      console.log(`[${done}/${list.length}] ${slug} (${parsed.workerMs}ms) ${summary}`);
      resolve();
    });
  });
}
async function pump() {
  while (true) {
    while (running < CONC && next < list.length) {
      const slug = list[next++];
      running++;
      startOne(slug).then(pump);
    }
    if (done >= list.length) break;
    await new Promise(r => setTimeout(r, 250));
  }
  console.log(`ALL DONE ${done}/${list.length}`);
}
pump().catch(e => { console.error(e); process.exit(1); });
