'use strict';
const {test,expect}=require('@playwright/test');
const path=require('node:path');
test.use({userAgent:'Mozilla/5.0 BridgeMobile/2.2.3-HarmonyOS BridgeBuild/144',reducedMotion:'reduce'});
const sid='12345678-1234-4234-9234-123456789011';
async function start(page,empty=false,beforeList,meta={}){
  const errors=[],requests=[];
  page.on('pageerror',e=>errors.push(e.stack||e.message));
  page.on('request',r=>{if(r.url().includes('/api/'))requests.push(new URL(r.url()).pathname);});
  await page.addInitScript({path:path.resolve(__dirname,'../../tests/fixtures/legacy/mobile-ui.js')});
  await page.addInitScript(()=>{
    window.calls=[];
    window.CodeAssistantNative={call:(op,id)=>{
      if(op!=='state')return window.calls.push([op,id]);
      return {computers:[{name:'Studio Mini',current:true,id:'1'},{name:'Workstation',id:'2'}],version:'2.2.3',connected:true};
    }};
    if(window.performanceFixture){
      const {marks}=performanceFixture,original=CodeAssistantNative.call;
      CodeAssistantNative.measure=()=>performanceFixture.key=crypto.randomUUID();
      CodeAssistantNative.canWrite=()=>true;
      CodeAssistantNative.call=(op,key)=>key===performanceFixture.key?!!marks.push(op):original(op,key);
    }
  });
  await page.route('**/api/sessions?*',async route=>{
    const response=await route.fetch(),data=await response.json();
    data.sessions[0].bridgePinned=true;data.sessions[0].recency=1;
    data.sessions[1].recency=Date.now();data.sessions[2].recency=Date.now()-86400000;
    if(empty)data.sessions=[];
    if(beforeList)await beforeList();
    await route.fulfill({json:data});
  });
  await page.route('**/api/sessions/*/changes?*',route=>new Promise(resolve=>page.once('close',resolve)));
 await page.route('**/api/sessions/*/timeline?*',route=>route.fulfill({json:{sequence:1,epoch:'x',before:'k0',hasMore:false,files:[],meta:{id:sid,title:'小平板交互设计',host:'local',requests:[],submissions:[],connected:true,status:'idle',historyComplete:true,...meta},rows:['怎么让竖屏下的工作台更好用？','先把阅读空间留给对话。电脑、应用和历史记录都放在左侧抽屉里，需要时再展开。','横屏时也可以同时看到会话吗？','可以。横屏有足够的宽度时，左栏会固定在对话旁边。打开设置或旋转屏幕，草稿会留在原处。'].map((text,i)=>({text,key:'k'+i,order:i,version:'v1',role:i%2?'assistant':'user'}))}}));
  await page.goto('/?case=session-menu');
  await expect(page.locator('#app')).toBeVisible();
  if(!empty)await expect(page.locator('#chat-title')).toHaveText('小平板交互设计');
  return ()=>{
    expect(errors).toEqual([]);
    expect(requests.filter(url=>/\/(accounts?|quota|reconnect|resume|send|app-update|cli-access)(\/|$)/.test(url))).toEqual([]);
    expect(requests.filter(url=>url.endsWith('/timeline'))).toEqual(empty?[]:['/api/sessions/'+sid+'/timeline']);
  };
}
const back=async page=>expect(await page.evaluate(()=>window.CodeAssistantBack())).toBe(true);
test('recent activity beats pins, rotation keeps the draft and settings are reachable',async({page},info)=>{
  const check=await start(page);
  await page.locator('#message').fill('未发送的草稿');
  for(const [width,height] of [[673,1077],[1077,673],[640,360],[600,960],[960,600],[800,1280],[1280,800],[1152,720],[720,1152],[360,640]]){
    await page.setViewportSize({width,height});
    const wide=width>=840&&width>height;
    await expect(page.locator('#sidebar')).toBeVisible({visible:wide});
    expect((await page.locator('#main').boundingBox()).width).toBeGreaterThanOrEqual(Math.min(width,560));
    await expect(page.locator('#ca-toggle')).toHaveAttribute('aria-expanded',String(wide));
    if(!wide)await page.locator('#ca-toggle').click();
    await expect(page.locator('#ca-settings')).toBeVisible();
    if(width===720)await page.screenshot({path:info.outputPath('sidebar.png')});
    await page.locator('#ca-settings').click();
    const settings=page.locator('#ca-preferences');
    await expect(settings).toBeVisible();
    for(let i=0;i<9;i++){
      await settings.locator('.ca-categories button').nth(i).click();
      const active=settings.locator('.ca-page').nth(i);
      await expect(active).toBeVisible();
      if(i===4)await expect(active.locator('.client-management-switch').first()).toBeVisible();
      if(i===2&&width===720)await page.screenshot({path:info.outputPath('settings.png')});
      expect(await active.evaluate(el=>el.scrollWidth-el.clientWidth),'category '+i+' at '+width).toBeLessThanOrEqual(1);
      if(width<600)await back(page);
    }
    await back(page);
    await expect(settings).toBeHidden();
    await expect(page.locator('#message')).toHaveValue('未发送的草稿');
    if(width===960||width===720)await page.screenshot({path:info.outputPath('chat-'+width+'.png')});
  }
  check();
});
test('empty state, host picker, large text and narrow settings',async({page},info)=>{
  await page.setViewportSize({width:360,height:540});await page.emulateMedia({colorScheme:'dark'});
  const check=await start(page,true);
  await expect(page.locator('#welcome .ca-create')).toBeVisible();
  await page.locator('#welcome .ca-create').click();
  await expect(page.locator('#new-chat-dialog')).toBeVisible();await back(page);
  const longName='长电脑名'.repeat(20);
  await page.evaluate(longName=>{
    document.documentElement.style.fontSize='26px';
    const original=CodeAssistantNative.call;
    CodeAssistantNative.call=(op,key)=>{
      const value=original(op,key);
      if(op==='state')value.computers[0].name=longName;
      return value;
    };
    dispatchEvent(new Event('assistant-state'));
  },longName);
  await page.locator('#ca-toggle').click();
  await expect(page.locator('.ca-host span')).toHaveText(longName);
  await expect(page.locator('#new-chat')).toBeInViewport();
  const accessible=el=>{
    const height=el.clientHeight;el.scrollTop=el.scrollHeight;
    const ok=el.scrollTop>0&&el.scrollHeight<=el.scrollTop+height+1&&el.scrollWidth<=el.clientWidth+1;
    el.scrollTop=0;return ok;
  };
  await expect(page.locator('.ca-host span').evaluate(accessible)).resolves.toBe(true);
  await page.screenshot({path:info.outputPath('large-host.png')});
  await page.locator('.ca-host').click();
  await expect(page.locator('.ca-computers .ca-computer').first()).toContainText(longName);
  await expect(page.getByText('Workstation',{exact:true})).toBeInViewport();
  await expect(page.locator('.ca-computer button:first-child>span').first().evaluate(accessible)).resolves.toBe(true);
  await page.screenshot({path:info.outputPath('large-picker.png')});
  await page.getByText('Workstation',{exact:true}).click();
  expect(await page.evaluate(()=>window.calls)).toEqual([['switch','2']]);
  await page.locator('#ca-settings').click();
  await page.locator('.ca-categories button').nth(5).click();
  await expect(page.getByText('尚未配置',{exact:true})).toBeVisible();
  await back(page);await back(page);check();
});

test('language changes relabel the current settings page without losing a draft',async({page})=>{
  await page.setViewportSize({width:720,height:1152});
  const check=await start(page);
  await page.locator('#message').fill('draft');
  await page.locator('#ca-toggle').click();await page.locator('#ca-settings').click();
  await page.locator('#appearance-language').selectOption('en');
  await expect(page.locator('.ca-top h1')).toHaveText('Settings');
  await expect(page.locator('.ca-categories button').nth(4)).toHaveText('Applications');
  await page.locator('#appearance-language').selectOption('zh');
  await expect(page.locator('.ca-top h1')).toHaveText('设置');
  await back(page);await expect(page.locator('#message')).toHaveValue('draft');check();
});
test('long execution groups scroll independently and hint only when overflowing',async({page})=>{
  await page.setViewportSize({width:600,height:960});
  const check=await start(page);
  await page.evaluate(()=>{
    const container=document.createElement('div');
    document.getElementById('messages').prepend(container);
    const rows=Array.from({length:18},(_,i)=>{
      const el=document.createElement('div');el.className='activity';el.dataset.key='step'+i;
      el.textContent='执行步骤 '+i;el.style.minHeight='44px';
      el.__chatMessage={turnId:'t',role:'activity',kind:'commandExecution'};return el;
    });
    container.append(...groupChatProcessNodes(container,rows,{compact:true}));
  });
  const body=page.locator('#messages .chat-process-group-body').first();
  const hint=page.getByText('上下滑动查看运行详情',{exact:true});
  await expect(hint).toBeVisible();
  expect(await body.evaluate(el=>el.clientHeight/innerHeight)).toBeCloseTo(.24,2);
  expect(await body.evaluate(el=>{el.scrollTop=el.scrollHeight;return el.scrollTop;})).toBeGreaterThan(0);
  await page.locator('.chat-process-group-toggle').first().click();await expect(hint).toBeHidden();
  await page.locator('.chat-process-group-toggle').first().click();await expect(hint).toBeVisible();
  await body.evaluate(el=>el.replaceChildren(el.firstChild,el.lastChild));
  await expect(hint).toBeHidden();check();
});
test('prose closes the preceding execution segment once, including single actions',async({page})=>{
  const check=await start(page);
  await page.evaluate(()=>{
    const container=document.createElement('div');container.id='segments';
    document.getElementById('messages').prepend(container);
    const row=(key,role,text,phase)=>{
      const el=document.createElement('div');el.dataset.key=key;el.textContent=text;
      el.__chatMessage={role,text,turnId:'running',phase,kind:role==='activity'?'commandExecution':undefined};
      return el;
    };
    const nodes=[row('a','activity','A'),row('b','activity','B'),row('c','assistant','','commentary')];
    window.paintSegment=(step,compact=true)=>{
      if(step===1){nodes[2].__chatMessage.text=nodes[2].textContent='进度说明';nodes.push(row('d','activity','D'));}
      if(step===2)nodes.push(row('e','assistant','完成','final_answer'));
      container.replaceChildren(...groupChatProcessNodes(container,nodes,{compact}));
    };
    paintSegment(0);
  });
  const buttons=page.locator('#segments .chat-process-group-toggle:not([hidden])');
  await expect(buttons.first()).toHaveAttribute('aria-expanded','true');
  await page.evaluate(()=>paintSegment(1));
  await expect(buttons.first()).toHaveAttribute('aria-expanded','false');
  await buttons.first().click();
  await page.evaluate(()=>paintSegment(2,false));
  await expect(buttons.first()).toHaveAttribute('aria-expanded','true');
  await expect(buttons.nth(1)).toHaveAttribute('aria-expanded','false');
  await expect(buttons.nth(1)).toBeVisible();check();
});
test('closing image details hides the preview and caption even after late repaint',async({page})=>{
  await page.emulateMedia({reducedMotion:'no-preference'});
  const check=await start(page);
  await page.route('**/desktop-images/*',route=>route.fulfill({path:path.resolve(__dirname,'../../mobile/harmony/entry/src/main/resources/base/media/startIcon.png'),contentType:'image/png'}));
  await page.evaluate(sid=>{
    const row={role:'activity',kind:'imageView',title:'图片预览',key:'photo',text:''};
    const {node,content}=createChatMessagePresentation(row,{toolImages:true});
    node.id='image-test';animateChatDisclosure(content);
    document.getElementById('messages').append(node);
    const url='/api/sessions/'+sid+'/desktop-images/'+'a'.repeat(64);
    renderChatAttachments(node,[{type:'toolImage',name:'sample.png'}],{url:()=>({preview:url,original:url})});
  },sid);
  const row=page.locator('#image-test'),summary=row.locator('summary'),img=row.locator('img');
  const closed=(await row.boundingBox()).height;
  await expect(img).toBeHidden();await summary.click();
  await expect(img).toBeVisible();await img.click();
  await expect(page.locator('#image-preview-dialog')).toBeVisible();
  await back(page);await expect(page.locator('#image-preview-dialog')).toBeHidden();
  await summary.click();
  await row.evaluate(el=>el.__refreshAttachmentLinks());
  await expect(img).toBeHidden();await expect(row.locator('.timeline-attachments')).toBeHidden();
  expect((await row.boundingBox()).height).toBeCloseTo(closed,0);
  await summary.click();await expect(img).toBeVisible();check();
});

test('A13 native notification handoff opens only the chosen endpoint and clears sensitive edits',async({page})=>{
  const calls=[],id='a'.repeat(32),other='b'.repeat(32);
  await page.route('**/api/notifications/channels/**',route=>{
    const request=route.request(),name=request.url().split('/').pop();
    calls.push([name,request.method()]);
    const endpoints=[other,id].map((key,i)=>({webhookId:key,webhookName:'Target '+i,hasWebhookUrl:true,webhookEnabled:false}));
    return route.fulfill({json:name==='webhook'?{webhookEndpoints:endpoints}:{}});
  });
  const check=await start(page);
  await page.setViewportSize({width:673,height:1077});
  await page.evaluate(()=>{
    window.BridgeChatSyncCache.owner={gatewayId:'gateway',identity:'owner'};
    window.CodexBridgeNativeOffline={};window.CodeAssistantNative.canWrite=()=>true;
  });
  const idle=()=>page.evaluate(()=>assistantUI.deliveryIdle('gateway','owner'));
  const open=key=>page.evaluate(key=>assistantUI.showSettings(6,key),key);
  expect(await idle()).toBe(true);
  expect(await page.evaluate(()=>assistantUI.deliveryIdle('other','owner'))).toBe(false);
  expect(await open('webhook:not-valid')).toBe(false);
  expect(await page.evaluate(()=>assistantUI.showSettings(3,'bark'))).toBe(false);
  expect(await open('webhook:'+id)).toBe(true);
  await expect(page.locator('#webhook-name')).toHaveValue('Target 1');
  await expect(page.locator('#webhook-url')).toHaveValue('');
  expect(await idle()).toBe(false);
  await page.locator('#webhook-url').fill('private-draft');
  await page.locator('#webhook-sign-secret').fill('fixture');
  await page.locator('.ca-categories button').nth(2).click();
  await expect(page.locator('#webhook-url')).toHaveValue('');
  await expect(page.locator('#webhook-sign-secret')).toHaveValue('');
  await back(page);await expect.poll(idle).toBe(true);
  expect(await open('webhook:'+'c'.repeat(32))).toBe(true);
  await expect(page.locator('#notification-common-error')).not.toBeEmpty();
  await expect(page.locator('#webhook-form')).toBeHidden();
  await back(page);await expect.poll(idle).toBe(true);
  expect(await open('ntfy')).toBe(true);
  await expect(page.locator('#notification-topic')).toBeVisible();
  await back(page);
  expect(calls.every(([name,method])=>method==='GET'&&['common','bark','ntfy','webhook','pushplus'].includes(name))).toBe(true);
  check();
});

test('inline notifications keep saved keys masked, protect edits and never write on open',async({page},info)=>{
  const writes=[];
  await page.route('**/api/notifications/channels/**',route=>{
    const request=route.request(),name=request.url().split('/').pop();
    if(request.method()!=='GET')writes.push(name);
    const config={common:{thirdPartyEnabled:true},bark:{hasBarkKey:true,barkEnabled:true},ntfy:{hasToken:true},pushplus:{hasPushplusToken:true},webhook:{hasWebhookUrl:true,webhookUrlDisplay:'https://example.invalid/…'}};
    return route.fulfill({json:config[name]||{}});
  });
  await page.setViewportSize({width:673,height:1077});
  const check=await start(page);
  await page.locator('#ca-toggle').click();await page.locator('#ca-settings').click();
  await page.locator('.ca-categories button').nth(6).click();
  await expect(page.locator('#ca-notify-all')).toBeChecked();
  await expect(page.locator('.notification-common [role=switch]')).toHaveCount(4);
  for(const channel of ['bark','ntfy','pushplus','webhook']){
    const trigger=page.locator('[data-notification-channel='+channel+']');
    await trigger.click();
    const input=page.locator(channel==='webhook'?'#webhook-url':'#pushplus-token');
    await expect(input).toBeVisible();await expect(input).toHaveValue('');
    await expect(page.locator('dialog[open]')).toHaveCount(1);
    if(channel==='bark'){
      await input.fill('unsaved');
      await page.locator('[data-notification-channel=ntfy]').click();
      await expect(input).toHaveValue('unsaved');
      await page.locator('#pushplus-form').getByText('取消',{exact:true}).click();
    }
    if(channel==='webhook'){
      await expect(page.locator('#webhook-name')).toBeInViewport();
      await page.screenshot({path:info.outputPath('channels.png')});
      await page.setViewportSize({width:360,height:640});
      await page.evaluate(()=>document.documentElement.style.fontSize='22px');
      await page.locator('#webhook-name').scrollIntoViewIfNeeded();
      const width=await page.locator('.ca-page:not([hidden])').evaluate(node=>[node.clientWidth,node.scrollWidth]);
      expect(width[1]).toBeLessThanOrEqual(width[0]+1);
      await page.screenshot({path:info.outputPath('channels-narrow.png')});
      await page.evaluate(()=>document.documentElement.dataset.theme='dark');
      await page.locator('#webhook-save').scrollIntoViewIfNeeded();
      const actions=page.locator('.webhook-actions button:visible');
      await expect(actions).toHaveCount(4);
      await expect(page.locator('#webhook-delete')).toHaveCSS('color','rgb(255, 173, 166)');
      for(const button of await actions.all()){
        const bounds=await button.boundingBox();
        expect(bounds.x).toBeGreaterThanOrEqual(0);expect(bounds.x+bounds.width).toBeLessThanOrEqual(360);
        expect(bounds.height).toBeGreaterThanOrEqual(48);
      }
      await page.screenshot({path:info.outputPath('channels-actions.png')});
    }
  }
  await back(page);expect(writes).toEqual([]);check();
});

