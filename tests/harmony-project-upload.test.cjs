'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const crypto=require('node:crypto'),{stripTypeScriptTypes}=require('node:module');
const block=1048576,root='mobile/harmony/entry/src/main/ets/services/';
const hash=b=>crypto.createHash('sha256').update(b).digest();
function fixture(size=block*2+31){
 const content=crypto.randomBytes(size),calls=[],reads=[],progress=[];
 let valid=true,visible=true,closed=0,position=0,limit=8,chain=Buffer.alloc(32),cursor=0,intercept=()=>{};
 const stamp={isFile:()=>true,size,ino:4n,mtime:1,ctime:1,mtimeNs:10n,ctimeNs:10n};
 const proof={verifiedSession:JSON.stringify(['deepseek:'+'d'.repeat(32),'local','case&thread/1'])};
 const access={base:'https://gateway.example.ts.net',cookie:'session=fixture',csrf:'q'.repeat(40),
  current:()=>valid,valid:async()=>valid};
 const reader={async projectAccess(){if(!valid)throw Error('stale');return {...access,limit};}};
 const fileIo={OpenMode:{READ_ONLY:0},open:async()=>{position=0;return {fd:7};},
  stat:async()=>({...stamp}),close:async()=>{closed++;},read:async(fd,data,options)=>{
   assert.equal(fd,7);assert.equal(options,undefined);reads.push(data.byteLength);
   const n=content.copy(Buffer.from(data),0,position,position+data.byteLength);position+=n;return n;
  }};
 class GatewayHttp{
  cancel(){}
  async request(base,path,cookie,cap,consume,body,headers){
   assert.equal(base,access.base);assert.equal(cookie,access.cookie);
   const url=new URL(path,base),q=Object.fromEntries(url.searchParams);
   const action=q.uploadAction||'read';calls.push({action,path,body});
   assert.equal(q.sessionId,'case&thread/1');assert.equal(q.entry,'deepseek:'+'d'.repeat(32));assert.equal(q.scope,undefined);
   assert.equal(q.path,'目录 & #/a+b 甲.bin');
   if(action==='read'){
    assert.equal(body,undefined);assert.equal(cap,1);assert.equal(headers.Range,size?'bytes=0-0':undefined);
    assert.equal(url.pathname,'/api/desktop-sessions/deepseek/workspace/download');
    const response={status:size?206:200,headers:{ETag:'"sha256-'+hash(content).toString('hex')+'"','Content-Range':'bytes 0-0/'+size},data:content.subarray(0,1)};
    await intercept(action,response);return response;
   }
   assert.equal(headers['X-CSRF-Token'],access.csrf);assert.equal(cap,32768);
   assert.equal(url.pathname,'/api/desktop-sessions/deepseek/workspace/upload');
   assert.equal(Number(q.total),size);assert.match(q.uploadId,/^[0-9a-f-]{36}$/);
   if(action==='append'){
    assert.equal(Number(q.offset),cursor);assert.equal(body.byteLength,Math.min(block,size-cursor));
    const bytes=Buffer.from(body);assert.deepEqual(bytes,content.subarray(cursor,cursor+bytes.length));
    assert.equal(q.digest,hash(bytes).toString('hex'));chain=hash(Buffer.concat([chain,hash(bytes)]));cursor+=bytes.length;
   }else{
    assert.equal(body.byteLength,0);assert.equal(Number(q.offset),action==='finish'?size:0);
    assert.equal(q.digest,action==='finish'?chain.toString('hex'):'0'.repeat(64));
   }
   const result={name:'a+b 甲.bin',path:q.path,size,offset:cursor};
   if(action==='finish'){assert.equal(cursor,size);result.sha256=hash(content).toString('hex');result.existing=false;}
   const status=await intercept(action,result);
   return {status:status||200,data:Buffer.from(JSON.stringify(result))};
  }
 }
 const context=vm.createContext({GatewayHttp,Uint8Array,ArrayBuffer,fileIo,
  util:{generateRandomUUID:crypto.randomUUID,TextDecoder:{create:()=>({decodeToString:b=>b.toString()})}},
  cryptoFramework:{createMd(kind){assert.equal(kind,'SHA256');const md=crypto.createHash('sha256');
   return {update:async({data})=>{md.update(data);},digest:async()=>({data:md.digest()})};}}});
 for(const name of ['Digest','ProjectTools','OnlineReader','ProjectUpload']){
  const source=fs.readFileSync(root+name+'.ets','utf8').replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
  vm.runInContext(stripTypeScriptTypes(source),context);
 }
 const {ProjectUpload,ProjectFile,projectDestination}=vm.runInContext('({ProjectUpload,ProjectFile,projectDestination})',context);
 const task=new ProjectUpload(reader,proof,()=>visible);
 const run=async()=>task.send(await ProjectFile.inspect('file:///fixture.bin'),'目录 & #','a+b 甲.bin',p=>progress.push(p));
 return {run,task,stamp,projectDestination,progress,calls,content,reads,closed:()=>closed,actions:()=>calls.map(c=>c.action),
  hook:fn=>intercept=fn,invalidate:()=>{valid=false;},hide:()=>{visible=false;},limit:n=>{limit=n;}};
}
test('A12 native upload binds each block, partial tail, empty file, final hash and a single attempt',async()=>{
 for(const size of [0,1,block,2*block+31]){
  const f=fixture(size);f.hook((action,r)=>{if(action==='finish')r.existing=true;});
  assert.equal(await f.run(),true);assert.equal(f.closed(),2);
  assert.deepEqual(f.actions(),['start',...Array(Math.ceil(size/block)).fill('append'),'finish']);
  assert.equal(new Set(f.calls.map(c=>new URL(c.path,'https://fixture.invalid').searchParams.get('uploadId'))).size,1);
  assert.equal(f.progress.at(-1),100);assert.deepEqual(f.reads,size===0?[]:size>block?[block,block,31]:[size]);
  await assert.rejects(f.run());assert.equal(f.actions().filter(a=>a==='finish').length,1);
 }
});
test('A12 native upload rejects non-project destinations and keeps names separate from directories',()=>{
 const {projectDestination:join}=fixture(0);
 assert.equal(join('','a #?.txt'),'a #?.txt');
 for(const [d,n] of [['','.'],['','..'],['','./file'],['','c:\\host'],['a/../b','file'],['','\u0000'],['.GiT. ','file'],
   ['',' \n'],['','a/b'],['','\u202etxt'],['/','file'],['a/.bridge-upload-stage','b'],['','x'.repeat(4097)]])assert.throws(()=>join(d,n));
});
test('A04 A06 A12 failed blocks, cancellation, replaced files, connection changes and lowered limits never publish',async()=>{
 for(const failure of ['offset','path','name','size','change','cancel','disconnect','owner','limit','hidden']){
  const f=fixture(block+2);f.hook((action,r)=>{
   if(action!=='append')return;
   if(failure in r)r[failure]='changed';
   if(failure==='change')f.stamp.ctimeNs++;
   if(failure==='cancel')f.task.cancel();
   if(failure==='disconnect')throw Error('lost');
   if(failure==='owner')f.invalidate();
   if(failure==='limit')f.limit(1);
   if(failure==='hidden')f.hide();
  });
  await assert.rejects(f.run());await new Promise(resolve=>setImmediate(resolve));
  assert.equal(f.closed(),2);assert(!f.actions().includes('finish'));assert.equal(f.task.unknown,false);
  assert.equal(f.actions().includes('cancel'),failure!=='owner',failure);
 }
});
test('A12 uncertain finish permits only a digest and range checked read with the original identity',async()=>{
 for(const size of [0,37]){
  for(const failure of ['lost','digest','path','size']){
   const f=fixture(size);f.hook((action,r)=>{if(action==='finish'){
    if(failure==='lost')throw Error('lost');r[failure==='digest'?'sha256':failure]='wrong';
   }});
   await assert.rejects(f.run());assert(f.task.unknown);
   f.hook((a,r)=>{assert.equal(a,'read');r.headers.ETag='"sha256-'+'0'.repeat(64)+'"';});assert.equal(await f.task.verify(),false);
   f.hook((a,r)=>{r.status=302;});assert.equal(await f.task.verify(),false);
   f.hook(()=>{});assert.equal(await f.task.verify(),true);
   f.invalidate();await assert.rejects(f.task.verify());await assert.rejects(f.run());
   assert.deepEqual(f.actions().slice(-4),['finish','read','read','read']);
  }
 }
});
test('A12 a definite name collision keeps rename available and removes only the staging transaction',async()=>{
 const f=fixture(4);f.hook((a,r)=>{if(a==='finish'){r.error='同名文件已存在，请修改上传文件名';return 400;}});
 await assert.rejects(f.run(),/同名/);await new Promise(resolve=>setImmediate(resolve));
 assert.equal(f.task.unknown,false);assert.deepEqual(f.actions(),['start','append','finish','cancel']);
});
