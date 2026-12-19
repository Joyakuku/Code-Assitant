'use strict';
// Production editor, ledger and online reader with in-memory SQLite and a
// closed synthetic transport. Delay is applied once per adapter invocation.
const {randomUUID}=require('node:crypto');
const {DatabaseSync}=require('node:sqlite');
const {setTimeout:pause}=require('node:timers/promises');
const assert=require('node:assert/strict');
const {load,base,id,auth,session,account,page,catalog}=require('./reader.cjs');
const run=randomUUID();
async function measure(code,variant,delay,iteration,lost=false){
  const sql=new DatabaseSync(':memory:');
  const frames=[],result={run,op:randomUUID(),variant,delay,iteration,lost,frames,posts:0};
  let start=0;
  const elapsed=()=>performance.now()-start;
  try{
    const db={async run(s,v=[]){sql.prepare(s).run(...v);},async rows(s,v=[]){return sql.prepare(s).all(...v).map(Object.values);}};
    const archive=new code.OfflineArchive(db);
    await archive.init();
    const owner=await archive.bind(base,'fixture',auth.sessionSync.gatewayId,auth.sessionSync.identity);
    code.GatewayHttp.prototype.json=async(origin,path,cookie,raw,headers)=>{
      assert.equal(origin,base);assert.equal(cookie,'fixture');
      const route=path==='/api/auth'?'auth':path.includes('/sync?')?'recent':path.includes('/delivery?')?(raw?'post':'lookup'):'catalog';
      const frame={route,start:elapsed()};
      if(start){frames.push(frame);if(delay)await pause(delay);}
      frame.end=elapsed();
      if(raw){
        result.posts++;
        const body=JSON.parse(raw);
        assert.equal(route,'post');assert.equal(body.text,'fixture');assert.equal(body.sessionId,id);
        assert.equal(headers['X-CSRF-Token'],auth.csrf);
        frame.bytes=lost?0:Buffer.byteLength(JSON.stringify({id:body.id,status:'accepted'}));
        if(lost)throw Error('lost');
        return {id:body.id,status:'accepted'};
      }
      const reply=structuredClone({auth:{...auth,recentDelivery:1},catalog,recent:page,
        lookup:{deliveryVersion:1,account,status:'notFound',ready:true}}[route]);
      const query=new URLSearchParams(path.split('?')[1]);
      if(route==='recent' && query.has('deliveryId')){
        assert.equal(query.get('account'),account);
        assert.equal(query.get('gatewayId'),auth.sessionSync.gatewayId);
        reply.delivery={id:query.get('deliveryId'),deliveryVersion:1,account,status:'notFound',ready:true};
      }
      frame.bytes=Buffer.byteLength(JSON.stringify(reply));
      return reply;
    };
    const reader=new code.OnlineReader(archive,owner,base,()=>true);
    const proof=await reader.recent(session);
    assert(proof?.canCompose && proof.modes.includes('send'),'reader unavailable');
    const transfer=new code.DraftTransfer(base,reader,()=>true),draft=await transfer.open(archive,owner,proof);
    draft.fields.text='fixture';await draft.store();
    const host=Object.assign(new code.Host(),{transferDraft:transfer,editingDraft:draft,openingDraft:false,active:true,
      current:()=>proof,workspaceCurrent:()=>true,flushEditor:async()=>{await draft.store();return true;},
      showPending(){result.pending=elapsed();},update(){},refresh(){},toast(){result.rejected=true;},
      completed(text){result.notice=elapsed();result.unknown=text.includes('待确认');}});
    Object.defineProperty(host,'submitStatus',{set(text){if(text && result.feedback===undefined)result.feedback=elapsed();}});
    Object.defineProperty(host,'checkingPreview',{set(text){if(text)result.local=elapsed();}});
    start=performance.now();
    await Promise.all([host.submitEditor('send'),host.submitEditor('send')]);
    result.end=elapsed();
    result.heap=process.memoryUsage().heapUsed;
    assert.equal(frames.at(-2)?.route,'auth');
    assert.equal(frames.at(-1)?.route,'post');
    result.success=!result.rejected&&result.posts===1&&result.unknown===lost&&frames.at(-1)?.route==='post';
    return result;
  }finally{sql.close();}
}
(async()=>{
  const versions=[load(process.argv[2]),load('.')],count=Number(process.argv[3]||20);
  assert(Number.isInteger(count)&&count>=1&&count<=50);
  for(const code of versions)assert((await measure(code,0,0,-1)).success,'preflight failed');
  for(const delay of [30,200,0]){
    for(let n=0;n<count;n++)for(const i of [n%2,1-n%2]){
      const sample=await measure(versions[i],i,delay,n,delay===0);
      console.log(JSON.stringify(sample));
      if(!sample.success)process.exitCode=1;
    }
  }
})().catch(e=>{console.error(e.name,e.message);process.exitCode=1;});
