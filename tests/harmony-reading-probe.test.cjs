'use strict';
const assert = require('node:assert/strict');
const {stripTypeScriptTypes} = require('node:module');
const {readFileSync} = require('node:fs');
const {runInNewContext} = require('node:vm');
const test = require('node:test');

function setup() {
  const source = readFileSync('mobile/harmony/entry/src/main/ets/services/ReadingProbe.ets', 'utf8')
    .replace(/^import .*;$/gm, '').replaceAll('export ', '');
  const log = [], GatewayHttp = {readSample:null};
  const ReadingProbe = runInNewContext(stripTypeScriptTypes(source) + '\nReadingProbe', {
    FrameCallback:class {}, GatewayHttp, hilog:{info:(_,tag,format,fields)=>log.push([tag,format,fields])},
    systemDateTime:{TimeType:{STARTUP:0},getUptime:()=>120}
  });
  return {log, GatewayHttp, ReadingProbe};
}

test('Reading diagnostics require both debug gates and reject text or obsolete owners',()=>{
  const {log, GatewayHttp, ReadingProbe}=setup();
  assert.equal(ReadingProbe.attach(false,'debug'),null);
  assert.equal(ReadingProbe.attach(true,'release'),null);
  assert.equal(GatewayHttp.readSample,null);
  const first=ReadingProbe.attach(true,'debug'), late=GatewayHttp.readSample;
  first.open();first.event(13,'private');first.event(13,Infinity);first.event(13,1e13);
  const second=ReadingProbe.attach(true,'debug');first.close();late(2,10,200,300);
  GatewayHttp.readSample(3,12,200,400);second.close();
  assert.equal(GatewayHttp.readSample,null);
  assert.deepEqual(log.map(row=>row[2]),['120,0,1,0,0,0,0','120,1,2,0,0,0,0','120,0,1,0,0,0,0','120,0,23,12,200,400,0']);
});

test('Reading diagnostics coalesce frames and release the viewport after a burst or detach',()=>{
  const probe=setup().ReadingProbe.attach(true,'debug'), frames=probe.frames(), queue=[];
  const context={postFrameCallback:frame=>queue.push(frame)};
  let samples=0;
  frames.request(context,()=>assert.fail('superseded'));
  frames.request(context,()=>samples++);
  assert.equal(queue.length,1);
  for(let i=0;i<4;i++)queue.shift().onFrame(i);
  assert.equal(queue.length,0);assert.equal(samples,4);
  frames.request(context,()=>samples++);frames.stop();queue.shift().onFrame(5);
  assert.equal(samples,4);assert.equal(queue.length,0);probe.close();
});