test('single bubble, live header clock, long code and growing composer',async({page},info)=>{
  await page.setViewportSize({width:673,height:1077});
  const check=await start(page);
  const bubble=page.locator('.message.user').first();
  await expect(bubble).toHaveCSS('background-color','rgba(0, 0, 0, 0)');
  await expect(bubble.locator('.message-body')).not.toHaveCSS('background-color','rgba(0, 0, 0, 0)');
  const input=page.locator('#message'),height=(await input.boundingBox()).height;
  await input.fill('一行\n'.repeat(12));
  await expect.poll(async()=>(await input.boundingBox()).height).toBeGreaterThan(height);
  await page.evaluate(()=>{
    const container=document.createElement('div');container.id='long-example';document.querySelector('#messages').prepend(container);
    const row={key:'example',role:'activity',kind:'commandExecution',text:'npm test',turnId:'one',turnStatus:'inProgress',turnStartedAt:Date.now()-6900000};
    const {node}=createChatMessagePresentation(row);node.dataset.key=row.key;
    container.append(...chatNodesWithTurnCompletions(container,[node],[row],{responsive:true,live:true}));
    const body=document.createElement('div');body.className='message-body';container.append(body);
    renderMarkdown(body,'```js\n'+('const line = "'+'a'.repeat(100)+'";\n').repeat(60)+'```');
  });
  const timer=page.locator('.ca-clock');
  await expect(timer).toBeVisible();await expect(timer).toHaveText(/^01:55:/);
  const first=await timer.textContent();await expect(timer).not.toHaveText(first);
  await timer.click();
  await expect(page.locator('.chat-turn-locator')).toBeHidden();
  const code=page.locator('#long-example .code-block');
  expect(await code.evaluate(el=>el.querySelector('.code-header').getBoundingClientRect().bottom<=el.querySelector('pre').getBoundingClientRect().top)).toBe(true);
  await page.evaluate(()=>Object.defineProperty(navigator,'clipboard',{configurable:true,value:{writeText:async value=>{window.copied=value;}}}));
  await code.locator('.code-copy').click();
  await expect(code.locator('.code-copy')).toHaveText('已复制');
  expect(await page.evaluate(()=>window.copied?.split('const line').length)).toBe(61);
  await code.getByText('换行',{exact:true}).click();await expect(code).toHaveClass(/ca-wrap/);
  await code.getByText('展开',{exact:true}).click();await expect(code).toHaveClass(/ca-full/);
  await code.getByText('收起',{exact:true}).click();await expect(code).not.toHaveClass(/ca-full/);
  await page.screenshot({path:info.outputPath('code.png')});
  await page.evaluate(()=>document.querySelector('#long-example').remove());
  await expect(timer).toBeHidden();check();
});

test('icon strip changes app directly and compact create follows the active search field',async({page})=>{
  await page.setViewportSize({width:360,height:640});
  await start(page);
  await page.locator('#ca-toggle').click();
  const strip=page.locator('.list-heading #client-switch');
  const create=page.locator('.chat-list-toolbar .search + #new-chat');
  await expect(strip.locator('button')).toHaveCount(3);
  await expect(create).toBeVisible();
  expect((await create.boundingBox()).width).toBeLessThanOrEqual(48);
  expect(await strip.locator('button').evaluateAll(items=>items.every(item=>
    item.getAttribute('aria-label')&&item.textContent===''&&item.querySelector('img')&&item.clientHeight>=44))).toBe(true);
  await page.evaluate(()=>{desktopSessions.create=async()=>{window.createdBy=clientNavigation.activeClient();};});
  await strip.locator('[data-client-id=claude]').click();
  await expect(strip.locator('[data-client-id=claude]')).toHaveAttribute('aria-pressed','true');
  await expect(page.locator('dialog[open]')).toHaveCount(0);
  await expect(page.locator('.ds-list #new-chat')).toBeVisible();
  await create.click();
  expect(await page.evaluate(()=>window.createdBy)).toBe('claude');
  await expect(page.locator('#new-chat-dialog')).toBeHidden();
  await page.locator('#ca-toggle').click();
  await strip.locator('[data-client-id=codex]').click();
  await expect(page.locator('#sidebar #new-chat')).toBeVisible();
  await create.click();await expect(page.locator('#new-chat-dialog')).toBeVisible();
});

test('dark narrow chat exposes effort and preserves the user choice of execution height',async({page},info)=>{
  await page.setViewportSize({width:360,height:640});
  await page.emulateMedia({colorScheme:'dark'});
  const check=await start(page);
  await page.evaluate(()=>renderComposerModel({model:'GPT-6.3 Astra',effort:'medium'}));
  await expect(page.locator('#composer .ca-effort')).toBeVisible();
  await expect(page.locator('#composer .ca-effort')).toHaveText('中');
  await expect(page.locator('#model-effort')).toBeHidden();
  await expect(page.locator('#composer .composer-submit')).toBeInViewport();
  await page.screenshot({path:info.outputPath('dark.png')});
  await page.locator('#ca-toggle').click();await page.locator('#ca-settings').click();
  await page.locator('.ca-categories button').nth(2).click();
  const limit=page.locator('#ca-process-height');
  await expect(limit).toHaveValue('24');await limit.focus();await page.keyboard.press('ArrowRight');
  await expect(limit).toHaveValue('25');
  await back(page);await page.locator('.ca-categories button').nth(2).click();
  await expect(limit).toHaveValue('25');await back(page);await back(page);
  check();
});

async function workspaceFixture(page){
  const errors=[],writes=[],child='11111111-1111-4111-8111-111111111111';
  page.on('pageerror',error=>errors.push(error.message));
  await start(page);
  await page.route('**/api/sessions/*/workspace?*',route=>route.fulfill({json:{project:'/dev/project',path:'/dev/project',entries:[{kind:'directory',name:'演示目录',path:'/dev/project/example'}],parentPath:'/dev',total:1,nextOffset:null}}));
  await page.route('**/api/sessions/*/side-chat?*',route=>{
    if(route.request().method()==='POST')writes.push(route.request().postDataJSON());
    return route.fulfill({json:{chats:[{id:child,host:'local',temporary:true,title:'独立诊断'}]}});
  });
  await page.route('**/api/sessions/'+child+'/timeline?*',route=>route.fulfill({json:{
    sequence:1,epoch:'y',before:'s0',hasMore:false,files:[],meta:{id:child,title:'独立诊断',host:'local',draftAccountIdentity:'temporary:'+child,
    attachedParent:{id:sid,host:'local',available:true},requests:[{id:'question',method:'item/commandExecution/requestApproval',supported:true,params:{command:'demo'}}],submissions:[],connected:true,status:'active',temporary:true,historyComplete:true},
    rows:Array.from({length:25},(_,i)=>({text:'侧聊测试 '+i,key:'s'+i,order:i,version:'v1',role:'assistant'}))}}));
  for(const action of ['respond','stop','send','settings']){
    await page.route('**/api/sessions/*/'+action+'?*',route=>{
      const request=route.request();
      writes.push([new URL(request.url()).pathname,request.postDataJSON()]);
      return route.fulfill({json:{status:'accepted',confirmed:true}});
    });
  }
  await page.route('**/api/sessions/*/catalog?*',route=>route.fulfill({json:{models:[{id:'demo',efforts:['low','high']}]}}));
  return {errors,writes,child};
}
test('workspace groups, title details and responsive tool rail preserve the main draft',async({page},info)=>{
  const {errors,writes}=await workspaceFixture(page);
  await page.locator('#message').fill('主对话草稿');
  await page.locator('#chat .chat-title-button').click();
  await expect(page.locator('.session-menu .sm-details')).toContainText('/synthetic/project');
  await expect(page.locator('.session-menu')).toContainText('Studio Mini');
  await page.screenshot({path:info.outputPath('details.png')});
  await back(page);await expect(page.locator('.session-menu')).toHaveCount(0);
  await page.locator('#ca-more').click();
  await expect(page.locator('.ca-panel[open]')).not.toContainText('会话详情与管理');
  await back(page);
  await page.setViewportSize({width:673,height:1077});
  await page.locator('#ca-toggle').click();
  await expect(page.locator('#sessions .project-group')).toHaveCount(1);
  await expect(page.locator('#sessions .project-session').first()).toContainText('页面交互验证');
  await expect(page.locator('#sessions .project-session.selected')).toContainText('文档整理');
  await page.screenshot({path:info.outputPath('groups.png')});await back(page);
  const trigger=page.locator('#chat .wb-workspace-entry'),rail=page.locator('#chat .ca-rail');
  await trigger.click();await expect(rail.locator('.wb-file')).toBeVisible();
  const address=rail.locator('.wb-path'),edit=rail.locator('.ca-edit-path');
  await expect(address).toBeHidden();
  await edit.click();await expect(address).toBeFocused();
  await address.fill('/new-path');await address.press('Escape');
  await expect(edit).toBeFocused();await expect(address).toHaveValue('/dev/project');
  await expect(rail.locator('.ca-crumbs')).toBeVisible();
  const options=rail.getByRole('button',{name:'筛选与排序'});
  await options.click();await expect(rail.locator('.wb-file-sort')).toBeVisible();
  await expect(rail.getByText('隐藏文件')).toBeVisible();await options.click();
  await rail.locator('input[type=search]').fill('未提交的搜索');
  for(const [width,height] of [[673,1077],[1077,673],[600,960],[960,600],[720,1152],[1152,720],[800,1280],[1280,800],[640,360],[360,640]]){
    await page.setViewportSize({width,height});
    await expect(rail).toBeVisible();
    await expect(rail.locator('input[type=search]')).toHaveValue('未提交的搜索');
    const dock=width>=932;
    await expect(page.locator('#chat')).toHaveClass(dock?/wb-split/:/^(?!.*wb-split)/);
    const box=await rail.boundingBox();
    expect(box.width).toBeGreaterThanOrEqual(dock?359:Math.min(639,width*.85));
    if(dock)expect((await page.locator('#chat .wb-main-pane').boundingBox()).width).toBeGreaterThanOrEqual(559);
    expect(await rail.evaluate(n=>n.scrollWidth-n.clientWidth)).toBeLessThanOrEqual(1);
    if(width===673)expect((await rail.locator('.wb-file').first().boundingBox()).y).toBeLessThanOrEqual(300);
    if([673,1077,360,1280].includes(width))await page.screenshot({path:info.outputPath('rail-'+width+'.png')});
  }
  await back(page);await expect(rail).toBeHidden();
  await trigger.click();await expect(rail.locator('input[type=search]')).toHaveValue('未提交的搜索');
  await expect(page.locator('#message')).toHaveValue('主对话草稿');
  expect(errors).toEqual([]);expect(writes).toEqual([]);
});
test('child composer, approvals, model and stop stay isolated through hide, rotation and tab closure',async({page},info)=>{
  const {errors,writes,child}=await workspaceFixture(page);
  await page.setViewportSize({width:1077,height:673});
  const trigger=page.locator('#chat .wb-workspace-entry'),rail=page.locator('#chat .ca-rail');
  await page.locator('#message').fill('保留主草稿');await trigger.click();
  await rail.locator('[data-workspace-tool=sideChat]').click();await rail.getByText('独立诊断').click();
  const input=rail.locator('.sc-composer textarea');
  await expect(input).toBeEnabled();await input.fill('保留侧草稿');
  await expect(page.locator('#chat-title')).toHaveText('小平板交互设计');
  await expect(rail.locator('.sc-messages')).toContainText('侧聊测试 24');
  await page.screenshot({path:info.outputPath('sidechat.png')});
  await rail.locator('.sc-timeline').evaluate(n=>n.scrollTop=180);
  await page.waitForTimeout(70);await trigger.click();await expect(rail).toBeHidden();
  await page.setViewportSize({width:673,height:1077});await trigger.click();
  await expect(input).toHaveValue('保留侧草稿');await expect(page.locator('#message')).toHaveValue('保留主草稿');
  expect(await rail.locator('.sc-timeline').evaluate(n=>n.scrollTop)).toBeGreaterThan(0);
  expect(writes).toEqual([]);
  await rail.locator('.sc-requests .primary').first().click();
  await rail.locator('.sc-model').click();await page.locator('.sc-models button').first().click();
  await rail.locator('.sc-send').click();await expect(input).toHaveValue('');
  await rail.locator('.sc-stop').click();
  await expect.poll(()=>writes.length).toBe(4);
  expect(writes.map(x=>x[0])).toEqual(['respond','settings','send','stop'].map(a=>'/api/sessions/'+child+'/'+a));
  expect(writes[2][1]).toMatchObject({text:'保留侧草稿',mode:'queue'});
  await input.fill('标签已关闭');await rail.locator('.ca-close-tab').click();
  await rail.locator('[data-workspace-tool=sideChat]').click();await rail.getByText('独立诊断').click();
  await expect(input).toHaveValue('标签已关闭');await back(page);
  await expect(page.locator('#message')).toHaveValue('保留主草稿');expect(writes.length).toBe(4);expect(errors).toEqual([]);
});

test('concurrent child and main writes keep their own receipts, approvals and stop targets',async({page})=>{
  const {errors,writes,child}=await workspaceFixture(page);
  await page.setViewportSize({width:1152,height:720});
  const rail=page.locator('#chat .ca-rail');
  await page.locator('#chat .wb-workspace-entry').click();
  await rail.locator('[data-workspace-tool=sideChat]').click();await rail.getByText('独立诊断').click();
  const input=rail.locator('.sc-composer textarea');
  await input.fill('queue on child');
  await page.locator('#message').fill('send to parent');
  let release;
  const pending=new Promise(resolve=>release=resolve);
  await page.route('**/api/sessions/*/send?*',async route=>{
    const request=route.request();
    writes.push([new URL(request.url()).pathname,request.postDataJSON()]);
    if(request.url().includes(child))await pending;
    await route.fulfill({json:{status:'accepted',confirmed:true}});
  });
  await rail.locator('.sc-send').click();await expect.poll(()=>writes.length).toBe(1);
  await page.locator('#composer').evaluate(el=>el.requestSubmit());
  await expect.poll(()=>writes.length).toBe(2);
  expect(writes.map(([url,body])=>[url,body.text])).toEqual([
    ['/api/sessions/'+child+'/send','queue on child'],['/api/sessions/'+sid+'/send','send to parent']]);
  expect(writes[0][1].id).not.toBe(writes[1][1].id);
  await expect(page.locator('#message')).toHaveValue('');
  await input.fill('newer child draft');release();
  await expect(rail.locator('.sc-send')).toBeEnabled();
  await expect(input).toHaveValue('newer child draft');
  await page.evaluate(()=>{
    state.status='active';
    renderApprovals([{method:'item/commandExecution/requestApproval',id:'question',supported:true,params:{command:'main only'}}]);
  });
  await page.locator('#approvals .primary').first().click();await rail.locator('.sc-requests .primary').first().click();
  await page.locator('#stop').evaluate(b=>b.onclick());await rail.locator('.sc-stop').click();
  await expect.poll(()=>writes.length).toBe(6);
  expect(writes.slice(2).map(x=>x[0])).toEqual(['respond','stop'].flatMap(action=>[sid,child].map(id=>'/api/sessions/'+id+'/'+action)));
  expect(errors).toEqual([]);
});
test('an expired temporary child stays disabled and is never re-created',async({page})=>{
  const {errors,writes,child}=await workspaceFixture(page);
  await page.route('**/api/sessions/'+child+'/timeline?*',route=>route.fulfill({status:404,json:{error:'not found'}}));
  const rail=page.locator('#chat .ca-rail'),trigger=page.locator('#chat .wb-workspace-entry');
  await trigger.click();await rail.locator('[data-workspace-tool=sideChat]').click();await rail.getByText('独立诊断').click();
  await expect(rail.locator('.sc-composer .error')).toContainText('已结束');
  await expect(rail.locator('.sc-send')).toBeDisabled();await back(page);await trigger.click();
  await expect(rail.locator('.sc-send')).toBeDisabled();expect(writes).toEqual([]);expect(errors).toEqual([]);
});
test('terminal survives hide, settings, root switch and cancelled close until confirmed',async({page},info)=>{
  const {errors}=await workspaceFixture(page),actions=[];
  await page.setViewportSize({width:1280,height:800});
  await page.route('**/api/sessions/*/terminal?*',route=>{
    const req=route.request();
    if(req.method()==='POST')actions.push(req.postDataJSON().action);
    return route.fulfill({json:{mode:'pty',cwd:'/dev/project',shell:'bash',running:true,cursor:1,output:'terminal fixture'}});
  });
  await page.evaluate(()=>{window.WebSocket=class{constructor(){throw Error('fixture');}};});
  const rail=page.locator('#chat .ca-rail'),trigger=page.locator('#chat .wb-workspace-entry');
  await trigger.click();await rail.locator('[data-workspace-tool=terminal]').click();
  await expect(rail.locator('.wb-terminal .wb-status')).toContainText('连续会话');
  await page.screenshot({path:info.outputPath('terminal.png')});
  await trigger.click();await page.locator('#ca-settings').click();await back(page);
  await trigger.click();await expect(rail.locator('.wb-terminal')).toBeVisible();
  await page.locator('#sessions .project-session').first().click();await expect(rail).toBeHidden();
  await page.locator('#sessions .project-session').nth(1).click();await expect(rail.locator('.wb-terminal')).toBeVisible();
  const close=rail.locator('.ca-close-tab');
  page.once('dialog',d=>d.dismiss());await close.click();
  await expect(rail.locator('.wb-terminal')).toBeVisible();
  expect(actions.filter(a=>a!=='resize')).toEqual(['open']);
  page.once('dialog',d=>d.accept());await close.click();
  await expect.poll(()=>actions.filter(a=>a!=='resize')).toEqual(['open','close']);
  expect(errors).toEqual([]);
});
test('workspace order uses native projects, then directory, scoped by host and instance',async({page})=>{
  await start(page);
  const result=await page.evaluate(()=>{
    const rows=[
      {id:'a',projectId:'1',projectName:'common',cwd:'/p',recency:6},
      {id:'b',projectId:'1',projectName:'common',cwd:'/q',recency:2,bridgePinned:true},
      {id:'c',projectId:'2',projectName:'common',cwd:'/p',recency:7},
      {id:'d',projectKey:'local|unassigned',cwd:'/a/demo/',recency:1},
      {id:'e',cwd:'/b/demo',recency:4},{id:'f',cwd:'/a/demo',recency:5},
      {id:'g',host:'ssh',cwd:'/b/demo',recency:8},{id:'h',recency:3}
    ];
    const groups=AssistantSurface.workspaces(rows,'codex');
    return [groups.map(g=>g.rows.map(r=>r.id)),groups[1].name!==groups[2].name,groups[4].name,groups[0].key!==AssistantSurface.workspaces(rows,'codex:other')[0].key];
  });
  expect(result).toEqual([[['g'],['c'],['b','a'],['f','d'],['e'],['h']],true,'demo · local · /b/demo',true]);
  await page.setViewportSize({width:600,height:960});await page.locator('#ca-toggle').click();
  const group=page.locator('#sessions details').first();
  await group.locator('summary').click();await expect(group).not.toHaveAttribute('open','');
  const search=page.locator('#search');await search.fill('文档');
  await expect(group).toHaveAttribute('open','');await search.fill('');
  await expect(group).not.toHaveAttribute('open','');
});

