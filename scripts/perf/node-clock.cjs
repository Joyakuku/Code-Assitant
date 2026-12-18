'use strict';
// Drive the actual ArkTS open loop against a fixed native timeline.
// All markers are relative milliseconds. No URLs, tokens or process data are read.
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { stripTypeScriptTypes } = require('node:module');
const { runInNewContext } = require('node:vm');
const assert = require('node:assert/strict');

async function replay(root, running, ready, variant) {
  const service = join(root,'mobile/harmony/entry/src/main/ets/services');
  let now=0, polls=0, started=false;
  const timers = new Set();
  const env = {
    Date:{now:()=>now},
    setTimeout(callback,ms) {
      if(ms===8000) {timers.add(callback);return callback;}
      assert(ms>0 && ms<=350);
      now+=ms;
      queueMicrotask(callback);
      return callback;
    },
    clearTimeout(key) {timers.delete(key);},
    native:{privateNet(input) {
      if(input.startsWith('/')) {started=true;return 'starting';}
      if(input==='stop') {started=false;return 'closed';}
      assert.equal(input,'status');
      if(!started)return 'closed';
      polls++;
      if(now>=ready)return 'ready:43210';
      return now<running?'starting':'dialing';
    }},
    connection:{getDefaultNetSync:()=>({netId:1}),getConnectionPropertiesSync:()=>({interfaceName:'test',linkAddresses:[]})},
    GatewayUrl:{connection:x=>x,privateRoutes:new Set(['https://pc.test.ts.net'])},
    webview:{ProxyConfig:class {insertProxyRule(){}insertBypassRule(){}enableReverseBypass(){}},
      ProxyController:{applyProxyOverride(_,cb){cb();}}}
  };
  const source = readFileSync(join(service,'PrivateNetwork.ets'),'utf8').replace(/^import .*;$/gm,'').replace('export class','class');
  const session = runInNewContext(stripTypeScriptTypes(source)+'\nnew PrivateNetwork()',env);
  session.prefs = {};
  assert(await session.open({filesDir:'/fixture'},'https://pc.test.ts.net',()=>true,()=>{}));
  assert(now>=ready && now-ready<=350);
  session.stop();
  await session.chain;
  assert(!started && !timers.size);
  return {variant,lag:now-ready,polls};
}
async function run(input, ...roots) {
  if (!roots.length || !input) throw Error('pass node-ui.jsonl and one or more checkout roots');
  const results=readFileSync(input,'utf8').trim().split('\n').map(line=>JSON.parse(line));
  for(const batch of results) {
    if(!batch.clean)continue;
    assert(/^lab[0-9]+$/.test(batch.label));
    for(const row of batch.rows) {
      assert(row.length===12 && row.every(Number.isSafeInteger));
      const [i,,ok,,,start,running,,ready,observed] = row;
      assert(ok===1 && start>=0 && start<=running && running<=ready && ready<=observed && observed<35000);
      for(const [variant,root] of roots.entries()) {
        const stats=await replay(root,running,ready,variant);
        console.log(JSON.stringify({label:batch.label,i,...stats}));
      }
    }
  }
}
run(...process.argv.slice(2)).catch(err=>{console.error(err);process.exitCode=1;});
