'use strict';
// The child owns both Unix endpoints. Nothing from the wire is printed.
const {spawn} = require('node:child_process');
const {randomUUID, createHash} = require('node:crypto');
const {join} = require('node:path');
const {createInterface} = require('node:readline');
const {DatabaseSync} = require('node:sqlite');
const {once} = require('node:events');
const assert = require('node:assert/strict');
const {load, base} = require('./reader.cjs');
const now = () => Number(process.hrtime.bigint() / 1000n);
const digest = text => createHash('sha256').update(text).digest('hex');
const run = randomUUID();
const scenario = process.argv[3] || 'manual';
assert(['manual','events','reconnect'].includes(scenario));

function subscription(code, reader, proof, rpc, result){
  let consume, close, ready, timer, changeCount=0;
  const events=result.events=[];
  function deliver({frame,read},kind){
    const data=Buffer.from(frame,'ascii');
    const pivot=1+(result.iteration*7+events.length)%(data.length-1);
    const before=changeCount;
    consume(Uint8Array.from(data.subarray(0,pivot)).buffer);
    assert.equal(changeCount,before);
    consume(Uint8Array.from(data.subarray(pivot)).buffer);
    assert.equal(changeCount,before+1);
    events.push({kind,read,received:now(),size:data.length,pivot});
  }
  const session=new code.SessionSubscription(reader,proof,()=>true,valid=>{
    if(valid)changeCount++;
    else result.interruptions++;
  },()=>ready.reject(Error('subscription ended')),()=>result.connections++);
  result.connections=0;
  result.interruptions=0;
  code.GatewayHttp.prototype.request=async (origin,path,cookie,limit,feed,raw,headers)=>{
    assert.equal(origin,base);
    assert.equal(path,'/api/updates');
    assert.equal(cookie,'fixture');
    const initial=await rpc({subscribe:JSON.parse(raw),csrf:headers['X-CSRF-Token']});
    const held=Promise.withResolvers();
    close=()=>held.resolve({status:200});
    consume=feed;
    deliver(initial,events.length?'resumed':'initial');
    ready.resolve();
    return held.promise;
  };
  async function connect(start){
    ready=Promise.withResolvers();
    timer=setTimeout(()=>ready.reject(Error('stream deadline')),6000);
    try { start();await ready.promise; }
    finally {clearTimeout(timer);}
  }
  return {
    start:()=>connect(()=>session.start()),
    async change(kind){
      const event=await rpc({event:true});
      deliver(event,kind);
    },
    async cut(){
      const {closed}=await rpc({disconnect:true});
      result.marks.disconnected=closed;
    },
    async reconnect(){
      const expired=consume;
      await connect(close);
      // An old transport callback must not re-enter this subscription.
      assert.throws(()=>expired(new Uint8Array([10]).buffer));
    },
    async stop(){
      session.cancel();
      close?.();
      await rpc({disconnect:true});
    }
  };
}