test('plans remain readable after prose, with compact actions and editable approval',async({page},info)=>{
  await page.setViewportSize({width:360,height:640});
  const check=await start(page);
  await page.evaluate(()=>{
    const plan='## 分步实施\n\n1. 先确认目标\n2. 核对布局\n\n'+('长路径/'+ 'a'.repeat(84)+'\n\n').repeat(10);
    chatTimeline.apply({meta:chatTimeline.meta,sequence:2,epoch:'x',files:[],
      rows:[{role:'assistant',kind:'plan',order:4,key:'plan',text:plan,version:'1'},
            {role:'assistant',kind:'agentMessage',turnId:'done',turnStatus:'completed',phase:'final_answer',order:5,key:'answer',text:'请确认计划。',version:'1'}]});
    renderApprovals([{method:'item/plan/requestImplementation',supported:true,id:'p1',params:{planContent:plan}}]);
  });
  const plan=page.locator('#messages .ca-plan'),approval=page.locator('#approvals .plan-approval');
  await expect(plan.locator('h2')).toHaveText('分步实施');
  await expect(plan.locator('.message-body')).toBeVisible();
  await expect(approval.locator('.plan-content h2')).toHaveText('分步实施');
  expect(await approval.locator('.plan-content').evaluate(n=>n.clientHeight>100&&n.scrollHeight>n.clientHeight)).toBe(true);
  await approval.locator('textarea').fill('补充测试');
  await expect(approval.locator('.primary')).toContainText('修改意见');
  await expect(approval.locator('.secondary')).toBeDisabled();
  await approval.locator('.primary').scrollIntoViewIfNeeded();
  await expect(approval.locator('.primary')).toBeInViewport({ratio:1});
  expect(await approval.evaluate(n=>n.scrollWidth-n.clientWidth)).toBeLessThanOrEqual(1);
  await expect(plan.locator('.message-copy')).toBeHidden();
  const icon=await page.locator('#messages [data-key=answer] .message-copy').evaluate(n=>[parseFloat(getComputedStyle(n,'::before').width),n.clientHeight]);
  expect(icon[0]).toBeLessThanOrEqual(17);expect(icon[1]).toBeGreaterThanOrEqual(40);
  await page.screenshot({path:info.outputPath('plan.png')});check();
});

test('compact tool menu folds on selection and restores on double tap or keyboard without losing drafts',async({page},info)=>{
  await page.setViewportSize({width:960,height:600});
  const {errors,writes}=await workspaceFixture(page);
  await expect(page.locator('#sidebar')).toBeVisible();
  await page.locator('#ca-settings').click();await page.locator('#appearance-language').selectOption('en');await back(page);
  const rail=page.locator('#chat .ca-rail'),tools=rail.locator('.ca-rail-tools'),toggle=rail.locator('.ca-rail-toggle');
  await page.locator('#chat .wb-workspace-entry').click();
  await rail.locator('[data-workspace-tool=sideChat]').click();await expect(tools).toBeHidden();
  await rail.locator('.ca-rail-head strong').dblclick();await expect(tools).toBeVisible();
  await toggle.press('Enter');await expect(tools).toBeHidden();
  await rail.locator('.ca-rail-head strong').evaluate(n=>{
    for(let i=0;i<2;i++)for(const type of ['pointerdown','pointerup'])n.dispatchEvent(new PointerEvent(type,{bubbles:true,isPrimary:true,pointerType:'touch',pointerId:i}));
  });
  await expect(tools).toBeVisible();
  await rail.locator('[data-workspace-tool=sideChat]').click();await rail.getByText('独立诊断').click();
  const input=rail.locator('.sc-composer textarea');await input.fill('keyboard draft');
  await page.evaluate(()=>document.documentElement.style.setProperty('font-size','24px','important'));
  for(const [width,height] of [[600,960],[960,340],[360,380],[1077,673]]){
    await page.setViewportSize({width,height});
    await expect(input).toHaveValue('keyboard draft');
    for(const selector of ['.sc-requests .primary','.sc-send']){
      const control=rail.locator(selector).first();
      await control.evaluate(n=>n.scrollIntoView({block:'center',behavior:'instant'}));
      await expect(control).toBeInViewport({ratio:1});
      expect(await control.evaluate(node=>{
        const {left,right,top,bottom}=node.getBoundingClientRect();
        return [top+2,bottom-2].every(y=>node.contains(document.elementFromPoint((left+right)/2,y)));
      })).toBeTruthy();
    }
    expect(await rail.evaluate(n=>n.scrollWidth-n.clientWidth)).toBeLessThanOrEqual(1);
    expect(await rail.locator('.sc-tools button:visible').evaluateAll(nodes=>nodes.every(n=>n.scrollWidth<=n.clientWidth+1&&n.scrollHeight<=n.clientHeight+1))).toBeTruthy();
    if(width===960)await page.screenshot({path:info.outputPath('keyboard.png')});
  }
  expect(errors).toEqual([]);expect(writes).toEqual([]);
});

test('a catalog error is not expiration and an unknown side send stays pending across hide',async({page})=>{
  const {errors,writes,child}=await workspaceFixture(page);
  await page.setViewportSize({width:673,height:1077});
  const rail=page.locator('#chat .ca-rail'),trigger=page.locator('#chat .wb-workspace-entry');
  await trigger.click();await rail.locator('[data-workspace-tool=sideChat]').click();await rail.getByText('独立诊断').click();
  await page.route('**/api/sessions/*/catalog?*',route=>route.fulfill({status:404,json:{error:'missing catalog'}}));
  await rail.locator('.sc-model').click();await expect(rail.locator('.sc-composer .error')).not.toBeEmpty();
  const input=rail.locator('.sc-composer textarea');await input.fill('uncertain');
  let release;
  const gate=new Promise(resolve=>release=resolve);
  await page.route('**/api/sessions/'+child+'/send?*',async route=>{
    writes.push(route.request().postDataJSON());await gate;
    await route.fulfill({json:{status:'unknown'}});
  });
  await rail.locator('.sc-send').click();await expect.poll(()=>writes.length).toBe(1);
  await back(page);release();await expect(rail).toBeHidden();
  await trigger.click();await expect(input).toHaveValue('uncertain');
  await expect(rail.locator('.sc-composer .error')).toContainText('消息可能已送达');
  expect(writes).toHaveLength(1);expect(errors).toEqual([]);
});

test('temporary side chat only ends on explicit confirmation',async({page})=>{
  const {child,errors,writes}=await workspaceFixture(page);
  await page.setViewportSize({width:673,height:1077});
  const rail=page.locator('#chat .ca-rail'),side=rail.locator('[data-workspace-tool=sideChat]');
  await page.locator('#chat .wb-workspace-entry').click();await side.click();
  await rail.getByText('独立诊断').click();await rail.locator('.sc-composer textarea').fill('temp');
  await side.click();const end=rail.locator('.wb-side-chat-row button').last();
  page.once('dialog',dialog=>dialog.dismiss());await end.click();expect(writes).toEqual([]);
  await rail.getByText('独立诊断',{exact:true}).last().click();await expect(rail.locator('.sc-composer textarea')).toHaveValue('temp');
  await side.click();page.once('dialog',dialog=>dialog.accept());await end.click();
  await expect.poll(()=>writes.length).toBe(1);expect(writes[0]).toEqual({action:'close',id:child});
  await expect(rail.locator('.sc-composer')).toHaveCount(0);expect(errors).toEqual([]);
});

test('A15 A16 live phases and final answer actions are scoped to each conversation',async({page},info)=>{
  await page.setViewportSize({width:1077,height:673});
  const {errors,writes}=await workspaceFixture(page);
  await page.locator('#chat .wb-workspace-entry').click();
  const rail=page.locator('#chat .ca-rail');
  await rail.locator('[data-workspace-tool=sideChat]').click();
  await rail.getByText('独立诊断').click();
  await expect(rail.locator('.sc-messages')).toContainText('侧聊测试 24');
  const main=page.locator('#messages'),side=rail.locator('.sc-messages');
  const status=root=>root.locator('.ca-task-status:visible');
  const actions=root=>root.locator('.message.assistant :is(.message-copy,.message-quote):visible');
  await expect(status(side)).toHaveText('等待你的确认');
  await page.evaluate(()=>{
    const left=chatTimeline;
    const tab=workbench.current.files.find(t=>t.body.querySelector('.sc-messages'));
    const right=Object.values(tab).find(value=>value?.timeline?.container===tab.body.querySelector('.sc-messages'))?.timeline;
    if(!right)throw Error('missing child timeline');
    window.paintPhase=(which,phase,flags={})=>{
      const reader=which==='main'?left:right;
      const rows=[['user','开始'],['assistant','检查中。还需要运行测试。','commentary'],['activity','echo ok','','commandExecution'],
        ['reasoning','已读取结果','','reasoning'],['assistant','第一段。','final_answer'],['assistant','第二段。\n\n```js\n42\n```','final_answer'],['assistant','第三段。','final_answer']];
      const completed=phase===7,stopped=phase===8,turnStatus=completed?'completed':stopped?'interrupted':'inProgress';
      const data=rows.slice(0,Math.min(7,phase+1)).map(([role,text,part,kind],i)=>({
        role,text,phase:part,kind:kind||role,key:'turn-'+i,turnId:'native',turnStatus,version:'v1',order:i,
        status:i===phase?'inProgress':'completed'
      }));
      const meta={...reader.meta,liveActivity:undefined,draftAccountIdentity:reader.meta.draftAccountIdentity||'fixture',connected:true,requests:[],status:completed||stopped?'idle':'active',turnStatus,...flags};
      reader.apply({rows:data,epoch:reader.epoch,files:[],meta,sequence:reader.sequence+1,hasMore:false},phase===0);
    };
    Object.defineProperty(navigator,'clipboard',{configurable:true,value:{writeText:async value=>{window.copied=value;}}});
  });
  const paint=(where,phase,flags)=>page.evaluate(args=>window.paintPhase(...args),[where,phase,flags]);
  for(const [which,root] of [['main',main],['side',side]]){
    await paint(which,0);await expect(status(root)).toHaveText('思考中');
    if(which==='main')await expect(status(side)).toHaveText('等待你的确认');
    await paint(which,1);await expect(status(root)).toHaveCount(0);await expect(actions(root)).toHaveCount(0);
    await paint(which,2);await expect(status(root)).toHaveText('正在执行工具');
    await paint(which,3);await expect(status(root)).toHaveText('思考中');
    await root.locator('.chat-process-group-toggle:visible').last().click();
    await expect(status(root)).toHaveText('思考中');
    for(const phase of [4,5,6]){
      await paint(which,phase);await expect(status(root)).toHaveCount(0);await expect(actions(root)).toHaveCount(0);
    }
    const streamed=await page.evaluate(which=>{
      const tab=workbench.current.files.find(t=>t.body.querySelector('.sc-messages'));
      const reader=which==='main'?chatTimeline:Object.values(tab).find(v=>v?.timeline?.container===tab.body.querySelector('.sc-messages')).timeline;
      const row=key=>reader.nodes.get(key).node;
      const prior=row('turn-4'),tail=row('turn-6'),group=reader.container.querySelector('.chat-process-group-toggle');
      const observer=new MutationObserver(()=>{});
      observer.observe(prior,{childList:true,subtree:true,attributes:true});
      const update=(version,text,phase)=>{
        const next={...reader.rows.get('turn-6').row,text,version};
        const meta={...reader.meta,liveActivity:{turnId:'native',phase}};
        reader.apply({rows:[next],epoch:reader.epoch,files:[],meta,sequence:reader.sequence+1,hasMore:false});
      };
      update('v2','第三段正在写','output');
      const sameNode=tail===row('turn-6')&&tail.textContent.includes('第三段正在写');
      update('v3','第三段即将结束','thinking');
      const thinking=reader.container.querySelector('.ca-task-status')?.textContent;
      update('v4','第三段。','output');
      const changes=observer.takeRecords().length;observer.disconnect();
      const current=reader.rows.get('turn-6').row;
      return {changes,sameNode,thinking,completedText:tail.__answerSource(),version:tail.__chatMessage.version,
        unchanged:prior===row('turn-4')&&tail===row('turn-6')&&group===reader.container.querySelector('.chat-process-group-toggle')&&
          current===tail.__chatMessage};
    },which);
    expect(streamed).toEqual({changes:0,sameNode:true,thinking:'思考中',completedText:'第三段。',version:'v4',unchanged:true});
    await expect(status(root)).toHaveCount(0);await expect(actions(root)).toHaveCount(0);
    await paint(which,7);
    await expect(root.locator('.message.assistant .message-copy:visible')).toHaveCount(1);
    await expect(root.locator('[data-key=turn-6] .message-copy')).toBeVisible();
    await root.locator('[data-key=turn-6] .message-copy').click();
    await expect.poll(()=>page.evaluate(()=>window.copied)).toBe('第一段。\n\n第二段。\n\n```js\n42\n```\n\n第三段。');
    await expect(root.locator('.code-copy:visible')).toHaveCount(1);
    await page.screenshot({path:info.outputPath(which+'-answer.png')});
    const composer=which==='main'?page.locator('#composer'):rail.locator('.sc-composer');
    const quote=root.locator('[data-key=turn-6] .message-quote');
    await expect(quote).toBeVisible();
    await quote.click();
    await expect(composer.locator('.composer-quote-full')).toHaveText('第一段。\n\n第二段。\n\n```js\n42\n```\n\n第三段。');
    await composer.locator('.composer-quote button').click();
    await root.locator('[data-key=turn-4] .message-body p').first().evaluate(node=>{
      const range=document.createRange();range.setStart(node.firstChild,1);range.setEnd(node.firstChild,3);
      const selection=getSelection();selection.removeAllRanges();selection.addRange(range);
    });
    await composer.locator('.composer-quote-selection').click();
    await expect(composer.locator('.composer-quote-full')).toHaveText('一段');
    await composer.locator('.composer-quote button').click();
    await page.setViewportSize({width:673,height:1077});
    await page.setViewportSize({width:1077,height:673});
    await expect(root.locator('.message.assistant .message-copy:visible')).toHaveCount(1);
    await paint(which,0);await paint(which,3);await expect(status(root)).toHaveText('思考中');
    await page.evaluate(()=>window.dispatchEvent(new Event('bridge-private-paused')));
    await expect(status(root)).toHaveCount(0);
    await root.locator('.chat-process-group-toggle:visible').last().click();
    await expect(status(root)).toHaveCount(0);
    await paint(which,0);await paint(which,3,{connected:false});await expect(status(root)).toHaveCount(0);
    await paint(which,8);await expect(status(root)).toHaveCount(0);await expect(actions(root)).toHaveCount(0);
  }
  expect(errors).toEqual([]);expect(writes).toEqual([]);
});


test('A06 local transport lock stops keyboard, approval and stop commands without changing the side draft',async({page})=>{
  const {errors,writes}=await workspaceFixture(page);
  await page.setViewportSize({width:1077,height:673});
  await page.locator('#chat .wb-workspace-entry').click();
  const rail=page.locator('#chat .ca-rail');
  await rail.locator('[data-workspace-tool=sideChat]').click();
  await rail.getByText('独立诊断').click();
  const input=rail.locator('.sc-composer textarea');
  await input.fill('保存草稿');
  await page.evaluate(()=>{window.CodeAssistantNative.canWrite=()=>false;});
  await input.press('Control+Enter');
  await expect(rail.locator('.sc-composer .error')).toContainText('连接已中断');
  await rail.locator('.sc-requests .primary').first().click();
  await rail.locator('.sc-stop').click();
  await expect(input).toHaveValue('保存草稿');
  expect(writes).toEqual([]);expect(errors).toEqual([]);
});

test('A02 blank startup on a fresh launch mirrors only the verified current owner',async({page})=>{
  await page.setViewportSize({width:673,height:1077});
  const check=await start(page);
  await page.evaluate(()=>{
    window.startupWrites=[];
    const cache=window.BridgeChatSyncCache;
    cache.owner={identity:'fixture',gatewayId:'fixture'};
    cache.nativeReady=Promise.resolve({recordPages:1});
    window.CodexBridgeNativeOffline={request:async event=>{
      if(event.type==='startupMode')window.startupWrites.push([event.mode,event.explicit,localStorage.getItem('ca-start')]);
      return {mode:event.mode};
    }};
  });
  await page.locator('#ca-toggle').click();await page.locator('#ca-settings').click();
  const mode=page.locator('#ca-preferences .ca-choice select').filter({has:page.locator('option[value=empty]')});
  await mode.selectOption('empty');
  await expect.poll(()=>page.evaluate(()=>window.startupWrites)).toEqual([['empty',true,'empty']]);
  // A reload with the previous #thread~host is an explicit deep link.
  // Launch the saved computer root, exactly as the native shell does.
  await page.goto('/?case=session-menu');await expect(page.locator('#app')).toBeVisible();
  await expect(page.locator('#sessions .project-session').first()).toBeAttached();
  await expect(page.locator('#chat')).toBeHidden();
  check();
});

test('A02 A03 only one automatically opened recent root can suggest an archive candidate',async({page})=>{
  await page.addInitScript(()=>localStorage.setItem('ca-start','recent'));
  const check=await start(page,false,()=>page.evaluate(()=>{
    if(window.initialHints)return;
    const cache=window.BridgeChatSyncCache;
    window.initialHints=[];
    cache.owner={gatewayId:'fixture',identity:'fixture'};
    cache.supported=()=>false;
    cache.nativeReady=Promise.resolve({recordPages:1});
    window.CodexBridgeNativeOffline={request:async event=>{
      if(event.type==='startupMode'||event.type==='startupCandidate')window.initialHints.push([event.type,event.mode||event.client,event.sessionId||'']);
      return {mode:event.mode};
    }};
  }));
  await expect.poll(()=>page.evaluate(()=>window.initialHints)).toEqual([
    ['startupMode','recent',JSON.stringify(['codex','local',sid])],['startupCandidate','codex',JSON.stringify(['codex','local',sid])]
  ]);
  await page.evaluate(()=>window.assistantUI.ready('codex',[{id:'other',host:'local',recency:999}]));
  expect(await page.evaluate(()=>window.initialHints.length)).toBe(2);
  check();
});

