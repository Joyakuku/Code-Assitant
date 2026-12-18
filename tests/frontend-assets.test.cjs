'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const root=path.resolve(__dirname,'..'),assets=require('../web/assets.json'),pkg=require('../package.json');
const references=html=>[...html.matchAll(/(?:src|href)="([^"]+)"/g)].map(match=>match[1]).filter(value=>!value.startsWith('#')&&!/^[a-z]+:/i.test(value));

test('every public web entry resolves through the static asset allowlist',()=>{
  for(const [url,file] of Object.entries(assets)){
    assert.ok(url.startsWith('/')&&!url.includes('?'),url);
    for(const part of [].concat(file)){
      assert.ok(!path.isAbsolute(part)&&!part.split('/').includes('..'),part);
      assert.ok(fs.statSync(path.join(root,'web',part)).isFile(),url);
    }
  }
  const html=fs.readFileSync(path.join(root,'web/index.html'),'utf8');
  for(const ref of references(html)){
    const url=new URL(ref,'http://gateway.invalid/').pathname;
    const file=assets[url]||(url.startsWith('/vendor/')?url.slice(1):null);
    assert.ok(file,'Unmapped public resource: '+url);
    for(const part of [].concat(file))assert.ok(fs.statSync(path.join(root,'web',part)).isFile(),url);
  }
  assert.equal(assets['/'],assets['/index.html']);
  assert.ok(assets['/app.js']);assert.ok(assets['/style.css']);
});

test('shared API editor loads before every account consumer without another Web request',()=>{
  assert.deepEqual(assets['/accounts.js'],['features/accounts/api-editor.js','features/accounts/accounts.js']);
  assert.equal(assets['/api-editor.js'],undefined);
  const web=fs.readFileSync(path.join(root,'web/index.html'),'utf8');
  for(const consumer of ['client-accounts.js','cli-access.js'])assert.ok(web.indexOf('data-bridge-src="/accounts.js')<web.indexOf('data-bridge-src="/'+consumer));
});
