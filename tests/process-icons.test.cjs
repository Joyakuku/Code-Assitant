'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const {icons}=require('../mobile/shared/process-icons.js');
test('the approved semantic artwork is exported without drift',()=>{
  assert.equal(Object.keys(icons).length,37);
  assert.deepEqual(Object.values(icons).map(icon=>icon.number),Array.from({length:37},(_,i)=>i+1));
  require('node:child_process').execFileSync(process.execPath,['scripts/export-process-icons.cjs','--check'],{cwd:require('node:path').resolve(__dirname,'..')});
});