test('native directory is offered only after a verified binding and opens full settings without replacing the draft',async({page})=>{
  await page.setViewportSize({width:673,height:1077});
  const check=await start(page);
  await page.locator('#message').fill('保留工作台草稿');
  await page.locator('#ca-toggle').click();await page.locator('.ca-host').click();
  await expect(page.getByText('浏览在线会话',{exact:true})).toHaveCount(0);
  expect(await page.evaluate(()=>window.assistantUI.showSettings())).toBe(false);
  await back(page);
  await page.evaluate(()=>{
    const original=window.CodeAssistantNative.call;
    window.CodeAssistantNative.call=(op,id)=>op==='state'?{...original(op,id),directory:true}:op==='directory'?!!window.calls.push([op,id]):original(op,id);
  });
  await page.locator('.ca-host').click();
  await page.getByText('浏览在线会话',{exact:true}).click();
  expect(await page.evaluate(()=>window.calls)).toEqual([['directory','']]);
  expect(await page.evaluate(()=>window.assistantUI.showSettings())).toBe(true);
  await expect(page.locator('#ca-preferences')).toBeVisible();
  await back(page);await expect(page.locator('#message')).toHaveValue('保留工作台草稿');check();
});

test('native create handoff rejects a foreign entry, preserves the draft and only opens the original form',async({page})=>{
  const check=await start(page),writes=[];
  page.on('request',r=>{if(r.method()!=='GET'&&/\/api\/(sessions|projects)/.test(r.url()))writes.push(r.url());});
  await page.locator('#message').fill('原对话草稿');
  expect(await page.evaluate(()=>window.assistantUI.showCreate('codex','other'))).toBe(false);
  expect(await page.evaluate(()=>window.assistantUI.showCreate('codex:'+'0'.repeat(32),'codex:'+'0'.repeat(32)))).toBe(false);
  await expect(page.locator('#new-chat-dialog')).toBeHidden();
  expect(await page.evaluate(()=>window.assistantUI.showCreate('codex','local'))).toBe(true);
  await expect(page.locator('#new-chat-dialog')).toBeVisible();
  expect(await page.evaluate(()=>window.assistantUI.showCreate('codex','local'))).toBe(false);
  await back(page);await expect(page.locator('#message')).toHaveValue('原对话草稿');
  expect(writes).toEqual([]);check();
});

test('native directory reads hidden app choices without changing the selected application',async({page})=>{
  const check=await start(page);
  const hidden=await page.evaluate(()=>{
    localStorage.setItem('navigation:switch:codex','false');
    return JSON.parse(window.assistantUI.hiddenApplications());
  });
  expect(hidden).toContain('codex');
  expect(await page.evaluate(()=>window.assistantUI.showCreate('codex','local'))).toBe(false);
  await expect(page.locator('#new-chat-dialog')).toBeHidden();check();
});

test('A03 A13 native app icons change only the top level preference and never activate a client',async({page})=>{
  const writes=[];
  page.on('request',request=>{if(request.method()!=='GET'&&request.url().includes('/api/clients'))writes.push(request.method());});
  const check=await start(page);
  await page.locator('#message').fill('保持草稿');
  const audit=await page.evaluate(()=>{
    const ui=window.assistantUI,cache=window.BridgeChatSyncCache,g='c'.repeat(32),i='a'.repeat(64);
    cache.owner={gatewayId:g,identity:i};window.CodexBridgeNativeOffline={};
    const read=()=>JSON.parse(ui.applicationIcons(g,i)).find(row=>row.id==='codex');
    const prior=read(),active=localStorage.getItem('bridge-client');
    const write=(id,name,expected,visible)=>ui.changeApplicationIcon(g,i,id,name,expected,visible);
    const results=[ui.applicationIcons('other',i),write('wsl:'+'c'.repeat(32),prior.name,true,false),
      write('codex','old',true,false),write('codex',prior.name,false,true),write('codex',prior.name,true,false),
      read().visible,document.getElementById('appearance-switch-codex').checked,
      JSON.parse(ui.hiddenApplications()).includes('codex'),write('codex',prior.name,true,false),
      write('codex',prior.name,false,true),read().visible,active===localStorage.getItem('bridge-client')];
    cache.owner={gatewayId:g,identity:'new'};
    return [...results,write('codex',prior.name,true,false),ui.applicationIcons(g,i)];
  });
  expect(audit).toEqual([null,false,false,false,true,false,false,true,false,true,true,true,false,null]);
  await expect(page.locator('#message')).toHaveValue('保持草稿');expect(writes).toEqual([]);check();
});

async function startNativeEditor(page,meta={}){
  const gateway='d'.repeat(64),account='c'.repeat(64),sessionSync={version:1,gatewayId:'a'.repeat(32),identity:'b'.repeat(64)};
  const id=JSON.stringify(['codex','local',sid]),handle='6936cff1-c987-468b-9424-6e2029bb5234';
  await page.route('**/api/auth',async route=>{
    const auth=await (await route.fetch()).json();
    await route.fulfill({json:{...auth,draftIdentity:gateway,sessionSync}});
  });
  await page.addInitScript(()=>{
    const rows=window.testComposerRows=new Map();
    window.CodexBridgeNativeOffline={async request({type,sessionId,revision,value}){
      if(window.performanceFixture&&sessionId===performanceFixture.id&&!rows.has(sessionId)){
        rows.set(sessionId,{revision:1,value:{account:'c'.repeat(64),gateway:'d'.repeat(64),canSend:true,
          draft:{text:'保持原草稿',workMode:'default',skills:[],quotes:[]},outbox:[]}});
      }
      const row=rows.get(sessionId)||{revision:0,value:null};
      if(type==='composerRead')return structuredClone(row);
      if(type==='composerWrite'){
        if(revision!==row.revision)return {...structuredClone(row),applied:false};
        const next={revision:revision+1,value:structuredClone(value)};
        rows.set(sessionId,next);return {...structuredClone(next),applied:true};
      }
      if(type==='composerPending')return {sessions:[]};
      return {};
    }};
  });
  const check=await start(page,false,null,{draftAccountIdentity:account,access:{source:'desktop',canSend:true},...meta});
  const input=page.locator('#message');
  return {input,check,account,gateway,id,handle,sid};
}
test('原生编辑交接冻结真实表单，拒绝其他实例，恢复正文与选区后才允许继续输入',async({page})=>{
  const {input,check,account,gateway,id,handle}=await startNativeEditor(page);
  await input.fill('原工作台正文');
  await expect.poll(()=>page.evaluate(id=>testComposerRows.get(id)?.value?.draft?.text,id)).toBe('原工作台正文');
  expect(await page.evaluate(({sid,handle,account,gateway})=>{
    const input=document.querySelector('#message');
    input.setSelectionRange(1,3);
    const take=host=>assistantUI.takeEditor(handle,'codex',host,sid,account,gateway);
    return [take('ssh-remote'),take('local'),input.form.inert,take('local')];
  },{sid,handle,account,gateway})).toEqual([false,true,true,false]);
  await expect.poll(()=>page.evaluate(key=>BridgeOfflineComposer.editorRevision(key),handle)).toBeGreaterThan(0);
  expect(await page.evaluate(({id,handle})=>{
    const input=document.querySelector('#message'),row=testComposerRows.get(id);
    input.form.requestSubmit();
    const draft=row.value.draft,selection=[draft.selectionStart,draft.selectionEnd];
    row.value.draft={...draft,text:'鸿蒙新草稿',selectionStart:2,selectionEnd:4};row.revision++;
    return [...selection,BridgeOfflineComposer.returnEditor(handle),input.form.inert];
  },{id,handle})).toEqual([1,3,true,true]);
  await expect.poll(()=>page.evaluate(key=>BridgeOfflineComposer.editorRevision(key),handle)).toBe(0);
  await expect(input).toHaveValue('鸿蒙新草稿');
  expect(await input.evaluate(el=>[el.form.inert,el.selectionStart,el.selectionEnd])).toEqual([false,2,4]);
  await input.fill('继续在网页修改');
  await expect.poll(()=>page.evaluate(id=>testComposerRows.get(id)?.value?.draft?.text,id)).toBe('继续在网页修改');
  check();
});

for(const mode of ['send','queue','steer','stale','unknown']){
  test('原生交回后仅按原目标和本次意图提交 '+mode,async({page})=>{
    const active=['queue','steer','stale'].includes(mode),calls=[],errors=[];
    page.on('pageerror',err=>errors.push(err.message));
    const key=await startNativeEditor(page,active?{status:'active',liveActivity:{turnId:'t',phase:'thinking'},capabilities:{steer:true,queue:true}}:{});
    const {input,id,handle}=key;
    await input.fill('交接前');
    await expect.poll(()=>page.evaluate(id=>testComposerRows.get(id)?.value?.draft?.text,id)).toBe('交接前');
    let finish;
    const waiting=new Promise(resolve=>{finish=resolve;});
    await page.route('**/api/sessions/*/send?*',async route=>{
      calls.push([new URL(route.request().url()).pathname,route.request().postDataJSON()]);
      await waiting;
      await route.fulfill({json:{status:mode==='unknown'?'unknown':mode==='queue'?'queued':'accepted'}});
    });
    const {input:_,check:__,...data}=key;
    expect(await page.evaluate(({handle,sid,account,gateway})=>{
      return [assistantUI.canEditSession('codex','local',sid),assistantUI.canEditSession('codex','remote',sid),
        assistantUI.takeEditor(handle,'codex','local',sid,account,gateway)];
    },data)).toEqual([true,false,true]);
    await expect.poll(()=>page.evaluate(key=>BridgeOfflineComposer.editorRevision(key),handle)).toBeGreaterThan(0);
    await page.evaluate(({id,handle,mode,active})=>{
      const row=testComposerRows.get(id);
      row.value.draft={...row.value.draft,text:'只发送 A',selectionStart:5,selectionEnd:5};row.revision++;
      const submit=()=>BridgeOfflineComposer.returnEditor(handle,mode==='stale'?'steer':mode==='unknown'?'send':mode,
        mode==='stale'?'previous':active?'t':'',row.revision);
      submit();submit();
    },{id,handle,mode,active});
    await expect.poll(()=>page.evaluate(k=>BridgeOfflineComposer.editorRevision(k),handle)).toBe(0);
    expect(await page.evaluate(k=>BridgeOfflineComposer.editorSubmitted(k),handle)).toBe(mode!=='stale');
    if(mode==='stale'){
      await expect(input).toHaveValue('只发送 A');expect(calls).toEqual([]);return;
    }
    await expect.poll(()=>calls.length).toBe(1);
    expect(calls[0][0]).toBe('/api/sessions/'+sid+'/send');
    expect(calls[0][1]).toMatchObject({mode:mode==='unknown'?'send':mode,text:'只发送 A'});
    expect(calls[0][1].id).toBeTruthy();
    await input.fill('较新的 B');finish();
    await expect.poll(()=>page.evaluate(id=>testComposerRows.get(id)?.value?.draft?.text,id)).toBe('较新的 B');
    await page.evaluate(k=>BridgeOfflineComposer.returnEditor(k,'send','',1),handle);
    await expect(page.locator('#send')).toBeEnabled();
    await expect(input).toHaveValue('较新的 B');
    if(mode==='unknown'){
      expect(await page.evaluate(({sid,account,gateway})=>assistantUI.takeEditor('11111111-1111-4111-9111-111111111111','codex','local',sid,account,gateway),data)).toBe(false);
    }
    expect(errors).toEqual([]);expect(calls.length).toBe(1);
  });
}

test('原生停止只提交一次，拒绝旧轮次和旧账号，响应丢失时不重试',async({page})=>{
 const {gateway,account}=await startNativeEditor(page,{status:'active',liveActivity:{phase:'thinking',turnId:'current'},
    access:{source:'desktop',canSend:true,canInterrupt:true}});
 const writes=[],version='a'.repeat(24);
 await page.route('**/api/sessions/*/interrupt-turn?*',async route=>{
   const request=route.request();
   writes.push([new URL(request.url()).pathname,request.postDataJSON(),request.headers()['x-csrf-token']]);
   return route.fulfill({status:500,json:{error:'response lost'}});
 });
 expect(await page.evaluate(({sid,account,gateway,version})=>{
   CodeAssistantNative.canWrite=()=>true;
   const stop=(a,turn)=>assistantUI.stopTurn('local',sid,gateway,a,turn,version);
   return [stop('other','current'),stop(account,'previous'),stop(account,'current'),stop(account,'current')];
 },{sid,account,gateway,version})).toEqual([false,false,true,false]);
 await expect.poll(()=>page.evaluate(v=>assistantUI.controlStatus(v),version)).toBe(-1);
 expect(await page.evaluate(({sid,account,gateway,version})=>assistantUI.stopTurn('local',sid,gateway,account,'current',version),
   {sid,account,gateway,version})).toBe(false);
 expect(writes).toEqual([['/api/sessions/'+sid+'/interrupt-turn',{account,turnId:'current',version},'synthetic']]);
});

for(const lost of [false,true]){
  test('原生审批锁定原卡片，保留主聊草稿，拒绝重复与越界提交 '+(lost?'响应丢失':'正常回应'),async({page})=>{
    const request={id:7,supported:true,method:'item/commandExecution/requestApproval',params:{command:'example'}};
    const {gateway,account,input}=await startNativeEditor(page,{status:'active',requests:[request],access:{source:'desktop',canSend:true,canApprove:true}});
    const writes=[],version='a'.repeat(24);
    await input.fill('保留主聊草稿');
    await page.route('**/api/sessions/*/reply-request?*',async route=>{
      const req=route.request();
      writes.push([new URL(req.url()).pathname,req.postDataJSON(),req.headers()['x-csrf-token']]);
      await route.fulfill({status:lost?500:200,json:lost?{error:'lost'}:{status:'submitted',version}});
    });
    await expect(page.locator('#approvals .approval')).toHaveCount(1);
    expect(await page.evaluate(({sid,account,gateway,version})=>{
      CodeAssistantNative.canWrite=()=>true;
      const reply=(a,id)=>assistantUI.replyRequest('local',sid,gateway,a,id,version,{decision:'decline'});
      return [reply('wrong','7'),reply(account,'other'),reply(account,'7'),reply(account,'7')];
    },{sid,account,gateway,version})).toEqual([false,false,true,false]);
    await expect.poll(()=>page.evaluate(v=>assistantUI.controlStatus(v),version)).toBe(lost?-1:1);
    await expect(page.locator('#approvals')).toContainText(lost?'结果待确认':'等待桌面确认');
    await expect(input).toHaveValue('保留主聊草稿');
    expect(writes).toEqual([['/api/sessions/'+sid+'/reply-request',{requestId:'7',version,account,response:{decision:'decline'}},'synthetic']]);
  });
}

test('原生回答保留多选、换行与引号，旧表单不能重复提交',async({page})=>{
  const request={id:8,supported:true,method:'item/tool/requestUserInput',params:{questions:[
    {id:'layout',question:'选择布局',multiSelect:true,options:[{label:'横屏'},{label:'竖屏'}]}]}};
  const {gateway,account}=await startNativeEditor(page,{status:'active',requests:[request],access:{source:'desktop',canSend:true,canApprove:true}});
  const writes=[],version='b'.repeat(24),response={answers:{layout:['横屏','竖屏','"分屏"\n🧭']}};
  await page.route('**/api/sessions/*/reply-request?*',async route=>{
    writes.push(route.request().postDataJSON());await route.fulfill({json:{status:'submitted',version}});
  });
  await expect(page.locator('#approvals form')).toHaveCount(1);
  expect(await page.evaluate(({sid,gateway,account,version,response})=>{
    CodeAssistantNative.canWrite=()=>true;
    return assistantUI.replyRequest('local',sid,gateway,account,'8',version,response);
  },{sid,gateway,account,version,response})).toBe(true);
  await expect(page.locator('#approvals [role=status]')).toContainText('等待桌面确认');
  await expect(page.locator('#approvals :is(input,button,textarea,select):enabled')).toHaveCount(0);
  await page.locator('#approvals form').evaluate(form=>form.requestSubmit());
  expect(writes).toEqual([{requestId:'8',version,account,response}]);
});

for(const action of ['revise','implement','skip']){
  test('原生计划和异步请求交接只影响本次表单 '+action,async({page})=>{
    const asyncQuestion=action==='skip';
    const request={id:'r',supported:true,method:asyncQuestion?'bridge/requestUserInputAsync':'item/plan/requestImplementation',
      params:asyncQuestion?{questions:[{id:'1',question:'第一项'},{id:'2',question:'第二项'}]}:{planContent:'# 计划\n\n原文'}};
    const {gateway,account,input}=await startNativeEditor(page,{status:'idle',requests:[request],access:{source:'desktop',canSend:true,canApprove:true,canUseModes:true}});
    const version='d'.repeat(24),writes=[],response=asyncQuestion?{action,questionId:'1'}:action==='revise'?{action,text:'修改\n这两处'}:{action};
    if(action!=='implement')await input.fill('其他草稿');
    await page.route('**/api/sessions/*/reply-request?*',async route=>{
      writes.push(route.request().postDataJSON());
      await route.fulfill({json:{status:action==='revise'?'unknown':'submitted',version}});
    });
    await expect(page.locator('#approvals .approval')).toHaveCount(1);
    expect(await page.evaluate(({sid,gateway,account,version,response})=>{
      CodeAssistantNative.canWrite=()=>true;
      return assistantUI.replyRequest('local',sid,gateway,account,'r',version,response);
    },{sid,gateway,account,version,response})).toBe(true);
    await expect.poll(()=>page.evaluate(v=>assistantUI.controlStatus(v),version)).toBe(action==='revise'?-1:1);
    await expect(page.locator('#approvals [role=status]')).toContainText(asyncQuestion?'已在远程跳过':action==='revise'?'结果待确认':'等待桌面确认');
    await expect(page.locator('#approvals :is(input,button,textarea,select):enabled')).toHaveCount(0);
    if(action!=='implement')await expect(input).toHaveValue('其他草稿');
    expect(writes).toEqual([{requestId:'r',version,account,response}]);
  });
}

