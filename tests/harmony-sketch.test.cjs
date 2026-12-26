'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {stripTypeScriptTypes} = require('node:module');
const {readFileSync} = require('node:fs');
const {runInNewContext} = require('node:vm');
const read = n => readFileSync('mobile/harmony/entry/src/main/ets/services/'+n+'.ets','utf8')
  .replace(/^import .*;$/gm,'').replaceAll('export ','');
const {Sketch,Stroke} = runInNewContext(stripTypeScriptTypes(read('Sketch'))+'\n({Sketch,Stroke})');
test('sketch commits pressure in source pixels, pinch discards provisional ink and resize retains history',()=>{
  const d = new Sketch();
  d.fit(800,1200);
  d.pending = new Stroke('#123456');
  assert.ok(d.add(400,600,10,0));assert.ok(d.add(420,610,10,1));
  const stroke=d.pending;d.commit();
  assert.deepEqual([...stroke.points.map(p=>[p.x,p.y])],[[800,1000],[840,1020]]);
  assert.equal(stroke.points[0].width,10);assert.ok(stroke.points[1].width>10&&stroke.points[1].width<17.5);
  d.pending=new Stroke('');d.add(410,610,5,0);d.pinch(400,600,200,300,2);
  assert.equal(d.pending,null);assert.equal(d.count,2);
  d.pending=new Stroke('');d.add(200,300,5,0);d.commit();
  assert.equal(d.strokes[1].points[0].x,800);assert.equal(d.strokes[1].points[0].y,1000);
  d.fit(1200,800);d.undo(false);assert.equal(d.strokes[0],stroke);d.undo(true);
  assert.equal(d.strokes[1].color,'');d.undo(false);d.pending=new Stroke('',true);d.commit();
  assert.equal(d.undone.length,0);d.undo(false);assert.equal(d.strokes[0],stroke);
  d.count=80000;d.pending=new Stroke('red');assert.equal(d.add(1,1,1,1),false);
});

test('interrupted canvas restores committed strokes, releases old maps, and refuses a resized underlay',()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/SketchBoard.ets','utf8');
  const code='class Board '+src.split('struct SketchBoard ')[1].split('  build() {')[0].replaceAll('@State ','')+'}';
  const Board=runInNewContext(stripTypeScriptTypes(code)+'\nBoard',{
    Sketch,Stroke,RenderingContextSettings:class{},CanvasRenderingContext2D:class{},
    SourceTool:{Pen:1},TouchType:{Down:1,Up:2,Move:3,Cancel:4}
  });
  const a=new Board();a.paint=()=>{};a.aboutToAppear();let saved=null;
  a.remember=doc=>{saved=doc;};
  const pen=type=>({type,sourceTool:1,touches:type===2?[]:[{x:2,y:4}],changedTouches:[],pressure:1,stopPropagation(){}});
  a.touch(pen(1));a.touch(pen(2));assert.equal(saved.strokes.length,1);
  a.touch(pen(1));a.aboutToDisappear();assert.equal(saved.pending,null);
  const b=new Board();b.resume=saved;b.paint=()=>{};b.aboutToAppear();
  assert.equal(b.doc,saved);b.doc.undo(false);assert.equal(b.doc.strokes.length,0);b.doc.undo(true);
  let releases=0;
  const map=(width,height)=>({getImageInfoSync:()=>({size:{width,height}}),release(){releases++;}});
  const bytes=new ArrayBuffer(10);b.remember=doc=>{saved=doc;};b.setBase(map(300,400),bytes);
  assert.equal(saved.underlay,bytes);assert.throws(()=>b.setBase(map(400,300),bytes,true),/size/);
  assert.equal(releases,0);b.aboutToDisappear();assert.equal(releases,1);
  assert.equal(saved.underlay,bytes);
});

test('no window play on list or declined presence, signed fields cannot be replaced',async()=>{
  const src=read('WindowLink');
  const body=src.slice(src.indexOf('const streamModes'));
  const actions=[],nativeActions=[];
  let alter=false,allow=false,signatureCount=0,visible=true,sameDevice=true,route='tunnel';
  const context={GatewayHttp:class{
    cancel(){}
    async json(base,path,cookie,body){
      if (!body) return {protocol:1,apps:[]};
      const b=JSON.parse(body);actions.push(b.action);
      if(b.action==='challenge'){
        const challenge='0'.repeat(48);
        return {challenge,message:JSON.stringify(['view-v1','gw','owner',alter?'other':b.app,'pin',b.window,'view-only',
          b.operation,challenge,Math.floor(Date.now()/1000)+20,b.codec,b.levels])};
      }
      if(b.action==='status')return {state:'closed',reason:'compositor'};
      if(b.action==='start')return {protocol:1,generation:4,ticket:'a'.repeat(64),target:'b'.repeat(64),codec:'hevc'};
      if(b.action==='renew')return {level:2,rate:24000,sourceHz:60,sampled:57,encoded:55};
    }},
    PrivateNetwork:{endpoint:()=> route},display:{getDefaultDisplaySync:()=>({refreshRate:60,supportedRefreshRates:[60,120]})},
    native:{windowPlayer(op){nativeActions.push(op);return op==='caps'?'255,255':'opening';}},
    DeviceAuthentication:{verify:async()=>allow},sign:async()=>{signatureCount++;return 'sig';},publicKey:async()=>new Uint8Array(91),
    b64:{encodeToStringSync:()=> 'key'},util:{generateRandomUUID:()=> 'op'},MobileIdentity:{userAgent:()=> 'tablet'}};
  const Link=runInNewContext(stripTypeScriptTypes(body)+'\nWindowLink',context);
  const link=new Link('url','cookie','gw','owner','csrf',()=>visible && sameDevice,()=>sameDevice);
  const app={app:'mpv',pin:'pin',name:'mpv'};
  await link.catalog();assert.deepEqual(nativeActions,[]);
  assert.equal(await link.choose(app,'',false),false);
  assert.equal(signatureCount,0);allow=true;alter=true;
  await assert.rejects(link.choose(app,'',false),/intent/);
  assert.equal(signatureCount,0);alter=false;
  assert.ok(await link.choose(app,'',true));assert.equal(signatureCount,1);
  assert.match(await link.status(), /niri/);
  assert.ok(link.play('surface'));
  assert.match(await link.renew([55,54,53,0,1,1,0,0]),/源上限 60 Hz · 采样 57 · 编码 55 帧/);
  visible=false;
  await assert.rejects(link.renew([]),/expired/);
  link.stop();link.stop();
  assert.deepEqual(actions,['challenge','challenge','challenge','start','status','renew','stop']);
  assert.deepEqual(nativeActions,['caps','caps','caps','play','stop']);
  visible=true;
  assert.ok(await link.choose(app,'',false));sameDevice=false;link.stop();
  sameDevice=true;
  assert.ok(await link.choose(app,'',false));route='other';link.stop();
  assert.equal(actions.filter(a=>a==='stop').length,1);
});

