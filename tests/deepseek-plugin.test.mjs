import assert from 'node:assert/strict';
import {test} from 'node:test';
import {mkdtemp,mkdir,cp,copyFile,readFile,writeFile,rm,stat,readdir} from 'node:fs/promises';
import {createServer} from 'node:net';
import {once} from 'node:events';
import {resolve,join} from 'node:path';
import {pathToFileURL} from 'node:url';

async function withPlugin(check, name = 'web'){
  await mkdir(resolve('.tmp'),{recursive:true});
  const root=await mkdtemp(resolve('.tmp/dsh-plugin-test-')),disposers=[];
  try{
    const source=resolve('bridge/clients/deepseek'),bundle=join(root,'bundle'),home=join(root,'home'),profile=join(home,'profiles',name);
    await mkdir(bundle);await mkdir(profile,{recursive:true});
    for (const directory of ['contract', 'drivers']) {
      await cp(join(source, 'plugin', directory), join(bundle, directory), {recursive: true});
    }
    await copyFile(join(source,'plugin/index.mjs'),join(bundle,'index.mjs'));
    await copyFile(join(source,'plugin/package.json'),join(bundle,'package.json'));
    await copyFile(join(source,'plugin/cordis.patch.yml'),join(bundle,'cordis.patch.yml'));
    await copyFile(join(source,'host.mjs'),join(bundle,'host.mjs'));
    const {apply}=await import(pathToFileURL(join(bundle,'index.mjs')));
    const ctx={profileContext:{name,dir:profile,home},
      sessionController:{list:async()=>({items:[]}),modelCatalog:async()=>({groups:[]})},
      sessionSkillCatalog:{},permissionPresets:{},agents:{list:()=>[]},workspaceRegistry:{},
      on:()=>{},effect:setup=>disposers.push(setup()),get:()=>undefined};
    const directory=join(profile,'codex-mobile-bridge');
    const json=async name=>JSON.parse(await readFile(join(directory,name),'utf8'));
    await check({start:()=>apply(ctx),stop:()=>disposers.pop()(),directory,json,ctx,apply,bundle});
  }finally{for(const dispose of disposers.reverse())await dispose();await rm(root,{recursive:true,force:true});}
}

test('standalone bundle preserves instance identity and refuses duplicate writers',()=>
  withPlugin(async({start,stop,directory,json,ctx,apply,bundle})=>{
    await start();
    const binding=await json('binding.json'),connection=await json('connection.json'),endpoint=await json('endpoint.json');
    assert.equal(binding.profile,'web');assert.equal(binding.instanceId,connection.instanceId);
    assert.equal(binding.packageDirectory,bundle);assert.equal(connection.token.length,64);
    if(process.platform!=='win32')assert.equal((await stat(join(directory,'connection.json'))).mode&0o777,0o600);
    const response=await fetch(`http://127.0.0.1:${endpoint.port}/mobile`,{method:'POST',headers:{Authorization:'Bearer '+connection.token},body:JSON.stringify({action:'status'})});
    const status = await response.json();
    assert.equal(status.contractVersion, 2);
    assert.deepEqual(status.plugin, binding.plugin);
    assert.equal(status.plugin.version, '0.3.0');
    assert.equal(status.instanceId, connection.instanceId);
    assert.equal(status.generation, endpoint.generation);
    assert.equal(status.capabilities.optimisticLock, true);
    assert.equal(status.capabilities.watch, false);
    assert.equal(status.nativeQuit, false);
    await assert.rejects(apply(ctx),/已有 Bridge 接入/);
    assert.deepEqual(await json('endpoint.json'),endpoint);
    await stop();
    await start();
    assert.deepEqual(await json('binding.json'),binding);
    assert.deepEqual(await json('connection.json'),connection);
    assert.notEqual((await json('endpoint.json')).generation,endpoint.generation);
    await stop();
    await writeFile(join(directory,'connection.json'),JSON.stringify({...connection,endpoint:'/other/endpoint.json'}),{mode:0o600});
    await assert.rejects(apply(ctx),/配置不匹配/);
    await assert.rejects(apply({...ctx,profileContext:{}}),/profileContext/);
  }));

