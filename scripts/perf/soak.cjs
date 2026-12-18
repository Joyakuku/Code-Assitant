'use strict';
// Actual request implementation with a deterministic in-memory RCP adapter.
const {readFileSync,readdirSync}=require('node:fs');
const {stripTypeScriptTypes}=require('node:module');
const {runInNewContext}=require('node:vm');
const {randomUUID}=require('node:crypto');
const assert=require('node:assert/strict');
const path='mobile/harmony/entry/src/main/ets/services/';
const src=['GatewayHttp','SessionFrames'].map(n=>readFileSync(path+n+'.ets','utf8')
  .replace(/^import .*;$/gm,'').replaceAll('export ','')).join('\n');
let open=0, high=0, observed=0, sequence=0;
const chunk=new TextEncoder().encode('data: {"changed":[0],"unavailable":[]}\n\n');
const env={systemDateTime:{getUptime:()=>Math.ceil(performance.now()),TimeType:{STARTUP:0}},
  util:{generateRandomUUID:randomUUID},GatewayUrl:{origin:v=>v,httpOrigin:v=>v},
  PrivateNetwork:{endpoint:()=>''},MobileIdentity:{userAgent:()=>''},
  rcp:{Request:class {},createSession({requestConfiguration:cfg}){
    high=Math.max(high,++open);
    return {close(){--open;},async fetch(){
      const receive=cfg.tracing.httpEventsHandler.onDataReceive;
      const pivot=1+(++sequence%(chunk.length-1));
      receive(chunk.slice(0,pivot).buffer);
      receive(chunk.slice(pivot).buffer);
      return {statusCode:200,headers:{}};
    }};
  }}};
const {GatewayHttp,SessionFrames}=runInNewContext(stripTypeScriptTypes(src)+'\n;({GatewayHttp,SessionFrames})',env);
(async()=>{
  const reader=new GatewayHttp();
  for(let round=0;round<36;round++){
    const level=round%3;
    GatewayHttp.diagnostics(level);
    global.gc();
    const cpu=process.cpuUsage(),start=performance.now();
    for(let n=0;n<2500;n++){
      const stream=new SessionFrames(1,()=>observed++);
      await reader.request('fixture','/api/updates','fixture',1024,bytes=>stream.feed(bytes),'{}');
      if(n%10===0)reader.cancel();
    }
    const elapsed=performance.now()-start,used=process.cpuUsage(cpu);
    global.gc();
    const memory=process.memoryUsage();
    assert.equal(observed,(round+1)*2500);
    assert.equal(open,0);
    assert.equal(GatewayHttp.report().split('\n').length,level?97:1);
    console.log(JSON.stringify({round,level,observed,open,high,elapsed,cpuMs:(used.user+used.system)/1000,
      heap:memory.heapUsed,rss:memory.rss,fds:readdirSync('/proc/self/fd').length,
      threads:readdirSync('/proc/self/task').length}));
  }
  GatewayHttp.diagnostics(0);
})().catch(e=>{console.error(e);process.exitCode=1;});