for(const revoked of [false,true]){
  test('原生技能与计划模式按原表单交接，撤权后仍保留选择 '+(revoked?'撤权':'正常'),async({page})=>{
    const {input,id,handle,account,gateway}=await startNativeEditor(page,{access:{source:'desktop',canSend:true,canUseModes:true,canSelectSkills:true}});
    const skill='a'.repeat(64),writes=[];
    await page.route('**/api/sessions/*/send?*',route=>{
      writes.push(route.request().postDataJSON());return route.fulfill({json:{status:'accepted'}});
    });
    await input.fill('原草稿');
    await expect.poll(()=>page.evaluate(id=>testComposerRows.get(id)?.value?.draft?.text,id)).toBe('原草稿');
    expect(await page.evaluate(({handle,sid,account,gateway})=>assistantUI.takeEditor(handle,'codex','local',sid,account,gateway),
      {handle,sid,account,gateway})).toBe(true);
    await expect.poll(()=>page.evaluate(handle=>BridgeOfflineComposer.editorRevision(handle),handle)).toBeGreaterThan(0);
    await page.evaluate(({handle,id,skill,revoked})=>{
      const row=testComposerRows.get(id);row.revision++;
      row.value.draft={...row.value.draft,skills:[skill],workMode:'plan',text:'带技能的计划'};
      if(revoked)state.access.canSelectSkills=false;
      BridgeOfflineComposer.returnEditor(handle,'send','',row.revision);
    },{handle,id,skill,revoked});
    await expect.poll(()=>page.evaluate(handle=>BridgeOfflineComposer.editorRevision(handle),handle)).toBe(0);
    expect(await page.evaluate(handle=>BridgeOfflineComposer.editorSubmitted(handle),handle)).toBe(!revoked);
    if(revoked){await expect(input).toHaveValue('带技能的计划');await expect(page.locator('#skill-pills button')).toHaveCount(1);expect(writes).toEqual([]);}
    else{await expect.poll(()=>writes.length).toBe(1);expect(writes[0]).toMatchObject({skills:[skill],text:'带技能的计划',workMode:'plan'});}
  });
}

for(const lost of [false,true]){
  test('原生模型设置只使用当前交接，保留草稿且不重发 '+(lost?'回执丢失':'正常'),async({page})=>{
    const {input,id,handle,account,gateway}=await startNativeEditor(page,{access:{source:'desktop',canSend:true,canChangeModel:true}});
    const version='b'.repeat(24),catalog='a'.repeat(24),model='供应商/模型',effort='high',posts=[];
    await page.route('**/api/sessions/*/model-choice?*',async route=>{
      const request=route.request();
      posts.push([new URL(request.url()).search,request.postDataJSON(),request.headers()['x-csrf-token']]);
      await route.fulfill(lost?{status:504,json:{}}:{json:{status:'applied',version}});
    });
    await input.fill('保留原始草稿');
    await expect.poll(()=>page.evaluate(id=>testComposerRows.get(id)?.value?.draft?.text,id)).toBe('保留原始草稿');
    const args={handle,sid,account,gateway,version,catalog,model,effort};
    expect(await page.evaluate(({handle,sid,account,gateway,version,catalog,model,effort})=>{
      CodeAssistantNative.canWrite=()=>true;
      return [assistantUI.changeModel(handle,'local',sid,gateway,account,version,catalog,model,effort),
        assistantUI.takeEditor(handle,'codex','local',sid,account,gateway)];
    },args)).toEqual([false,true]);
    await expect.poll(()=>page.evaluate(handle=>BridgeOfflineComposer.editorRevision(handle),handle)).toBeGreaterThan(0);
    expect(await page.evaluate(({handle,sid,account,gateway,version,catalog,model,effort})=>{
      const apply=(key=handle,host='local',a=account)=>assistantUI.changeModel(key,host,sid,gateway,a,version,catalog,model,effort);
      const statuses=[apply('another'),apply(handle,'other'),apply(handle,'local','a'.repeat(64))];
      state.access.canChangeModel=false;statuses.push(apply());state.access.canChangeModel=true;
      state.status='active';statuses.push(apply());state.status='idle';
      return [...statuses,apply(),apply()];
    },args)).toEqual([false,false,false,false,false,true,false]);
    await expect.poll(()=>page.evaluate(version=>assistantUI.controlStatus(version),version)).toBe(lost?-1:1);
    expect(await page.evaluate(({handle,sid,account,gateway,version,catalog,model,effort})=>{
      const retry=assistantUI.changeModel(handle,'local',sid,gateway,account,version,catalog,model,effort);
      BridgeOfflineComposer.returnEditor(handle);return retry;
    },args)).toBe(false);
    await expect.poll(()=>page.evaluate(handle=>BridgeOfflineComposer.editorRevision(handle),handle)).toBe(0);
    await expect(input).toHaveValue('保留原始草稿');
    expect(posts).toEqual([['?host=local&version='+version,{account,catalog,model,effort},'synthetic']]);
  });
}

test('原生交回的纯项目引用与已上传图片只向原会话提交一次',async({page})=>{
  const {input,id,handle,account,gateway}=await startNativeEditor(page);
  await input.fill('原草稿');
  await expect.poll(()=>page.evaluate(id=>testComposerRows.get(id)?.value?.draft?.text,id)).toBe('原草稿');
  const writes=[],reference={path:'src/设计 & #.md',absolutePath:'/workspace/src/设计 & #.md'};
  const upload='12345678-1234-4123-9123-123456789011';
  await page.route('**/api/sessions/*/send?*',route=>{
    writes.push(route.request().postDataJSON());return route.fulfill({json:{status:'accepted'}});
  });
  expect(await page.evaluate(({handle,sid,account,gateway})=>assistantUI.takeEditor(handle,'codex','local',sid,account,gateway),
    {handle,sid,account,gateway})).toBe(true);
  await expect.poll(()=>page.evaluate(handle=>BridgeOfflineComposer.editorRevision(handle),handle)).toBeGreaterThan(0);
  await page.evaluate(({handle,id,upload,reference})=>{
    const row=testComposerRows.get(id);row.revision++;
    row.value.draft={...row.value.draft,text:'',attachmentDrafts:[
      {id:upload,name:'照片.png',size:100,image:'image/png',status:'ready'},
      {id:'12345678-1234-4123-9123-123456789012',name:'设计 & #.md',size:4,kind:'file',reference,status:'ready'}]};
    BridgeOfflineComposer.returnEditor(handle,'send','',row.revision);
  },{handle,id,upload,reference});
  await expect.poll(()=>page.evaluate(handle=>BridgeOfflineComposer.editorRevision(handle),handle)).toBe(0);
  await expect.poll(()=>writes.length).toBe(1);
  expect(writes[0]).toMatchObject({text:'',attachments:[upload],references:[reference]});
  await expect(page.locator('#attachment-list .attachment-chip')).toHaveCount(0);
});

test('附件上传丢失回执不重发，手动重试保留编号和草稿',async({page})=>{
  const {input,check}=await startNativeEditor(page);
  const ids=[];
  await page.route('**/api/sessions/*/uploads?*',async route=>{
    const url=new URL(route.request().url()),id=url.searchParams.get('id');
    ids.push(id);
    if(ids.length===1)return route.abort('failed');
    await route.fulfill({json:{id,name:'样例.txt',size:5}});
  });
  await input.fill('保留正文');
  const picker=page.locator('#attachment-input');
  await picker.evaluate(el=>el.onclick());
  await picker.setInputFiles({name:'样例.txt',mimeType:'text/plain',buffer:Buffer.from('hello')});
  const chip=page.locator('#attachment-list .attachment-chip');
  await expect(chip).toContainText('上传结果待确认');
  await expect(page.locator('#send')).toBeDisabled();
  expect(ids).toHaveLength(1);expect(ids[0]).toBeTruthy();
  await chip.getByRole('button',{name:'重试'}).click();
  await expect(chip).toContainText('已上传');
  expect(ids).toEqual([ids[0],ids[0]]);
  await expect(input).toHaveValue('保留正文');check();
});

test('原生上传待核对时仍可保存正文并重新交接，核对后才允许发送',async({page})=>{
  const {input,id,account,gateway,handle,check}=await startNativeEditor(page);
  await input.fill('原稿');
  await expect.poll(()=>page.evaluate(id=>testComposerRows.get(id)?.value?.draft?.text,id)).toBe('原稿');
  const take=async key=>{
    expect(await page.evaluate(({key,sid,account,gateway})=>assistantUI.takeEditor(key,'codex','local',sid,account,gateway),
      {key,sid,account,gateway})).toBe(true);
    await expect.poll(()=>page.evaluate(k=>BridgeOfflineComposer.editorRevision(k),key)).toBeGreaterThan(0);
  };
  const restore=async(key,ready)=>{
    await page.evaluate(({id,key,ready})=>{
      const row=testComposerRows.get(id),data={id:'12345678-1234-4123-9123-123456789012',name:'报告.pdf',size:3};
      row.value.draft.attachmentDrafts=[ready?{...data,status:'ready',image:null}:{...data,status:'checking',sha256:'1'.repeat(64)}];
      row.revision++;BridgeOfflineComposer.returnEditor(key);
    },{id,key,ready});
    await expect.poll(()=>page.evaluate(k=>BridgeOfflineComposer.editorRevision(k),key)).toBe(0);
  };
  await take(handle);await restore(handle,false);
  const chip=page.locator('#attachment-list .attachment-chip');
  await expect(chip).toContainText('上传结果待确认');await expect(chip.getByText('重试')).toHaveCount(0);
  await expect(page.locator('#send')).toBeDisabled();
  await input.fill('仍可继续编辑');
  await expect.poll(()=>page.evaluate(id=>testComposerRows.get(id).value.draft.text,id)).toBe('仍可继续编辑');
  expect(await page.evaluate(id=>testComposerRows.get(id).value.draft.attachmentDrafts[0].sha256,id)).toBe('1'.repeat(64));
  const next='12345678-1234-4123-9123-123456789013';
  await take(next);await restore(next,true);
  await expect(chip).toContainText('已上传');await expect(input).toHaveValue('仍可继续编辑');
  await expect(page.locator('#send')).toBeEnabled();check();
});

test('同一根会话更换账号后隔离附件和旧选择回调，切回原账号仍可读',async({page})=>{
  const {account,check}=await startNativeEditor(page);
  const result=await page.evaluate(account=>{
    const info={kind:'file',path:'a.txt',absolutePath:'/project/a.txt',size:5,name:'a.txt'};
    const add=attachments.addReference(info),old=attachments.storageKey;
    const input=document.querySelector('#attachment-input');
    input.onclick();
    bindCodexDraft({draftAccountIdentity:'b'.repeat(64)});
    const empty=attachments.rows.length,changed=old!==attachments.storageKey;
    const dt=new DataTransfer();
    dt.items.add(new File(['late'],'late.txt'));input.files=dt.files;input.onchange();
    const after=attachments.rows.length;
    bindCodexDraft({draftAccountIdentity:account});
    const previous=attachments.rows.map(r=>r.name);
    bindCodexDraft({});
    return {add,empty,changed,after,previous,unbound:attachments.rows.length};
  },account);
  expect(result).toEqual({add:true,empty:0,changed:true,after:0,previous:['a.txt'],unbound:0});
  check();
});

test('A03 A13 站点用量估算仅交给当前文档的同一身份和请求',async({page})=>{
  const check=await start(page);
  const result=await page.evaluate(async()=>{
    const ui=window.assistantUI,cache=window.BridgeChatSyncCache,gateway='c'.repeat(32),identity='a'.repeat(64);
    const owner=cache.owner={gatewayId:gateway,identity},pending=[];
    window.CodexBridgeNativeOffline={};
    Object.defineProperty(navigator,'storage',{configurable:true,value:{estimate:()=>new Promise((resolve,reject)=>pending.push({resolve,reject}))}});
    const request=id=>ui.estimateSite(gateway,identity,id),read=id=>ui.siteEstimate(gateway,identity,id);
    const first=crypto.randomUUID(),second=crypto.randomUUID(),out=[];
    out.push(ui.estimateSite('wrong',identity,first),request('invalid'),request(first),request(first),read(first),request(second));
    const tick=()=>new Promise(done=>setTimeout(done,0));
    pending[1].resolve({usage:1234,quota:9999});await tick();
    pending[0].resolve({usage:4321});await tick();
    out.push(read(first),read(second),ui.siteEstimate(gateway,'wrong',second));
    cache.owner={...owner};out.push(read(second));
    for(const usage of [0,undefined,-1,2.5,Number.MAX_SAFE_INTEGER+1,'25',null]){
      const id=crypto.randomUUID();request(id);
      if(usage===null)pending.at(-1).reject(new Error('denied'));else pending.at(-1).resolve({usage});
      await tick();out.push(read(id));
    }
    const id=crypto.randomUUID();request(id);cache.owner=owner;pending.at(-1).resolve({usage:1024});await tick();out.push(read(id));
    return out;
  });
  expect(result).toEqual([false,false,true,false,-2,true,-1,1234,-1,-1,0,-1,-1,-1,-1,-1,-1,-1]);
  check();
});

test('A02 A13 原生偏好沿用原表单、限制性启动顺序和同一身份，过期修改不生效',async({page})=>{
  const check=await start(page);
  const result=await page.evaluate(async()=>{
    const ui=window.assistantUI,cache=window.BridgeChatSyncCache,gateway='c'.repeat(32),identity='a'.repeat(64);
    const owner=cache.owner={gatewayId:gateway,identity},events=[];
    cache.nativeReady=Promise.resolve(true);
    window.CodexBridgeNativeOffline={request:async event=>{
      if(event.type==='startupMode')events.push([event.mode,localStorage.getItem('ca-start')]);
      return {mode:event.mode};
    }};
    const read=()=>JSON.parse(ui.preferences(gateway,identity));
    localStorage.setItem('ca-leading','obsolete');
    const previous=read(),statuses=[];
    const set=async(key,value,expected=read()[key])=>{
      const id=crypto.randomUUID(),ok=ui.updatePreference(gateway,identity,id,key,expected,value);
      if(!ok)return 'duplicate';
      for(let n=0;n<20&&ui.preferenceStatus(id)==='saving';n++)await new Promise(resolve=>setTimeout(resolve,10));
      return ui.preferenceStatus(id);
    };
    for(const [key,value] of [['startup','empty'],['startup','recent'],['leading','1.9'],['fontSize','20'],
      ['codeSize','18'],['theme','dark'],['showReasoning','false'],['showProcess','false'],
      ['showToolImages','false'],['showFileThumbnails','false'],['processWide','60'],
      ['processNarrow','31'],['processWide','0'],['listDensity','relaxed'],['listSessionGap','40'],
      ['listFontSize','28'],['listHeaderGap','12'],['listFontSize','auto'],['listSessionGap','auto'],
      ['fontSizeWide','32'],['fontSizeNarrow','10'],['codeSizeNarrow','8'],['codeSizeWide','28'],['codeSizeWide','auto'],
      ['inputOpenNarrow','false'],['outputOpenWide','false'],['codeWrapWide','false'],['processDefaultNarrow','open'],
      ['processDefaultWide','closed']])statuses.push(await set(key,value));
    const invalid=[await set('fontSize','99'),await set('theme','light','system'),await set('anything','unknown'),
      await set('processNarrow','31','24'),await set('processWide','19'),await set('processWide','61'),await set('listFontSize','9'),
      await set('listSessionGap','04'),await set('listHeaderGap','auto'),await set('listDensity','foreign'),
      await set('fontSizeWide','12','auto'),await set('fontSizeNarrow','9'),await set('fontSizeWide','33'),
      await set('codeSizeNarrow','08'),await set('codeSizeWide','29'),await set('processDefaultWide','off'),
      await set('inputOpenNarrow','0'),await set('codeWrapWide','true','true'),await set('codeWrapMedium','true')];
    const values=read(),unknown=ui.preferences('other',identity);
    localStorage.setItem('ca-start','empty');
    let release;
    window.CodexBridgeNativeOffline.request=event=>new Promise(done=>{release=()=>done({mode:event.mode});});
    const task=set('startup','recent');
    for(let i=0;i<10&&!release;i++)await new Promise(resolve=>setTimeout(resolve,10));
    const busy=await set('startup','empty');
    cache.owner={...owner};release();
    const stale=await task;
    return {previous,events,statuses,invalid,values,busy,stale,mode:read().startup,unknown,theme:document.documentElement.dataset.theme};
  });
  expect(result.previous.startup).toBe('');
  expect(result.previous.leading).toBe('1.65');
  expect(result.events).toEqual([['empty','empty'],['recent','empty']]);
  expect(result.statuses).toEqual(Array(29).fill('applied'));
  expect(result.invalid).toEqual(Array(19).fill('blocked'));
  expect(result.values).toEqual({startup:'recent',theme:'dark',fontSize:'20',codeSize:'18',leading:'1.9',
    showReasoning:'false',showProcess:'false',showToolImages:'false',showFileThumbnails:'false',processNarrow:'31',processWide:'0',
    fontSizeWide:'32',fontSizeNarrow:'10',codeSizeNarrow:'8',codeSizeWide:'auto',processDefaultWide:'closed',processDefaultNarrow:'open',
    inputOpenNarrow:'false',inputOpenWide:'true',outputOpenNarrow:'true',outputOpenWide:'false',codeWrapNarrow:'true',codeWrapWide:'false',
    listDensity:'relaxed',listSessionGap:'auto',listFontSize:'auto',listHeaderGap:'12'});
  expect(result).toMatchObject({theme:'dark',unknown:null,busy:'duplicate',stale:'unknown',mode:'empty'});
  check();
});

test('原生设置只打开所选分类，窄窗返回分类列表，未配置页不发账号请求',async({page})=>{
  await page.setViewportSize({width:412,height:780});const check=await start(page);
  await page.locator('#message').fill('等待修改');
  for(const n of [0,1,2,3,4,5,6,7,8]){
    expect(await page.evaluate(i=>window.assistantUI.showSettings(i),n)).toBe(true);
    await expect(page.locator('#ca-preferences .ca-page').nth(n)).toBeVisible();
    await back(page);await expect(page.locator('#ca-preferences .ca-categories')).toBeVisible();
    await back(page);
  }
  expect(await page.evaluate(()=>[-1,9,'0',null].map(n=>assistantUI.showSettings(n)))).toEqual([false,false,false,false]);
  await expect(page.locator('#message')).toHaveValue('等待修改');check();
});