const portReuse={skip:process.platform!=='linux'&&process.platform!=='win32'};
test('recovers stale endpoint when retained PID no longer listens and refuses occupied port without credentials',portReuse,()=>
  withPlugin(async({start,stop,directory,json})=>{
    await start();
    const binding=await json('binding.json'),connection=await json('connection.json'),endpoint=await json('endpoint.json');
    await stop();
    const path=join(directory,'endpoint.json');
    await writeFile(path,JSON.stringify({...endpoint,pid:process.pid}),{mode:0o600});
    await start();
    assert.deepEqual(await json('binding.json'),binding);
    assert.deepEqual(await json('connection.json'),connection);
    assert.notEqual((await json('endpoint.json')).generation,endpoint.generation);
    const refreshed=await json('endpoint.json');
    await stop();
    await writeFile(path,JSON.stringify({...refreshed,port:0}),{mode:0o600});
    await assert.rejects(start(),/端口无效/);
    let bytes=0,connections=0;
    const listener=createServer(socket=>{
      connections++;
      socket.on('data',data=>{bytes+=data.length;});
    });
    listener.listen(0,'127.0.0.1');
    await once(listener,'listening');
    const record={...refreshed,pid:process.pid,port:listener.address().port};
    try{
      await writeFile(path,JSON.stringify(record));
      await assert.rejects(start(),/已有 Bridge 接入/);
      assert.deepEqual(await json('endpoint.json'),record);
    }finally{await new Promise(resolve=>listener.close(resolve));}
    assert.equal(connections,1);
    assert.equal(bytes,0);
    await start();
  }));

const linux={skip:process.platform!=='linux'};
test('Linux recovers reused process and thread IDs without changing credentials',linux,()=>
  withPlugin(async({start,stop,directory,json})=>{
    await start();
    const binding=await json('binding.json'),connection=await json('connection.json');
    const tid=(await readdir('/proc/self/task')).map(Number).find(id=>id!==process.pid);
    assert.ok(tid);
    for(const pid of [tid,process.pid,2147483647]){
      const endpoint=await json('endpoint.json');
      await stop();
      await writeFile(join(directory,'endpoint.json'),JSON.stringify({...endpoint,pid}),{mode:0o600});
      await start();
      assert.deepEqual(await json('binding.json'),binding);
      assert.deepEqual(await json('connection.json'),connection);
      assert.notEqual((await json('endpoint.json')).generation,endpoint.generation);
    }
  }));

test('Linux refuses an occupied endpoint without transmitting credentials and releases failed startup locks',linux,()=>
  withPlugin(async({start,stop,directory,json})=>{
    await start();
    const endpoint=await json('endpoint.json');
    await stop();
    const path=join(directory,'endpoint.json');
    await writeFile(path,JSON.stringify({...endpoint,port:0}),{mode:0o600});
    await assert.rejects(start(),/端口无效/);
    let bytes=0,connections=0;
    const listener=createServer(socket=>{
      connections++;
      socket.on('data',data=>{bytes+=data.length;});
    });
    listener.listen(0,'127.0.0.1');
    await once(listener,'listening');
    const record={...endpoint,port:listener.address().port};
    try{
      await writeFile(path,JSON.stringify(record));
      await assert.rejects(start(),/已有 Bridge 接入/);
      assert.deepEqual(await json('endpoint.json'),record);
    }finally{await new Promise(resolve=>listener.close(resolve));}
    assert.equal(connections,1);
    assert.equal(bytes,0);
    await start();
  }));

test('Linux permits only one publisher when a profile starts concurrently',linux,()=>
  withPlugin(async({start,json})=>{
    const results=await Promise.allSettled([start(),start()]);
    assert.equal(results.filter(r=>r.status==='fulfilled').length,1);
    assert.match(results.find(r=>r.status==='rejected').reason.message,/已有 Bridge 接入/);
    assert.equal((await json('binding.json')).instanceId,(await json('connection.json')).instanceId);
    assert.equal((await json('endpoint.json')).pid,process.pid);
  }));

