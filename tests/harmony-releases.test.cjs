'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const crypto = require('node:crypto');
const { stripTypeScriptTypes } = require('node:module');
const moduleText = fs.readFileSync('mobile/harmony/entry/src/main/ets/services/ReleaseFlow.ets', 'utf8')
  .replace(/^import .*;$/gm, '').replaceAll('export ', '');
const keys = crypto.generateKeyPairSync('ed25519');
const signingKey = keys.publicKey.export({format: 'der', type: 'spki'}).subarray(-32).toString('base64');
const pinned = /der\.set\(codec.decodeSync\('(.+)'\), 12/.exec(moduleText)[1];
const sha = bytes => crypto.createHash('sha256').update(bytes).digest('hex');

function load(installed = 146) {
  // Replace only the public key in this isolated VM. The HAP has no runtime key override.
  const source = moduleText.replace(pinned, signingKey);
  const context = {
    util: {
      Base64Helper: class { decodeSync(s) { return Buffer.from(s, 'base64'); } },
      TextDecoder: {create: () => ({decodeToString: bytes => new TextDecoder().decode(bytes)})},
      generateRandomUUID: crypto.randomUUID
    },
    Digest: {sha256: async bytes => sha(bytes)},
    MobileIdentity: {buildNumber: () => installed}, setTimeout, clearTimeout,
    cryptoFramework: {
      createAsyKeyGenerator: alg => ({
        convertKey: async ({data}) => {
          assert.equal(alg, 'Ed25519');
          return {pubKey: crypto.createPublicKey({key: Buffer.from(data), format: 'der', type: 'spki'})};
        }
      }),
      createVerify: () => ({
        async init(key) { this.key = key; },
        async verify(data, sig) { return crypto.verify(null, data.data, this.key, sig.data); }
      })
    }
  };
  return vm.runInNewContext(stripTypeScriptTypes(source) + ';({verifiedRelease,ReleaseFlow})', context);
}

function snapshot(options = {}) {
  const name = 'Code-Assitant-HarmonyOS-arm64-unsigned.hap';
  const asset = {platform:'harmony',channel:'local',build:147,version:'2.3.1',name,
    url:'https://github.com/Joyakuku/Code-Assitant/releases/download/v0.9.4/' + name,
    size:320,sha256:'ab'.repeat(32),minProtocol:1,maxProtocol:1,...options.asset};
  const doc = {schema:1,keyId:'v1',tag:'v0.9.4',seq:4,notes:'Changes',assets:[asset],...options.document};
  const bytes=Buffer.from(JSON.stringify(doc));
  return {...asset, seq:doc.seq, notes:doc.notes, manifest:bytes.toString('base64'),
    signature:crypto.sign(null,bytes,keys.privateKey).toString('base64'),
    authorized:true,compatible:true,device:'abc1234abc123400',received:0,state:'idle',...options.response};
}

function fixture(stored = '', installed = 146) {
  const { ReleaseFlow } = load(installed);
  let view, active = true;
  const calls = [], api = {
    projectReader: () => api, releaseScope: () => active ? 'verified-pair' : '', cancel: () => {},
    archiveUsage: async () => ({pending:0}),
    async releaseRequest(action, fields, permitted) {
      calls.push({action, fields});
      assert.ok(permitted());
      return api.reply(action,fields);
    },
    reply: () => snapshot()
  };
  const prefs = {
    releaseState: () => stored,
    async saveRelease(scope, prior, next) {
      assert.equal(scope,'verified-pair'); assert.equal(prior,stored); stored=next;
    }
  };
  const flow = new ReleaseFlow(api,prefs,value => {view=value;},()=>assert.fail('unexpected revoke'),()=>true);
  return {flow,api,calls,view:()=>view,stored:()=>stored,disconnect:()=>{active=false;}};
}

test('manifest selection verifies the signed raw bytes, exact target, sequence and compatibility', async () => {
  const {verifiedRelease} = load(), good = snapshot();
  const hash = sha(Buffer.from(good.manifest,'base64'));
  assert.equal((await verifiedRelease(good,4,hash)).version,'2.3.1');
  for (const bad of [
    {...good,signature:Buffer.alloc(64).toString('base64')}, {...good,build:999},
    {...good,notes:'tampered'}, {...good,sha256:'f'.repeat(64)}, {...good,received:321},
    snapshot({asset:{channel:'public'}}),snapshot({asset:{url:'https://example.invalid/foo'}}),
    snapshot({document:{keyId:'unknown'}}),snapshot({document:{seq:3}})
  ]) await assert.rejects(verifiedRelease(bad,4,hash));
  await assert.rejects(verifiedRelease(good,4,'0'.repeat(64)));
  const newer=snapshot({asset:{minProtocol:2,maxProtocol:3}});
  assert.equal((await verifiedRelease(newer,0,'')).compatible,false);
});

test('fresh profiles only check and an opt-in download never installs or fetches a skipped release', async t => {
  const f=fixture(); t.after(()=>f.flow.close());
  await f.flow.request('check');
  assert.deepEqual(f.calls.map(c=>c.action),['check']);
  assert.equal(f.view().check,true);assert.equal(f.view().download,false);
  await f.flow.option('skip');await f.flow.option('download');await f.flow.request('check',true);
  assert.equal(f.view().skipped,true);assert.equal(f.calls.length,2);
  await f.flow.option('skip');await f.flow.request('check');await new Promise(setImmediate);
  assert.deepEqual(f.calls.map(c=>c.action),['check','check','check','download']);
  assert.equal(f.calls[3].fields.seq,4);
  await f.flow.option('check');
  const off=fixture(f.stored());t.after(()=>off.flow.close());
  off.flow.start();assert.equal(off.calls.length,0);
});

test('uncertain installation records one UUID before dispatch, then only reconciles that request', async t=>{
  const f=fixture();t.after(()=>f.flow.close());
  f.flow.open(true);
  f.api.reply=(action,fields)=>{
    if (action==='install') {
      assert.equal(JSON.parse(f.stored()).operation,fields.operation);
      throw Error('lost');
    }
    return snapshot({response:{state:'ready',received:320}});
  };
  await f.flow.request('check');await f.flow.request('install');await f.flow.request('install');
  assert.equal(f.view().pending,true);assert.equal(f.calls.filter(c=>c.action==='install').length,1);
  const resumed=fixture(f.stored());t.after(()=>resumed.flow.close());
  resumed.api.reply=()=>snapshot({response:{state:'unknown'}});
  resumed.flow.start();await new Promise(setImmediate);
  assert.equal(resumed.calls[0].action,'status');
  assert.equal(resumed.calls[0].fields.operation,f.calls[1].fields.operation);
  assert.equal(resumed.view().pending,true);
  const upgraded=fixture(f.stored(),147);t.after(()=>upgraded.flow.close());
  upgraded.flow.start();assert.equal(upgraded.view().pending,false);assert.equal(upgraded.calls.length,0);
});

test('revoked ownership, hidden pages, missing grants and queued delivery all prevent installation', async t=>{
  const f=fixture();t.after(()=>f.flow.close());
  f.api.reply=()=>snapshot({response:{state:'ready',authorized:false}});
  await f.flow.request('check');await f.flow.request('install');
  f.api.reply=()=>snapshot({response:{state:'ready'}});
  await f.flow.request('check');await f.flow.request('install');
  f.flow.open(true);await new Promise(setImmediate);
  f.api.archiveUsage=async()=>({pending:1});
  await f.flow.request('install');assert.match(f.view().message,/待发/);
  f.disconnect();await f.flow.request('install');
  assert.equal(f.calls.some(c=>c.action==='install'),false);
});

test('desktop controls allow a signed gateway check and download only, never an installation or restart', async t=>{
  const f=fixture();t.after(()=>f.flow.close());
  const name='Code-Assitant-Gateway.zip';
  f.api.reply=action=>snapshot({asset:{platform:'gateway',channel:'public',name,build:10001,version:'0.10.1',
    url:'https://github.com/Joyakuku/Code-Assitant/releases/download/v0.9.4/'+name},
    response:{gatewayVersion:'0.10.0',gatewayBuild:10000,state:action==='download'?'downloading':'idle'}});
  f.flow.open(true);
  await f.flow.request('gateway-check');await f.flow.request('gateway-download');
  await f.flow.request('gateway-install');await f.flow.request('gateway-restart');
  assert.deepEqual(f.calls.map(c=>c.action),['check','download']);
  assert.equal(f.calls[0].fields.manual,true);
  assert.equal(f.calls[1].fields.seq,4);
  assert.equal(f.calls[1].fields.platform,'gateway');
  assert.equal(f.calls[1].fields.channel,'public');
  assert.equal(f.view().computer.state,'downloading');
  assert.equal(f.view().build,0);
});

test('Harmony 236 237 verifies an interrupted download or cancellation by status before allowing a new request', async t=>{
  for(const operation of ['download','cancel']){
    const f=fixture();t.after(()=>f.flow.close());f.flow.open(true);
    f.api.reply=action=>{
      if(action===operation){
        assert.equal(JSON.parse(f.stored()).transfer,operation);
        throw Error('reply lost');
      }
      return snapshot({response:{state:operation==='download'?'idle':'downloading'}});
    };
    await f.flow.request('check');await f.flow.request(operation);await f.flow.request(operation);
    assert.deepEqual(f.calls.map(c=>c.action),['check',operation]);assert.equal(f.view().transfer,operation);
    const resumed=fixture(f.stored());t.after(()=>resumed.flow.close());
    resumed.api.reply=()=>snapshot({response:{state:operation==='download'?'ready':'idle'}});
    resumed.flow.start();await new Promise(setImmediate);
    assert.deepEqual(resumed.calls.map(c=>c.action),['status']);
    assert.equal(resumed.view().pending,false);
  }
});
test('Harmony 239 240 will not accept an installation receipt for a different release', async t=>{
  const f=fixture();t.after(()=>f.flow.close());f.flow.open(true);
  f.api.reply=action=>{
    if(action==='install')throw Error('lost');
    if(action==='status')return snapshot({asset:{build:149},document:{seq:6},response:{state:'installed'}});
    return snapshot({response:{state:'ready'}});
  };
  await f.flow.request('check');await f.flow.request('install');await f.flow.request('status');
  assert.equal(f.view().pending,true);assert.match(f.view().message,/待核对/);
  await f.flow.request('install');assert.equal(f.calls.filter(c=>c.action==='install').length,1);
});
test('Harmony 241 reconciles a gateway download on the original platform without resending it', async t=>{
  const f=fixture();t.after(()=>f.flow.close());f.flow.open(true);
  const name='Code-Assitant-Gateway.zip';
  const reply=(action,fields)=>{
    assert.equal(fields.platform,'gateway');assert.equal(fields.channel,'public');
    if(action==='download')throw new Error('lost');
    return snapshot({asset:{platform:'gateway',channel:'public',name,build:10001,version:'0.10.1',
      url:'https://github.com/Joyakuku/Code-Assitant/releases/download/v0.9.4/'+name},
      response:{gatewayVersion:'0.10.0',gatewayBuild:10000,state:'idle'}});
  };
  f.api.reply=reply;await f.flow.request('gateway-check');await f.flow.request('gateway-download');
  assert.equal(f.view().transfer,'gateway-download');
  await f.flow.request('gateway-download');assert.equal(f.calls.length,2);
  const resumed=fixture(f.stored());t.after(()=>resumed.flow.close());resumed.api.reply=reply;
  resumed.flow.start();await new Promise(setImmediate);
  assert.deepEqual(resumed.calls.map(c=>c.action),['status']);assert.equal(resumed.view().pending,false);
});