test('恢复计时只接受可见的当前正文和已核实的原草稿，不计遮挡或用户输入等待',async({page})=>{
  const errors=[],writes=[];
  page.on('pageerror',error=>errors.push(error.message));
  page.on('request',request=>{if(request.method()!=='GET'&&request.url().includes('/api/sessions/'))writes.push(request.method());});
  await page.addInitScript(({sid})=>{
    window.performanceFixture={marks:[],id:JSON.stringify(['codex','local',sid])};
    const key='composer-v1:draft:'+JSON.stringify(['d'.repeat(64),'codex','c'.repeat(64),'local',sid]);
    localStorage.setItem(key,JSON.stringify({text:'保持原草稿',skills:[],quotes:[],attachmentDrafts:[],workMode:'default',revision:1}));
    document.addEventListener('DOMContentLoaded',()=>{
      const mask=document.createElement('div');mask.id='test-mask';
      mask.style.cssText='position:fixed;inset:0;background:white;z-index:99999999';document.body.append(mask);
    });
  },{sid});
  await page.route('**/api/sessions/*/sync?*',route=>{
    const row={key:'1'.repeat(24)+'-0',version:'2'.repeat(24),turnId:'t',role:'assistant',order:0};
    return route.fulfill({json:{sourceVersion:'3'.repeat(24),version:'4'.repeat(24),index:[row],
      rows:[{...row,text:'核对当前会话的正文，保留用户已经输入的草稿。'}],turns:[{id:'t',status:'completed'}],files:[],
      meta:{id:sid,title:'小平板交互设计',host:'local',requests:[],submissions:[],connected:true,status:'idle',
        access:{source:'desktop',canSend:true},draftAccountIdentity:'c'.repeat(64)}}});
  });
  const {input,id}=await startNativeEditor(page);
  const marks=()=>page.evaluate(()=>performanceFixture.marks);
  await expect.poll(marks).toContain('merged');
  expect(await marks()).not.toContain('bodyOnline');
  expect(await marks()).not.toContain('sendReady');
  await expect(input).toHaveValue('保持原草稿');
  await page.evaluate(id=>{
    if(!testComposerRows.get(id))throw Error('未取得本机草稿');
    document.querySelector('#test-mask').remove();
    dispatchEvent(new Event('assistant-measure'));
  },id);
  await expect.poll(marks).toEqual(expect.arrayContaining(['merged','bodyOnline','writable','sendReady']));
  const original=await marks();expect(new Set(original).size).toBe(original.length);
  await input.fill('我已修改内容');
  await page.evaluate(()=>{dispatchEvent(new Event('assistant-measure'));dispatchEvent(new Event('bridge-private-paused'));});
  await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
  expect(await marks()).toEqual(original);expect(errors).toEqual([]);expect(writes).toEqual([]);
});

test('旧请求、历史发现、待确认写入和手动编辑都不能完成新的恢复计时',async({page})=>{
  const errors=[];
  page.on('pageerror',error=>errors.push(error.message));
  const {input}=await startNativeEditor(page);
  const result=await page.evaluate(async sid=>{
    const events=[],key=crypto.randomUUID(),scope=BridgeChatSync.scope('codex','local',sid);
    CodeAssistantNative.measure=()=>key;
    CodeAssistantNative.canWrite=()=>true;
    const original=CodeAssistantNative.call;
    CodeAssistantNative.call=(op,k)=>k===key?!!events.push(op):original(op,k);
    const observe=AssistantSurface.measureChat({active:()=>true,scope,host:'local',id:sid,permission:measuredCodexPermission});
    const row={key:'msg',version:'v1'},meta={...state};
    const view={abort:new AbortController(),rows:new Map([[row.key,{row}]]),meta,container:document.querySelector('#messages'),
      viewport:document.querySelector('#timeline'),sync:{value:{meta}}};
    const next=()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
    const apply=async(attempt,patch={},index=[row])=>{
      const page={meta:{...meta,...patch},index};
      observe.received(page,attempt);observe.applied(page,false);dispatchEvent(new Event('assistant-measure'));await next();
    };
    observe.attach(view);
    const old=observe.capture();dispatchEvent(new Event('bridge-private-paused'));
    dispatchEvent(new Event('bridge-private-ready'));
    await apply(old);
    const current=observe.capture();
    await apply(current,{loadingHistory:true});await apply(current,{},[]);await apply(current,{host:'other'});
    const invalid=events.splice(0);
    const saved=state.submissions;
    state.submissions=[{id:'unconfirmed',status:'unknown'}];
    await apply(current);
    const blocked=events.splice(0);
    state.submissions=saved;
    const input=document.getElementById('message');
    input.value='刚刚输入';input.dispatchEvent(new Event('input',{bubbles:true}));
    await apply(current);
    view.abort.abort();dispatchEvent(new Event('bridge-private-ready'));await next();
    return {invalid,blocked,after:events,closed:!observe.capture()};
  },sid);
  expect(result.invalid).toEqual([]);expect(result.blocked).toContain('merged');
  expect(result.blocked).not.toContain('writable');expect(result.blocked).not.toContain('sendReady');
  expect(result.after).not.toContain('sendReady');expect(result.closed).toBe(true);
  await expect(input).toHaveValue('刚刚输入');expect(errors).toEqual([]);
});

for(const [temporary,mode] of [[false,'send'],[true,'queue'],[true,'steer']]){
 test('原生侧聊只交接原表单与轮次，回执不清后续草稿 '+mode,async({page})=>{
  const child='11111111-1111-4111-8111-111111111111',account=temporary?'temporary:'+child:'f'.repeat(64);
  const {gateway,input,handle}=await startNativeEditor(page,{access:{source:'desktop',canUseSideChat:true,canSend:true}});
  const route={host:'local',id:child,parent:sid,gateway,account,temporary},turn=mode==='send'?'':'active-child';
  const writes=[],errors=[];page.on('pageerror',e=>errors.push(e.message));
  let release;
  const wait=new Promise(resolve=>release=resolve);
  await page.route('**/api/sessions/'+child+'/timeline?*',r=>r.fulfill({json:{
   sequence:1,epoch:'child',hasMore:false,rows:[],files:[],meta:{id:child,host:'local',title:'独立侧聊',
    temporary,attachedParent:{id:sid,host:'local',available:true},connected:true,historyComplete:true,
    status:turn?'active':'idle',liveActivity:turn?{turnId:turn,phase:'thinking'}:null,draftAccountIdentity:account,
    access:{source:temporary?'temporary':'desktop',canSend:true},requests:[],submissions:[]}}}));
  await page.route('**/api/sessions/*/send?*',async r=>{
   const req=r.request();writes.push([new URL(req.url()).pathname,req.postDataJSON()]);await wait;
   await r.fulfill({json:{status:'accepted',confirmed:true,id:req.postDataJSON().id}});
  });
  await input.fill('主聊的草稿');
  await page.evaluate(({route,handle})=>{
   CodeAssistantNative.canWrite=()=>true;
   CodeAssistantNative.ownsSide=(key,host,id)=>key==='fixture'&&id===route.id&&host===route.host;
   window.childEdit=(action,data={},patch={})=>JSON.parse(assistantUI.sideEditor('fixture',handle,{...route,...patch},action,data));
  },{route,handle});
  const edit=(action,data={},patch={})=>page.evaluate(args=>window.childEdit(...args),[action,data,patch]);
  expect((await edit('open',{},{parent:child})).status).toBe('blocked');
  expect((await edit('open',{},{host:'codex:'+'c'.repeat(32)})).status).toBe('blocked');
  let opened=await edit('open');
  await expect.poll(async()=>{if(opened.status==='loading')opened=await edit('read');return opened.status;}).toBe('ready');
  const area=page.locator('.sc-composer textarea');
  await expect(area).toHaveValue('');
  expect(await area.evaluate(n=>n.form.inert)).toBe(true);
  const fields={text:'独立正文\n"引用"',selectionStart:1,selectionEnd:2,quotes:[{provider:'codex',text:'第一段\n第二段',source:'source'}]};
  const draft={revision:opened.draft.revision,fields};
  expect((await edit('save',draft,{account:'e'.repeat(64)})).status).toBe('blocked');
  const saved=await edit('save',draft);expect(saved.status).toBe('saved');
  expect((await edit('save',draft)).status).toBe('blocked');
  await expect(area).toHaveValue(fields.text);
  const command={revision:saved.revision,attempt:handle,turn,mode};
  expect((await edit('submit',{...command,turn:'foreign-turn'})).status).toBe('blocked');
  expect((await edit('submit',command)).status).toBe('sending');
  expect((await edit('submit',command)).status).toBe('blocked');
  await expect.poll(()=>writes.length).toBe(1);
  expect(writes[0][0]).toBe('/api/sessions/'+child+'/send');
  expect(writes[0][1]).toMatchObject({text:'> 第一段\n> 第二段\n\n'+fields.text,mode});
  expect((await edit('save',{revision:saved.revision,fields:{...fields,text:'下一条',quotes:[]}})).status).toBe('saved');
  release();await expect.poll(async()=>(await edit('status',command)).status).toBe('confirmed');
  expect((await edit('leave')).status).toBe('closed');
  await expect(area).toHaveValue('下一条');expect(await area.evaluate(n=>n.form.inert)).toBe(false);
  await expect(input).toHaveValue('主聊的草稿');expect(writes).toHaveLength(1);expect(errors).toEqual([]);
 });
}

for(const scenario of ['lost','changed','storage','replaced']){
 test('原生侧聊在回执丢失或交接失效时不重放 '+scenario,async({page})=>{
  const child='11111111-1111-4111-8111-111111111111',account='temporary:'+child,writes=[];
  const {gateway,input,handle}=await startNativeEditor(page,{access:{source:'desktop',canUseSideChat:true,canSend:true}});
  await input.fill('主聊保留');
  await page.route('**/api/sessions/'+child+'/timeline?*',r=>r.fulfill({json:{
   sequence:1,epoch:'child',hasMore:false,rows:[],files:[],meta:{id:child,host:'local',title:'临时',
    temporary:true,attachedParent:{id:sid,host:'local',available:true},connected:true,historyComplete:true,
    status:'idle',draftAccountIdentity:account,access:{source:'temporary',canSend:true},requests:[],submissions:[]}}}));
  await page.route('**/api/sessions/*/send?*',r=>{
   writes.push(r.request().postDataJSON());return r.fulfill({status:503,json:{error:'synthetic lost response'}});
  });
  const route={id:child,host:'local',parent:sid,gateway,account,temporary:true};
  await page.evaluate(({route,handle})=>{
   CodeAssistantNative.canWrite=()=>true;
   CodeAssistantNative.ownsSide=(key,host,id)=>key==='fixture'&&id===route.id&&host===route.host;
   window.childEdit=(action,data={})=>JSON.parse(assistantUI.sideEditor('fixture',handle,route,action,data));
  },{route,handle});
  const edit=(action,data)=>page.evaluate(args=>window.childEdit(...args),[action,data]);
  let opened=await edit('open');
  await expect.poll(async()=>{if(opened.status==='loading')opened=await edit('read');return opened.status;}).toBe('ready');
  const fields={text:'仅投递一次',selectionStart:0,selectionEnd:0,quotes:[]};
  const saved=await edit('save',{revision:opened.draft.revision,fields});
  const command={revision:saved.revision,mode:'send',turn:'',attempt:handle};
  await page.evaluate(scenario=>{
   const side=workbench.current.files.find(t=>t.conversation).conversation;
   window.activeChild=side;
   if(scenario==='changed'){
    const coordinate=composerDrafts.coordinate.bind(composerDrafts);
    composerDrafts.coordinate=fn=>new Promise(resolve=>{
     window.advance=()=>{composerDrafts.coordinate=coordinate;resolve(coordinate(fn));};
    });
   }
   if(scenario==='storage')composerDrafts.coordinator=null;
   if(scenario==='replaced')composerDrafts.save(side.scope,{text:'另一份草稿'});
  },scenario);
  const first=await edit('submit',command);
  if(scenario==='changed'){
   await page.evaluate(()=>{activeChild.view.status='active';window.advance();});
  }
  if(scenario!=='replaced'){
   expect(first.status).toBe('sending');
   await expect.poll(async()=>(await edit('status',command)).status).toBe(scenario==='lost'?'unknown':'blocked');
  }else expect(first.status).toBe('blocked');
  expect((await edit('submit',command)).status).toBe('blocked');
  expect((await edit('leave')).status).toBe('closed');
  await expect(input).toHaveValue('主聊保留');
  expect(await page.evaluate(()=>composerDrafts.load(activeChild.scope).text)).toBe(scenario==='replaced'?'另一份草稿':fields.text);
  if(scenario==='lost'){
   const pending=await page.evaluate(()=>composerDrafts.pendingSend(activeChild.scope));
   expect(pending.id).toBe(writes[0].id);expect((await edit('open')).status).toBe('pending');
   await edit('leave');
  }
  expect(writes).toHaveLength(scenario==='lost'?1:0);
 });
}

for(const [temporary,action,lost] of [[false,'interrupt-turn',false],[true,'reply-request',false],[true,'interrupt-turn',true],[false,'reply-request',true]]){
 test('原生侧聊控制只提交原目标一次 '+action+' '+temporary+' '+lost,async({page})=>{
  const {gateway,account:parentAccount,input,handle}=await startNativeEditor(page,{access:{source:'desktop',canUseSideChat:true,canSend:true}});
  const id='11111111-1111-4111-8111-111111111111',account=temporary?'temporary:'+id:'f'.repeat(64);
  const route={host:'local',id,parent:sid,gateway,account,temporary},writes=[],errors=[];
  const payload={action,version:'a'.repeat(24),turnId:'turn',parentAccount};
  if(action==='reply-request')Object.assign(payload,{requestId:'7',response:{decision:'decline'}});
  page.on('pageerror',error=>errors.push(error.message));
  await page.route('**/api/sessions/*/side-chat?*',r=>{
   if(r.request().method()!=='POST')return r.fallback();
   const request=r.request();writes.push([new URL(request.url()).pathname,request.postDataJSON()]);
   return lost?r.fulfill({status:503,json:{error:'lost'}}):r.fulfill({json:{
    id,turnId:payload.turnId,version:payload.version,status:action==='reply-request'?'submitted':'requested'}});
  });
  await input.fill('保留主聊草稿');
  await page.evaluate(({route,handle,payload})=>{
   CodeAssistantNative.canWrite=()=>true;
   CodeAssistantNative.ownsSide=(key,host,id)=>key==='fixture'&&host===route.host&&id===route.id;
   window.controlChild=(op,patch={},scope={},key='fixture')=>JSON.parse(
    assistantUI.sideEditor(key,handle,{...route,...scope},op,{...payload,...patch})).status;
  },{route,handle,payload});
  const attempt=(...args)=>page.evaluate(args=>controlChild(...args),args);
  for(const args of [[{parentAccount:'e'.repeat(64)}],[{version:''}],[{action:'stop'}],[{},{parent:id}],[{},{gateway:'b'.repeat(64)}],[{},{},'detached']]){
   expect(await attempt('control',...args)).toBe('blocked');
  }
  expect(writes).toEqual([]);
  expect(await attempt('control')).toBe('sending');
  expect(await attempt('control')).toBe('blocked');
  await expect.poll(()=>attempt('controlStatus')).toBe(lost?'unknown':'requested');
  expect(await attempt('control')).toBe('blocked');
  expect(writes).toEqual([['/api/sessions/'+sid+'/side-chat',{...payload,account,temporary,id}]]);
  await expect(input).toHaveValue('保留主聊草稿');expect(errors).toEqual([]);
  expect(await page.locator('.sc-composer').count()).toBe(0);
 });
}

for(const action of ['create','create-temporary','end-temporary','lost','pending']){
 test('原生侧聊新建和结束仅作用于确认的实例 '+action,async({page})=>{
  const {gateway,account,input,handle}=await startNativeEditor(page,{access:{source:'desktop',canUseSideChat:true,canSend:true}});
  const child='11111111-1111-4111-8111-111111111111',writes=[],ending=['end-temporary','pending'].includes(action);
  const scope={gateway,account,host:'local',parent:sid,action:ending?'end-temporary':action==='lost'?'create':action,
    attempt:handle,version:'a'.repeat(24),id:ending?child:'',closeVersion:ending?'b'.repeat(24):''};
  await page.route('**/api/sessions/*/side-chat?*',r=>{
   if(r.request().method()!=='POST')return r.fallback();
   writes.push([new URL(r.request().url()).pathname,r.request().postDataJSON()]);
   return action==='lost'?r.fulfill({status:503,json:{error:'lost'}}):r.fulfill({json:{
    id:child,parentId:sid,host:'local',temporary:action==='create-temporary',closed:ending}});
  });
  await input.fill('主聊原始输入');
  await page.evaluate(({child,action})=>{
    CodeAssistantNative.canWrite=()=>true;
    window.cleanupIds=[];
    const cleanup=workbench.temporaryCleanup;
    workbench.temporaryCleanup=(id,host)=>{
      const run=cleanup(id,host);
      return ()=>{window.cleanupIds.push([id,host]);run();};
    };
    if(action==='pending')composerDrafts.pendingRecords=()=>[{id:child}];
  },{child,action});
  const start=(patch={})=>page.evaluate(route=>assistantUI.sideLifecycle(route),{...scope,...patch});
  for(const patch of [{parent:child},{gateway:'e'.repeat(64)},{account:'f'.repeat(64)},{version:''},{action:'close'}]){
   expect(await start(patch)).toBe(false);
  }
  expect(writes).toEqual([]);
  expect(await start()).toBe(action!=='pending');expect(await start()).toBe(false);
  await expect.poll(()=>page.evaluate(handle=>assistantUI.sideResult(handle),handle))
   .toBe(['pending','lost'].includes(action)?'unknown':ending?'closed':child);
  expect(writes).toEqual(action==='pending'?[]:[['/api/sessions/'+sid+'/side-chat',
    {action:scope.action,version:scope.version,account,...(ending?{id:child,closeVersion:scope.closeVersion}:{creationId:handle})}]]);
  expect(await page.evaluate(()=>window.cleanupIds)).toEqual(action==='end-temporary'?[[child,'local']]:[]);
  await expect(input).toHaveValue('主聊原始输入');
 });
}