function nativeSession(ctx, {locked, events = true} = {}) {
  const row = {
    sessionId: 'test-session', cwd: ctx.profileContext.dir, running: false,
    projections: {asOfSeq: 8, values: {modelSelection: {next: {provider: 'deepseek-account', model: 'chat'}}}},
  };
  const event = (seq, type, data) => ({event: {seq, type, time: seq * 1000, data}});
  const records = [
    event(1, 'turn/start', {turn: 1}),
    event(2, 'user/message', {content: [{text: 'hello'}, {type: 'image', attachment: {name: '图.png'}}]}),
    event(3, 'tool/call', {name: '🔎', query: '例子'}),
    event(4, 'tool/result', {result: true}),
    event(5, 'request/header', {header: {config: {provider: 'deepseek-account', model: 'chat', reasoningEffort: 'high', secret: 'private'}}}),
    event(6, 'assistant/message', {message: {source: {provider: 'deepseek-account', model: 'chat'},
      content: [{type: 'thinking', thinking: 'first'}, {text: 'done'}]}}),
    event(7, 'turn/end', {turn: 1, reason: {kind: 'completed'}}),
    event(8, 'turn/start', {turn: 2}),
  ];
  const calls = [], handlers = {};
  ctx.on = (name, callback) => { handlers[name] = callback; };
  ctx.agents = new Map([[row.sessionId, {id: row.sessionId}]]);
  ctx.permissionPresets.catalog = () => ({options: []});
  ctx.get = key => key === 'deepseekAccount' ? {getState: async () => ({status: 'credential-stored'})} : null;
  Object.assign(ctx.sessionController, {
    list: async () => ({items: [row]}),
    [events ? 'events' : 'page']: async () => ({records, hasMore: false}),
    projections: async () => row.projections,
    prompt: async value => { calls.push(value); return {accepted: true}; },
    modelCatalog: async () => ({groups: [{id: 'deepseek-account', models: [{id: 'chat'}]}]}),
  });
  if (locked) ctx.sessionController.state = async () => ({cursor: 8, running: false, active: true});
  return {row, calls, handlers};
}

async function client(json) {
  const {instanceId, token} = await json('connection.json');
  const {port, generation} = await json('endpoint.json');
  const header = {contractVersion: 2, generation, instanceId};
  return async (action, fields = {}, body = {}, authorization = 'Bearer ' + token) => {
    const response = await fetch('http://127.0.0.1:' + port + '/mobile', {
      method: 'POST', headers: {authorization},
      body: JSON.stringify({...header, action, sid: action === 'status' ? null : 'test-session', ...fields, body}),
    });
    return {http: response.status, ...response.status === 403 ? {} : await response.json()};
  };
}

function proofFor(detail) {
  return {
    expectedCatalogRevision: detail.catalogRevision,
    ownerRevision: detail.ownerRevision, expectedCwd: detail.session.cwd, expectedModel: detail.session.model,
  };
}

