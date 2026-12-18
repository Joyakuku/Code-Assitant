'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const {resolve} = require('node:path');

test('A05 Python sync and native reader transfer only verified growth, recover edits and reuse stable text',()=>{
  const rows=execFileSync(process.execPath,['scripts/perf/replay.cjs','--growth'],
    {cwd:resolve(__dirname,'..'),encoding:'utf8'}).trim().split('\n').map(line=>JSON.parse(line));
  assert.equal(rows.length,35);
  assert(rows.every(r=>r.complete));
  const total=r=>r.frames.reduce((n,f)=>n+f.bodyBytes,0);
  for (const r of rows.slice(2,32)) assert.equal(total(r),r.added);
  for (const r of rows.slice(32,34)) assert(total(r)>=r.sourceBytes);
  assert.equal(total(rows[34]),0);
});
