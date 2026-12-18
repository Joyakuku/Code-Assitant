'use strict';
// Real HTTP over a task-private Unix socket. No IP listener or live credentials.
// Replace the listener between a truncated event and the next subscription.
const {mkdtempSync,rmdirSync,readFileSync}=require('node:fs');
const {stripTypeScriptTypes}=require('node:module');
const {runInNewContext}=require('node:vm');
const http=require('node:http');
const assert=require('node:assert/strict');
const {resolve}=require('node:path');
const source=['SessionFrames','SessionSubscription'].map(name=>
  readFileSync('mobile/harmony/entry/src/main/ets/services/'+name+'.ets','utf8')
  .replace(/^import .*;$/gm,'').replaceAll('export ','')).join('\n');
class Transport{
  cancel(){this.request?.destroy();this.request=null;}
}
const Subscription=runInNewContext(stripTypeScriptTypes(source)+'\nSessionSubscription',
  {GatewayHttp:Transport,setTimeout,clearTimeout});
const event='data: {"changed":[0],"unavailable":[]}\n\n';
const beat=': heartbeat\n\n';

async function replay(socketPath,n){
  const sockets=new Set();
  let server,subscription,dials=0,observed=0,late,cut,start=performance.now(),recovered,previous;
  let authorized=true;
  const hints=[];
  const {promise,resolve:done,reject:failed}=Promise.withResolvers();
  const timeout=setTimeout(()=>failed(Error('recovery timeout')),4000);
  const stop=async()=>{
    if(!server)return;
    const closing=new Promise(resolve=>server.close(resolve));
    const closed=Array.from(sockets,socket=>new Promise(resolve=>{
      socket.once('close',resolve);socket.destroy();
    }));
    await Promise.all([closing,...closed]);
  };
  const listen=async(second)=>{
    server=http.createServer((req,res)=>{
      assert.equal(req.method,'POST');assert.equal(req.url,'/api/updates');
      req.resume();
      res.writeHead(200,{'Content-Type':'text/event-stream'});
      if(second){
        res.write(beat);
        res.write(event.slice(0,9));
        res.write(event.slice(9));
        return;
      }
      res.write(beat+event.slice(0,1+n%(event.length-1)),async()=>{
        try{
          cut=performance.now();
          await stop();
          await listen(true);
        }catch(error){failed(error);}
      });
    });
    server.on('connection',socket=>{sockets.add(socket);socket.on('close',()=>sockets.delete(socket));});
    await new Promise((resolve,reject)=>{server.on('error',reject);server.listen(socketPath,resolve);});
  };
  const child={cancel(){},watchSession(_proof,transport,started,consume){
    if(!dials)previous=consume;
    dials++;started();
    return new Promise((resolve,reject)=>{
      const req=transport.request=http.request({socketPath,path:'/api/updates',method:'POST',agent:false},res=>{
        res.on('data',chunk=>{try{consume(Uint8Array.from(chunk).buffer);}catch(error){reject(error);}});
        res.on('error',reject);res.on('end',()=>resolve(res.statusCode));
      });
      req.on('error',reject);req.end('{}');
    });
  }};
  try{
    await listen(false);
    subscription=new Subscription({projectReader:()=>child},{},()=>authorized,valid=>{
      hints.push(valid);
      if(valid){recovered=performance.now();done();}
    },()=>failed(Error('subscription retired')),()=>observed++);
    subscription.start();
    await promise;
    assert.equal(dials,2);assert.equal(observed,2);assert.deepEqual(hints,[false,true]);
    assert.throws(()=>previous(new TextEncoder().encode(event).buffer));
    authorized=false;subscription.cancel();
    assert.deepEqual(hints,[false,true]);
    late=hints.length;
  }finally{
    clearTimeout(timeout);subscription?.cancel();
    await stop();
  }
  assert.equal(sockets.size,0);assert.equal(hints.length,late);
  return {n,dials,observed,invalidations:hints.filter(Boolean).length,open:sockets.size,
    recovery:recovered-cut,elapsed:performance.now()-start};
}
(async()=>{
  const dir=mkdtempSync(resolve('.tmp','subscription-'));
  try{
    for(let i=0;i<40;i++)console.log(JSON.stringify(await replay(dir+'/s',i)));
  }finally{rmdirSync(dir);}
})().catch(error=>{console.error(error.name,error.message);process.exitCode=1;});
