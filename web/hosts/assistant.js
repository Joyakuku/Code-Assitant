'use strict';
// The UA selects presentation only. Only the native document bridge can act on saved computers.
window.AssistantSurface = (() => {
  const enabled = typeof BridgeHost !== 'undefined' && BridgeHost.kind?.() === 'harmony';
  const online = enabled && !document.documentElement.hasAttribute('data-bridge-offline');
  const translations=new Map();
  function local(zh,en){
    translations.set(zh,[zh,en]);translations.set(en,[zh,en]);
    return BridgeI18n.language()==='en'?en:zh;
  }
  function translate(item,label,aria=false){
    if(translations.has(label))item.dataset[aria?'caAria':'caLabel']=label;
  }
  const call = (op,key='') => window.CodeAssistantNative?.call(op,key);
  // Measure only the selected root. Receipts live outside cache payloads.
  // No polling, extra sync requests or synthetic submissions.
  function measureChat({active,scope,id,host,permission}){
    if(!online||!window.CodeAssistantNative?.measure||!window.CodexBridgeNativeOffline)return;
    const receipts=new WeakMap(),events=new AbortController(),{signal}=events;
    const input=document.getElementById('message');
    let sample,frame=0,view;
    const valid=()=>!signal.aborted&&active()&&!document.hidden&&window.BridgeChatSync.foreground()&&
      !window.OfflineChatReader?.enabled&&window.BridgeChatSyncCache?.active(scope);
    function pause(){
      sample=null;cancelAnimationFrame(frame);frame=0;
    }
    function begin(){
      pause();
      if(!valid())return;
      let key;
      try{key=window.CodeAssistantNative.measure();}catch{return;}
      if(typeof key==='string'&&/^[a-f0-9-]{36}$/.test(key)){
        sample={key,seen:new Set(),edited:false,latest:null,retained:!!view?.rows.size};
        schedule();
      }
    }
    function report(op){
      if(!sample.seen.has(op)&&call(op,sample.key)===true)sample.seen.add(op);
      return sample.seen.has(op);
    }
    function readable(){
      const {viewport,container}=view,box=viewport.getBoundingClientRect();
      const left=Math.max(0,box.left),top=Math.max(0,box.top);
      const width=Math.min(innerWidth,box.right)-left,height=Math.min(innerHeight,box.bottom)-top;
      if(height<24||width<40||!['scroll','auto'].includes(getComputedStyle(viewport).overflowY))return false;
      // Bound hit testing by the viewport, independent of transcript length.
      const edge=container.querySelector('.message .message-body');
      if(edge){
        const rect=edge.getBoundingClientRect(),x=rect.left+rect.width/2,y=rect.top+Math.min(12,rect.height/2);
        if(y>=top&&y<top+height&&edge.contains(document.elementFromPoint(x,y))&&edge.textContent.trim()&&
           edge.checkVisibility?.({opacityProperty:true,visibilityProperty:true})!==false)return true;
      }
      for(const y of [.5,.25,.75,.125,.875,.05,.95])for(const x of [.5,.2,.8]){
        const body=document.elementFromPoint(left+width*x,top+height*y)?.closest('.message .message-body');
        if(body&&container.contains(body)&&body.textContent.trim()&&
           body.checkVisibility?.({opacityProperty:true,visibilityProperty:true})!==false)return true;
      }
      return false;
    }
    function check(){
      frame=0;
      // Collection must not interfere with the reader on unavailable storage.
      try{inspect();}catch{pause();}
    }
    function inspect(){
      if(!sample||!view||!valid()||view.abort.signal.aborted||view.sync?.needsRefill||
         view.sync?.deferred||!view.rows.size)return;
      const fresh=sample.latest&&sample.latest===view.meta&&!view.cached;
      if(fresh){
        report('merged');
        if(!view.meta.access?.canSend)sample.readOnly=true;
      }
      if(document.querySelector('dialog[open]')||document.getElementById('chat').hidden)return;
      if(!fresh&&!sample.retained&&!view.cached)return;
      const body=fresh?'bodyOnline':'bodyCached';
      if(!sample.seen.has(body)&&readable())report(body);
      if(!fresh||!sample.seen.has('merged')||sample.seen.has('sendReady')||
          sample.edited&&sample.seen.has('writable'))return;
      if(sample.readOnly||sample.seen.has('writable')&&(!input.value.trim()||sample.edited))return;
      const ready=permission();
      if(ready&&report('writable')&&ready==='draft'&&!sample.edited){
        const button=document.getElementById('send'),box=button.getBoundingClientRect();
        if(button.contains(document.elementFromPoint(box.left+box.width/2,box.top+box.height/2)))report('sendReady');
      }
    }
    function schedule(){
      if(!sample||sample.finished||frame||!view)return;
      if(sample.seen.has('bodyOnline')&&(sample.readOnly||sample.seen.has('writable')&&
         (sample.edited||!input.value.trim()||sample.seen.has('sendReady')))){sample.finished=true;return;}
      frame=requestAnimationFrame(()=>{frame=requestAnimationFrame(check);});
    }
    function dispose(){pause();events.abort();}
    for(const type of ['pagehide','offline','bridge-private-paused'])window.addEventListener(type,pause,{signal});
    for(const type of ['bridge-auth-lost','bridge-logged-out'])document.addEventListener(type,dispose,{signal});
    window.addEventListener('bridge-private-ready',begin,{capture:true,signal});
    window.addEventListener('online',()=>{if(!sample)begin();},{capture:true,signal});
    document.addEventListener('visibilitychange',()=>{if(document.hidden)pause();else if(!sample)begin();},{capture:true,signal});
    input.addEventListener('input',()=>{if(sample)sample.edited=true;},{signal});
    for(const type of ['assistant-measure','bridge-offline-composer-change','resize'])window.addEventListener(type,schedule,{signal});
    document.addEventListener('close',schedule,{capture:true,signal});
    begin();
    return {
      dispose,
      capture(){return sample?.finished?null:sample;},
      received(page,attempt){if(attempt&&attempt===sample&&page)receipts.set(page,attempt);},
      attach(timeline){
        view=timeline;view.abort.signal.addEventListener('abort',dispose,{once:true});
        view.viewport.addEventListener('scroll',schedule,{passive:true,signal});
        schedule();
      },
      applied(page,cached){
        if(!sample||!view||sample.finished)return;
        const meta=page.meta;
        sample.retained=false;
        sample.latest=!cached&&receipts.get(page)===sample&&page.index?.length&&meta?.id===id&&meta.host===host&&
          !meta.loadingHistory&&!meta.activating&&!meta.preview&&!page.pending&&!page.reset&&!page.attachedParent&&
          !page.temporary&&page.readable!==false&&meta.connected===true&&view.sync?.value?.meta===view.meta&&
          page.index.every(row=>row.version&&view.rows.get(row.key)?.row.version===row.version||
            row.kind==='processPage'&&view.sync.processes.get(row.key)?.version===row.version)?view.meta:null;
        if(cached||sample.latest)schedule();
      }
    };
  }
  const time = row => {
    const n=Number(row.recency || row.updatedAt || row.lastUserInputAt || 0);
    return n<1e12 ? n*1000 : n;
  };
  // Display groups never rewrite native memberships or the list used for startup.
  function workspaces(rows,client){
    const groups=new Map(),names=new Map(),paths=new Map(),locations=new Map();
    for(const row of rows){
      const host=row.host||'local';
      const project=row.projectId||(row.projectKey!==host+'|unassigned'&&row.projectKey)||'';
      const cwd=typeof row.cwd==='string'?row.cwd.trim():'';
      const path=cwd.replace(/[\\/]+$/,'')||cwd;
      const key=JSON.stringify([client,host,row.backend||'',project?'project':'cwd',project||path]);
      if(!groups.has(key)){
        const name=project&&row.projectName||path.split(/[\\/]/).pop()||path||local('未分配','Unassigned');
        groups.set(key,{key,name,path,host:row.hostLabel||host,project,rows:[],last:0});
        const location=JSON.stringify([name,path,row.hostLabel||host]);
        locations.set(location,(locations.get(location)||0)+1);
        names.set(name,(names.get(name)||0)+1);
        const pair=JSON.stringify([name,path]);paths.set(pair,(paths.get(pair)||0)+1);
      }
      const group=groups.get(key);
      group.last=Math.max(group.last,time(row));group.rows.push(row);
    }
    return [...groups.values()].sort((a,b)=>b.last-a.last||a.key.localeCompare(b.key)).map(group=>{
      group.rows.sort((a,b)=>Number(!!b.bridgePinned)-Number(!!a.bridgePinned)||time(b)-time(a)||b.id.localeCompare(a.id));
      if(names.get(group.name)>1){
        const duplicatePath=paths.get(JSON.stringify([group.name,group.path]))>1;
        const ambiguous=locations.get(JSON.stringify([group.name,group.path,group.host]))>1;
        const suffix=duplicatePath?[group.host,group.path,ambiguous&&(group.project||group.rows[0].backend||group.rows[0].host)].filter(Boolean).join(' · '):group.path;
        if(suffix&&suffix!==group.name)group.name+=' · '+suffix;
      }
      return group;
    });
  }
  function workspaceRows(rows,client,container,searching){
    const ordered=[];
    for(const group of workspaces(rows,client)){
      const details=node('details','project-group'),key='ca-workspace:'+group.key;
      details.open=searching||localStorage.getItem(key)!=='closed';
      const summary=chatProjectSummary(node,group.name,group.rows[0]);
      details.append(summary);
      // A list refresh can replace <details> before its deferred toggle
      // event. Store the user's decision during activation, never on mount.
      summary.addEventListener('click',event=>{
        if(event.defaultPrevented||!details.isConnected)return;
        event.preventDefault();
        details.open=!details.open;
        if(!searching)try{localStorage.setItem(key,details.open?'open':'closed');}catch{}
      });
      container.append(details);
      for(const row of group.rows)ordered.push([row,details]);
    }
    return ordered;
  }
  function workspaceMeta(item,row){
    const stamp=time(row);
    if(row.bridgePinned){
      const pin=icon('pin');pin.setAttribute('aria-hidden','false');pin.setAttribute('aria-label',local('已置顶','Pinned'));item.append(pin);
    }
    if(stamp>0)item.append(node('time','',listTime(new Date(stamp))));
  }
  // Keep the web value authoritative for the online workbench. The native
  // mirror is scoped by the verified archive and never selects a session.
  async function saveStartup(mode,explicit=false,hint){
    const cache=window.BridgeChatSyncCache,owner=cache?.owner;
    if(!online||!owner||!window.CodexBridgeNativeOffline)return false;
    if(!await cache.nativeReady||owner!==cache.owner)return false;
    const result=await cache.event('startupMode',{mode,explicit,...hint?.()});
    return owner===cache.owner&&result?.mode===mode;
  }
  function latest(rows) {
    return rows.filter(r=>r.id&&!r.archived&&r.readable!==false&&r.access?.readable!==false&&r.available!==false)
      .sort((a,b)=>time(b)-time(a)||b.id.localeCompare(a.id))[0];
  }
  const paths={
    edit:'m4 16 12-12 4 4-12 12H4z M13 7l4 4',
    pin:'m15 3 6 6-3 1-4 5v3l-8-8h3l5-4zM10 14l-7 7',
    right:'M3 5h18v14H3z M14 5v14',
    menu:'M3 5h18v14H3z M10 5v14', close:'M6 6l12 12M18 6 6 18', add:'M5 12h14M12 5v14',
    computer:'M3 4h18v13H3z M12 17v3M8 20h8', down:'m7 10 5 5 5-5', back:'m14 5-7 7 7 7',
    filter:'M3 7h8m4 0h6M3 17h3m4 0h11M11 5h4v4h-4zM6 15h4v4H6z',
    settings:'M4 8l2-3 3 1 1-3h4l1 3 3-1 2 3-2 2v4l2 2-2 3-3-1-1 3h-4l-1-3-3 1-2-3 2-2v-4z M15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0',
    more:'M5 12h.4M12 12h.4M19 12h.4', search:'M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0M15 15l6 6',
    apps:'M4 4h6v6H4zM14 4h6v6h-6zM4 14h6v6H4zM14 14h6v6h-6z',
    theme:'M21 12a9 9 0 1 1-9-9v18M12 3a9 9 0 0 1 9 9',
    chat:'M4 4h16v13H9l-5 4zM8 9h8m-8 4h5', user:'M16 8a4 4 0 1 1-8 0 4 4 0 1 1 8 0M4 21a8 7 0 0 1 16 0',
    bell:'M5 16h14l-1-3V9a6 6 0 0 0-12 0v4zM10 20h4', data:'M4 5h16v5H4zM5 10v10h14V10M10 14h4',
    info:'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 11v5m0-9v.5'
  };
  function icon(name){
    const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');
    svg.setAttribute('viewBox','0 0 24 24');svg.setAttribute('aria-hidden','true');
    const path=document.createElementNS(svg.namespaceURI,'path');
    path.setAttribute('d',paths[name]);svg.append(path);svg.classList.add('ca-icon');
    return svg;
  }
  function node(tag,cls,label){
    const item=document.createElement(tag);item.className=cls;
    if(label){item.textContent=label;translate(item,label);}
    return item;
  }
  function button(label,action,symbol,only=false){
    const btn=node('button',only?'ca-button ca-square':'ca-button');
    translate(btn,label,true);btn.type='button';btn.setAttribute('aria-label',label);btn.onclick=action;
    if(symbol)btn.append(icon(symbol));
    if(!only)btn.append(node('span','',label));
    return btn;
  }
  function logo(){
    const mark=node('span','ca-mark');mark.setAttribute('aria-hidden','true');
    return mark;
  }
  function panel(title){
    const dialog=node('dialog','picker ca-panel'),head=node('div','picker-head');
    head.append(node('h2','',title),button(local('关闭','Close'),()=>dialog.close(),'close',true));
    dialog.append(head);dialog.setAttribute('aria-label',title);document.body.append(dialog);
    dialog.addEventListener('close',()=>dialog.remove(),{once:true});return dialog;
  }
  function listTime(date){
    const now=new Date(),start=new Date(now.getFullYear(),now.getMonth(),now.getDate());
    if(now>=date&&now-date<60000)return local('刚刚','Now');
    if(date>=start)return date.toLocaleTimeString('en-GB',{hour:'2-digit',minute:'2-digit'});
    if(date>=start.setDate(start.getDate()-1))return local('昨天','Yesterday');
    return date.toLocaleDateString(BridgeI18n.locale(),{month:'short',day:'numeric'});
  }
  function activity(heading,label,row,kind){
    heading.dataset.action=kind;
    const names={'file-read':['读取文件','Read file'],'file-search':['查找文件','Find file'],
      'text-search':['搜索文本','Search text'],directory:['浏览目录','List directory'],
      command:['执行命令','Command'],image:['查看图片','View image'],'terminal-input':['终端输入','Terminal input']};
    const action=row.commandActions?.[0];
    const raw=String(row.text||'').split('\n')[0].trim();
    // Drop a shell wrapper and leading environment exports only from the summary.
    const command=raw.replace(/^(?:\/\S+\/)?(?:ba|z)?sh\s+-[a-z]*c\s+['"]?/,'')
      .replace(/^(?:export\s+[^;]+;\s*)+/,'').replace(/['"]$/,'');
    if(kind==='command'&&/^(?:npm (?:run )?test|node --test|pytest|python3? -m (?:pytest|unittest)|go test|cargo test)\b/.test(command)){
      names.command=['运行测试','Run tests'];
      heading.dataset.action='test';
      heading.querySelector('svg path')?.setAttribute('d','M9 3h6M10 3v7l-6 9q-1 2 2 2h12q3 0 2-2l-6-9V3M8 14h8');
    }
    if(Object.hasOwn(names,kind)&&!row.activityFiles?.length){
      const detail=String(action?.query||action?.path?.split(/[\\/]/).pop()||action?.name||(kind==='command'?command:raw));
      label.textContent=local(...names[kind])+(detail?' · '+detail.slice(0,64)+(detail.length>64?'…':''):'');
    }
    const state={failed:['失败','Failed'],error:['错误','Error'],inProgress:['执行中','Running'],running:['执行中','Running'],pendingApproval:['等待授权','Approval required'],waitingForApproval:['等待授权','Approval required']};
    if(Object.hasOwn(state,row.status)){
      heading.dataset.state=row.status;heading.prepend(node('strong','ca-state',local(...state[row.status])));
    }else delete heading.dataset.state;
  }
  function timeline(rows){
    let previous;
    for(const row of rows){
      const heading=row.querySelector('summary[data-action]'),kind=heading?.dataset.action;
      heading?.classList.toggle('ca-repeat',!!kind&&kind===previous&&!heading.dataset.state);
      previous=kind;
    }
  }
  function effortControl(model,effort,open){
    if(!model.closest('[data-tool=model]'))return;
    if(!model.effortButton){
      const target=button(local('思考强度','Reasoning effort'),async()=>{
        const dialog=document.getElementById('model-dialog');
        const ready=open();
        const focus=()=>{if(dialog.open)document.getElementById('effort-options').scrollIntoView({block:'center'});};
        requestAnimationFrame(focus);await ready;focus();
      });
      target.classList.add('ca-effort');target.append(icon('down'));model.after(target);model.effortButton=target;
      const sync=()=>{target.disabled=model.disabled;};
      new MutationObserver(sync).observe(model,{attributes:true,attributeFilter:['disabled']});sync();
    }
    const target=model.effortButton;
    target.hidden=effort.hidden;
    const text=target.firstChild;
    delete text.dataset.caLabel;
    if(text.textContent!==effort.textContent)text.textContent=effort.textContent;
  }
  function codeTools(wrapper,header,pre){
    const wrap=button(local('换行','Wrap'),()=>{
      wrap.setAttribute('aria-pressed',String(wrapper.classList.toggle('ca-wrap')));
    });
    wrap.setAttribute('aria-pressed','false');
    const expand=button(local('展开','Expand'),()=>{
      const open=wrapper.classList.toggle('ca-full'),title=open?local('收起','Collapse'):local('展开','Expand');
      expand.setAttribute('aria-expanded',String(open));expand.setAttribute('aria-label',title);
      expand.replaceChildren(node('span','',title));translate(expand,title,true);
    });
    expand.hidden=true;expand.setAttribute('aria-expanded','false');
    header.insertBefore(wrap,header.lastChild);header.insertBefore(expand,header.lastChild);
    new ResizeObserver(()=>{expand.hidden=!wrapper.classList.contains('ca-full')&&pre.scrollHeight<=pre.clientHeight+1;}).observe(pre);
  }
  function thumbnail(link,image){
    link.classList.add('ca-loading');
    image.onload=()=>link.classList.remove('ca-loading');
    image.onerror=()=>{
      link.classList.remove('ca-loading');
      const retry=button(local('图片加载失败，重试','Image unavailable · Retry'),()=>{
        retry.replaceWith(link);link.classList.add('ca-loading');image.src=image.src;
      });
      link.replaceWith(retry);
    };
  }
  function file(link,item){
    link.classList.add('ca-file');
    link.prepend(window.BridgeProcessIcons.create('file-read'));
    if(Number.isFinite(item.size)&&item.size>=0)link.append(node('small','',item.size<1024?item.size+' B':Math.ceil(item.size/1024)+' KB'));
  }
  function newMessages(container,nodes,previous){
    const last=container.lastElementChild;
    if(!last||!last.dataset.key)return;
    const boundary=nodes.findLastIndex(item=>item.dataset.key===last.dataset.key);
    if(boundary<0)return;
    for(const item of nodes.slice(boundary+1)){
      if(previous.has(item.dataset.key)||!item.matches('.message.user,.message.assistant'))continue;
      item.classList.add('ca-arrive');
      item.addEventListener('animationend',()=>item.classList.remove('ca-arrive'),{once:true});
    }
  }
  function observeProcess(body){
    if(!online)return;
    const group=body.closest('.chat-process-group');
    const hint=node('small','ca-scroll-hint',local('上下滑动查看运行详情','Scroll to see execution details'));
    hint.hidden=true;
    group.querySelector('.chat-process-group-inner').append(hint);
    let frame=0;
    const measure=()=>{
      if(frame)return;
      frame=requestAnimationFrame(()=>{
        frame=0;
        hint.hidden=!body.clientHeight||body.scrollHeight<=body.clientHeight+1;
      });
    };
    // Content can shrink while the viewport stays capped, e.g. when closing a tool.
    new ResizeObserver(measure).observe(body);
    new MutationObserver(measure).observe(body,{childList:true,subtree:true,characterData:true,
      attributes:true,attributeFilter:['open','hidden']});
    body.addEventListener('load',measure,true);
  }
  function mount({queueJournal,terminalOwner,manageSide,sideControl,replyRequest,interruptTurn,changeModel,editorOwner,nav,view,workbench,openChat,active,matchesStartup,toast,toolbar,transferRequest,closeSessionMenu,createCodex}){
    if(!online)return;
    const root=document.documentElement,by=id=>document.getElementById(id),app=by('app');
    root.classList.add('code-assistant');
    document.title='Code Assitant';
    by('login').querySelector('h1').textContent='Code Assitant';
    by('login').querySelector('.login-card').append(button(local('切换电脑','Switch computer'),()=>call('choose'),'computer'));
    const setTitle=()=>{if(document.title.includes('手机连接')||document.title.includes('Mobile Bridge'))document.title='Code Assitant';};
    const title=document.querySelector('title');if(title)new MutationObserver(setTitle).observe(title,{childList:true});
    const native=()=>call('state')||{computers:[],connected:false};
    let snapshot=native(),cold=true,manual=false,pending=null;
    const heading=nav.heading,brand=node('div','ca-brand'),shade=node('div','ca-shade');
    const toggle=button(local('侧边栏','Sidebar'),()=>drawer(!visible()),'menu',true);toggle.id='ca-toggle';
    const close=button(local('收起侧边栏','Hide sidebar'),()=>drawer(false),'close',true);
    brand.append(logo(),node('strong','','Code Assitant'),close);
    const host=button('',()=>computerPicker(),'computer');
    host.classList.add('ca-host');host.append(icon('down'));
    heading.prepend(brand,host);
    // Reuse the keyed application buttons, selection and overflow behaviour.
    nav.clientPicker.closest('h2').replaceWith(nav.switcher);
    nav.switchDock.remove();
    const createChat=by('new-chat');
    createChat.replaceChildren(icon('add'));
    const createLabel=local('新建对话','New chat');
    createChat.setAttribute('aria-label',createLabel);translate(createChat,createLabel,true);
    nav.inlineSwitcher=(side,clients)=>{
      const bar=side.querySelector('.chat-list-toolbar');
      if(createChat.parentNode!==bar)bar.querySelector('.search').after(createChat);
      nav.switcher.hidden=!clients.length;
      for(const client of clients){
        const item=nav.switchNodes.get(client.id);
        if(!item.hasAttribute('aria-label')){
          item.replaceChildren(nav.icon(client.id));item.title=client.name;item.setAttribute('aria-label',client.name);
        }
      }
    };
    const current=()=>snapshot.computers.find(row=>row.current);
    function refreshHost(){
      snapshot=native();
      const label=current()?.name||nav.computerName.textContent||local('选择电脑','Select computer');
      const name=host.querySelector('span');
      if(name.textContent!==label){name.textContent=label;name.scrollTop=0;}
      host.setAttribute('aria-label',label);
      host.classList.toggle('connected',!!snapshot.connected);
    }
    function computerRows(container,manage){
      container.replaceChildren();
      for(const row of snapshot.computers){
        const line=node('div','ca-computer');
        const pick=button('',()=>{container.closest('.ca-panel')?.close();if(!row.current)call('switch',row.id);},'computer');
        pick.querySelector('span').textContent=row.name;pick.setAttribute('aria-label',row.name);
        if(row.current)pick.append(node('small','',snapshot.connected?local('已连接','Connected'):local('当前','Current')));
        line.append(pick);
        if(manage){
          for(const [op,label] of [['details',local('详情','Details')],['rename',local('重命名','Rename')],['remove',local('移除','Remove')]]){
            const action=button(label,()=>call(op,row.id));if(op==='remove')action.classList.add('ca-danger');line.append(action);
          }
        }else line.append(button(local('管理','Manage'),()=>{container.closest('dialog').close();settings.open(3);},'more',true));
        container.append(line);
      }
      container.append(button(local('添加电脑','Add computer'),()=>{container.closest('.ca-panel')?.close();call('add');},'add'));
    }
    function computerPicker(){
      refreshHost();const dialog=panel(local('电脑','Computers')),list=node('div','ca-computers');
      computerRows(list,false);
      if(snapshot.directory&&snapshot.connected){
        list.prepend(button(local('浏览在线会话','Browse conversations'),()=>{
          if(call('directory')===true){dialog.close();drawer(false,true);}
        },'menu'));
      }
      dialog.append(list);dialog.showModal();
    }
    const settings=AssistantSettings({local,button,node,logo,nav,view,by,native,call,computerRows,refreshHost,toast,toolbar,transferRequest});
    const gear=button(local('设置','Settings'),()=>{drawer(false,true);settings.open();},'settings');
    gear.id='ca-settings';nav.navigation.append(gear);
    for(const side of [nav.sidebar,view.list]){
      const bar=side.querySelector('.chat-list-toolbar');
      const filters=bar.querySelector('.list-filters');
      const filter=button(local('筛选','Filters'),()=>{
        filter.setAttribute('aria-expanded',String(filters.classList.toggle('ca-expanded')));
      },'filter',true);
      filter.setAttribute('aria-expanded','false');bar.insertBefore(filter,filters);
    }
    nav.inlineSwitcher(heading.parentElement,nav.visibleClients());
    const wide=AssistantLayout.sidebar();
    let pinned=true,opened=false;
    const currentBench=()=>isCodexClient(nav.provider)?workbench:view.workbench;
    function visible(){return wide.matches?pinned&&!AssistantLayout.reserveRight(app,currentBench().rail?.open):opened;}
    for(const bench of [workbench,view.workbench]){
      bench.rail=new AssistantRail(bench,{node,button,local,icon,layout});
    }
    new ResizeObserver(layout).observe(app);
    function layout(){
      const shown=visible(),overlay=shown&&!wide.matches;
      app.classList.toggle('ca-visible',shown);app.classList.toggle('ca-overlay',overlay);
      toggle.setAttribute('aria-expanded',String(shown));
      for(const side of [nav.sidebar,view.list])if(side.inert===shown)side.inert=!shown;
      for(const pane of [by('main'),view.main])if(pane.inert!==overlay)pane.inert=overlay;
    }
    function drawer(value,onlyOverlay=false){
      if(value&&currentBench().rail.open&&(!wide.matches||AssistantLayout.reserveRight(app,true)))currentBench().rail.hide();
      if(wide.matches){if(onlyOverlay)return;pinned=value;}else opened=value;
      layout();
      if(value)close.focus({preventScroll:true});else if(nav.heading.parentNode.contains(document.activeElement))toggle.focus({preventScroll:true});
    }
    shade.onclick=()=>drawer(false);app.append(shade);
    wide.addEventListener('change',()=>{if(wide.matches)opened=false;layout();});
    layout();
    let finger;
    app.addEventListener('touchstart',e=>{
      const p=e.touches[0];
      finger=!wide.matches&&!opened&&e.touches.length===1&&p.clientX>=8&&p.clientX<=28&&
        !e.target.closest('pre,code,table,textarea,input,button,.wb-terminal,[contenteditable]')&&!window.getSelection()?.toString()?p:null;
    },{passive:true});
    app.addEventListener('touchmove',e=>{
      if(!finger)return;
      const p=e.touches[0],dx=p.clientX-finger.clientX,dy=Math.abs(p.clientY-finger.clientY);
      if(e.touches.length!==1||dy>22||dx<0)finger=null;
      else if(dx>48){finger=null;drawer(true);}
    },{passive:true});
    app.addEventListener('click',e=>{
      if(e.target.closest('.session,#new-chat,.client-switch button,.ca-host,.ca-square,#ca-settings'))manual=true;
      if(e.target.closest('.session,#new-chat'))drawer(false,true);
    },true);
    app.addEventListener('input',()=>{manual=true;},{once:true});
    function menu(){
      const isCodex=isCodexClient(nav.provider);
      const dialog=panel(local('对话操作','Conversation'));
      const item=(label,run,symbol)=>dialog.append(button(label,()=>{dialog.close();run();},symbol));
      item(local('查找已加载的消息','Find in loaded messages'),()=>{
        const find=panel(local('查找消息','Find messages')),input=node('input','search'),hits=node('div','ca-hits');
        input.placeholder=local('搜索对话内容','Search messages');
        input.oninput=()=>{
          hits.replaceChildren();const q=input.value.trim().toLowerCase();if(!q)return;
          for(const msg of (isCodex?by('messages'):view.messageList).querySelectorAll('.message')){
            const content=msg.innerText,index=content.toLowerCase().indexOf(q);
            if(index<0)continue;
            hits.append(button(content.slice(Math.max(0,index-32),index+72),()=>{find.close();msg.scrollIntoView({block:'center'});}));
          }
          if(!hits.children.length)hits.textContent=local('没有匹配的消息','No messages found');
        };
        find.append(input,hits);find.showModal();input.focus();
      },'search');
      dialog.showModal();
    }
    for(const welcome of [by('welcome'),view.welcome]){
      const create=button(local('新建对话','New chat'),()=>by('new-chat').click(),'add');
      create.classList.add('ca-create');
      welcome.replaceChildren(logo(),node('h1','','Code Assitant'),create);
    }
    const timer=button(local('查看当前执行过程','Show current progress'),()=>timer.source?.click());
    timer.classList.add('ca-clock');timer.hidden=true;
    function updateClock(chat){
      const control=[...chat.querySelectorAll('.wb-main-pane .chat-turn-locator')].findLast(el=>!el.closest('[hidden]'));
      timer.source=control;timer.hidden=!control;
      if(!control)return;
      const turn=control.__chatTurn,start=chatMessageDate(turn?.start);
      const seconds=Math.floor((turn?.observedAt-start)/1000);
      const pad=n=>String(n).padStart(2,'0');
      const text=start&&Number.isFinite(seconds)&&seconds>=0?
        [Math.floor(seconds/3600),Math.floor(seconds/60)%60,seconds%60].map(pad).join(':'):local('执行中','Running');
      if(timer.firstChild.textContent!==text)timer.firstChild.textContent=text;delete timer.firstChild.dataset.caLabel;
      timer.title=control.getAttribute('aria-label')||'';
    }
    let clockChat;
    const clocks=new MutationObserver(records=>{
      if(records.some(r=>r.target===timer.source||r.target.closest?.('.chat-turn-locator')||
        [...r.addedNodes,...r.removedNodes].some(n=>n.matches?.('.chat-turn-locator')||n.querySelector?.('.chat-turn-locator'))))updateClock(clockChat);
    });
    const more=button(local('对话操作','Conversation actions'),menu,'more',true);
    more.id='ca-more';
    function switchView(){
      const codex=isCodexClient(nav.provider)||!nav.provider;
      const chat=codex?by('chat'):view.conversation;
      const welcome=codex?by('welcome'):view.welcome;
      const head=chat.querySelector('.chat-head'),target=chat.hidden?welcome:head;
      if(toggle.parentNode!==target)target.prepend(toggle);
      if(more.parentNode!==head){
        clockChat=chat;head.append(timer,more);clocks.disconnect();clocks.observe(chat,{childList:true,subtree:true,attributes:true,attributeFilter:['class']});
      }
      updateClock(chat);
      welcome.querySelector('.ca-create').disabled=by('new-chat').disabled;
      app.classList.toggle('ca-desktop',!codex);layout();

    }
    const observer=new MutationObserver(switchView);
    for(const target of [by('chat'),view.conversation,view.container,by('new-chat')])
      observer.observe(target,{attributes:true,attributeFilter:['hidden','disabled']});
    switchView();refreshHost();
    window.addEventListener('assistant-state',()=>{refreshHost();settings.refresh();});
    document.addEventListener('bridge-computer',refreshHost);
    document.addEventListener('bridge-language',()=>{
      for(const el of document.querySelectorAll('[data-ca-label],[data-ca-aria]')){
        const {caLabel,caAria}=el.dataset;
        if(caLabel&&el.firstChild?.nodeType===Node.TEXT_NODE)el.firstChild.data=local(...translations.get(caLabel));
        if(caAria)el.setAttribute('aria-label',local(...translations.get(caAria)));
      }
      settings.dialog.setAttribute('aria-label',local('设置','Settings'));
      settings.refresh();
    });
    window.CodeAssistantBack=()=>{
      const dialog=document.activeElement?.closest('dialog[open]')||[...document.querySelectorAll('dialog[open]')].at(-1);
      if(dialog){if(dialog===settings.dialog)settings.back();else if(dialog.requestClose)dialog.requestClose();else dialog.close();return true;}
      if(closeSessionMenu())return true;
      if(opened){drawer(false);return true;}
      return !!(isCodexClient(nav.provider)?workbench:view.workbench).back();
    };
    document.addEventListener('keydown',e=>{if(e.key!=='Escape'||e.defaultPrevented||document.querySelector('dialog[open]'))return;if(opened)drawer(false);else if(currentBench().rail.open)currentBench().back();});
    // One in-flight local save per pane. Keep the last receipt for polling.
    const queueSaves={main:null,side:null},queueRecords={main:null,side:null};
    function releaseQueue(pane,owner){
      if(!['main','side'].includes(pane)||!owner||queueRecords[pane]?.owner!==owner)return false;
      queueRecords[pane]=null;return true;
    }
    for(const event of ['bridge-logged-out','bridge-auth-lost']){
      document.addEventListener(event,()=>{queueRecords.main=queueRecords.side=null;});
    }
    let control=null,preferenceWrite=null,siteUsage=null,sideEditor=null,childControl=null,sideMutation=null;
    function releaseSide(key,handle){
      if(!handle&&childControl?.key===key)childControl=null;
      if(!handle&&queueRecords.side?.key===key)queueRecords.side=null;
      if(!sideEditor||sideEditor.key!==key||(handle&&handle!==sideEditor.handle))return false;
      const old=sideEditor;sideEditor=null;
      old.child.releaseNative(old);
      return true;
    }
    function settingsOwner(gateway,identity){
      const owner=window.BridgeChatSyncCache?.owner;
      return !app.hidden&&!document.hidden&&!document.querySelector('dialog[open]')&&gateway&&identity&&
        owner?.gatewayId===gateway&&owner.identity===identity&&window.CodexBridgeNativeOffline?owner:null;
    }
    // A native reservation survives view disposal. Only the same authenticated
    // workbench may resume it, and an interrupted write needs review first.
    workbench.canResumeTerminal=session=>{
      try{
        const key='pty:'+session.key,binding=sessionStorage.getItem(key+':binding');
        if(!sessionStorage.getItem(key)||!binding)return true;
        const [gateway,account,cwd]=JSON.parse(binding);
        return !sessionStorage.getItem(key+':pending')&&terminalOwner?.({host:session.host,id:session.id,gateway,account,cwd})&&
          window.CodeAssistantNative?.canWrite?.()===true;
      }catch{return false;}
    };
    function issueControl(host,session,version,invoke,accepted){
      if(app.hidden||document.hidden||document.querySelector('dialog[open]')||control?.version===version||
         control?.status===0||!matchesStartup?.('codex',host,session)||!/^[a-f0-9]{24}$/.test(version))return false;
      const task=invoke();
      if(!task)return false;
      const attempt=control={version,status:0};
      task.then(result=>{attempt.status=accepted(result)?1:-1;},()=>{attempt.status=-1;});
      return true;
    }
    // Only a verified, fresh list can start the initial read. Neither polling nor resuming may reselect.
    return {
      computerName:()=>current()?.name,
      releaseSide,releaseQueue,
      queueRecord(route,operation,attempt,previous,next){
        const {host,id,account,gateway,parent,parentAccount,temporary,key}=route||{};
        const digest=/^[a-f0-9]{64}$/,uuid=/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
        if(!queueJournal||!host||!uuid.test(id)||!digest.test(gateway)||
          (parent!==undefined?(!uuid.test(parent)||parent===id||typeof temporary!=='boolean'||!digest.test(parentAccount)||
            (temporary?account!=='temporary:'+id:!digest.test(account))):
            (key!==undefined||temporary!==undefined||parentAccount!==undefined||!digest.test(account))))return '';
        const current=()=>!document.hidden&&!app.hidden&&!document.querySelector('dialog[open]')&&
          matchesStartup('codex',host,parent||id)&&window.CodeAssistantNative?.canWrite?.()===true&&
          (!parent||(!sideEditor&&sideMutation?.status!=='waiting'&&window.CodeAssistantNative.ownsSide?.(key,host,id)===true));
        try{
          const journal=queueJournal(route,current);
          if(!journal)return '';
          const pane=parent?'side':'main',queueSaving=queueSaves[pane];
          const scope=JSON.stringify([host,id,account,gateway,parent,parentAccount,temporary,key]);
          if(operation==='status')return queueSaving?.scope===scope&&queueSaving.attempt===attempt?queueSaving.status:'';
          if(queueSaving?.status==='saving')return '';
          if(operation==='read'){
            // Keep sensitive versions inside the owning document. A later read
            // revokes all previous selections, even when the text is identical.
            const records=new Map();
            const pending=journal.pending().map(row=>{
              const token=journal.token();
              records.set(token,row);
              return {source:row.source,id:row.id,text:typeof row.body?.text==='string'?row.body.text:'',token};
            });
            queueRecords[pane]=records.size?{scope,key,records,owner:attempt}:null;
            return JSON.stringify({editor:journal.read(),pending});
          }
          if(!/^[a-f0-9-]{36}$/i.test(attempt)||queueSaving?.attempt===attempt)return '';
          if(operation==='ignore-local'){
            const capture=queueRecords[pane],record=capture?.records.get(previous?.token);
            if(!record||capture.scope!==scope||record.id!==previous.id||record.source!==previous.source||
                next!==null||journal.read()!==null||!current())return '';
            capture.records.delete(previous.token);
            const receipt=queueSaves[pane]={scope,attempt,status:'saving'};
            journal.ignore(record).then(ok=>{receipt.status=ok?'saved':'failed';},()=>{receipt.status='failed';});
            return 'saving';
          }
          if(operation!=='save'||
              (previous!==null&&previous?.operation!=='edit')||
              (next!==null&&(next?.operation!=='edit'||typeof next.body?.text!=='string'||next.body.text.length>200000||
                next.sourceId!==next.id||!['editing','unknown'].includes(next.status)))||
              JSON.stringify(journal.read())!==JSON.stringify(previous))return '';
          const record=queueSaves[pane]={scope,attempt,status:'saving'};
          journal.save(next,previous).then(()=>{
            record.status=JSON.stringify(journal.read())===JSON.stringify(next)?'saved':'failed';
          }).catch(()=>{record.status='failed';});
          return 'saving';
        }catch{return '';}
      },
      terminalSlot(route){
        const {host,id,handle,action,terminal,account,gateway,cwd}=route||{};
        const uuid=/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
        if(!uuid.test(id)||!uuid.test(handle)||!uuid.test(terminal)||!host||
           !/^[a-f0-9]{64}$/.test(account)||!/^[a-f0-9]{64}$/.test(gateway)||!cwd)return '';
        const key=host+'|'+id,session=workbench.sessions.get(key);
        if(!session||session.host!==host||session.id!==id)return '';
        const record='pty:'+session.key,scope=JSON.stringify([gateway,account,cwd]);
        const owns=()=>session.nativeTerminal?.handle===handle&&session.nativeTerminal.scope===scope&&
          session.nativeTerminal.terminal===terminal;
        if(action==='release'){
          if(owns())delete session.nativeTerminal;
          return 'released';
        }
        if(workbench.current!==session||app.hidden||document.hidden||document.querySelector('dialog[open]')||
           !matchesStartup('codex',host,id)||!terminalOwner?.(route)||window.CodeAssistantNative?.canWrite?.()!==true)return '';
        if(session.files.some(tab=>tab.id==='terminal'))return 'web';
        try{
          const saved=sessionStorage.getItem(record),binding=sessionStorage.getItem(record+':binding');
          if(action==='take'){
            if(session.nativeTerminal&&!owns())return '';
            if(saved&&(!uuid.test(saved)||binding!==scope||sessionStorage.getItem(record+':directory')==='home'))return 'web';
            if(!saved){
              sessionStorage.setItem(record+':binding',scope);
              sessionStorage.setItem(record+':directory','project');
              sessionStorage.setItem(record,terminal);
              if(sessionStorage.getItem(record)!==terminal||sessionStorage.getItem(record+':binding')!==scope)return '';
            }
            session.nativeTerminal={handle,scope,terminal:saved||terminal};
            if(saved&&sessionStorage.getItem(record+':pending'))return 'uncertain:'+saved;
            return saved?'existing:'+saved:'reserved:'+terminal;
          }
          if(!owns()||saved!==terminal||binding!==scope)return '';
          if(action==='check')return 'owned';
          if(action==='input'){
            if(sessionStorage.getItem(record+':pending'))return '';
            sessionStorage.setItem(record+':pending',terminal);
            return sessionStorage.getItem(record+':pending')===terminal?'owned':'';
          }
          if(action==='settle'){
            sessionStorage.removeItem(record+':pending');
            return 'settled';
          }
          if(action==='forget'){
            sessionStorage.removeItem(record+':pending');sessionStorage.removeItem(record);sessionStorage.removeItem(record+':binding');
            sessionStorage.removeItem(record+':directory');delete session.nativeTerminal;
            return 'forgotten';
          }
        }catch{}
        return '';
      },
      sideLifecycle(route){
        const {host,parent,account,gateway,attempt,action,id,version,closeVersion}=route||{};
        const root=workbench.current,ending=action==='end-temporary';
        const uuid=/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
        const current=()=>!!root&&workbench.current===root&&root.access?.canUseSideChat===true&&root.host===host&&
          root.id===parent&&matchesStartup('codex',host,parent)&&!app.hidden&&!document.hidden&&
          !document.querySelector('dialog[open]')&&window.CodeAssistantNative?.canWrite?.()===true;
        if(!current()||!manageSide||sideEditor||sideMutation?.status==='waiting'||sideMutation?.attempt===attempt||
           !uuid.test(attempt)||!uuid.test(parent)||!/^[a-f0-9]{64}$/.test(account)||!/^[a-f0-9]{64}$/.test(gateway)||
           !/^[a-f0-9]{24}$/.test(version)||!['create','create-temporary','end-temporary'].includes(action)||
           (ending?(!uuid.test(id)||id===parent||!/^[a-f0-9]{24}$/.test(closeVersion)):(id||closeVersion)))return false;
        const task=manageSide(route,current);
        if(!task)return false;
        const job=sideMutation={attempt,status:'waiting'};
        task.then(result=>{
          job.status=result?.parentId===parent&&result.host===host&&uuid.test(result.id)&&result.id!==parent?
            (ending?(result.id===id&&result.closed===true?'closed':'unknown'):
              (!!result.temporary===(action==='create-temporary')?result.id:'unknown')):'unknown';
        },()=>{job.status='unknown';});
        return true;
      },
      sideResult(attempt){return sideMutation?.attempt===attempt?sideMutation.status:'unknown';},
      sideEditor(key,handle,route,action,payload){
        const {host,id,parent,account,gateway,temporary}=route||{};
        const blocked=JSON.stringify({status:'blocked'});
        if(action==='leave')return JSON.stringify({status:releaseSide(key,handle)?'closed':'gone'});
        const root=workbench.current;
        const current=()=>!!root&&workbench.current===root&&root.access?.canUseSideChat===true&&root.host===host&&
          root.id===parent&&id!==parent&&matchesStartup('codex',host,parent)&&!app.hidden&&!document.hidden&&
          !document.querySelector('dialog[open]')&&window.CodeAssistantNative?.ownsSide?.(key,host,id)===true;
        if(!current()||!/^([0-9a-f]{8})(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(handle)||
           !/^[a-f0-9]{64}$/.test(gateway)||typeof temporary!=='boolean'||
           (temporary?account!=='temporary:'+id:!/^[a-f0-9]{64}$/.test(account)))return blocked;
        const matches=owner=>owner.key===key&&owner.handle===handle&&owner.root===root&&
          owner.host===host&&owner.id===id&&owner.gateway===gateway&&owner.account===account&&owner.temporary===temporary;
        if(action==='controlStatus'){
          return JSON.stringify({status:childControl&&matches(childControl)&&childControl.version===payload?.version?
            childControl.status:'unknown'});
        }
        if(action==='control'){
          const version=payload?.version;
          if(!sideControl||sideEditor||!['interrupt-turn','reply-request'].includes(payload?.action)||window.CodeAssistantNative.canWrite?.()!==true||
             childControl?.status==='sending'||childControl?.version===version||!/^[a-f0-9]{24}$/.test(version))return blocked;
          const task=sideControl(route,payload,current);
          if(!task)return blocked;
          const attempt=childControl={key,handle,root,host,id,account,gateway,temporary,version,status:'sending'};
          task.then(result=>{
            attempt.status=result?.version===version&&result.id===id&&result.turnId===payload.turnId&&
              result.status===(payload.action==='interrupt-turn'?'requested':'submitted')?'requested':'unknown';
          },()=>{attempt.status='unknown';});
          return JSON.stringify({status:'sending'});
        }
        if(action==='open'){
          if(sideEditor||window.CodeAssistantNative.canWrite?.()!==true)return blocked;
          // A user gesture may select the existing child view. Never create a runtime or change the main chat.
          if(!root.files.some(tab=>tab.id==='side:'+id)){
            workbench.openSideConversation(root,{id,host,parentId:parent,temporary});
          }
          const child=root.files.find(tab=>tab.id==='side:'+id)?.conversation;
          if(!child||child.session!==root||child.id!==id||child.host!==host||!!child.chat.temporary!==temporary)return blocked;
          const changeModel=(payload,valid)=>sideControl?.(route,payload,()=>current()&&valid());
          sideEditor={key,handle,root,host,id,account,gateway,temporary,child,current,changeModel};
        }
        const owner=sideEditor;
        if(!owner||!matches(owner)||!owner.current())return blocked;
        const answer=owner.child.nativeEdit(owner,action,payload);
        return JSON.stringify(answer);
      },
      changeModel(handle,host,session,gateway,account,version,catalog,model,effort){
        if(!changeModel||!handle||!account||!gateway||!model||typeof effort!=='string'||
           !/^[a-f0-9]{24}$/.test(catalog)||!(window.BridgeOfflineComposer?.editorRevision?.(handle)>0))return false;
        return issueControl(host,session,version,()=>changeModel(host,session,gateway,account,version,catalog,model,effort),
          result=>result?.status==='applied'&&result.version===version);
      },
      stopTurn(host,session,gateway,account,turn,version){
        if(!interruptTurn||!turn||!account||!gateway)return false;
        return issueControl(host,session,version,()=>interruptTurn(host,session,gateway,account,turn,version),
          result=>result?.status==='requested'&&result.turnId===turn);
      },
      replyRequest(host,session,gateway,account,id,version,response){
        if(!replyRequest||!id||!account||!gateway)return false;
        return issueControl(host,session,version,()=>replyRequest(host,session,gateway,account,id,version,response),
          result=>result?.status==='submitted'&&result.version===version);
      },
      controlStatus(version){return control?.version===version?control.status:-1;},
      canEditSession(provider,host,session){
        return !!window.CodexBridgeNativeOffline&&!!window.BridgeOfflineComposer&&!app.hidden&&!document.hidden&&
          matchesStartup(provider,host,session);
      },
      takeEditor(handle,provider,host,session,account,gateway){
        if(app.hidden||document.hidden||document.querySelector('dialog[open]')||
           !window.CodexBridgeNativeOffline||!window.BridgeOfflineComposer||
           !/^[a-f0-9]{64}$/.test(account)||!/^[a-f0-9]{64}$/.test(gateway))return false;
        const route={provider,host,session};
        return window.BridgeOfflineComposer.takeEditor(handle,route,editorOwner?.(route,account,gateway));
      },
      applicationIcons(gateway,identity){
        if(!settingsOwner(gateway,identity)||!nav.clientsKnown||nav.statusPending||nav.pending.size||
           nav.choosing||nav.hasUncertain())return null;
        return JSON.stringify(nav.clients.map(({id,name})=>({id,name,visible:nav.preference('switch:'+id)})));
      },
      changeApplicationIcon(gateway,identity,id,name,expected,visible){
        if(!settingsOwner(gateway,identity)||typeof visible!=='boolean'||expected!==!visible||
           !nav.clientsKnown||nav.statusPending||nav.pending.size||nav.choosing||nav.hasUncertain()||
           typeof id!=='string'||typeof name!=='string'||!id||!name||
           nav.clients.filter(row=>row.id===id).length!==1||
           !nav.clients.some(row=>row.id===id&&row.name===name)||
           nav.preference('switch:'+id)!==expected)return false;
        const box=by('appearance-switch-'+id);
        if(!box||box.type!=='checkbox'||!nav.switchPreferences.contains(box))return false;
        // Presentation only. Reuse the existing preference and render path.
        // No client activation, enable/disable, or navigation is performed.
        if(nav.preference('switch:'+id,visible)!==visible)return false;
        box.checked=visible;nav.paint();
        return nav.preference('switch:'+id)===visible;
      },
      hiddenApplications(){
        if(app.hidden||document.hidden)return null;
        return JSON.stringify(nav.managementClients().filter(row=>!nav.preference('switch:'+row.id)).map(row=>row.id));
      },
      showCreate(entry,host){
        const allowed=()=>!app.hidden&&!document.hidden&&!document.querySelector('dialog[open]')&&
          nav.clientsKnown&&!nav.pendingChatLink&&nav.managementClients().some(row=>
            row.id===entry&&row.enabled&&row.capabilities?.create!==false);
        const instance=isCodexEntry(entry);
        if(typeof entry!=='string'||!entry||host!==(instance?entry:'local')||!allowed()||
          !nav.preference('switch:'+entry)||entry.startsWith('wsl:')&&!nav.preference('switch:codex'))return false;
        this.cancel();drawer(false,true);
        const ready=nav.choose(entry,{activate:false,loadList:false}),revision=nav.revision,generation=view.generation;
        ready.then(()=>{
          const selected=nav.provider==='codex'?nav.codexEntry||'codex':nav.provider;
          if(!allowed()||nav.revision!==revision||generation!==view.generation||selected!==entry||
            view.previewOnly||createChat.disabled){
            toast(local('应用状态已变化，请重新选择','The app changed. Select it again.'));return;
          }
          if(nav.provider==='codex')return createCodex(entry);
          return view.create();
        }).catch(toast);
        return true;
      },
      deliveryIdle(gateway,identity){
        return !!settingsOwner(gateway,identity)&&settings.deliveryIdle()&&window.CodeAssistantNative?.canWrite?.()===true;
      },
      estimateSite(gateway,identity,id){
        const owner=settingsOwner(gateway,identity);
        if(!owner||typeof id!=='string'||!/^[a-f0-9-]{36}$/i.test(id)||id===siteUsage?.id)return false;
        const attempt=siteUsage={owner,id,bytes:-2};
        const finish=bytes=>{
          if(siteUsage!==attempt)return;
          attempt.bytes=settingsOwner(gateway,identity)===owner&&bytes!==null?bytes:-1;
        };
        settings.siteBytes().then(finish,()=>finish(null));
        return true;
      },
      siteEstimate(gateway,identity,id){
        if(!siteUsage||siteUsage.id!==id||siteUsage.owner!==settingsOwner(gateway,identity))return -1;
        return siteUsage.bytes;
      },
      preferences(gateway,identity){
        if(!settingsOwner(gateway,identity))return null;
        return JSON.stringify(settings.snapshot());
      },
      updatePreference(gateway,identity,id,key,expected,value){
        const owner=settingsOwner(gateway,identity);
        if(!owner||preferenceWrite?.status==='saving'||preferenceWrite?.id===id||
           typeof id!=='string'||!/^[a-f0-9-]{36}$/i.test(id))return false;
        const attempt=preferenceWrite={id,status:'saving'};
        const valid=()=>settingsOwner(gateway,identity)===owner&&preferenceWrite===attempt;
        settings.update(key,expected,value,valid).then(status=>{attempt.status=status;},()=>{attempt.status='unknown';});
        return true;
      },
      preferenceStatus(id){return preferenceWrite?.id===id?preferenceWrite.status:'unknown';},
      showSettings(section,channel){
        if(app.hidden||document.hidden||document.querySelector('dialog[open]')||
           section!==undefined&&(!Number.isInteger(section)||section<0||section>8))return false;
        this.cancel();drawer(false,true);return settings.open(section,section!==undefined,channel);
      },
      cancel(){manual=true;pending=null;},
      clientsReady(){
        const list=pending;pending=null;
        if(list&&list.client===nav.activeClient())this.ready(list.provider,list.rows);
      },
      ready(provider,rows){
        if(!cold||manual||app.hidden||provider!==nav.provider||active()||
          document.hidden||nav.pendingChatLink||location.hash)return;
        if(!nav.clientsKnown){pending={provider,rows,client:nav.activeClient()};return;}
        if(!nav.managementClients().some(c=>c.id===nav.activeClient()&&c.enabled))return;
        cold=false;
        let mode;
        try{mode=localStorage.getItem('ca-start')||'';}catch{return;}
        const first=(!mode||mode==='recent')&&latest(rows);
        const client=nav.activeClient(),cache=window.BridgeChatSyncCache,owner=cache?.owner;
        const host=provider==='codex'?first?.host||'local':'local';
        const eligible=mode==='recent'&&owner&&first&&!first.temporary&&!first.attachedParent&&
          !first.attachedParentId&&!first.parentId&&!first.sideChat&&!first.orphanedSideChat;
        const hint=eligible?{client,sessionId:JSON.stringify([provider,host,first.id])}:null;
        let settled=false;
        const mirrored=saveStartup(mode,false,()=>!settled&&!manual&&!document.hidden&&!nav.pendingChatLink&&
          provider===nav.provider&&client===nav.activeClient()&&localStorage.getItem('ca-start')===mode?hint:null).catch(()=>false);
        if(!first)return;
        const opened=provider==='codex'?openChat(first.id,host,true):view.open(first.id,{passive:true});
        opened.catch(toast);
        if(!eligible)return;
        const finish=()=>{
          settled=true;
          if(cache.owner===owner&&window.CodexBridgeNativeOffline)cache.event('startupSettled').catch(()=>{});
        };
        opened.then(finish,finish);
        // The hint follows the one successful automatic selection. Independent
        // native checks decide whether an archive record can be indexed.
        Promise.all([opened,mirrored]).then(([,saved])=>{
          if(!saved||manual||document.hidden||app.hidden||nav.pendingChatLink||owner!==cache.owner||
             client!==nav.activeClient()||provider!==nav.provider||!active()||localStorage.getItem('ca-start')!=='recent')return;
          if(!matchesStartup?.(provider,host,first.id))return;
          return cache.event('startupCandidate',hint);
        }).catch(()=>{});
      }
    };
  }
  // Re-evaluate reused rows, including pages that only change turn metadata.
  function answerActions(nodes,turns,byKey,hasMore,canQuote){
    const final=new Map(),continued=new Set();
    for(const turn of turns.values()){
      if(turn.status!=='completed'||!turn.id||turn.rows.some(({row})=>row.turnCompletionKnown===false||row.turnError||row.role==='error'))continue;
      if(hasMore&&turn.rows[0].index===0&&!turn.rows.some(({row})=>row.originalQuestion||row.role==='user'&&row.interaction!=='response'))continue;
      const parts=[];
      for(const {row,key} of turn.rows){
        if(row.role==='fileChanges'||row.fileSummary)continue;
        if(!chatFinalAnswer(row)||row.kind==='plan'){parts.length=0;continue;}
        parts.push(byKey.get(key));
      }
      if(!parts.length||parts.some(n=>!n?.__answerSource||n.hidden))continue;
      final.set(parts.at(-1),parts);
      for(const part of parts.slice(1))continued.add(part);
    }
    for(const node of nodes){
      if(!node.__answerActions)continue;
      node.classList.toggle('ca-continuation',continued.has(node));
      const parts=final.get(node);
      const [copy,quote]=node.__answerActions;
      if(copy.hidden===!!parts)copy.hidden=!parts;
      if(quote.hidden===!!(parts&&canQuote))quote.hidden=!(parts&&canQuote);
      if(parts&&node.__answerParts?.length===parts.length&&parts.every((part,index)=>part===node.__answerParts[index]))continue;
      node.__answerParts=parts;
      node.__answerText=parts?async()=>{
        const texts=[];
        for(const part of parts){
          const text=await part.__answerSource();
          if(typeof text!=='string'||!part.isConnected||node.__answerParts!==parts)throw Error(BridgeI18n.t('读取完整正文失败，请重试'));
          texts.push(text);
        }
        return texts.join('\n\n');
      }:null;
    }
  }
  // Disclosure, relayout and paged history can reuse the previous metadata.
  // Only a new live snapshot may restore a status after losing the route.
  let statusGeneration=0;
  const statusSnapshots=new WeakMap();
  function acceptStatus(container,meta){
    if(online&&container&&meta&&!document.hidden&&navigator.onLine!==false&&window.BridgeChatForeground!==false&&!window.OfflineChatReader?.enabled)
      statusSnapshots.set(container,{meta,generation:statusGeneration});
  }
  function invalidateStatus(root=document){
    if(!online)return;
    if(root===document)statusGeneration++;
    else if(root)statusSnapshots.delete(root);
    for(const item of root?.querySelectorAll?.('.ca-task-status')||[]){
      item.hidden=true;item.textContent='';
    }
  }
  if(online){
    for(const name of ['offline','pagehide','bridge-private-ready','bridge-private-paused'])window.addEventListener(name,()=>invalidateStatus());
    document.addEventListener('visibilitychange',()=>{if(document.hidden)invalidateStatus();});
    document.addEventListener('bridge-hot-offline',()=>invalidateStatus());
  }
  function taskStatus(container,meta,rows,live){
    const snapshot=statusSnapshots.get(container);
    if(!live||snapshot?.generation!==statusGeneration||snapshot.meta!==meta||document.hidden||navigator.onLine===false||window.BridgeChatForeground===false||
       window.OfflineChatReader?.enabled||meta.loadingHistory||meta.connected===false)return;
    const task=meta.liveActivity;
    const last=rows.findLast(row=>row.kind!=='syncProcessPage'&&!row.fileSummary);
    let state='';
    if(meta.requests?.length)state='waiting';
    else if(meta.status==='active'&&(!meta.turnStatus||meta.turnStatus==='inProgress')){
      if(task&&(!last||String(last.turnId)===String(task.turnId)))state=task.phase;
      else if(!task&&last?.turnStatus==='inProgress'&&(!meta.turnId||meta.turnId===last.turnId)){
        if(last.role==='user'||chatActivityKind(last)==='reasoning'&&!['failed','completed'].includes(last.status)||
           last.role==='assistant'&&last.phase==='commentary'&&last.status==='completed')state='thinking';
        else if(chatActivityKind(last)==='tool'&&['inProgress','running','pending'].includes(last.status))state='tool';
        else if(last.role==='assistant'&&last.text?.trim())state='output';
        else state='running';
      }
    }
    const text={thinking:local('思考中','Thinking'),tool:local('正在执行工具','Running a tool'),
      waiting:local('等待你的确认','Waiting for your confirmation'),running:local('执行中','Running')}[state];
    if(!text)return;
    const item=container.__taskStatus??=document.createElement('div');
    item.className='ca-task-status';item.setAttribute('role','status');item.setAttribute('aria-live','polite');
    item.dataset.key='ca-task-status';item.hidden=false;
    if(item.textContent!==text)item.textContent=text;
    return item;
  }
  return {measureChat,saveStartup,answerActions,taskStatus,acceptStatus,invalidateStatus,enabled,online,workspaces,workspaceRows,workspaceMeta,latest,mount,observeProcess,newMessages,listTime,icon,activity,timeline,effortControl,codeTools,thumbnail,file};
})();