test('v2 projects desktop history and binds the native write to its generation, catalog and owner', () =>
  withPlugin(async ({ctx, start, stop, json}) => {
    const {calls} = nativeSession(ctx);
    await start();
    const call = await client(json);
    const status = await call('status');
    assert.equal(status.capabilities.optimisticLock, false);
    assert.equal(status.capabilities.send, true);
    assert.equal((await call('status', {}, {}, (await json('connection.json')).token)).http, 403);
    assert.equal((await call('quit')).code, 'unsupported');
    assert.equal((await call('detail', {sid: 'missing'})).code, 'not_found');
    assert.equal((await call('detail', {contractVersion: 1})).http, 400);
    const detail = await call('detail');
    assert.equal(detail.http, 200);
    assert.equal(detail.sid, 'test-session');
    assert.equal(detail.catalogRevision, status.catalogRevision);
    assert.match(detail.ownerRevision, /^[a-f0-9]{64}$/);
    assert.deepEqual(detail.capabilities, detail.session.capabilities);
    assert.equal(detail.session.web, undefined);
    assert.equal(detail.records, undefined);
    assert.ok(!JSON.stringify(detail).includes('private'));
    assert.deepEqual(detail.turns, [
      {turnId: '1', status: 'completed', sequence: 7, endReason: 'completed'},
      {turnId: '2', status: 'inProgress', sequence: 8},
    ]);
    const [user, image, tool, result, reasoning, answer] = detail.messages;
    assert.equal(user.timestamp, 2000);
    assert.equal(image.timestamp, undefined);
    assert.deepEqual(image.attachments[0]._nativeImage, {seq: 2, part: 1});
    assert.equal(tool.activityInputLength, Array.from(tool.text).length);
    assert.equal(tool.activityOutputOffset, tool.activityInputLength);
    assert.equal(result.activityType, 'tool-output');
    assert.equal(reasoning.role, 'reasoning');
    assert.equal(reasoning.timestamp, undefined);
    assert.equal(answer.phase, 'final_answer');
    assert.equal(answer.forkMessageId, '7');
    assert.equal(answer.effort, 'high');
    assert.equal(answer.turnStartedAt, 1000);
    assert.equal(answer.turnCompletedAt, 7000);
    const proof = proofFor(detail), body = {id: 'write', text: 'text'};
    for (const key of ['ownerRevision', 'generation', 'instanceId', 'expectedCwd', 'expectedModel', 'expectedCatalogRevision']) {
      const denied = await call('send', {...proof, [key]: 'other'}, body);
      assert.equal(denied.code, 'conflict');
      assert.equal(denied.notSent, true);
    }
    assert.equal(calls.length, 0);
    assert.equal((await call('send', proof, body)).status, 'accepted');
    assert.equal(calls.length, 1);
    await stop();
    await start();
    const updated = await client(json);
    const fresh = await updated('detail');
    assert.notEqual(fresh.generation, detail.generation);
    assert.equal(fresh.ownerRevision, detail.ownerRevision);
    await writeFile(join(ctx.profileContext.home, 'settings.yaml'), 'provider: changed');
    assert.equal((await updated('send', proof, body)).code, 'conflict');
    assert.notEqual((await updated('detail')).ownerRevision, detail.ownerRevision);
    assert.equal(calls.length, 1);
  }, 'desktop'));

test('v2 lock is mandatory for writes and native approvals stay tied to the exact request', () =>
  withPlugin(async ({ctx, start, json}) => {
    const {handlers, row, calls} = nativeSession(ctx, {locked: true, events: false});
    await start();
    const call = await client(json);
    const first = await call('detail');
    assert.equal(first.http, 200);
    assert.equal(first.capabilities.optimisticLock, true);
    const proof = proofFor(first);
    const body = {text: 'guarded', id: 'write'};
    assert.equal((await call('send', proof, body)).notSent, true);
    assert.equal(calls.length, 0);
    const lock = {webCwd: row.cwd, webModel: first.session.model, webVersion: first.session.web.version};
    assert.equal((await call('send', proof, {...lock, ...body})).status, 'accepted');
    const pending = handlers['approval/request']({agent: {id: row.sessionId}, toolName: 'read'}, () => 'unavailable');
    const guarded = await call('detail');
    const {requests, web} = guarded.session;
    assert.equal(web.forms[0].id, requests[0].id);
    assert.equal(web.forms[0].method, 'dsh/approval');
    assert.equal(web.versions[0].id, requests[0].id);
    assert.match(web.versions[0].version, /^[a-f0-9]{24}$/);
    assert.equal(web.versions[0].sketch, undefined);
    const response = {...lock, requestId: requests[0].id, decision: 'decline'};
    assert.equal((await call('respond', proof, response)).code, 'conflict');
    assert.equal((await call('respond', proof, {...response, webVersion: web.version})).status, 'accepted');
    assert.equal(await pending, 'rejected');
    ctx.sessionController.prompt = async () => { throw new Error('private path'); };
    const uncertain = await call('send', proof, {...lock, ...body});
    assert.equal(uncertain.code, 'internal');
    assert.equal(uncertain.notSent, undefined);
    assert.ok(!uncertain.error.includes('private path'));
  }));

test('a locked host missing state and projection services can still read the saved cut', () =>
  withPlugin(async ({ctx, start, json}) => {
    const {calls} = nativeSession(ctx);
    delete ctx.sessionController.projections;
    await start();
    const call = await client(json);
    const detail = await call('detail');
    assert.equal(detail.http, 200);
    assert.equal(detail.readOnly, true);
    assert.equal(detail.ownerRevision, '');
    assert.equal(detail.capabilities.send, false);
    assert.equal(detail.messages.length, 6);
    assert.equal((await call('send', proofFor(detail), {id: 'blocked', text: 'text'})).notSent, true);
    assert.equal(calls.length, 0);
  }));