for(const outcome of ['formal','temporary','mismatch','lost']){
 test('原生侧聊模型只更新原子会话并保留两份草稿 '+outcome,async({page})=>{
  const temporary=outcome!=='formal',id='11111111-1111-4111-8111-111111111111';
  const {gateway,account:parentAccount,input,handle}=await startNativeEditor(page,{access:{source:'desktop',canUseSideChat:true,canSend:true}});
  const account=temporary?'temporary:'+id:'f'.repeat(64),route={host:'local',id,parent:sid,account,temporary,gateway};
  const writes=[],errors=[],version='a'.repeat(24),catalog='b'.repeat(24);
  page.on('pageerror',error=>errors.push(error.message));
  await input.fill('主聊保持原样');
  await page.route('**/api/sessions/'+id+'/timeline?*',r=>r.fulfill({json:{
    sequence:1,epoch:'child',hasMore:false,rows:[],files:[],meta:{id,host:'local',title:'独立侧聊',
     temporary,attachedParent:{id:sid,host:'local',available:true},connected:true,historyComplete:true,
     status:'idle',model:'current',effort:'low',draftAccountIdentity:account,
     access:{source:temporary?'temporary':'desktop',canSend:true,canChangeModel:true},requests:[],submissions:[]}}}));
  await page.route('**/api/sessions/*/side-chat?*',r=>{
   const req=r.request();
   if(req.method()!=='POST')return r.fallback();
   writes.push([new URL(req.url()).pathname,req.postDataJSON()]);
   if(outcome==='lost')return r.fulfill({status:503,json:{error:'synthetic lost response'}});
   return r.fulfill({json:{status:'applied',version,host:'local',parentId:sid,id:outcome==='mismatch'?sid:id,temporary}});
  });
  await page.evaluate(({handle,route})=>{
   CodeAssistantNative.canWrite=()=>true;
   CodeAssistantNative.ownsSide=(key,host,id)=>key==='fixture'&&host===route.host&&id===route.id;
   window.childEdit=(action,data={})=>JSON.parse(assistantUI.sideEditor('fixture',handle,route,action,data));
  },{handle,route});
  const edit=(action,data={})=>page.evaluate(args=>window.childEdit(...args),[action,data]);
  let opened=await edit('open');
  await expect.poll(async()=>{if(opened.status==='loading')opened=await edit('read');return opened.status;}).toBe('ready');
  const fields={text:'侧聊继续编辑',selectionStart:1,selectionEnd:3,quotes:[{provider:'codex',text:'参考',source:'source'}]};
  const saved=await edit('save',{revision:opened.draft.revision,fields});
  expect(saved.status).toBe('saved');
  const body={attempt:handle,revision:saved.revision,parentAccount,version,catalog,model:'next',effort:'high',previousModel:'current',previousEffort:'low'};
  for(const patch of [{parentAccount:'e'.repeat(64)},{previousModel:'different'},{revision:opened.draft.revision},{previousEffort:'high'}]){
   expect((await edit('model',{...body,...patch})).status).toBe('blocked');
  }
  expect(writes).toHaveLength(0);
  expect((await edit('model',body)).status).toBe('sending');
  expect((await edit('model',body)).status).toBe('blocked');
  await expect.poll(async()=>(await edit('status',body)).status).toBe(['lost','mismatch'].includes(outcome)?'unknown':'applied');
  expect(writes).toEqual([['/api/sessions/'+sid+'/side-chat',{action:'model-choice',id,temporary,account,parentAccount,version,catalog,model:'next',effort:'high'}]]);
  expect((await edit('leave')).status).toBe('closed');
  const reopened=await edit('open');
  expect(reopened.draft).toMatchObject(fields);
  await expect(input).toHaveValue('主聊保持原样');
  await expect(page.locator('.sc-composer textarea')).toHaveValue(fields.text);
  expect(errors).toEqual([]);
 });
}

for(const temporary of [false,true]){
 test('原生侧聊附件持久化后才允许上传，未核对前禁止发送 '+(temporary?'临时':'正式'),async({page})=>{
  const id='11111111-1111-4111-8111-111111111111',errors=[],writes=[];
  const {gateway,input,handle}=await startNativeEditor(page,{access:{source:'desktop',canUseSideChat:true,canSend:true}});
  const account=temporary?'temporary:'+id:'f'.repeat(64),route={host:'local',id,parent:sid,account,temporary,gateway};
  page.on('pageerror',error=>errors.push(error.message));
  await input.fill('主聊保持原样');
  await page.route('**/api/sessions/'+id+'/timeline?*',r=>r.fulfill({json:{
    sequence:1,epoch:'child',hasMore:false,rows:[],files:[],meta:{id,host:'local',title:'独立侧聊',
     temporary,attachedParent:{id:sid,host:'local',available:true},connected:true,historyComplete:true,
     status:'idle',draftAccountIdentity:account,access:{source:temporary?'temporary':'desktop',canSend:true},requests:[],submissions:[]}}}));
  await page.route('**/api/sessions/*/send?*',r=>{
   const req=r.request();writes.push([new URL(req.url()).pathname,req.postDataJSON()]);
   return r.fulfill({json:{status:'accepted',confirmed:true,id:req.postDataJSON().id}});
  });
  await page.evaluate(({handle,route})=>{
   CodeAssistantNative.canWrite=()=>true;
   CodeAssistantNative.ownsSide=(key,host,id)=>key==='fixture'&&host===route.host&&id===route.id;
   window.childEdit=(action,data={})=>JSON.parse(assistantUI.sideEditor('fixture',handle,route,action,data));
   const write=Storage.prototype.setItem;
   Storage.prototype.setItem=function(key,value){
    if(window.storageFull&&key.startsWith('attachments:'))throw Error('storage full');
    return write.call(this,key,value);
   };
  },{handle,route});
  const edit=(action,data={})=>page.evaluate(args=>window.childEdit(...args),[action,data]);
  let opened=await edit('open');
  await expect.poll(async()=>{if(opened.status==='loading')opened=await edit('read');return opened.status;}).toBe('ready');
  let revision=opened.draft.revision;
  const file={id:'aba80659-65d3-4b32-b862-ae962c5051f6',name:'文件 & #.txt',status:'checking',size:18,sha256:'a'.repeat(64)};
  const stored=()=>page.evaluate(()=>Object.entries(sessionStorage).filter(([key])=>key.startsWith('attachments:composer-v1:side-attachments:')).map(([,value])=>JSON.parse(value)));
  await page.evaluate(()=>window.storageFull=true);
  expect((await edit('prepareFile',{file,revision,before:[]})).status).toBe('blocked');
  await page.evaluate(()=>window.storageFull=false);
  expect((await edit('prepareFile',{file,revision,before:[]})).files).toEqual([file]);
  expect(await stored()).toEqual([[file]]);
  expect((await edit('prepareFile',{file,revision,before:[file]})).status).toBe('blocked');
  expect((await edit('submit',{attempt:handle,revision,turn:'',mode:'send'})).status).toBe('blocked');
  expect((await edit('leave')).status).toBe('closed');
  await expect(page.locator('.sc-send')).toBeDisabled();
  opened=await edit('open');expect(opened.files).toEqual([file]);revision=opened.draft.revision;
  expect((await edit('confirmFile',{file:{...file,sha256:'b'.repeat(64)},revision,before:[file]})).status).toBe('blocked');
  expect((await edit('removeFile',{file,revision,before:[]})).status).toBe('blocked');
  expect((await edit('checkFile',{file,revision,before:[file]})).files).toEqual([file]);
  const ready={id:file.id,name:file.name,size:file.size,status:'ready',image:null};
  expect((await edit('confirmFile',{file:{...file,image:null},revision,before:[file]})).files).toEqual([ready]);
  expect((await edit('removeFile',{file,revision,before:[ready]})).files).toEqual([]);
  expect(await stored()).toEqual([[]]);
  expect(writes).toHaveLength(0);
  expect((await edit('prepareFile',{file,revision,before:[]})).files).toEqual([file]);
  expect((await edit('confirmFile',{file,revision,before:[file]})).files).toEqual([ready]);
  expect((await edit('submit',{attempt:handle,revision,turn:'',mode:'send'})).status).toBe('sending');
  await expect.poll(async()=>(await edit('status',{attempt:handle})).status).toBe('confirmed');
  expect(writes).toHaveLength(1);expect(writes[0][0]).toBe('/api/sessions/'+id+'/send');
  expect(writes[0][1].attachments).toEqual([file.id]);
  await expect(input).toHaveValue('主聊保持原样');expect(errors).toEqual([]);
 });
}

test('原生终端独占同一根会话，退出交接时只保留已绑定编号',async({page})=>{
  const cwd='/dev/project', {account,gateway,handle,check}=await startNativeEditor(page,{cwd});
  const terminal='11111111-aaaa-4444-bbbb-000000000000';
  const route={host:'local',id:sid,cwd,handle,account,gateway,terminal};
  await page.evaluate(()=>{CodeAssistantNative.canWrite=()=>true;});
  const invoke=(action,extra={})=>page.evaluate(r=>assistantUI.terminalSlot(r),{...route,action,...extra});
  for(const invalid of [{host:'elsewhere'},{cwd:'/'},{account:'e'.repeat(64)},{gateway:'a'.repeat(64)}]){
    expect(await invoke('take',invalid)).toBe('');
  }
  expect(await invoke('take')).toBe('reserved:'+terminal);
  expect(await invoke('check')).toBe('owned');
  expect(await invoke('take',{handle:sid})).toBe('');
  expect(await invoke('forget',{terminal:handle})).toBe('');
  await invoke('release',{handle:sid});
  expect(await invoke('check')).toBe('owned');
  expect(await invoke('input')).toBe('owned');
  expect(await invoke('input')).toBe('');
  expect(await invoke('release')).toBe('released');
  expect(await invoke('take')).toBe('uncertain:'+terminal);
  expect(await invoke('settle')).toBe('settled');
  expect(await invoke('release')).toBe('released');
  expect(await invoke('check')).toBe('');
  expect(await invoke('take',{terminal:handle})).toBe('existing:'+terminal);
  expect(await invoke('forget')).toBe('forgotten');
  const key='pty:local|'+sid;
  expect(await page.evaluate(key=>sessionStorage.getItem(key),key)).toBeNull();
  await page.evaluate(({key,terminal})=>sessionStorage.setItem(key,terminal),{key,terminal});
  expect(await invoke('take')).toBe('web');
  check();
});

test('局部终端屏幕只接收一次绑定，按渲染顺序回执，缩放和禁写可恢复',async({page},info)=>{
  const base='https://terminal-screen.invalid/',files=['screen.html','screen.js','xterm.js','xterm.css','addon-fit.js'];
  const others=[],errors=[];
  page.on('pageerror',e=>errors.push(e.message));
  await page.route('**/*',route=>{
    const url=route.request().url(),name=url.slice(base.length);
    if(!url.startsWith(base)||!files.includes(name)){others.push(url);return route.abort();}
    const folder=name.startsWith('screen.')?'mobile/harmony/entry/src/main/resources/rawfile/terminal':'web/vendor/xterm';
    return route.fulfill({path:path.resolve(__dirname,'../..',folder,name)});
  });
  await page.addInitScript(key=>{
    window.events=[];
    window.prompt=(message,value)=>{
      if(message!=='terminal:'+key)throw new Error('unexpected screen key');
      const event=JSON.parse(value);
      events.push(event);
      return window.denyInput&&event.kind==='input'?null:'ok';
    };
  },sid);
  await page.setViewportSize({width:360,height:420});
  await page.goto(base+'screen.html');
  expect(await page.evaluate(key=>[TerminalScreen.bind('bad'),TerminalScreen.bind(key),
    TerminalScreen.bind(key),TerminalScreen.configure(false,true,14),TerminalScreen.configure(true,true,99),
    TerminalScreen.write(1,true,'\x1b[32m~/project\x1b[0m  编译完成 ✓\r\n'+
      '\x1b]52;c;YQ==\x07\x1b[?2004h$ git status\r\nOn branch main\r\n工作区干净\r\n$ '),
    TerminalScreen.write(2,false,'duplicate')],sid)).toEqual([false,true,false,true,false,true,false]);
  const values=kind=>page.evaluate(kind=>events.filter(e=>e.kind===kind).map(e=>e.value),kind);
  await expect.poll(()=>values('rendered')).toEqual([1]);
  await expect(page.locator('.xterm-rows')).toContainText('工作区干净');
  const input=page.locator('.xterm-helper-textarea');
  await expect(input).toHaveJSProperty('readOnly',true);
  expect(await page.evaluate(()=>TerminalScreen.pasteMode())).toBe(1);
  const narrow=(await values('size')).at(-1);
  expect(narrow[0]).toBeGreaterThan(20);
  await page.screenshot({path:info.outputPath('terminal-narrow.png')});
  await page.setViewportSize({width:720,height:360});
  await expect.poll(async()=>(await values('size')).at(-1)[0]).toBeGreaterThan(narrow[0]);
  await page.evaluate(()=>TerminalScreen.configure(true,true,18));
  await input.focus();await page.keyboard.press('x');
  await expect.poll(()=>values('input')).toEqual(['x']);
  await page.evaluate(()=>{window.denyInput=true;});
  await page.keyboard.press('y');
  await expect(input).toHaveJSProperty('readOnly',true);
  await page.keyboard.press('z');
  expect(await values('input')).toEqual(['x','y']);
  expect(await page.evaluate(()=>TerminalScreen.write(2,false,'\x1b[?2004l'))).toBe(true);
  await expect.poll(()=>values('rendered')).toEqual([1,2]);
  expect(await page.evaluate(()=>TerminalScreen.pasteMode())).toBe(0);
  await page.screenshot({path:info.outputPath('terminal-wide.png')});
  expect(errors).toEqual([]);
  expect(others.filter(url=>url!==base+'favicon.ico')).toEqual([]);
});

for(const temporary of [false,true])test('原生侧聊消息管理不激活子标签并与主聊独立保存 '+temporary,async({page})=>{
  const {account:parentAccount,gateway,handle,check,input}=await startNativeEditor(page,
    {access:{source:'desktop',canUseSideChat:true,canSend:true}});
  const id='11111111-1111-4111-8111-111111111111',account=temporary?'temporary:'+id:'a'.repeat(64);
  const route={host:'local',parent:sid,id,parentAccount,account,gateway,temporary,key:'owner'};
  const main={host:'local',id:sid,account:parentAccount,gateway};
  await input.fill('保留主聊输入');
  await page.evaluate(id=>{
    CodeAssistantNative.canWrite=()=>true;
    CodeAssistantNative.ownsSide=(key,host,child)=>key==='owner'&&host==='local'&&child===id;
  },id);
  const requests=[];
  page.on('request',req=>{if(req.url().includes('/'+id+'/'))requests.push(req.method());});
  const invoke=(target,operation,attempt='',previous=null,next=null)=>
    page.evaluate(args=>assistantUI.queueRecord(...args),[target,operation,attempt,previous,next]);
  const editor=text=>({operation:'edit',id,sourceId:id,status:'editing',body:{text}});
  const a=editor('主聊编辑'),b=editor('侧聊编辑');
  expect(JSON.parse(await invoke(route,'read'))).toEqual({editor:null,pending:[]});
  for(const patch of [{key:'old'},{parent:id},{id:sid},{temporary:!temporary},{parentAccount:'e'.repeat(64)},
    {gateway:'f'.repeat(64)},{host:'other'},{account:''}]){
    expect(await invoke({...route,...patch},'read')).toBe('');
  }
  expect(await page.evaluate(({main,route,a,b,handle})=>[main,route].map((target,i)=>
    assistantUI.queueRecord(target,'save',handle,null,i?b:a)),{main,route,a,b,handle})).toEqual(['saving','saving']);
  for(const target of [route,main])await expect.poll(()=>invoke(target,'status',handle)).toBe('saved');
  expect(JSON.parse(await invoke(route,'read')).editor).toEqual(b);
  expect(JSON.parse(await invoke(main,'read')).editor).toEqual(a);
  expect(await invoke(route,'save',sid,a,null)).toBe('');
  expect(await invoke(route,'save',sid,b,null)).toBe('saving');
  await expect.poll(()=>invoke(route,'status',sid)).toBe('saved');
  expect(JSON.parse(await invoke(main,'read')).editor).toEqual(a);
  await expect(input).toHaveValue('保留主聊输入');expect(requests).toEqual([]);
  await expect(page.locator('.sc-composer')).toHaveCount(0);check();
});

for(const side of [false,true])test('本机未确认记录只允许忽略原版本且保留后来草稿 '+side,async({page})=>{
  const {account,gateway,handle,check,input}=await startNativeEditor(page,
    {access:{source:'desktop',canUseSideChat:true,canSend:true}});
  const id=side?'11111111-1111-4111-8111-111111111111':sid;
  const route=side?{host:'local',parent:sid,id,parentAccount:account,account:'temporary:'+id,gateway,temporary:true,key:'owner'}:
    {host:'local',id,account,gateway};
  await input.fill('保留后来草稿');
  const posts=[];page.on('request',req=>{if(req.method()==='POST'&&/\/(send|message-management|side-chat)$/.test(new URL(req.url()).pathname))posts.push(req.url());});
  await page.evaluate(({route,handle})=>{
    CodeAssistantNative.canWrite=()=>true;
    CodeAssistantNative.ownsSide=(key,host,id)=>key==='owner'&&host===route.host&&id===route.id;
    const scope={provider:'codex',gateway:route.gateway,host:route.host,session:route.id,account:route.account};
    window.pendingTestScope=scope;
    composerDrafts.write(composerDrafts.key(scope,'pending-v2'),{id:handle,body:{text:'待确认正文'},attempts:['one']});
    sessionStorage.setItem('pending:'+route.host+'|'+route.id,JSON.stringify({
      id:route.id,gateway:route.gateway,target:route.host+'|'+route.id,body:{text:'无账号的旧记录'}}));
  },{route,handle});
  const invoke=(op,attempt='',record=null)=>page.evaluate(args=>assistantUI.queueRecord(...args),[route,op,attempt,record,null]);
  const read=async()=>JSON.parse(await invoke('read',handle)).pending;
  await invoke('read',sid);
  expect(await page.evaluate(({side,sid})=>assistantUI.releaseQueue(side?'side':'main',sid),{side,sid})).toBe(true);
  const first=await read();expect(first).toHaveLength(1);const old=first[0];
  expect(old.text).toBe('待确认正文');expect(old.version).toBeUndefined();
  const [current]=await read();expect(current.token).not.toBe(old.token);
  expect(await page.evaluate(({side,sid})=>assistantUI.releaseQueue(side?'side':'main',sid),{side,sid})).toBe(false);
  expect(await invoke('ignore-local',handle,old)).toBe('');
  expect(await invoke('ignore-local',handle,{...current,source:'session'})).toBe('');
  await page.evaluate(()=>{
    const key=composerDrafts.key(pendingTestScope,'pending-v2');
    composerDrafts.write(key,{...composerDrafts.read(key),attempts:['one','two']});
  });
  expect(await invoke('ignore-local',handle,current)).toBe('saving');
  await expect.poll(()=>invoke('status',handle)).toBe('failed');
  const [fresh]=await read();expect(fresh.text).toBe(old.text);
  expect(await invoke('ignore-local',sid,fresh)).toBe('saving');
  await expect.poll(()=>invoke('status',sid)).toBe('saved');
  expect(await invoke('ignore-local',handle,fresh)).toBe('');
  expect(await read()).toEqual([]);
  expect(await page.evaluate(()=>composerDrafts.pendingRecords(pendingTestScope,{temporary:sessionStorage})
    .map(row=>[row.source,row.accountUnverified]))).toEqual([['session',true]]);
  await expect(input).toHaveValue('保留后来草稿');expect(posts).toEqual([]);check();
});

