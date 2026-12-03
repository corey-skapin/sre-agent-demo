// Runs the "Help me choose" score from the diagram gallery (docs/scenarios/out/src/gallery.js) on the data embedded in
// docs/scenarios/out/index.html, and prints {scenario id: total} as JSON. Used by tests/Test-SreScenarioScoreParity.ps1.
// Usage: node gallery-score.js <repo root> <answers>, where <answers> is JSON or b64: followed by the JSON in base64 (no shell quoting to get wrong).
// Answers: {aud:[ids], story:[ids], servers:'unsure|arc|cloud', github:'unsure|yes|no', preview:true, existing:false, time:'any'|minutes}
'use strict';
const fs = require('fs');
const path = require('path');
const root = process.argv[2];
const raw = process.argv[3] || '{}';
const answers = raw.startsWith('b64:') ? Buffer.from(raw.slice(4), 'base64').toString('utf8') : raw;
const A = Object.assign({ aud: {}, story: {}, servers: 'unsure', github: 'unsure', preview: true, existing: false, time: 'any' }, JSON.parse(answers));
['aud', 'story'].forEach(function (k) {
  if (Array.isArray(A[k])) { const o = {}; A[k].forEach(function (id) { o[id] = true; }); A[k] = o; }
});
const html = fs.readFileSync(path.join(root, 'docs', 'scenarios', 'out', 'index.html'), 'utf8');
const D = JSON.parse(html.match(/<script id="data" type="application\/json">([\s\S]*?)<\/script>/)[1]);
const src = fs.readFileSync(path.join(root, 'docs', 'scenarios', 'out', 'src', 'gallery.js'), 'utf8');
function slice(from, to) {
  const a = src.indexOf(from), b = src.indexOf(to, a);
  if (a < 0 || b < 0) throw new Error('gallery.js changed shape: cannot find ' + from + ' or ' + to);
  return src.slice(a, b);
}
const code = slice('function reWord', 'function audMatch') + slice('function hasPreview', '/* ---------- filtering') + slice('function score(s)', 'function anyAnswer');
const score = new Function('CH', 'A', code + '; return score;')(D.chooser, A);
const out = {};
D.scenarios.forEach(function (s) { out[s.id] = score(s).total; });
process.stdout.write(JSON.stringify(out));
