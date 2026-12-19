'use strict';
// Pipe the real Python projection into the production ArkTS reader. No device, account or network.
const {execFileSync} = require('node:child_process');
const {readFileSync} = require('node:fs');
const {stripTypeScriptTypes} = require('node:module');
const {join} = require('node:path');
const {runInNewContext} = require('node:vm');
const {randomUUID, createHash} = require('node:crypto');
const {gzipSync, gunzipSync} = require('node:zlib');
const root = process.cwd();
const run = randomUUID();
const script = ['ArchiveReader','OnlineReader'].map(name =>
  readFileSync(join(root,'mobile/harmony/entry/src/main/ets/services',name+'.ets'),'utf8')
    .replace(/^import .*;$/gm,'').replaceAll('export ','')).join('\n');
const growth = process.argv.includes('--growth');
function option(name, fallback, min, max) {
  const arg = process.argv.find(s => s.startsWith('--' + name + '='));
  if (!arg) return fallback;
  const n = Number(arg.split('=')[1]);
  if (!Number.isSafeInteger(n) || n < min || n > max) throw Error('invalid ' + name);
  return n;
}
const delay = option('delay-ms',0,0,1000);
const samples = option('samples',0,1,100);
const size = option('points',0,1,1048576);
const normal = process.argv.includes('--normal-only');
const codecs = process.argv.includes('--codec-cost');
if (growth && (delay || samples || size || normal || codecs)) throw Error('growth has its own fixed sequence');
const source = growth ? '' : execFileSync('python3',['-B',join(__dirname,'fixture.py')], {encoding:'utf8',maxBuffer:32000000});
const data = growth ? [] : source.trim().split('\n').map(line=>JSON.parse(line));
const id = '00000000-0000-4000-8000-000000000001';
const session = JSON.stringify(['codex','local',id]);
const account = {id:1,epoch:1,revision:0,status:'valid',gateway:'a'.repeat(32),identity:'b'.repeat(64)};
const meta = {id,host:'local',connected:true,status:'idle',access:{canSend:true},draftAccountIdentity:'e'.repeat(64)};
const catalog = {sessions:[meta],complete:true,remoteHosts:[]};
const auth = {authenticated:true,enabledClients:['codex'],draftIdentity:'c'.repeat(64),
  sessionSync:{version:1,gatewayId:account.gateway,identity:account.identity}};
const archive = {serial:f=>f(),forAddress:async()=>account};
const env = {Digest:{sha256:async bytes=>digest(bytes)},util:{TextEncoder:class {
  encodeInto(value){return Buffer.from(value);}
}},GatewayHttp:class {cancel(){}},DeviceBinding:{load:async()=>({name:'test',token:'test'}),
  credential:()=>({token:'test'}),cookies:()=>'fixture'}};
const {OnlineReader,ReadingRoute,ReadingWindow} = runInNewContext(stripTypeScriptTypes(script)+
  '\n;({OnlineReader,ReadingRoute,ReadingWindow})',env);