test('原生消息管理沿用原编辑记录，拒绝并发覆盖、异账号和失效工作台',async({page})=>{
  const {account,gateway,handle,check,input}=await startNativeEditor(page);
  await input.fill('聊天草稿');
  const route={host:'local',id:sid,account,gateway};
  await page.evaluate(()=>{CodeAssistantNative.canWrite=()=>true;});
  const invoke=(operation,attempt='',previous=null,next=null,override={})=>
    page.evaluate(args=>assistantUI.queueRecord(...args),[{...route,...override},operation,attempt,previous,next]);
  const editor={operation:'edit',id:sid,sourceId:sid,status:'editing',body:{text:'独立修改'}};
  expect(JSON.parse(await invoke('read'))).toEqual({editor:null,pending:[]});
  expect(await invoke('save',handle,null,editor)).toBe('saving');
  await expect.poll(()=>invoke('status',handle)).toBe('saved');
  expect(JSON.parse(await invoke('read')).editor).toEqual(editor);
  expect(await invoke('save',sid,null,editor)).toBe('');
  expect(await invoke('read','',null,null,{account:'e'.repeat(64)})).toBe('');
  expect(await invoke('save',sid,editor,null)).toBe('saving');
  await expect.poll(()=>invoke('status',sid)).toBe('saved');
  await expect(input).toHaveValue('聊天草稿');
  await page.evaluate(()=>{CodeAssistantNative.canWrite=()=>false;});
  expect(await invoke('read')).toBe('');
  check();
});


// Execute the production ArkTS resource mapping and CSP against the staged
// assets, including the same opaque iframe and SVG sanitizer used online.
async function readingShell(page,diagram,info){
  const {stripTypeScriptTypes}=require('node:module'),vm=require('node:vm'),fs=require('node:fs');
  const root=path.resolve(__dirname,'../..'),raw=path.join(root,'mobile/harmony/entry/src/main/resources/rawfile');
  const source=fs.readFileSync(path.join(raw,'../../ets/services/ReadingShell.ets'),'utf8')
    .replace(/^import .*;\r?\n/gm,'').replace('export class','class');
  const Shell=vm.runInNewContext(stripTypeScriptTypes(source)+'\nReadingShell',{Uint8Array,
    util:{TextDecoder:{create:()=>({decodeToString:bytes=>new TextDecoder().decode(bytes)})}},WebResourceResponse:class{
    setResponseCode(n){this.status=n;}setReasonMessage(){}setResponseEncoding(){}setResponseMimeType(m){this.contentType=m;}
    setResponseHeader(list){this.headers=Object.fromEntries(list.map(item=>[item.headerKey,item.headerValue]));}
    setResponseData(data){this.body=Buffer.from(data);}
  }});
  const staged=info.outputPath('generated');
  require('node:child_process').execFileSync('python3',['-B','scripts/prepare-harmony.py','--destination',staged],{cwd:root});
  const shell=new Shell({resourceManager:{getRawFileContentSync:name=>new Uint8Array(fs.readFileSync(
    name.startsWith('generated/')?path.join(staged,name.slice(10)):path.join(raw,name)))}},diagram);
  const denied=[],errors=[],requests=[];
  page.on('pageerror',error=>errors.push(error.message));
  await page.route('**/*',route=>{
    const request=route.request(),url=request.url();
    const response=shell.response(url,request.method());
    if(response.status!==200){denied.push(url);return route.abort();}
    requests.push(url.slice(Shell.ORIGIN.length));
    return route.fulfill({status:200,body:response.body,headers:response.headers,contentType:response.contentType});
  });
  await page.goto(Shell.PAGE);
  return {requests,check:()=>{fs.rmSync(staged,{recursive:true,force:true});expect(denied).toEqual([]);expect(errors).toEqual([]);}};
}

test('阅读预览仅为选中公式加载本机资源，支持大字号和失败回退',async({page},info)=>{
  const {requests,check}=await readingShell(page,false,info);
  await page.setViewportSize({width:320,height:420});
  expect(await page.evaluate(()=>[startPreview('html','anything',17),startPreview('math','x'.repeat(4097),17),
    startPreview('math',String.raw`\int_0^1 \frac{x^2}{1+x^2}\,dx = 1-\frac{\pi}{4}`,28),startPreview('math','again',17)]))
    .toEqual([false,false,true,false]);
  await expect(page).toHaveTitle('preview-ready');
  await expect(page.locator('main .katex')).toHaveCount(1);
  await expect(page.locator('main math')).toHaveCount(1);
  expect(requests.some(path=>/\.woff2\?v=[a-f0-9]{64}$/.test(path))).toBe(true);
  expect(await page.evaluate(()=>Array.from(document.fonts).some(face=>face.family==='KaTeX_Main'&&face.status==='loaded'))).toBe(true);
  expect(requests.some(path=>path.includes('mermaid'))).toBe(false);
  expect(await page.evaluate(()=>document.querySelector('main').getBoundingClientRect().left)).toBe(0);
  expect(await page.evaluate(()=>document.documentElement.scrollWidth)).toBeLessThanOrEqual(321);
  await page.screenshot({path:info.outputPath('formula-narrow.png')});
  await page.getByRole('button',{name:'原始大小'}).click();
  expect(await page.locator('#viewport').evaluate(node=>node.scrollWidth)).toBeGreaterThan(320);
  expect(await page.evaluate(()=>document.documentElement.scrollWidth)).toBeLessThanOrEqual(321);
  await page.locator('#viewport').evaluate(node=>{node.scrollLeft=50;});
  await expect(page.locator('#size')).toBeInViewport();
  await page.getByRole('button',{name:'适应窗口'}).click();
  expect(await page.locator('#viewport').evaluate(node=>node.scrollLeft)).toBe(0);
  await page.emulateMedia({colorScheme:'dark'});await page.setViewportSize({width:720,height:360});
  await expect(page.locator('#size')).toBeHidden();
  await page.screenshot({path:info.outputPath('formula-wide.png')});
  for(const dark of [true,false]){
    await page.emulateMedia({colorScheme:dark?'light':'dark'});
    await page.reload();
    expect(await page.evaluate(value=>startPreview('math','a+b',17,value),dark)).toBe(true);
    await expect(page).toHaveTitle('preview-ready');
    await expect(page.locator('html')).toHaveCSS('background-color',dark?'rgb(20, 21, 25)':'rgb(255, 255, 255)');
  }
  await page.reload();
  expect(await page.evaluate(()=>startPreview('math','\\frac{bad',17))).toBe(true);
  await expect(page).toHaveTitle('preview-failed');await expect(page.locator('main')).toBeEmpty();
  check();
});

test('阅读预览只显示隔离渲染并过滤后的 Mermaid 图片，拒绝自定义配置',async({page},info)=>{
  const {requests,check}=await readingShell(page,true,info);
  await page.emulateMedia({colorScheme:'dark'});await page.setViewportSize({width:360,height:480});
  expect(await page.evaluate(()=>startPreview('mermaid','flowchart TD\n A[读取本机记录] --> B{在线核对}\n B -->|通过| C[继续阅读]\n B -->|中断| D[保留草稿]',17))).toBe(true);
  await expect(page).toHaveTitle('preview-ready',{timeout:15000});
  const image=page.getByRole('img',{name:'Mermaid 图表'});
  await expect(image).toBeVisible();await expect(image).toHaveAttribute('src',/^data:image\/svg\+xml/);
  expect(await image.evaluate(node=>node.naturalWidth)).toBeGreaterThan(120);
  await expect(page.locator('iframe, svg, a')).toHaveCount(0);
  expect(requests).toContain('/mermaid-render-shell');expect(requests.some(path=>path.includes('katex'))).toBe(false);
  await page.screenshot({path:info.outputPath('diagram-narrow.png')});
  await page.setViewportSize({width:720,height:360});
  await page.screenshot({path:info.outputPath('diagram-wide.png')});
  await page.reload();await page.evaluate(()=>startPreview('mermaid','%%{init: {}}%%\nflowchart LR\n A --> B',17));
  await expect(page).toHaveTitle('preview-failed',{timeout:15000});await expect(page.locator('iframe, img')).toHaveCount(0);
  check();
});

async function injectReadingScript(page,file){
  const url='/__test_session_'+path.basename(file);
  await page.route(url,route=>route.fulfill({path:path.resolve(__dirname,'../..',file),contentType:'application/javascript'}));
  await page.addScriptTag({url});
}
const nativeReadingScript='tests/fixtures/legacy/assistant.js';
async function passiveReading(page){
  const errors=[];
  page.on('pageerror',error=>errors.push(error.message));
  await page.goto('/__fixture_health');
  await page.evaluate(()=>{
    window.prompts=[];window.dials=[];
    window.prompt=(_name,raw)=>{window.prompts.push(JSON.parse(raw));return 'true';};
    window.assistantUI={canEditSession:(_provider,_host,id)=>id==='editing'};
    window.WebSocket=class {
      constructor(){window.dials.push(this);queueMicrotask(()=>this.onopen());}
      send(text){this.specs=JSON.parse(text).specs;}
      close(){this.closed=true;}
      push(index){this.onmessage({data:JSON.stringify({changed:[index],unavailable:[]})});}
    };
  });
  for(const file of ['web/shared/updates.js',nativeReadingScript])await injectReadingScript(page,file);
  return errors;
}

test('A06 A10 native passive reading yields to the exact page session and shares its one live stream',async({page})=>{
  const errors=await passiveReading(page);
  const selected=await page.evaluate(()=>{
    const api=window.CodeAssistantNative;
    const key=window.sampleKey=crypto.randomUUID(),host='codex:'+'1'.repeat(32),id=crypto.randomUUID();
    const spec=window.sampleSpec={kind:'session',provider:'codex',entry:host,host,id};
    BridgeUpdates.bind('fixture',()=>{},['session']);
    const editing=api.reserve(crypto.randomUUID(),'codex','local','editing');
    const reserved=api.reserve(key,'codex',host,id);
    window.reads=0;
    const other=BridgeUpdates.listen({...spec,host:'local',entry:''},()=>{});
    const before=prompts.length;
    window.releasePage=BridgeUpdates.listen(spec,()=>{window.reads++;});
    const after=prompts.slice();
    const resumed=api.resume(key);
    other();
    return {editing,reserved,before,after,resumed,key};
  });
  expect(selected).toEqual({editing:false,reserved:true,before:0,after:[{op:'streamLost',key:selected.key}],resumed:true,key:selected.key});
  await expect.poll(()=>page.evaluate(()=>window.dials.at(-1)?.specs?.length)).toBe(1);
  const result=await page.evaluate(async()=>{
    const socket=dials.at(-1);
    const match=JSON.stringify(socket.specs[0])===JSON.stringify(sampleSpec);
    socket.push(0);await Promise.resolve();
    const stop=CodeAssistantNative.detach(sampleKey);
    socket.push(0);await Promise.resolve();
    releasePage();BridgeUpdates.suspend();
    return {match,stop,reads,hints:prompts.map(item=>item.op),dials:dials.length,closed:socket.closed};
  });
  expect(result).toEqual({match:true,stop:true,reads:2,hints:['streamLost','changed'],dials:1,closed:true});
  const replacement=await page.evaluate(()=>{
    const api=window.CodeAssistantNative;
    const next=crypto.randomUUID();
    BridgeUpdates.bind('first',()=>{},['session']);
    const held=api.reserve(next,'codex',sampleSpec.host,sampleSpec.id);
    BridgeUpdates.bind('second',()=>{},['session']);
    const lost=prompts.at(-1);
    const stale=api.resume(next);
    const current=crypto.randomUUID();
    const taken=api.reserve(current,'codex',sampleSpec.host,sampleSpec.id);
    document.dispatchEvent(new Event('bridge-auth-lost'));
    const closed=prompts.at(-1);
    return {held,expired:lost.op==='readerExpired'&&lost.key===next,stale,taken,
      closed:closed.op==='readerExpired'&&closed.key===current,resumed:api.resume(current),count:dials.length};
  });
  expect(replacement).toEqual({held:true,expired:true,stale:false,taken:true,closed:true,resumed:false,count:1});
  expect(errors).toEqual([]);
});

test('A06 A08 native passive reading replaces only the matching pane and yields each session independently',async({page})=>{
  const errors=await passiveReading(page);
  const result=await page.evaluate(()=>{
    const api=CodeAssistantNative,updates=BridgeUpdates;
    updates.bind('fixture',()=>{},['session']);
    const pane=()=>({key:crypto.randomUUID(),id:crypto.randomUUID()});
    const [oldRoot,oldSide,root,side]=Array.from({length:4},pane);
    const spec=({id})=>({kind:'session',provider:'codex',entry:'',host:'local',id});
    const rootRead=item=>api.reserve(item.key,'codex','local',item.id);
    const sideRead=item=>api.reserve(item.key,'codex','local',item.id,true);
    const free=item=>{
      const release=updates.reserveSession(spec(item),()=>{});
      if(!release)return false;
      release();return true;
    };
    const first=[rootRead(oldRoot),sideRead(oldSide),free(oldRoot),free(oldSide)];
    const conflict=[rootRead({...root,id:oldSide.id}),sideRead({...side,id:oldRoot.id}),free(oldRoot),free(oldSide)];
    const replaceRoot=[rootRead(root),api.resume(oldRoot.key),free(oldRoot),free(oldSide),free(root)];
    const replaceSide=[sideRead(side),api.detach(oldSide.key),free(oldSide),free(root),free(side)];
    const before=[prompts.length,dials.length];
    window.panes={root,side,reads:[0,0],off:[]};
    const take=(item,index)=>{
      panes.off.push(updates.listen(spec(item),()=>{panes.reads[index]++;}));
      return api.resume(item.key);
    };
    const sideFirst=[take(side,1),free(root),prompts.length,prompts.at(-1)?.key===side.key];
    const rootNext=[take(root,0),prompts.length,prompts.at(-1)?.key===root.key];
    return {first,conflict,replaceRoot,replaceSide,before,sideFirst,rootNext,hints:prompts.map(p=>p.op)};
  });
  expect(result).toEqual({first:[true,true,false,false],conflict:[false,false,false,false],
    replaceRoot:[true,false,true,false,false],replaceSide:[true,false,true,false,false],
    before:[0,0],sideFirst:[true,false,1,true],rootNext:[true,2,true],hints:['streamLost','streamLost']});
  await expect.poll(()=>page.evaluate(()=>dials.at(-1)?.specs?.length)).toBe(2);
  const shared=await page.evaluate(async()=>{
    const {root,side,reads,off}=panes,socket=dials.at(-1);
    const push=async item=>{
      socket.push(socket.specs.findIndex(topic=>topic.id===item.id));
      await Promise.resolve();
    };
    prompts.length=0;
    await push(side);await push(root);
    const detached=CodeAssistantNative.detach(side.key);
    await push(side);await push(root);
    const hints=prompts.map(({op,key})=>[op,key===root.key?'root':key===side.key?'side':'foreign']);
    const active=!socket.closed;
    const released=CodeAssistantNative.detach(root.key);
    for(const stop of off)stop();
    BridgeUpdates.suspend();
    return {detached,released,reads,hints,active,dials:dials.length,closed:socket.closed};
  });
  expect(shared).toEqual({detached:true,released:true,reads:[2,2],
    hints:[['changed','side'],['changed','root'],['changed','root']],active:true,dials:1,closed:true});
  expect(errors).toEqual([]);
});

test('A08 A09 native passive reading cannot acquire a side editor, control a turn or alter queue records',async({page})=>{
  const {account:parentAccount,gateway,input,handle,check}=await startNativeEditor(page,
    {access:{source:'desktop',canUseSideChat:true,canSend:true}});
  const id='11111111-1111-4111-8111-111111111111';
  const route={host:'local',id,parent:sid,parentAccount,gateway,account:'f'.repeat(64),temporary:false};
  const requests=[];
  await page.route('**/api/sessions/**',request=>{
    const req=request.request();
    if(req.method()==='GET'&&!req.url().includes('/'+id+'/'))return request.fallback();
    requests.push([req.method(),new URL(req.url()).pathname]);
    return request.abort();
  });
  await input.fill('只读侧聊保留主聊草稿');
  await page.evaluate(()=>{window.prompt=(_name,raw)=>JSON.parse(raw).op==='transport'?'true':'null';});
  await injectReadingScript(page,nativeReadingScript);
  const result=await page.evaluate(({route,handle})=>{
    const api=CodeAssistantNative,key=crypto.randomUUID(),{host,id,parentAccount}=route;
    BridgeUpdates.bind('fixture',()=>{},['session','queue']);
    const held=api.reserve(key,'codex',host,id,true);
    const write=(action,data)=>JSON.parse(assistantUI.sideEditor(key,handle,route,action,data)).status;
    const editor={operation:'edit',id,sourceId:id,status:'editing',body:{text:'只读'}};
    const result={held,transport:api.canWrite(),owner:api.ownsSide(key,host,id),
      watch:api.watchQueue(key,crypto.randomUUID(),host,id,true),
      queue:assistantUI.queueRecord({...route,key},'save',handle,null,editor),
      control:write('control',{action:'interrupt-turn',turnId:'turn',version:'a'.repeat(24),parentAccount}),
      open:write('open',{}),submit:write('submit',{revision:1,attempt:handle,mode:'send',turn:''}),
      released:api.detach(key)};
    BridgeUpdates.suspend();
    return result;
  },{route,handle});
  expect(result).toEqual({held:true,transport:true,owner:false,watch:false,queue:'',
    control:'blocked',open:'blocked',submit:'blocked',released:true});
  await expect(page.locator('.sc-composer')).toHaveCount(0);
  await expect(input).toHaveValue('只读侧聊保留主聊草稿');
  expect(requests).toEqual([]);check();
});