async function trial(rpc, lost, iteration, result) {
  const {id,sync} = await rpc({begin:true});
  const session = JSON.stringify(['codex','local',id]);
  const code = load('.',scenario!=='manual');
  let live;
  const sql = new DatabaseSync(':memory:');
  const db = {
    async run(s,v=[]) { sql.prepare(s).run(...v); },
    async rows(s,v=[]) { return sql.prepare(s).all(...v).map(Object.values); }
  };
  try {
    const archive = new code.OfflineArchive(db);
    await archive.init();
    const owner = await archive.bind(base,'fixture',sync.gatewayId,sync.identity);
    const reader = new code.OnlineReader(archive,owner,base,()=>true);
    const message = '测试 🪐 '+iteration, next = '下一条 📌';
    const {frames,marks} = result;
    let phase = 'open', draft, transfer, pending, notice;
    code.GatewayHttp.begin = () => ({mark(name){marks[name]=now();}});
    code.GatewayHttp.prototype.json = async (origin,path,cookie,raw,headers) => {
      assert.equal(origin,base);
      assert.equal(cookie,'fixture');
      const body = raw ? JSON.parse(raw) : undefined;
      if(body){
        result.posts++;
        assert.equal(phase,'submit');
        assert.equal(body.text,message);
        assert.equal(body.sessionId,id);
        assert.equal(draft.pending()[0].state,'checking');
        assert.equal(draft.pending()[0].id,body.id);
        assert.equal(pending,message);
      }
      const before=now();
      const {frame,data}=await rpc({path,body,csrf:headers?.['X-CSRF-Token']});
      frames.push({...frame,phase,before,after:now()});
      if(body){
        draft.fields.text=next;
        await draft.store();
        if(live)await receive(false);
      }
      if(body && lost)throw Error('simulated response loss');
      return data;
    };
    const proof=await reader.recent(session);
    assert(proof?.canCompose && proof.modes.includes('send'));
    let previous=proof;
    if(scenario!=='manual'){
      live=subscription(code,reader,proof,rpc,result);
      phase='subscribe';
      await live.start();
    }
    async function receive(final){
      const savedPhase=phase;
      phase=final?'final':'first';
      const disconnect=final && scenario==='reconnect';
      if(disconnect)await live.cut();
      const {emitted,applied,text}=await rpc({final});
      marks[phase+'Emitted']=emitted;
      marks[phase+'Applied']=applied;
      if(disconnect)await live.reconnect();
      else if(live)await live.change(phase);
      previous=await reader.refresh(previous);
      const page=previous?.page;
      assert(page);
      const window=new code.ReadingWindow(page,new code.ReadingRoute('recent',session));
      window.rows();
      marks[phase+'Window']=now();
      const users=page.rows.filter(row=>row.role==='user');
      assert.equal(users.length,1);
      assert.equal(users[0].text,message);
      const answers=page.rows.filter(row=>row.role==='assistant');
      assert.equal(answers.length,1);
      const [answer]=answers;
      assert(!answer.truncated && answer.text===text && (final ? digest(answer.answer)===digest(text) : !answer.answer));
      result[phase+'Points']=Array.from(text).length;
      phase=savedPhase;
    }
    async function open(){
      transfer=new code.DraftTransfer(base,reader,()=>true);
      draft=await transfer.open(archive,owner,proof);
    }
    await open();
    draft.fields.text=message;
    await draft.store();
    const host=Object.assign(new code.Host(),{transferDraft:transfer,editingDraft:draft,openingDraft:false,active:true,
      current:()=>proof,workspaceCurrent:()=>true,flushEditor:async()=>{await draft.store();return true;},
      showPending(_,text){pending=text;},update(){},refresh(){},toast(){result.blocked=true;},
      completed(text){notice=text;marks.notice=now();}});
    phase='submit';
    marks.click=now();
    await Promise.all([host.submitEditor('send'),host.submitEditor('send')]);
    assert.equal(notice,lost?'发送结果待确认，请查看会话记录':'电脑已受理');
    assert.equal(result.posts,1);
    const routes = ['auth','list','recent','auth','post'];
    if (process.argv.includes('--legacy-lookup')) routes.splice(3,0,'lookup');
    assert.deepEqual(frames.filter(f=>f.phase==='submit').map(f=>f.route),routes);
    assert.equal(Boolean(marks.receipt),!lost);
    phase='reopen';
    await open();
    assert.equal(draft.fields.text,next);
    if(lost){
      assert.equal(draft.pending().length,1);
      assert.equal(draft.pending()[0].body.text,message);
      assert.equal(draft.pending()[0].state,'checking');
      phase='check';
      marks.check=now();
      assert.equal(await transfer.submit('check'),'submitted');
      marks.checked=now();
      assert.equal(frames.filter(f=>f.phase==='check' && f.route==='lookup').length,1);
      phase='reopen';
      await open();
    }
    assert.equal(draft.pending().length,0);
    assert.equal(draft.fields.text,next);
    await transfer.release();
    if(!live)await receive(false);
    await receive(true);
    if(live){
      assert(marks.firstWindow<marks.notice);
      assert.equal(result.connections,scenario==='reconnect'?2:1);
      assert.equal(result.interruptions,scenario==='reconnect'?1:0);
      assert.equal(result.events.length,3);
      await live.stop();
      live=null;
    }
    assert.equal(result.posts,1);
    assert((await rpc({finish:true})).done);
    const low=Math.max(...frames.map(f=>f.end-f.after-1));
    const high=Math.min(...frames.map(f=>f.start-f.before+1));
    result.offsetUs=[low,high];
    assert(low<=0 && high>=0);
    result.ok=true;
  } finally { sql.close(); if(live)await live.stop(); }
}

async function main(){
  const count=Number(process.argv[2]||10);
  assert(Number.isInteger(count) && count>=1 && count<=50);
  const child=spawn(process.env.PYTHON||'python3',['-B',join(__dirname,'delivery.py')],{stdio:['pipe','pipe','inherit']});
  const closed=once(child,'close');
  const lines=createInterface({input:child.stdout})[Symbol.asyncIterator]();
  async function rpc(request){
    child.stdin.write(JSON.stringify(request)+'\n');
    const line=await lines.next();
    assert(!line.done);
    return JSON.parse(line.value);
  }
  try {
    for(let i=0;i<count;i++)for(const lost of [!!(i%2),!(i%2)]){
      const result={run,scenario,op:randomUUID(),iteration:i,lost,posts:0,ok:false,frames:[],marks:{}};
      try { await trial(rpc,lost,i,result); }
      finally { console.log(JSON.stringify(result)); }
    }
  } finally {
    child.stdin.end();
    const [status]=await closed;
    assert.equal(status,0);
  }
}
main().catch(error=>{
  console.error(error.name, String(error.stack).match(/delivery\.cjs:\d+/g));
  process.exitCode=1;
});