// Exercise the actual form projection, ArkUI submit handler, writer checks,
// durable claim and transport envelopes without opening a live conversation.
function imageReply(provider) {
  const online=read('OnlineReader');
  const target=online.slice(online.indexOf('class SessionTarget'),online.indexOf('function listPath'));
  const panel=readFileSync('mobile/harmony/entry/src/main/ets/pages/ApprovalPanel.ets','utf8');
  const send=panel.slice(panel.indexOf('  private sendSketch'),panel.indexOf('  embeddedTitle:'));
  const posts=[],uploads=[],storage={};
  const clock={lost:true,switched:false,wrong:false};
  const digest='d'.repeat(64);
  const {liveApprovals,NativeCommands,Form}=runInNewContext(stripTypeScriptTypes(
    [target,read('Approval'),read('NativeCommands'),'class Form {'+send+'}'].join('\n'))+
    '\n({liveApprovals,NativeCommands,Form})',{
    DeviceBinding:{cookies:()=> 'cookie'},Digest:{sha256:async()=>digest},
    util:{TextDecoder:{create:()=>({decodeToString:v=>v})},generateRandomUUID:()=>crypto.randomUUID()},
    GatewayHttp:class{
      async request(base,path,cookie,limit,consumer,png,headers) {
        uploads.push({path,png,headers});
        if(clock.lost)throw Error('lost response');
        return {status:200,data:JSON.stringify({image:'image/png',sha256:clock.wrong?'bad':digest,size:3})};
      }
      async json(base,path,cookie,wire,headers) {
        const body=JSON.parse(wire);posts.push({path,body,headers});
        return provider==='codex'?{status:'submitted',version:body.version}:{status:'accepted',id:body.id};
      }
    }
  });
  const grant=crypto.randomUUID(),id=crypto.randomUUID(),version='a'.repeat(24);
  const proof={id,version,scope:'c'.repeat(24),sketchRequest:true,sketch:grant,expires:Math.floor(Date.now()/1000)+90,
    imageMessage:true,directImageResult:false,baseImage:'last-user-image'};
  function cards(change={}) {
    const method=provider==='codex'?'bridge/requestUserInputAsync':'item/tool/requestUserInput';
    return liveApprovals({approvalVersions:[{...proof,...change}],requests:[{id,method,supported:true,params:{questions:[
      {id:'q',question:'画在哪里？',options:['绘制回答（标注上图 v1）','文字说明','暂不提供'].map(label=>({label}))}
    ]}}]});
  }
  const [card]=cards(),session=JSON.stringify([provider,'local',crypto.randomUUID()]);
  const state={verifiedSession:session,page:{session},binding:'owner',directory:'cwd',draftGateway:'f'.repeat(64),
    draftAccount:'b'.repeat(64),activeTurn:'turn',canCompose:true,approvals:[card],webVersion:provider==='codex'?'':'e'.repeat(24)};
  const reader={projectReader:()=>reader,commandAccess:async()=>'csrf',recent:async()=>({
    ...state,approvals:cards(),draftAccount:clock.switched?'c'.repeat(64):state.draftAccount})};
  const account={revision:1,status:'valid'};
  const archive={serial:fn=>fn(),current:async()=>account,composer:async(a,op,data)=>{
    if(op==='composerRead')return storage;
    storage.value=data.value;return {applied:true};
  }};
  const commands=new NativeCommands('url',reader,()=>true,archive,account);
  const form=Object.assign(new Form(),{card,detail:'左侧',active:true,preview:{},submit:(c,r)=>{form.response=r;}});
  card.png=new Uint8Array([1,2,3]).buffer;card.submission=crypto.randomUUID();
  form.sendSketch(false);
  return {uploads,posts,clock,cards,card,form,submit:()=>commands.control(state,card,form.response)};
}
for(const provider of ['codex','deepseek']) {
  test(provider+' sketch binds question, reconciles a lost upload read-only and sends one associated reply',async()=>{
    const {uploads,posts,clock,card,form,submit}=imageReply(provider);
    assert.ok(card.annotateLast);assert.equal(form.response.sketch,card.sketch);
    assert.equal(await submit(),'blocked');assert.equal(posts.length,0);
    assert.equal(uploads[0].png,card.png);assert.equal(uploads[0].headers['X-CSRF-Token'],'csrf');
    clock.lost=false;clock.wrong=true;
    assert.equal(await submit(),'blocked');assert.equal(posts.length,0);
    clock.wrong=false;
    assert.equal(await submit(),'requested');
    assert.equal(uploads.length,3);
    for(const row of uploads.slice(1)){assert.equal(row.path,uploads[0].path);assert.equal(row.png,undefined);}
    assert.equal(posts.length,1);
    const {path,body}=posts[0];
    const reply=provider==='codex'?body.response:body;
    assert.equal(reply.sketch,card.sketch);assert.equal(reply.submission,card.submission);
    assert.equal(body.requestId,card.id);
    assert.match(path,provider==='codex'?/reply-request/:/deepseek\/respond/);
    assert.ok(JSON.stringify(reply.answers).includes(card.sketch));
    assert.ok(JSON.stringify(reply.answers).includes('左侧'));
    assert.equal(JSON.stringify(body).includes('image/png'),false);
  });
  test(provider+' sketch rejects account switches, replaced submission, expiration and unsupported image capability',async()=>{
    const {cards,clock,card,form,uploads,posts,submit}=imageReply(provider);
    card.sketchDraft=new Sketch();form.response=undefined;form.sendSketch(false);
    assert.equal(form.response,undefined);assert.match(form.message,/未完成/);
    card.sketchDraft=null;form.sendSketch(false);
    clock.switched=true;assert.equal(await submit(),'blocked');clock.switched=false;
    const submission=card.submission;card.submission=crypto.randomUUID();assert.equal(await submit(),'blocked');
    card.submission=submission;card.expires=1;assert.equal(await submit(),'blocked');
    for(const [row] of [cards({expires:1}),cards({imageMessage:false,expires:0})]){
      assert.equal(row.sketch,'');assert.equal(row.questions[0].options.length,1);
      assert.equal(row.questions[0].options[0].label,'暂不提供');
    }
    assert.equal(uploads.length+posts.length,0);
    form.sendSketch(true);assert.equal(form.response.sketch,undefined);
    assert.equal(form.response.answers.q[0],'暂不提供');
  });
}

