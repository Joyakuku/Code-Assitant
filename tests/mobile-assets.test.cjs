'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const {createHash}=require('node:crypto');
const directory=path.resolve(__dirname,'../mobile/shared');
const read=name=>fs.readFileSync(path.join(directory,name));
test('mobile offline renderers and licenses match the pinned file list',()=>{
  const expected=JSON.parse(read('sha256.json'));
  const actual={};
  for(const file of fs.readdirSync(directory,{recursive:true,encoding:'utf8'})){
    const key=file.replaceAll('\\','/');
    if(key==='README.md'||key==='sha256.json')continue;
    const info=fs.lstatSync(path.join(directory,file));
    if(info.isDirectory())continue;
    assert.ok(info.isFile(),key);
    actual[key]=createHash('sha256').update(read(key)).digest('hex');
  }
  assert.deepEqual(actual,expected);
  for(const name of ['katex/LICENSE','mermaid/LICENSE','xterm/LICENSE-xterm','xterm/LICENSE-fit'])
    assert.ok(read('vendor/'+name).length>100);
  assert.equal(Object.keys(actual).filter(name=>name.endsWith('.woff2')).length,20);
});
test('offline formula and diagram frames do not need the retired origin',()=>{
  const katex=require('../mobile/shared/vendor/katex/katex.min.js');
  assert.equal(katex.version,'0.18.9');
  assert.match(katex.renderToString('x^2',{displayMode:true,trust:false}),/katex-display/);
  assert.doesNotMatch(katex.renderToString('\\href{https://example.com}{x}',{trust:false}),/<a\b/);
  const shell=read('mermaid-render-shell.html').toString();
  const scripts=Array.from(shell.matchAll(/<script src="([^"]+)"/g),m=>m[1]);
  assert.deepEqual(scripts,['vendor/mermaid/mermaid.min.js','mermaid-render-frame.js']);
  for(const script of scripts)assert.ok(read(script).length>0);
});
