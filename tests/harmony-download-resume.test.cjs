'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),crypto=require('node:crypto');
const {stripTypeScriptTypes}=require('node:module');
const ROOT='mobile/harmony/entry/src/main/ets/services/';
function load(name,c){const s=fs.readFileSync(ROOT+name+'.ets','utf8').replace(/^import .*;\r?\n/gm,'').replace(/export (class|interface)/g,'$1');vm.runInContext(stripTypeScriptTypes(s)+';globalThis.'+name+'='+name,c);return c[name];}
function fixture(t){
 fs.mkdirSync('.tmp',{recursive:true});const dir=fs.mkdtempSync('.tmp/harmony-download-');t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));
 const data=Buffer.alloc(1048576+219,7),requests=[],changed=[];let cookie='valid-cookie',identity='identity',hook=null,reply=null;
 const fileIo={OpenMode:{CREATE:1,READ_WRITE:2,TRUNC:4,APPEND:8,READ_ONLY:16},mkdirSync:fs.mkdirSync,listFileSync:fs.readdirSync,
  statSync:fs.statSync,readTextSync:p=>fs.readFileSync(p,'utf8'),unlinkSync:fs.unlinkSync,renameSync:fs.renameSync,fsyncSync:fs.fsyncSync,
  openSync(p,flags){return {fd:fs.openSync(p,flags&4?'w+':flags&8?'a+':flags&16?'r':'r+')};},closeSync:f=>fs.closeSync(typeof f==='number'?f:f.fd),
  writeSync:(fd,b)=>typeof b==='string'?fs.writeSync(fd,b):fs.writeSync(fd,Buffer.from(b)),readSync:(fd,b)=>fs.readSync(fd,Buffer.from(b),0,b.byteLength,null),copyFile:async(p,fd)=>fs.writeSync(fd,fs.readFileSync(p))};
 const c=vm.createContext({Uint8Array,ArrayBuffer,Date,Map,Set,fileIo,url:{URL:{parseURL:v=>new URL(v)}},
  util:{TextEncoder:class{encodeInto(v){return Buffer.from(v);}},TextDecoder:{create:()=>({decodeToString:d=>Buffer.from(d).toString()})}},
  Digest:{sha256:async b=>crypto.createHash('sha256').update(b).digest('hex')},DeviceBinding:{cookies:()=>cookie},
  GatewayHttp:class{cancel(){} async json(){return {authenticated:!!cookie,sessionSync:{gatewayId:'gateway',identity}};} async request(base,path,credential,limit,consume,body,headers){
   requests.push({base,path,credential,headers});const offset=Number(headers.Range.match(/=(\d+)/)[1]),last=Math.min(offset+1048576,data.length);
   let result={status:206,headers:{etag:'"one"','content-range':`bytes ${offset}-${last-1}/${data.length}`,'content-length':String(last-offset)},data:data.subarray(offset,last)};
   if(reply)result=await reply(result,offset);if(hook)await hook(offset);
   if(consume){consume(Uint8Array.from(result.data).buffer);return {...result,data:new Uint8Array(0)};}return result;
  }}});
 load('GatewayUrl',c);const Download=load('AttachmentDownload',c),d=new Download(s=>changed.push({...s}));d.init({filesDir:dir});
 return {d,Download,dir,data,requests,changed,c,cookie:v=>cookie=v,identity:v=>identity=v,hook:v=>hook=v,reply:v=>reply=v,
 start:()=>d.start({filesDir:dir},'https://gateway.example.ts.net/api/sessions/12345678-1234-4234-9234-123456789012/workspace/download?path=a','https://gateway.example.ts.net','attachment; filename="a.bin"',data.length)};
}
const digest=data=>crypto.createHash('sha256').update(data).digest('hex');
function digestGateway(f) {
 f.c.cryptoFramework={createMd(){const hash=crypto.createHash('sha256');return {
  update:async({data})=>hash.update(data),digest:async()=>({data:hash.digest()})
 };}};
 f.c.Digest.hex=data=>Buffer.from(data).toString('hex');
 f.reply(r=>({...r,headers:{...r.headers,etag:'"sha256-'+digest(f.data)+'"','X-Chunk-SHA256':digest(r.data)}}));
}
test('P2 #222 download verifies a resumed prefix before completion and requires an explicit restart after corruption',async t=>{
 const f=fixture(t);digestGateway(f);f.hook(offset=>{if(offset)f.d.pause();});await f.start();
 const path=f.dir+'/bridge-download/attachment.part',bytes=fs.readFileSync(path);bytes[0]^=1;fs.writeFileSync(path,bytes);
 f.hook(null);const restored=new f.Download(()=>{});restored.init({filesDir:f.dir});await restored.resume();
 assert.equal(restored.state.phase,'paused');assert.equal(restored.state.restart,true);assert.match(restored.state.error,/完整性/);
 const requests=f.requests.length;await restored.resume();assert.equal(f.requests.length,requests);
 await restored.resume(true);assert.equal(restored.state.phase,'complete');assert.deepEqual(fs.readFileSync(path),f.data);
});
test('P2 #222 reject a bad advertised chunk before append and reject same-size replacements after picker',async t=>{
 const f=fixture(t);digestGateway(f);f.reply(r=>({...r,headers:{...r.headers,'x-chunk-sha256':'0'.repeat(64)}}));
 await f.start();assert.equal(f.d.state.restart,true);assert.equal(f.d.state.bytes,0);
 digestGateway(f);await f.d.resume(true);assert.equal(f.d.state.phase,'complete');
 const output=f.dir+'/chosen.bin';fs.writeFileSync(output,'');
 f.c.picker={DocumentSaveOptions:class{},DocumentViewPicker:class{async save(){
  const file=f.dir+'/bridge-download/attachment.part',bytes=fs.readFileSync(file);bytes[1]^=1;fs.writeFileSync(file,bytes);return [output];
 }}};
 await assert.rejects(f.d.save({}),/完整性/);assert.equal(f.d.state.phase,'paused');assert.equal(f.d.state.restart,true);
 assert.equal(fs.statSync(output).size,0);
});
test('ordinary attachment pause/restart resumes validated chunks with Range and If-Range, no persisted credential',async t=>{
 const f=fixture(t);f.hook(offset=>{if(offset)f.d.pause();});await f.start();assert.equal(f.d.state.phase,'paused');assert.equal(f.d.state.bytes,1048576);
 const checkpoint=fs.readFileSync(f.dir+'/bridge-download/attachment.json','utf8');assert.ok(!checkpoint.includes('valid-cookie'));assert.match(JSON.parse(checkpoint).identity,/^[a-f0-9]{64}$/);
 f.hook(null);const restored=new f.Download(()=>{});restored.init({filesDir:f.dir});assert.equal(restored.state.phase,'paused');await restored.resume();
 assert.equal(restored.state.phase,'complete');assert.deepEqual(fs.readFileSync(f.dir+'/bridge-download/attachment.part'),f.data);
 const request=f.requests.at(-1);assert.equal(request.headers.Range,'bytes=1048576-2097151');assert.equal(request.headers['If-Range'],'"one"');
});
test('changed file and invalid ranges never append a mismatching suffix',async t=>{
 const f=fixture(t);f.reply((r,offset)=>offset?{...r,headers:{...r.headers,etag:'"two"'}}:r);await f.start();
 assert.equal(f.d.state.phase,'paused');assert.equal(f.d.state.restart,true);assert.equal(fs.statSync(f.dir+'/bridge-download/attachment.part').size,1048576);
 f.reply((r,offset)=>offset?{...r,headers:{...r.headers,'content-range':`bytes 0-${r.data.length-1}/${f.data.length}`}}:r);await f.d.resume(true);
 assert.equal(f.d.state.phase,'paused');assert.equal(fs.statSync(f.dir+'/bridge-download/attachment.part').size,1048576);
});
test('late response after pause and account switch cannot append or resume another account',async t=>{
 const f=fixture(t);let release;f.hook(offset=>offset?new Promise(done=>release=done):null);
 const work=f.start();for(let i=0;!release&&i<1000;i++)await new Promise(setImmediate);assert.ok(release);f.d.pause();release();await work;assert.equal(f.d.state.bytes,1048576);
 f.identity('another-account');f.hook(null);const before=f.requests.length;await f.d.resume();assert.equal(f.requests.length,before);assert.match(f.d.state.error,/身份已变化/);
 f.d.cancel();assert.equal(fs.existsSync(f.dir+'/bridge-download/attachment.part'),false);
});
test('legacy full response can download larger than a chunk, but resumed 200 must restart',async t=>{
 const f=fixture(t);f.reply(()=>({status:200,headers:{'content-length':String(f.data.length)},data:f.data}));await f.start();
 assert.equal(f.d.state.phase,'complete');assert.deepEqual(fs.readFileSync(f.dir+'/bridge-download/attachment.part'),f.data);
 const restored=new f.Download(()=>{});restored.init({filesDir:f.dir});assert.equal(restored.state.phase,'complete');
});
test('401 retains progress and corrupted checkpoint cannot select an arbitrary file',async t=>{
 const f=fixture(t);f.reply((r,offset)=>offset?{status:401,headers:{},data:Buffer.from('unauthorized')}:r);await f.start();
 assert.equal(f.d.state.bytes,1048576);assert.match(f.d.state.error,/重新登录/);
 const manifest=f.dir+'/bridge-download/attachment.json',row=JSON.parse(fs.readFileSync(manifest));row.route='/api/auth';fs.writeFileSync(manifest,JSON.stringify(row));
 const restored=new f.Download(()=>{});restored.init({filesDir:f.dir});assert.equal(restored.state.phase,'cancelled');assert.equal(fs.existsSync(f.dir+'/bridge-download/attachment.part'),false);
});
test('A04 A12 restarting under the wrong account keeps the original ETag, checkpoint and partial bytes',async t=>{
 const f=fixture(t),base='https://gateway.example.ts.net';
 f.reply((r,offset)=>offset?{...r,headers:{...r.headers,etag:'"changed"'}}:r);await f.start();
 assert.equal(f.d.state.restart,true);
 const owner=await f.Download.identityFor('gateway','identity');
 assert(f.d.belongs(base,owner));assert(!f.d.belongs('https://other.example.ts.net',owner));
 assert(!f.d.belongs(base,'different'));assert(!f.d.belongs(base,''));
 const before=f.requests.length;f.identity('other');await f.d.resume(true);
 assert.equal(f.requests.length,before);assert.equal(f.d.state.bytes,1048576);assert.equal(f.d.state.restart,true);
 const copy=new f.Download(()=>{});copy.init({filesDir:f.dir});assert.equal(copy.state.bytes,1048576);
 assert.equal(copy.state.restart,true);assert(copy.belongs(base,owner));
 f.identity('identity');f.reply(null);await copy.resume(true);
 assert.equal(copy.state.phase,'complete');assert.equal(f.requests[before].headers.Range,'bytes=0-1048575');
 assert.deepEqual(fs.readFileSync(f.dir+'/bridge-download/attachment.part'),f.data);
 await copy.resume(true);assert.equal(f.requests.length,before+2);
});
test('A04 A12 owner changes before the first byte cannot authorize a new project download or replace a checkpoint',async t=>{
 const f=fixture(t),base='https://gateway.example.ts.net',url=base+'/api/sessions/12345678-1234-4234-9234-123456789012/workspace/download?host=local&path=a';
 const hash=await f.Download.identityFor('gateway','identity');f.identity('other');
 await f.d.start({filesDir:f.dir},url,base,"attachment; filename*=UTF-8''%E5%9B%BE.png",f.data.length,hash);
 assert.equal(f.requests.length,0);assert.equal(f.d.state.phase,'paused');assert.equal(f.d.state.name,'图.png');
 assert(f.d.belongs(base,hash));assert(!f.d.belongs(base,await f.Download.identityFor('gateway','other')));
 const fresh=new f.Download(()=>{});
 await assert.rejects(fresh.start({filesDir:f.dir},url,base,'',0,hash));
 assert.equal(fresh.state.name,'图.png');f.identity('identity');await fresh.resume();
 assert.equal(fresh.state.phase,'complete');assert.equal(f.requests.length,2);
});
test('A12 a picker cannot save a different account or replacement file, and duplicate taps open one picker',async t=>{
 const f=fixture(t);await f.start();
 const target=f.dir+'/output.bin';let open=0,finish;
 fs.writeFileSync(target,'');
 f.c.picker={DocumentSaveOptions:class{},DocumentViewPicker:class{save(){open++;return new Promise(r=>finish=r);}}};
 const save=async()=>{
  const work=f.d.save({});await new Promise(setImmediate);await f.d.save({});return {work};
 };
 const first=await save();assert.equal(open,1);f.identity('switched');finish([target]);
 await assert.rejects(first.work);assert.equal(fs.statSync(target).size,0);assert.equal(f.d.state.phase,'complete');
 f.identity('identity');const second=await save();finish([]);await second.work;assert.equal(f.d.state.phase,'complete');
 const third=await save();finish([target]);await third.work;assert.deepEqual(fs.readFileSync(target),f.data);assert.equal(f.d.state.phase,'cancelled');
});
test('A05 A12 last-chunk checkpoint failure keeps a validated file available for immediate export',async t=>{
 const f=fixture(t),rename=f.c.fileIo.renameSync;
 f.c.fileIo.renameSync=(from,to)=>{
  if(JSON.parse(fs.readFileSync(from,'utf8')).state.phase==='complete')throw Error('disk full');
  return rename(from,to);
 };
 await f.start();assert.equal(f.d.state.phase,'complete');assert.match(f.d.state.error,/立即保存/);
 assert.deepEqual(fs.readFileSync(f.dir+'/bridge-download/attachment.part'),f.data);
 const before=f.requests.length;await f.d.resume();assert.equal(f.requests.length,before);
});
test('A02 A04 download fallback independently binds the current cookie if the archive is unavailable',async t=>{
 const f=fixture(t),base='https://gateway.example.ts.net';
 assert.equal(await f.d.confirmIdentity(base),await f.Download.identityFor('gateway','identity'));
 f.d.http.json=async()=>({authenticated:true});
 assert.equal(await f.d.confirmIdentity(base),crypto.createHash('sha256').update('valid-cookie').digest('hex'));
 f.d.http.json=async()=>{f.cookie('other');return {authenticated:true};};
 await assert.rejects(f.d.confirmIdentity(base));assert.equal(f.requests.length,0);
});