test('full-screen covers paint under system bars and inset controls once, including all sketch hosts',()=>{
  const dir='mobile/harmony/entry/src/main/ets/pages/';
  const page=n=>readFileSync(dir+n+'.ets','utf8');
  const covers=[];
  for(const file of require('node:fs').readdirSync(dir).filter(f=>f.endsWith('.ets'))){
    const src=readFileSync(dir+file,'utf8');
    for(const entry of src.split('.bindContentCover(').slice(1)){
      covers.push(file.slice(0,-4));
      const options=entry.slice(0,entry.indexOf('})'));
      assert.match(options,/enableSafeArea:\s*true/,file);
      assert.match(options,/backgroundColor:\s*\$r\('app.color.paper'\)/,file);
    }
  }
  for(const name of ['ApprovalPanel','ConversationInput','DraftPanel','ReadingPage','SideComposer','WorkspacePage']){
    assert.ok(covers.includes(name),name);
  }
  const src=page('SketchBoard');
  assert.doesNotMatch(src,/\b(?:Scroll|Slider|Swiper|List|getWindowAvoidArea|expandSafeArea)\s*\(/);
  assert.match(src,/label: '适配'[\s\S]+label: '清空'[\s\S]+this\.clearInk\(\)/);
  assert.match(src,/private sizes: number\[\] = \[2, 6, 12, 22, 36\]/);
  assert.match(src,/@State widthPx: number = 6/);
});

test('workspace overlays cover the extended rail and scrim without resizing the video surface',()=>{
  const page=n=>readFileSync('mobile/harmony/entry/src/main/ets/pages/'+n+'.ets','utf8');
  const bg=page('WindowBackdrop');
  assert.match(bg,/backgroundColor\(\$r\('app.color.paper'\)\)/);
  for(const edge of ['TOP','BOTTOM','START','END']) assert.ok(bg.includes('SafeAreaEdge.'+edge));
  assert.match(bg,/hitTestBehavior\(HitTestMode.None\).accessibilityLevel\('no'\)/);
  assert.match(page('WorkspacePage'),/this\.navigation\(\)[\s\S]+this.settings \|\| this.details\) \{ WindowBackdrop\(\) \}[\s\S]+this.preferences\(\)/);
  assert.match(page('Index'),/WorkspacePage\([\s\S]+WindowBackdrop\(\)\s*\}\s*if \(this.creationEntry/);
  assert.match(page('WindowPanel'),/if \(!this.playing\) \{ WindowBackdrop\(\) \}/);
  assert.match(page('WindowPanel'),/XComponent\([\s\S]+\.expandSafeArea\([\s\S]+\.onAreaChange\(/);
});

test('application streaming is beside settings and outside the project tools',()=>{
  const page=name=>readFileSync('mobile/harmony/entry/src/main/ets/pages/'+name+'.ets','utf8');
  assert.doesNotMatch(page('ProjectPanel'),/WindowPanel|应用串流|streamPanel/);
  const workspace=page('WorkspacePage');
  const foot=workspace.slice(workspace.indexOf('  private navigationFoot()'),workspace.indexOf('  private navigation()'));
  assert.match(foot,/切换电脑[\s\S]*?if \(this\.streamVisible\(\)\)[\s\S]*?label: '应用串流'[\s\S]*?sessions-settings[\s\S]*?QuotaShortcut\(\{[^}]*openPreferences\(true\)/);
  assert.equal(workspace.match(/label: '应用串流'/g).length,1);
  assert.match(foot,/available: !this\.streamReason\(\)/);
  assert.match(workspace,/pageIndex\(\) === WorkspacePreferences.quotaIndex\)[^{]*\{\s*QuotaPanel/);
  assert.match(page('QuotaPanel'),/ProgressType.Ring/);
});

test('launcher settings are passive, app tap plays directly and Back releases the active session',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/WindowPanel.ets','utf8');
  const code='class Panel '+src.split('struct WindowPanel ')[1].split('  @Builder')[0].replaceAll('@State ','')+'}';
  const bars=[],calls=[],saved=[];
  const main={setSpecificSystemBarEnabled:async(name,show)=>bars.push([name,show])};
  const Panel=runInNewContext(stripTypeScriptTypes(code)+'\nPanel',{
    setInterval:()=>1,clearInterval:()=>{},XComponentController:class{},SessionWindow:{stage:{getMainWindowSync:()=>main}},StreamStyle:class{}
  });
  const app={app:'mpv',pin:'old',name:'Player',available:true};
  const p=new Panel(),surface=p.surface;
  const link={pointerSupported:true,resizeSupported:true,width:1920,choose:async(a,w,motion)=>{calls.push(['choose',a.app,w,motion]);return true;},
    stop:()=>calls.push('stop'),release:()=>calls.push('release')};
  Object.assign(p,{active:true,visible:()=>true,apps:[app],now:()=>1,getUIContext:()=>({px2vp:n=>n}),
    reader:{windowLink:async()=>link},prefs:{save:async(k,v)=>saved.push([k,{...v}])}});
  p.styles.set('mpv',{pinned:true,recent:123,quality:0,fit:0,sensitivity:2});
  p.editOptions({...app,pin:'stale'});assert.equal(p.editingApp,null);
  p.editOptions(app);assert.equal(p.editingApp,app);
  p.setOption('quality',2);p.setOption('fit',1);p.setOption('sensitivity',0);
  p.setOption('askMouse',1);p.setOption('window',2);
  p.setOption('askMouse',2);p.setOption('window',4);p.setOption('mouse',1);p.setOption('fit',10);
  assert.equal(saved.length,5);assert.deepEqual(saved.at(-1),['mpv',{pinned:true,recent:123,quality:2,fit:1,sensitivity:1,askMouse:true,windowMode:2}]);
  await p.open(app);assert.equal(p.playing,false);assert.equal(p.focused,false);assert.equal(calls.length,0);
  p.returnStep();assert.equal(p.editingApp,null);assert.equal(calls.length,0);
  await Promise.all([p.open(app),p.open(app)]);await p.barUpdates;
  assert.deepEqual(calls,[['choose','mpv','',true]]);
  assert.equal(p.playing,true);assert.equal(p.controls,false);assert.equal(p.mouse,false);
  assert.equal(p.sensitivity,1);assert.equal(p.mode,1);assert.equal(p.preference,2);
  p.editOptions(app);assert.equal(p.editingApp,null);
  p.frame=true;p.mouse=true;p.pending=[{kind:'left'}];p.finger=5;p.showControls(true);
  assert.equal(p.pending.length,0);assert.equal(p.finger,-1);assert.equal(p.surface,surface);
  p.details=true;p.returnStep();assert.equal(p.details,false);assert.equal(p.controls,true);
  p.returnStep();assert.equal(p.controls,false);assert.equal(p.playing,true);
  p.returnStep();await p.barUpdates;
  assert.deepEqual(calls.slice(1),['release','stop']);assert.equal(p.playing,false);
  assert.equal(p.focused,false);assert.equal(p.mouse,false);assert.equal(p.apps[0],app);
  assert.deepEqual(bars,[['status',false],['navigationIndicator',false],['status',true],['navigationIndicator',true]]);
  assert.match(src,/label: '串流设置'[\s\S]*?this\.editOptions\(app\)/);
  assert.doesNotMatch(src,/this\.drawer\(|this\.edge\(|private edge\(|drawerWidth/);
});

test('window fit removes only encoder padding across rotation, resize and zoom changes',()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/WindowPanel.ets','utf8');
  const code='class Panel '+src.split('struct WindowPanel ')[1].split('  @Builder')[0].replaceAll('@State ','')+'}';
  const Panel=runInNewContext(stripTypeScriptTypes(code)+'\nPanel',{setInterval:()=>1,clearInterval:()=>{},XComponentController:class{}});
  const p=new Panel();
  for(const [w,h] of [[1953,2121],[1080,1920],[2560,1440],[3440,1440],[900,900]]) {
    for(const [vw,vh] of [[720,1130],[1130,720],[380,950]]) {
      p.viewWidth=vw;p.viewHeight=vh;p.pixelWidth=1280;
      p.updateShape(w*65536+h);
      for(const mode of [0,1,2]){
        p.mode=mode;p.fitVideo();
        const W=p.videoWidth*p.zoom*Math.min(1,w*9/(h*16));
        const H=p.videoHeight*p.zoom*Math.min(1,h*16/(w*9));
        assert.ok(Math.abs(W/H-w/h)<1e-6);
        if(mode===2)assert.ok(Math.abs(p.videoWidth*p.zoom-1280)<1e-6);
        else {
          assert.ok(Math.abs(W-vw)<1e-6 || Math.abs(H-vh)<1e-6);
          if(mode===0)assert.ok(W<=vw+1e-6 && H<=vh+1e-6);
          else assert.ok(W>=vw-1e-6 && H>=vh-1e-6);
        }
      }
    }
  }
  const prior=p.shape;
  for(const bad of [NaN,0,65536,-1,2**32,65535])p.updateShape(bad);
  assert.equal(p.shape,prior);
});

test('mouse pad reserves the system edge, separates wheel, tap, right click and drag, and discards cancelled touches',()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/WindowPanel.ets','utf8');
  const code='class Panel '+src.split('struct WindowPanel ')[1].split('  @Builder')[0].replaceAll('@State ','')+'}';
  const Panel=runInNewContext(stripTypeScriptTypes(code)+'\nPanel',{
    setInterval:()=>1,clearInterval:()=>{},XComponentController:class{},TouchType:{Down:0,Move:1,Up:2,Cancel:3}
  });
  const p=new Panel(),events=[];let now=0;
  Object.assign(p,{playing:true,frame:true,viewWidth:900,now:()=>now,enqueue:(...args)=>events.push(args)});
  const touch=(type,x,y=100,second=false)=>{
    const point={id:0,x,y},other={id:1,x:x+20,y};
    p.pad({type,changedTouches:[second?other:point],touches:second?[point,other]:type===2?[]:[point]});
  };
  touch(0,100);touch(2,100);p.mouse=true;
  touch(0,890);touch(1,770);touch(2,720);
  touch(0,110);touch(3,120);touch(2,120);
  p.controls=true;touch(0,100);touch(2,100);p.controls=false;
  p.controls=true;touch(0,100);p.controls=false;touch(1,135);touch(2,140);
  p.resizing=true;touch(0,100);p.resizing=false;touch(2,100);
  assert.equal(events.length,0);
  touch(0,110);touch(2,111);
  touch(0,110);now+=480;touch(2,112);
  touch(0,110);touch(1,120);touch(2,121);
  touch(0,110);now+=500;touch(1,120);touch(2,140);
  touch(0,110);touch(0,110,100,true);touch(1,110,54,true);touch(2,110);touch(2,110);
  assert.deepEqual(events,[['left'],['right'],['move',20,0],['move',2,0],['drag',60,0],['scroll',0,2]]);
  p.releaseMouse('off');touch(0,110);touch(2,10);assert.equal(events.length,6);
});

test('native control signs only the expected active target, refuses cancellation and destroys access on exit',async()=>{
  const src=read('WindowLink'),body=src.slice(src.indexOf('const streamModes'));
  let allow=false,alter=false,signed=0;const actions=[];
  const target='a'.repeat(64),access='b'.repeat(64);
  const context={GatewayHttp:class{
    cancel(){}
    async json(base,path,cookie,wire,headers) {
      assert.equal(headers['X-CSRF-Token'],'csrf');
      const b=JSON.parse(wire);actions.push(b.action);
      if(b.action==='permit'){
        const challenge='e'.repeat(48);
        return {challenge,message:JSON.stringify(['interact-v1','gw','owner','mpv','pin','op',4,
          alter?'wrong':target,b.scope,b.width,b.height,challenge,Math.floor(Date.now()/1000)+20])};
      }
      if(b.action==='grant')return {access,clock:Date.now()};
      if(b.action==='pointer'){assert.equal(b.access,access);assert.equal(b.kind,'left');return {seq:b.seq};}
      return {};
    }},
    PrivateNetwork:{endpoint:()=> 'tunnel'},native:{windowPlayer:()=> 'open'},
    DeviceAuthentication:{verify:async()=>allow},sign:async()=>{signed++;return 'sig';}};
  const Link=runInNewContext(stripTypeScriptTypes(body)+'\nWindowLink',context);
  const link=new Link('url','cookie','gw','owner','csrf',()=>true);
  Object.assign(link,{playing:true,op:'op',ticket:'ticket',appId:'mpv',appPin:'pin',target,generation:4});
  await assert.rejects(link.gesture('left',0,0,Date.now()));
  assert.equal(await link.interact('mouse',0,0),'已取消');
  allow=true;alter=true;await assert.rejects(link.interact('fit',900,540),/intent/);
  assert.equal(signed,0);alter=false;await link.interact('mouse',0,0);
  assert.equal(signed,1);assert.equal(link.controlling(),true);
  await link.gesture('left',0,0,Date.now());link.release();
  await assert.rejects(link.gesture('left',0,0,Date.now()));
  link.stop();assert.equal(link.controlling(),false);
  assert.deepEqual(actions,['permit','permit','permit','grant','pointer','release','stop']);
});

test('manual reopen uses only the newly selected window’s restore dimensions and clears on confirmed restore',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/WindowPanel.ets','utf8');
  const code='class Panel '+src.split('struct WindowPanel ')[1].split('  @Builder')[0].replaceAll('@State ','')+'}';
  const Panel=runInNewContext(stripTypeScriptTypes(code)+'\nPanel',{setInterval:()=>1,clearInterval:()=>{},XComponentController:class{}});
  const p=new Panel(),calls=[];
  let next='1262 × 1374';
  Object.assign(p,{active:true,visible:()=>true,bars:()=>{},now:()=>1,getUIContext:()=>({px2vp:n=>n}),
    reader:{windowLink:async()=>({width:1920,restoreSize:next,stop(){},choose:async()=>true,
      async interact(scope,w,h){calls.push([scope,w,h]);this.restoreSize='';return '已恢复电脑窗口尺寸';}})}});
  await p.open({available:true});assert.equal(p.canRestore,true);
  p.controls=true;await p.authorize('restore');assert.equal(calls.length,0);
  p.frame=true;await p.authorize('restore');assert.equal(p.canRestore,false);
  assert.deepEqual(calls,[['restore',0,0]]);
  p.stop();next='';await p.open({available:true});assert.equal(p.canRestore,false);
  const service=read('WindowLink');
  const Link=runInNewContext(stripTypeScriptTypes(service.slice(service.indexOf('const streamModes')))+'\nWindowLink',
    {GatewayHttp:class{},PrivateNetwork:{endpoint:()=> 'tunnel'}});
  const link=new Link('url','cookie','gw','owner','csrf',()=>true);
  link.readRestoreSize({restoreWidth:1262,restoreHeight:1374});assert.equal(link.restoreSize,'1262 × 1374');
  for(const w of [0,17000,true,'200',2.5]) {
    link.readRestoreSize({restoreWidth:w,restoreHeight:1374});assert.equal(link.restoreSize,'');
  }
});

test('frame annotation copies pixels before stopping and drops late, protected and failed captures',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/WindowPanel.ets','utf8');
  assert.match(src,/SketchBoard\(\{ initial: this.picture/);
  const code='class Panel '+src.split('struct WindowPanel ')[1].split('  @Builder')[0].replaceAll('@State ','')+'}';
  for(const mode of ['ok','hidden','stop','protected','encode','switched','gateway']){
    const events=[],bytes=new ArrayBuffer(16);
    let resolveCopy;
    const image={createPixelMapFromSurface:async id=>{
      assert.equal(id,'video');events.push('read');
      if(mode==='protected')throw Error('protected');
      return {getImageInfoSync:()=>({size:{width:2560,height:1440}}),release:async()=>events.push('release')};
    },createImagePacker:()=>({packToData:async(map,opts)=>{
      events.push('encode');assert.equal(opts.format,'image/png');
      if(mode==='encode')throw Error('failed');
      return new Promise(resolve=>{resolveCopy=resolve;});
    },release:async()=>events.push('packer')})};
    const Panel=runInNewContext(stripTypeScriptTypes(code)+'\nPanel',{image,setInterval:()=>1,clearInterval:()=>{},XComponentController:class{}});
    const p=new Panel(),link={current:()=>true,healthy:()=>true,draftGateway:'gw',stop:()=>events.push('stop')};
    Object.assign(p,{active:true,visible:()=>true,playing:true,frame:true,controls:true,link,
      bars:()=>{},surface:{getXComponentSurfaceId:()=> 'video'}});
    const pending=p.freezeFrame();await p.freezeFrame();
    if(mode==='hidden')p.visible=()=>false;
    if(mode==='stop')p.stop();
    if(mode==='switched')p.link={...link};
    if(mode==='gateway')link.draftGateway='other';
    resolveCopy?.(bytes);await pending;
    assert.equal(p.loadingFrame,false);
    assert.equal(events.filter(x=>x==='read').length,1);
    assert.equal(events.filter(x=>x==='release').length,mode==='protected'?0:1);
    if(mode==='ok'){
      assert.deepEqual(events,['read','encode','stop','packer','release']);
      assert.equal(p.picture,bytes);assert.equal(p.annotating,true);assert.equal(p.pictureGateway,'gw');assert.equal(p.playing,false);
      p.clear();assert.equal(p.annotating,false);assert.equal(p.picture,null);assert.equal(p.pictureGateway,'');
    }else{
      assert.equal(p.picture,null);assert.equal(p.pictureGateway,'');
      if(mode==='protected'||mode==='encode'){assert.match(p.feedback,/无法/);assert.equal(p.playing,true);}
    }
  }
});

test('annotation waits for canvas readiness and owns only decoded copies, including retry and late completion',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/SketchBoard.ets','utf8');
  const code='class Board '+src.split('struct SketchBoard ')[1].split('  build() {')[0].replaceAll('@State ','')+'}';
  const releases=[],bytes=new ArrayBuffer(8);
  let failed=true;
  const info={size:{width:1920,height:1080}};
  const map=name=>({getImageInfoSync:()=>info,release(){releases.push(name);}});
  const image={PropertyKey:{ORIENTATION:1},PixelMapFormat:{RGBA_8888:3},createImageSource:data=>{
    assert.equal(data,bytes);
    return {getImageInfo:async()=>info,getImageProperty:async()=>'1',createPixelMap:async opts=>{
      if(failed)throw Error('decode');
      assert.equal(opts.desiredPixelFormat,3);return map('copy');
    },release(){}};
  }};
  const Board=runInNewContext(stripTypeScriptTypes(code)+'\nBoard',{Sketch,Stroke,image,
    RenderingContextSettings:class{},CanvasRenderingContext2D:class{get width(){throw Error('not mounted');}}});
  const b=new Board();b.initial=bytes;b.aboutToAppear();await new Promise(setImmediate);
  assert.equal(b.restoreFailed,true);assert.equal(b.base,null);
  failed=false;b.retryBase();await new Promise(setImmediate);
  assert.equal(b.restoreFailed,false);assert.equal(b.note,'');assert.equal(b.doc.width,1920);
  assert.equal(releases.length,0);b.ctx={width:800,height:600};b.canvasReady=true;
  let paints=0;b.paint=()=>paints++;b.fit();assert.equal(paints,1);assert.equal(b.doc.top,75);
  b.aboutToDisappear();assert.deepEqual(releases,['copy']);
  const c=new Board();c.picture=map('borrowed');c.aboutToAppear();assert.equal(c.note,'');
  c.aboutToDisappear();assert.deepEqual(releases,['copy']);
  const late=new Board();late.initial=bytes;late.aboutToAppear();late.aboutToDisappear();await new Promise(setImmediate);
  assert.equal(late.base,null);assert.deepEqual(releases,['copy','copy']);
});

test('native image data stays out of ArkUI state wrappers when opening a frame',()=>{
  const page=n=>readFileSync('mobile/harmony/entry/src/main/ets/pages/'+n+'.ets','utf8');
  const panel=page('WindowPanel'),board=page('SketchBoard');
  assert.doesNotMatch(panel,/@State[^\n]*picture: ArrayBuffer/);
  assert.match(panel,/@State annotating: boolean/);
  assert.match(panel,/this.annotating && this.picture/);
  assert.doesNotMatch(board,/@State[^\n]*base: image.PixelMap/);
  assert.match(board,/Image\(this.baseVersion > 0 && this.base/);
});

test('launcher ignores unsigned entries and untrusted icon sources, preferences never convey authority',async()=>{
  const src=read('WindowLink');
  const Link=runInNewContext(stripTypeScriptTypes(src.slice(src.indexOf('const streamModes')))+'\nWindowLink',
    {GatewayHttp:class{},PrivateNetwork:{endpoint:()=> 'tunnel'}});
  const link=new Link('url','cookie','gw','owner','csrf',()=>true);
  const a={app:'mpv',registered:true,name:'Player',pin:'c'.repeat(64),available:true};
  link.call=async()=>({protocol:1,apps:[{...a,registered:false},{...a,app:'../cmd'},{...a,icon:'https://example.invalid/x.png'},
    {...a,app:'other',icon:'data:image/png;base64,iVBORw0KGgoAAAA='}]});
  const apps=await link.catalog(); assert.equal(apps.length,2);assert.equal(apps[0].icon,'');
  assert.match(apps[1].icon,/^data:image/);
  const data=new Map(),storage={getSync:k=>data.get(k),putSync:(k,v)=>data.set(k,v),flush:async()=>{}};
  const Pref=runInNewContext(stripTypeScriptTypes(read('StreamPreferences'))+'\nStreamPreferences',
    {preferences:{getPreferencesSync:()=>storage}});
  const prefs=new Pref({},'first'),other=new Pref({},'second');
  await prefs.save('mpv',{pinned:true,quality:2,fit:1,sensitivity:3,recent:123,askMouse:true,windowMode:2,access:'never',ticket:'secret'});
  assert.equal(prefs.read('mpv').quality,2);assert.equal(other.read('mpv').quality,0);
  assert.equal(prefs.read('other').pinned,false);assert.equal([...data.values()][0],'[1,123,2,1,3,1,2]');
  assert.equal(prefs.read('mpv').askMouse,true);assert.equal(prefs.read('mpv').windowMode,2);
  assert.equal(other.read('mpv').askMouse,false);assert.equal(prefs.read('other').windowMode,0);
  for(const row of ['[1,123,2,1,3]','[1,123,2,1,3,1,4]','[1,123,2,1,3,2,1]']){
    data.set([...data.keys()][0],row);
    const v=prefs.read('mpv');
    assert.equal(v.fit,1);assert.equal(v.sensitivity,3);assert.equal(v.askMouse,false);assert.equal(v.windowMode,0);
  }
  data.set([...data.keys()][0],'[1,123,99,99,-4]');
  assert.equal(prefs.read('mpv').sensitivity,2);assert.equal(prefs.read('mpv').quality,0);
});

test('each stream option reads current selection for text, background and accessibility without reopening',()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/WindowPanel.ets','utf8').replaceAll('\r\n','\n');
  const panel=src.split('struct WindowPanel ')[1].split('  @Builder')[0].replaceAll('@State ','');
  const option=src.slice(src.indexOf('  private optionIndex('),src.indexOf('  @Builder\n  private choices('));
  const Panel=runInNewContext(stripTypeScriptTypes('class Panel '+panel+option+'}')+'\nPanel',{setInterval:()=>1,clearInterval:()=>{},XComponentController:class{}});
  const p=new Panel(),app={app:'player',pin:'pin'};
  Object.assign(p,{active:true,visible:()=>true,apps:[app],prefs:{save:async()=>{}}});
  p.styles.set(app.app,{quality:0,fit:0,sensitivity:2,askMouse:false,windowMode:0});
  p.editOptions(app);
  const fields=['askMouse','sensitivity','window','quality','fit'];
  const selected=()=>fields.map(field=>p.optionIndex(field));
  const expected=[0,1,0,0,0];
  assert.deepEqual(selected(),expected);
  for(const [i,count] of [2,3,4,3,3].entries()){
    for(let n=0;n<count;n++){
      expected[i]=(expected[i]+1)%count;
      p.setOption(fields[i],expected[i]);
      assert.deepEqual(selected(),expected);
    }
  }
  const buttons=src.split('  private choices(')[1].split('  @Builder')[0];
  for(const prop of ['fontColor','backgroundColor','accessibilitySelected']){
    assert.ok(buttons.includes('.'+prop+'(this.optionIndex(field) === index'),prop);
  }
  assert.doesNotMatch(buttons,/selected: number/);
});

test('start options wait for a displayed frame and renewal, then request window and mouse separately',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/WindowPanel.ets','utf8');
  const code='class Panel '+src.split('struct WindowPanel ')[1].split('  @Builder')[0].replaceAll('@State ','')+'}';
  const Panel=runInNewContext(stripTypeScriptTypes(code)+'\nPanel',{setInterval:()=>1,clearInterval:()=>{},XComponentController:class{},
    thermal:{getLevel:()=>0,ThermalLevel:{HOT:3,WARNING:4}}});
  const app={app:'player',name:'Player',pin:'pin',available:true};
  async function setup(windowMode,askMouse=true,restoreSize='100 × 200'){
    const p=new Panel(),calls=[],notes=[];
    const link={pointerSupported:true,resizeSupported:true,width:1920,restoreSize,choose:async()=>true,current:()=>true,healthy:()=>true,
      geometry:()=>0,stats:()=>Array(15).fill(0),renew:async()=>'auto',stop(){},release(){},unfollow(){},
      controlling:()=>true,interact:async(...args)=>{calls.push(args);return 'ok';}};
    Object.assign(p,{active:true,visible:()=>true,apps:[app],now:()=>1,getUIContext:()=>({px2vp:n=>n}),
      reader:{windowLink:async()=>link},prefs:{save:async()=>{}},bars:()=>{},notifyStart:m=>notes.push(m)});
    p.styles.set(app.app,{quality:0,fit:1,sensitivity:2,windowMode,askMouse});
    await p.open(app);assert.equal(p.playing,true);assert.equal(calls.length,0);
    await p.applyStart();assert.equal(calls.length,0);
    Object.assign(p,{viewWidth:800,viewHeight:500});
    return {p,link,calls,notes};
  }
  for(const [mode,scope] of [[1,'fit'],[2,'follow'],[3,'restore']]){
    const {p,link,calls}=await setup(mode);
    p.next=0;p.tick();await new Promise(setImmediate);assert.equal(calls.length,0);
    let resolve;
    link.stats=()=>[1,1,1,...Array(12).fill(0)];
    link.renew=()=>new Promise(r=>resolve=r);
    p.next=0;p.tick();assert.equal(p.frame,true);assert.equal(calls.length,0);
    resolve('auto');await new Promise(setImmediate);
    await p.applyStart();
    assert.deepEqual(calls,[[scope,mode===3?0:800,mode===3?0:500],['mouse',0,0]]);
    assert.equal(p.trackingSize,mode===2);assert.equal(p.mode,1);assert.equal(p.mouse,true);
    assert.equal(p.controls,false);assert.equal(p.pendingStart,false);
    p.stop();assert.equal(p.mouse,false);assert.equal(p.trackingSize,false);
  }
  for(const reason of ['cancel','error','disconnect','exit','manual','failed renewal']){
    const {p,link,calls}=await setup(2);
    p.frame=true;
    if(reason==='manual'){p.showControls(true);p.showControls(false);}
    if(reason==='failed renewal'){
      link.stats=()=>[1,1,1,...Array(12).fill(0)];link.renew=async()=>{throw Error('offline');};
      p.next=0;p.tick();await new Promise(setImmediate);assert.equal(p.playing,false);
    }
    link.interact=async scope=>{
      calls.push(scope);
      if(reason==='cancel')return '已取消';
      if(reason==='error')throw Error('unknown');
      if(reason==='disconnect')link.healthy=()=>false;
      if(reason==='exit')p.stop();
      return 'ok';
    };
    await Promise.all([p.applyStart(),p.applyStart()]);await p.applyStart();
    assert.deepEqual(calls,['manual','failed renewal'].includes(reason)?[]:['follow'],reason);
    assert.equal(p.mouse,false);assert.equal(p.confirming,false);
  }
  const {p,notes,calls}=await setup(3,true,'');
  p.frame=true; p.viewWidth=0;await p.applyStart();assert.equal(calls.length,0);
  p.viewWidth=900;await p.applyStart();assert.deepEqual(calls,[['mouse',0,0]]);assert.match(notes[0],/没有可恢复/);
  const view=await setup(0,false);view.p.frame=true;await view.p.applyStart();assert.equal(view.calls.length,0);
  const windowOnly=await setup(1,false);windowOnly.p.frame=true;await windowOnly.p.applyStart();
  assert.deepEqual(windowOnly.calls,[['fit',800,500]]);
});

test('layout changes coalesce only with explicit tracking and never replay on timeout or exit',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/WindowPanel.ets','utf8');
  const code='class Panel '+src.split('struct WindowPanel ')[1].split('  @Builder')[0].replaceAll('@State ','')+'}';
  const jobs=new Map(),calls=[];let n=0;
  const Panel=runInNewContext(stripTypeScriptTypes(code)+'\nPanel',{setInterval:()=>1,clearInterval:()=>{},XComponentController:class{},
    setTimeout:(f,ms)=>{assert.equal(ms,550);jobs.set(++n,f);return n;},clearTimeout:id=>jobs.delete(id)});
  const panel=new Panel(),link={healthy:()=>true,current:()=>true,unfollow(){calls.push('off');},
    stop(){calls.push('stop');},async interact(...args){calls.push(args);return 'ok';},async resize(...args){calls.push(args);}};
  Object.assign(panel,{active:true,visible:()=>true,playing:true,frame:true,controls:true,viewWidth:800,viewHeight:500,
    bars:()=>{},link,showControls:()=>{}});
  panel.scheduleSize();assert.equal(jobs.size,0);
  await panel.authorize('follow');assert.equal(jobs.size,0);
  for(let i=0;i<60;i++){panel.viewWidth=801+i;panel.scheduleSize();}
  assert.equal(jobs.size,1);const run=async()=>{const fn=[...jobs.values()][0];jobs.clear();await fn();};
  await run();assert.equal(jobs.size,0);assert.deepEqual(calls,[['follow',800,500],[860,500]]);
  panel.viewHeight=650;panel.scheduleSize();link.resize=async()=>{throw Error('unknown');};
  await run();assert.equal(jobs.size,0);assert.equal(panel.trackingSize,false);assert.equal(calls.at(-1),'off');
  await panel.authorize('follow');panel.viewHeight=651;panel.scheduleSize();
  const late=[...jobs.values()][0];panel.stop();await late();assert.equal(calls.at(-1),'stop');assert.equal(jobs.size,0);
});

test('fit animator can be interrupted without replaying old transforms or freeing borrowed pixels',()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/SketchBoard.ets','utf8');
  const code='class Board '+src.split('struct SketchBoard ')[1].split('  build() {')[0].replaceAll('@State ','')+'}';
  const Board=runInNewContext(stripTypeScriptTypes(code)+'\nBoard',{Sketch,Stroke,RenderingContextSettings:class{},
    CanvasRenderingContext2D:class{},Motion:{},reducedMotion:()=>false});
  const b=new Board(),anim={play(){},cancel(){}};
  Object.assign(b,{active:true,canvasReady:true,ctx:{width:800,height:600},getUIContext:()=>({createAnimator:()=>anim}),paint(){}});
  b.doc.left=70;b.doc.scale=1;b.fit(true);anim.onFrame(.5);
  assert.equal(b.doc.left,115);b.stopFit();b.doc.left=51;anim.onFrame(.95);anim.onFinish();
  assert.equal(b.doc.left,51);assert.equal(b.fitting,null);
});

test('private mouse window bounds movement and fences clicks, timeouts and old grants',async()=>{
  const src=read('WindowLink'),body=src.slice(src.indexOf('const streamModes'));
  const commands=[],requests=[],waiters=[];
  const access='2'.repeat(64),target='3'.repeat(64);
  let status='0,0,0';
  const context={GatewayHttp:class{
    cancel(){}
    async json(base,path,cookie,wire){
      const b=JSON.parse(wire);requests.push(b.action);
      if(b.action==='permit'){
        const challenge='a'.repeat(48);
        return {challenge,message:JSON.stringify(['interact-v1','gw','owner','mpv','pin','op',4,
          target,b.scope,b.width,b.height,challenge,Math.floor(Date.now()/1000)+20])};
      }
      if(b.action==='grant')return {access,clock:Date.now(),inputProtocol:1};
      if(b.action==='pointer')throw Error('unexpected fallback');
      return {};
    }},
    PrivateNetwork:{endpoint:()=> 'tunnel'},MobileIdentity:{userAgent:()=> 'agent'},
    DeviceAuthentication:{verify:async()=>true},sign:async()=> 'sig',
    setTimeout:fn=>waiters.push(fn),
    native:{windowPlayer:()=> 'open',privateNet:cmd=>{
      const [action,key,data]=cmd.split('\n');assert.equal(key,access);
      if(action==='input|open')assert.deepEqual(JSON.parse(data),['url','cookie','agent','csrf','ticket',key,'tunnel']);
      if(action==='input|send')commands.push(JSON.parse(data));
      return status;
    }}};
  const Link=runInNewContext(stripTypeScriptTypes(body)+'\nWindowLink',context);
  const link=new Link('url','cookie','gw','owner','csrf',()=>true);
  Object.assign(link,{playing:true,op:'op',ticket:'ticket',appId:'mpv',appPin:'pin',target,generation:4,refresh:120});
  await link.interact('mouse',0,0);
  assert.equal(link.inputHz(),120);
  for(let i=1;i<=4;i++)await link.gesture('move',i,-i,Date.now());
  assert.equal(link.canSend('move'),false);
  status='3,39000,1200';
  assert.equal(link.canSend('move'),true);assert.equal(link.canSend('left'),false);
  assert.equal(link.inputHz(),90);
  status='4,51000,700';assert.equal(link.canSend('left'),true);assert.equal(link.inputHz(),60);
  await assert.rejects(link.gesture('move',1,2,Date.now()-101),/stale/);
  const click=link.gesture('left',0,0,Date.now());
  assert.equal(waiters.length,1);status='5,6000,800';waiters.shift()();await click;
  assert.deepEqual(commands.map(c=>c[0]),[1,2,3,4,5]);
  assert.match(link.inputSummary(),/51.0 ms/);
  const pending=link.gesture('right',0,0,Date.now());
  link.release();waiters.shift()();await assert.rejects(pending,/closed/);
  status='closed';await assert.rejects(link.interact('mouse',0,0),/input unavailable/);
  assert.equal(link.controlling(),false);
  assert.deepEqual(requests,['permit','grant','release','permit','grant','release']);
});

test('blocked movement merges until capacity and clearing the pad discards waiting commands',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/WindowPanel.ets','utf8');
  const code='class Panel '+src.split('struct WindowPanel ')[1].split('  @Builder')[0].replaceAll('@State ','')+'}';
  const waiters=[],events=[];
  const Panel=runInNewContext(stripTypeScriptTypes(code)+'\nPanel',{setInterval:()=>1,clearInterval:()=>{},XComponentController:class{},setTimeout:fn=>waiters.push(fn)});
  const p=new Panel();let ready=false;
  Object.assign(p,{mouse:true,playing:true,now:()=>1000,link:{canSend:()=>ready,inputHz:()=>120,
    gesture:async(kind,x,y)=>events.push([kind,x,y]),release(){}}});
  p.enqueue('move',2,3);p.enqueue('move',4,-5);p.enqueue('left');
  assert.equal(p.pending.length,2);
  ready=true;waiters.shift()();await new Promise(setImmediate);
  assert.deepEqual(events,[['move',6,-2],['left',0,0]]);
  ready=false;p.enqueue('move',3,4);p.releaseMouse('off');
  ready=true;waiters.shift()();await new Promise(setImmediate);
  assert.equal(events.length,2);
});

test('window capabilities restrict the v1 control surface without opening a player or posting input',async()=>{
  const src=read('WindowLink');
  const Link=runInNewContext(stripTypeScriptTypes(src.slice(src.indexOf('const streamModes')))+'\nWindowLink',
    {GatewayHttp:class{},PrivateNetwork:{endpoint:()=> 'tunnel'}});
  const link=new Link('url','cookie','gw','owner','csrf',()=>true);
  assert.throws(()=>link.negotiate({protocol:2,watch:true}),/stream-version/);
  assert.throws(()=>link.negotiate({protocol:1,watch:false}),/stream-version/);
  link.negotiate({protocol:1,watch:true,pointer:false,resize:true});
  let reads=0;
  link.call=async body=>{
    assert.equal(body,undefined);reads++;
    return {protocol:1,capabilities:{protocol:1,watch:true,pointer:true,resize:false},apps:[]};
  };
  await link.catalog();
  assert.equal(link.pointerSupported,false);assert.equal(link.resizeSupported,false);
  Object.assign(link,{playing:true,healthy:()=>true,target:'c'.repeat(64)});
  await assert.rejects(link.interact('mouse',0,0),/unavailable/);
  await assert.rejects(link.interact('follow',100,100),/unavailable/);
  assert.equal(reads,1);
});

test('only the current surface owns the lease timer and disconnect, including late callbacks',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/WindowPanel.ets','utf8');
  const code='class Panel '+src.split('struct WindowPanel ')[1].split('  @Builder')[0].replaceAll('@State ','')+'}';
  const clocks=new Map(),closed=[];
  const Panel=runInNewContext(stripTypeScriptTypes(code)+'\nPanel',{
    XComponentController:class{},setInterval(fn){clocks.set(10,fn);return 10;},clearInterval(id){clocks.delete(id);}
  });
  const panel=new Panel(), app={app:'player',name:'Player',available:true};
  let generation=0;
  Object.assign(panel,{active:true,visible:()=>true,bars:()=>{},now:()=>100,getUIContext:()=>({px2vp:x=>x}),
    reader:{windowLink:async()=>{
      const id=++generation;
      return {width:1920,stop:()=>closed.push(id),choose:async()=>true,pointerSupported:false,resizeSupported:false};
    }}});
  panel.styles.set('player',{askMouse:true,windowMode:2});
  assert.equal(clocks.size,0);
  await panel.open(app);
  const prior=panel.epoch,late=clocks.get(10);assert.equal(panel.pendingStart,false);
  panel.stop();assert.equal(clocks.size,0);
  await panel.open(app);panel.tick=()=>assert.fail('stale timer tick');
  late();panel.start(prior);panel.surfaceClosed(prior);
  assert.equal(panel.playing,true);assert.deepEqual(closed,[1]);
  panel.surfaceClosed(panel.epoch);assert.equal(clocks.size,0);
  assert.deepEqual(closed,[1,2]);assert.equal(panel.frame,false);
});
