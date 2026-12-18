const {chromium}=require('playwright'),assert=require('node:assert/strict');
// Start bootstrap-fixture.py on loopback first. Synthetic renderer load only,
// with a live xterm instance and both chat controllers reading earlier history.
const [count='30',seconds='0',port='18287']=process.argv.slice(2);
const work=+seconds,sample=+count;
assert(Number.isInteger(work)&&work>=0&&Number.isInteger(sample)&&sample>0&&/^\d+$/.test(port));
(async()=>{
 const browser=await chromium.launch(),page=await browser.newPage({userAgent:'Mozilla/5.0 BridgeMobile/2.2.3-HarmonyOS BridgeBuild/144',reducedMotion:'reduce',viewport:{width:1077,height:673}});
 const cdp=await page.context().newCDPSession(page),errors=[],commands=[];
 const metrics=async()=>{await cdp.send('HeapProfiler.collectGarbage');return Object.fromEntries((await cdp.send('Performance.getMetrics')).metrics.filter(r=>['Nodes','JSHeapUsedSize','JSEventListeners','LayoutCount','RecalcStyleCount'].includes(r.name)).map(r=>[r.name,r.value]));};
 console.log(JSON.stringify({version:browser.version(),sample,work}));

 const quantiles=arr=>[.5,.95,.99,1].map(p=>+arr.slice().sort((a,b)=>a-b)[Math.ceil(p*arr.length)-1].toFixed(2));
 try{
 const child='11111111-1111-4111-8111-111111111111';
 page.on('pageerror',error=>{if(errors.length<10)errors.push(error.message);});
 await page.addInitScript({path:'tests/fixtures/legacy/mobile-ui.js'});
 await page.addInitScript(()=>{window.CodeAssistantNative={call:()=>({computers:[],connected:true,version:'2.2.3'})};window.WebSocket=class{constructor(){throw Error('fixture');}};});
 let rootId='';page.setDefaultTimeout(6000);
 const route=(op,handler)=>page.route('**/api/sessions/*/'+op+'?*',handler);
 await route('changes',r=>new Promise(resolve=>page.once('close',resolve)));
 await route('workspace',r=>r.fulfill({json:{project:'/dev/project',path:'/dev/project',entries:[],total:0,nextOffset:null}}));
 await route('side-chat',r=>r.fulfill({json:{chats:[{id:child,host:'local',temporary:true,title:'独立诊断'}]}}));
 await route('terminal',r=>{
  const request=r.request();if(request.method()==='POST')commands.push(request.postDataJSON().action);
  return r.fulfill({json:{mode:'pty',cwd:'/dev/project',shell:'bash',running:true,cursor:1,output:''}});
 });
 await route('timeline',r=>{
  const id=new URL(r.request().url()).pathname.split('/')[3];
  if(id!==child)rootId=id;
  return r.fulfill({json:{sequence:1,epoch:'x',before:'k0',hasMore:false,files:[],meta:{id,title:'诊断',host:'local',requests:[],submissions:[],connected:true,status:'idle',historyComplete:true,...(id===child?{temporary:true,attachedParent:{id:rootId,host:'local',available:true},draftAccountIdentity:'temporary:'+child}:{})},rows:[{key:'a',role:'assistant',version:'1',text:'初始化',order:0}]}});
 });
 await page.goto('http://127.0.0.1:'+port+'/?case=session-menu');
 const rail=page.locator('#chat .ca-rail');
 await page.waitForSelector('#messages .message');
 await page.locator('#chat .wb-workspace-entry').click();
 await rail.locator('[data-workspace-tool=terminal]').click();
 await rail.locator('.wb-terminal .wb-status').filter({hasText:'连续会话'}).waitFor();
 if(!await rail.locator('[data-workspace-tool=sideChat]').isVisible())await rail.locator('.ca-rail-toggle').click();
 await rail.locator('[data-workspace-tool=sideChat]').click();
 await rail.getByText('独立诊断').click();await rail.locator('.sc-messages .message').waitFor();
 await page.locator('#message').fill('主聊草稿');await rail.locator('.sc-composer textarea').fill('侧聊草稿');
 await cdp.send('Performance.enable');
 await page.evaluate(()=>{
  const session=workbench.current,tab=session.files.find(t=>t.body.querySelector('.sc-messages'));
  const child=Object.values(tab).find(o=>o?.timeline?.container===tab.body.querySelector('.sc-messages')).timeline;
  const terminal=session.files.find(t=>t.terminal).terminal;
  const state=window.mix={readers:[chatTimeline,child],terminal,actions:0};
  const listeners=[chatTimeline,child,terminal].map(t=>t.unlisten);
  const screen=terminal.term,initialFiles=session.files.slice();
  state.parsed=()=>{
    const b=screen.buffer.active;
    return b.getLine(b.baseY+b.cursorY-1)?.translateToString(true)==='sample '+state.actions;
  };
  const draw=(reader,rows,reset)=>reader.apply({sequence:reader.sequence+1,epoch:reader.epoch,meta:{...reader.meta,requests:[],turnStatus:'inProgress',status:'active'},rows,hasMore:false,files:[]},reset);
  const line=(i,n,k)=>({role:i%2?'assistant':'user',order:i,key:'r'+i,turnId:'turn'+(i>>1),turnStatus:i<n-2?'completed':'inProgress',
    text:(i===n-1?'回复 '+k:i%20===3?'\x60\x60\x60js\n'+('const value = 42;\n').repeat(10)+'\x60\x60\x60':i%20===7?'| 项 | 数值 |\n|---|---|\n|a|1|\n|b|2|':'记录 '+i+'，测试正文换行、长列表与中文输入。'),phase:i%2?'final_answer':undefined,version:String(k)});
  state.prepare=n=>{
   state.n=n;
   for(const [index,reader] of state.readers.entries()){
    const size=index?Math.min(100,n):n;
    draw(reader,Array.from({length:size},(_,i)=>line(i,size,0)),true);
    reader.viewport.scrollTop=0;reader.following=false;
   }
  };
  state.tick=()=>{
   const k=++state.actions;
   for(const [index,reader] of state.readers.entries()){
    const size=index?Math.min(100,state.n):state.n;
    reader.following=false;
    draw(reader,[line(size-1,size,k)],false);
   }
   terminal.apply({mode:'pty',shell:'bash',running:true,cwd:'/dev/project',cursor:k+1,output:'sample '+k+'\r\n'});
  };
  state.verify=()=>({counts:state.readers.map(r=>r.nodes.size),end:state.readers.map(r=>r.container.querySelector('[data-key=r'+(r.nodes.size-1)+']')?.textContent.includes('回复 '+state.actions)),drafts:document.querySelector('#message').value==='主聊草稿'&&tab.body.querySelector('.sc-composer textarea').value==='侧聊草稿',terminal:terminal.running&&!terminal.disposed&&screen===terminal.term&&state.parsed(),
    listeners:[chatTimeline,child,terminal].map((t,i)=>typeof listeners[i]==='function'&&t.unlisten===listeners[i]),
    files:session.files.length===initialFiles.length&&initialFiles.every(t=>session.files.includes(t)),session:workbench.current===session&&session.files.filter(t=>t.terminal).length===1,active:state.actions});
 });
 for(const n of (work?[1200]:[10,100,500,1000,1200])){
  await page.evaluate(n=>mix.prepare(n),n);await page.waitForTimeout(200);
  const before=await metrics(),start=Date.now();
  let cycle=0;
  do{
   const result=await page.evaluate(async sample=>{
    const raf=()=>new Promise(done=>requestAnimationFrame(done));
    const dt=[],frames=[];let t=await raf();
    for(let i=0;i<sample;i++){
     const a=performance.now();mix.tick();dt.push(performance.now()-a);const b=await raf();frames.push(b-t);t=b;
    }
    for(let wait=0;wait<60&&!mix.parsed();wait++)await raf();
    await raf();return {dt,frames,status:mix.verify()};
   },sample);
   const {counts,end,drafts,terminal,session}=result.status;
   assert.deepEqual(counts,[n,Math.min(100,n)]);assert(end.every(Boolean)&&drafts&&terminal&&session&&result.status.files&&result.status.listeners.every(Boolean),JSON.stringify(result.status));assert.deepEqual(errors,[]);
   if(work&&cycle<100){
    await page.evaluate(()=>document.querySelector('#chat .wb-workspace-entry').click());
    await rail.waitFor({state:'hidden'});
    await page.setViewportSize(cycle%2?{width:1077,height:673}:{width:673,height:1077});
    await page.evaluate(()=>document.querySelector('#chat .wb-workspace-entry').click());
    await rail.waitFor();cycle++;
   }
   const after=await metrics();
   assert.deepEqual(commands.filter(k=>k!=='resize'),['open']);
   console.log(JSON.stringify({n,cycle,elapsed:Date.now()-start,before,after,durationQuantiles:quantiles(result.dt),frameQuantiles:quantiles(result.frames),...result}));
  }while(Date.now()-start<work*1000);
 }
 assert.deepEqual(commands.filter(k=>k!=='resize'),['open']);
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
