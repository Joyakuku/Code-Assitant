import assert from 'node:assert/strict';
import {test} from 'node:test';
import {mkdtemp,mkdir,copyFile,readFile,writeFile,rm,stat,readdir} from 'node:fs/promises';
import {createServer} from 'node:net';
import {once} from 'node:events';
import {resolve,join} from 'node:path';
import {pathToFileURL} from 'node:url';

async function withPlugin(check){
  await mkdir(resolve('.tmp'),{recursive:true});
  const root=await mkdtemp(resolve('.tmp/dsh-plugin-test-')),disposers=[];
  try{
    const source=resolve('bridge/clients/deepseek'),bundle=join(root,'bundle'),home=join(root,'home'),profile=join(home,'profiles/web');
    await mkdir(bundle);await mkdir(profile,{recursive:true});
    await copyFile(join(source,'plugin/index.mjs'),join(bundle,'index.mjs'));
    await copyFile(join(source,'plugin/package.json'),join(bundle,'package.json'));
    await copyFile(join(source,'plugin/cordis.patch.yml'),join(bundle,'cordis.patch.yml'));
    await copyFile(join(source,'host.mjs'),join(bundle,'host.mjs'));
    const {apply}=await import(pathToFileURL(join(bundle,'index.mjs')));
    const ctx={profileContext:{name:'web',dir:profile,home},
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
    const status=await response.json();assert.equal(status.bridgeRevision,11);assert.deepEqual(status.plugin,binding.plugin);assert.equal(status.plugin.version,'0.2.1');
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