const digest = value => createHash('sha256').update(value).digest('hex');
// Separate from the timed reader, using the gateway's minimum size and level.
// This measures local zlib CPU only, not RCP, ArkUI or network latency.
function codecCost(frames, payloads) {
  let encodedBytes = 0, gzipUs = 0, inflateUs = 0;
  for (const [i, payload] of payloads.entries()) {
    const bytes = Buffer.from(payload);
    if (frames[i].mode === 'auth' || bytes.length < 1024) {
      encodedBytes += bytes.length;
      continue;
    }
    let start = process.cpuUsage();
    const compressed = gzipSync(bytes, {level: 5});
    const encode = process.cpuUsage(start);
    gzipUs += encode.user + encode.system;
    encodedBytes += Math.min(bytes.length, compressed.length);
    if (compressed.length >= bytes.length) continue;
    start = process.cpuUsage();
    const decoded = gunzipSync(compressed, {maxOutputLength: 2 * 1024 * 1024});
    const decode = process.cpuUsage(start);
    inflateUs += decode.user + decode.system;
    if (!decoded.equals(bytes)) throw Error('gzip mismatch');
  }
  return {encodedBytes, gzipUs, inflateUs};
}
async function replay(item, fault, iteration) {
  const reader = new OnlineReader(archive,account,'fixture',()=>true,false,false);
  const op = randomUUID();
  const frames = [];
  const page = {...item.page,meta:{...item.page.meta,...meta}};
  const wire = new Map(Object.entries({auth,catalog,recent:page,...item.chunks}).map(([key,v])=>[key,JSON.stringify(v)]));
  let dropped = false;
  const start = performance.now();
  reader.http.json = async (_,path) => {
    if (delay) await new Promise(resolve => setTimeout(resolve,delay));
    const query = new URLSearchParams(path.split('?')[1]);
    const mode = query.get('mode') || (path==='/api/auth'?'auth':'catalog');
    const key = mode==='body'?query.get('offset'):mode;
    if (mode==='body' && query.has('wide') !== (page.bodyWindow === 65536)) throw Error('invalid negotiation');
    const json = wire.get(key);
    if (!json) throw Error('unexpected fixture route');
    const fail = fault && mode==='body' && item.chunks[key].next===null && !dropped;
    const begin = performance.now();
    if (fail) {
      dropped = true; frames.push({mode,start:begin-start,offset:Number(key),error:502,bytes:0});
      throw Error('transport 502');
    }
    const result = JSON.parse(json);
    frames.push({mode,start:begin-start,parse:performance.now()-begin,offset:mode==='body'?Number(key):undefined,
      bytes:Buffer.byteLength(json)});
    return result;
  };
  let previewMs = null;
  const proof = size ? await reader.recent(session,0,undefined,false,() => { previewMs ??= performance.now()-start; }) :
    await reader.recent(session);
  const elapsed = performance.now()-start;
  const answer = proof?.page?.rows.at(-1);
  if (!answer) throw Error('fixture did not reach reader');
  const window = new ReadingWindow(proof.page,new ReadingRoute('recent',session));
  window.rows();
  const complete = !answer.truncated && answer.text === item.source && digest(answer.text)===digest(item.source);
  const presented = answer.presentation();
  const payloads = frames.filter(x=>!x.error).map(x=>wire.get(x.mode==='body'?String(x.offset):x.mode));
  const result = {run,op,iteration,points:item.size,delay,previewMs,heap:process.memoryUsage().heapUsed,sourceBytes:Buffer.byteLength(item.source),fault,dropped,complete,
    copy:answer.answer===item.source,blocks:presented.length,elapsed,requests:frames.length,
    raw:frames.reduce((n,f)=>n+f.bytes,0),gzipCandidate:payloads.reduce((n,v)=>n+Math.min(Buffer.byteLength(v),gzipSync(v,{level:5}).length),0),
    frames};
  if (codecs) result.codec = codecCost(frames.filter(x=>!x.error),payloads);
  console.log(JSON.stringify(result));
  if(process.argv.includes('--check') && (!complete || !result.copy || fault!==dropped)) throw Error('verification failed');
}
async function stream() {
  const child = require('node:child_process').spawn('python3',['-B',join(__dirname,'growth.py')],{stdio:['pipe','pipe','inherit']});
  const lines = require('node:readline').createInterface({input:child.stdout})[Symbol.asyncIterator]();
  async function exchange(request) {
    child.stdin.write(JSON.stringify(request)+'\n');
    return JSON.parse((await lines.next()).value);
  }
  try {
    const reader = new OnlineReader(archive,account,'fixture',()=>true,true,false);
    let proof, held = '';
    for(let step=1;step<=35;step++){
      const {source} = await exchange({advance:true});
      const op=randomUUID(),frames=[],start=performance.now();
      reader.http.json=async (_,path)=>{
        const query=path.split('?')[1] || '';
        const mode=new URLSearchParams(query).get('mode') || (path==='/api/auth'?'auth':'catalog');
        const begin=performance.now();
        const result=mode==='auth'?auth:mode==='catalog'?catalog:await exchange({query});
        if(mode==='recent')Object.assign(result.meta,meta);
        frames.push({mode,start:begin-start,end:performance.now()-start,bytes:Buffer.byteLength(JSON.stringify(result)),
          bodyBytes:Buffer.byteLength(result.text||'')+(result.rows||[]).reduce((n,r)=>n+Buffer.byteLength(r.text||''),0)});
        return result;
      };
      proof=proof?await reader.refresh(proof):await reader.recent(session);
      const row=proof?.page?.rows.at(-1);
      if (row) new ReadingWindow(proof.page,new ReadingRoute('recent',session)).rows();
      const complete=!!row && !row.truncated && row.text===source && row.answer===source;
      console.log(JSON.stringify({run,op,step,complete,elapsed:performance.now()-start,frames,
        sourceBytes:Buffer.byteLength(source),added:source.startsWith(held)?Buffer.byteLength(source.slice(held.length)):null}));
      if (!complete) throw Error('failed growth verification at step '+step);
      held=source;
    }
  } finally { child.stdin.end(); }
}
(async()=>{
  if (growth) return stream();
  if (size && !data.some(item => item.size === size)) throw Error('unknown fixture size');
  for (const item of data) {
    if (size && item.size !== size) continue;
    for (const fault of !normal && Object.keys(item.chunks).length ? [false,true] : [false]) {
      for (let i=0;i<(samples || (item.size>100000 ? 2 : 10));i++) await replay(item,fault,i);
    }
  }
})().catch(e=>{console.error(e.message);process.exitCode=1;});
