const test = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { stripTypeScriptTypes } = require('node:module');
const { runInNewContext } = require('node:vm');

const folder = 'mobile/harmony/entry/src/main/ets/pages/';
const read = file => readFileSync(folder + file + '.ets', 'utf8');
const capsule = read('AgentCapsule'), reading = read('ReadingPage');
const done = {id:'one', name:'安装检查', version:'A', state:'completed', failed:false};
const other = {id:'two', name:'回归验证', version:'B', state:'errored', failed:true};

function harness(reduced) {
  const timers = new Map(), retired = [];
  let time=10, index=0;
  function after(fn, ms) { timers.set(++index,{fn,at:time+ms}); return index; }
  const context = { Date:{now:()=>time}, curves:{cubicBezierCurve:()=>0},Curve:{EaseOut:1},
    reducedMotion:()=>reduced,setTimeout:after,clearTimeout:id=>timers.delete(id) };
  function advance(ms) {
    const stop = time + ms;
    while (true) {
      const next=[...timers].sort((a,b)=>a[1].at-b[1].at)[0];
      if (!next || next[1].at>stop) break;
      timers.delete(next[0]);time=next[1].at;next[1].fn();
    }
    time=stop;
  }
  function object(body) {
    const plain=body.replace(/@(State|Prop) |@Watch\('[a-zA-Z]+'\) /g,'');
    return runInNewContext(stripTypeScriptTypes('new (class Host {'+plain+'})()'),context);
  }
  const host=object(capsule.split('export struct AgentCapsule {')[1].split('  build()')[0]);
  host.getUIContext=()=>({animateTo:(opt,doIt)=>{doIt();after(opt.onFinish,opt.duration);}});
  host.dismiss=revision=>retired.push(revision);
  host.events=[done];host.revision=1;host.aboutToAppear();host.enter();
  const page=object(reading.slice(reading.indexOf('  private agentTracker:'),reading.indexOf('  private acceptAgentPage(')));
  Object.assign(page, {proof:{tasks:true},attached:true,presented:true,toolbarReady:()=>true,workspaceProof:()=>page.proof});
  return {host,advance,retired,page};
}
test('agent notification enters for 240 ms, stays readable for 2 s and fades for 180 ms',()=>{
  const {host,advance,retired}=harness(false);
  assert.equal(host.name(),done.name);assert.equal(host.label(),'子智能体已完成');
  advance(2239);assert.equal(host.phase,1);assert.deepEqual(retired,[]);
  advance(1);assert.equal(host.phase,2);advance(179);assert.deepEqual(retired,[]);
  advance(1);assert.deepEqual(retired,[1]);
});
test('reduced motion skips both transitions, retaining the whole reading interval',()=>{
  const {host,advance,retired}=harness(true);
  advance(1999);assert.equal(host.phase,1);assert.deepEqual(retired,[]);
  advance(1);assert.deepEqual(retired,[1]);
});
test('a concurrent batch resets dwell, an obsolete fade or destroyed view cannot clear a replacement',()=>{
  const {host,advance,retired}=harness(false);
  advance(500);host.revision=2;host.events=[done,other];host.schedule();
  assert.equal(host.label(),'1 个完成，1 个失败');assert.equal(host.name(),'');
  advance(1999);assert.equal(host.phase,1);advance(2);assert.equal(host.phase,2);
  host.revision=3;host.schedule();advance(179);assert.equal(host.phase,1);assert.deepEqual(retired,[]);
  host.aboutToDisappear();advance(5000);assert.deepEqual(retired,[]);
});
test('single and merged taps address only the current root, do not jump and clear before forwarding',()=>{
  const {page}=harness(false),opened=[];
  page.openAgent=id=>{assert.equal(page.agentItems.length,0);opened.push(id);};
  page.onAgentNotices([done]);const one=page.agentRevision;
  page.onAgentNotices([done]);assert.equal(page.agentRevision,one);
  page.visitAgents(one);page.visitAgents(one);assert.deepEqual(opened,['one']);
  page.onAgentNotices([done]);page.onAgentNotices([other]);page.visitAgents(one);
  assert.equal(page.agentItems.length,2);page.visitAgents(page.agentRevision);
  assert.deepEqual(opened,['one','']);
  for (const flag of ['finding','turnDiff','queueOpen','questionVersion','imageName','historyOpen','interrupted']) {
    page[flag]=true;page.onAgentNotices([done]);assert.equal(page.agentItems.length,0,flag);page[flag]=false;
  }
  page.onAgentNotices([other]);page.proof.tasks=false;page.visitAgents(page.agentRevision);
  assert.deepEqual(opened,['one','']);page.onAgentNotices([]);assert.equal(page.agentItems.length,0);
});
test('the control is in the action row with no full-area overlay or body-height reservation',()=>{
  const dock=reading.slice(reading.indexOf('  private historyActions()'),reading.indexOf('  private readingActions()'));
  assert.match(dock,/this\.readingActions\(\)[\s\S]*?AgentCapsule\(/);
  assert.doesNotMatch(dock,/\.overlay\(|height\('100%'|\.onClick\(/);
  assert.match(capsule,/minHeight: PageMetrics.touch/);
});

test('lifecycle status and mixed progress are never presented as completion',()=>{
  const {host}=harness(true);
  for (const [state,title] of [['started','已启动子智能体'],['interacted','与子智能体协作'],['interrupted','子智能体已停止']]) {
    host.events=[{...done,state}]; assert.equal(host.label(),title);
    host.events.push({...done,id:'two'}); assert.equal(host.label(),'2 个子智能体有更新');
  }
});
