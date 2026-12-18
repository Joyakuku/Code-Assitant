'use strict';
// Keep the existing form controls and change handlers, including their draft and sync semantics.
function AssistantSettings({local:L,button,node,logo,nav,view,by,native,call,computerRows,refreshHost,toast,toolbar,transferRequest}){
  const items=[
    ['settings','通用','General'],['theme','外观与显示','Appearance'],['chat','对话与输入','Chat and input'],
    ['computer','电脑与连接','Computers'],['apps','应用管理','Applications'],['user','账号与中转','Accounts and relay'],
    ['bell','通知','Notifications'],['data','数据与存储','Data and storage'],['info','关于','About']
  ];
  const dialog=node('dialog','ca-settings'),header=node('header','ca-top'),body=node('div','ca-body');
  dialog.id='ca-preferences';dialog.setAttribute('aria-label',L('设置','Settings'));
  const menu=node('nav','ca-categories'),right=node('div','ca-details');
  let selected=0;
  function back(){
    if(dialog.classList.contains('ca-small')&&dialog.classList.contains('ca-drilled')){
      notifications.hide();dialog.classList.remove('ca-drilled');menu.children[selected].focus();
    }else dialog.close();
  }
  header.append(button(L('返回','Back'),back,'back',true),node('h1','',L('设置','Settings')));
  body.append(menu,right);dialog.append(header,body);document.body.append(dialog);
  dialog.oncancel=e=>{e.preventDefault();back();};
  const pages=items.map(([icon,zh,en],index)=>{
    menu.append(button(L(zh,en),()=>show(index),icon));
    const page=node('section','ca-page');page.hidden=true;
    page.append(node('h2','',L(zh,en)));right.append(page);return page;
  });
  function show(index,enter=true){
    if(selected===6&&index!==6)notifications.hide();
    selected=index;
    pages.forEach((p,i)=>{p.hidden=index!==i;menu.children[i].setAttribute('aria-current',String(index===i));});
    dialog.classList.toggle('ca-drilled',enter);
    if(index===6&&dialog.open){window.loadNotificationDefaults?.();notifications.show();}
    if(index===4&&dialog.open)nav.refresh().catch(error=>toast(error.message));
    if(index===7&&dialog.open)refreshUsage();
    refresh();
  }
  function resize(){
    dialog.classList.toggle('ca-small',AssistantLayout.singlePane(menu));
  }
  new ResizeObserver(resize).observe(dialog);
  const action=(index,label,fn,symbol)=>pages[index].append(button(label,fn,symbol));
  const note=(index,text)=>pages[index].append(node('p','ca-note',text));
  function move(index,id,selector){
    const control=by(id);if(control)pages[index].append(selector?control.closest(selector):control);
  }
  let savingStartup=false;
  async function writeStartup(mode,valid){
    if(savingStartup||!['empty','recent'].includes(mode)||!valid())return 'blocked';
    savingStartup=true;startup.disabled=true;
    try{
      // Commit the restrictive half first. Never opt into history after the
      // selected computer changed or a newer blank choice arrived.
      const before=localStorage.getItem('ca-start');
      if(mode==='empty')localStorage.setItem('ca-start',mode);
      const mirrored=await window.AssistantSurface.saveStartup(mode,true);
      if(!valid())return 'unknown';
      if(mode==='recent'){
        if(localStorage.getItem('ca-start')!==before)return 'unknown';
        if(!mirrored&&window.CodexBridgeNativeOffline)return 'unknown';
        localStorage.setItem('ca-start',mode);
      }
      return mirrored||!window.CodexBridgeNativeOffline?'applied':'partial';
    }catch{return 'unknown';}
    finally{
      savingStartup=false;startup.disabled=false;
      try{startup.value=localStorage.getItem('ca-start')||'recent';}catch{}
    }
  }
  function choice(index,title,key,options,apply){
    const label=node('label','ca-choice',title),select=node('select','');
    for(const [value,name] of options){
      const option=node('option','',name);option.value=value;select.add(option);
    }
    const saved=localStorage.getItem(key);
    select.value=options.some(([value])=>value===saved)?saved:options[0][0];
    select.onchange=async()=>{
      if(key!=='ca-start'){localStorage.setItem(key,select.value);apply?.(select.value);return;}
      const owner=window.BridgeChatSyncCache?.owner;
      const result=await writeStartup(select.value,()=>owner===window.BridgeChatSyncCache?.owner);
      if(result==='partial')toast(L('启动方式仅保存在当前网页','Startup preference saved only on this page'));
      else if(result!=='applied')toast(L('未能完整保存启动方式，请核对设置','Check the startup preference before trying again.'));
    };
    label.append(select);pages[index].append(label);if(key==='ca-leading')apply(select.value);
    return select;
  }
  move(0,'appearance-language','label');
  const startup=choice(0,L('启动时','On startup'),'ca-start',[['recent',L('最近活动的对话','Most recent conversation')],['empty',L('空白工作台','Empty workspace')]]);
  action(0,L('刷新页面','Reload'),()=>location.reload());
  action(0,L('会话诊断','Session diagnostics'),()=>by('open-session-diagnostics').click());
  move(1,'appearance-theme','label');
  move(1,'appearance-accent','fieldset');
  move(1,'appearance-list-font','fieldset');
  const preview=node('div','ca-preview',L('你好，今天想做什么？','What would you like to build?'));
  pages[1].append(preview);
  const leading=choice(1,L('正文行距','Line height'),'ca-leading',[['1.65',L('标准','Standard')],['1.45',L('紧凑','Compact')],['1.9',L('宽松','Relaxed')]],
    value=>document.documentElement.style.setProperty('--ca-leading',value));
  const content=by('appearance-font').closest('fieldset');
  for(const id of ['appearance-font','appearance-code']){
    const input=by(id);
    pages[1].append(content.querySelector('label[for="'+id+'"]'),input);
  }
  const sample=()=>{preview.style.fontSize=by('appearance-font').value+'px';};
  by('appearance-font').addEventListener('input',sample);
  move(1,'appearance-reset');
  pages[2].append(content);
  move(2,'appearance-file-thumbnails','fieldset');
  const options=node('fieldset','appearance-section');
  options.append(node('legend','',L('执行详情','Execution details')));
  const heightLabel=node('label','range-label'),height=node('input',''),amount=node('output','');
  height.type='range';height.min='20';height.max='60';height.id='ca-process-height';
  heightLabel.htmlFor=height.id;
  heightLabel.append(node('span','',L('最大高度','Maximum height')),amount);options.append(heightLabel,height);
  const toggles=new Map();
  const currentLayout=()=>[...by('app').querySelectorAll('[data-chat-layout]')].find(el=>el.clientWidth&&el.clientHeight)?.dataset.chatLayout||'narrow';
  function updateDetail(key,value){
    const prefs=window.BridgeAppearance.get();
    prefs.chatLayouts[currentLayout()][key]=value;window.BridgeAppearance.commit(prefs);
    refreshDetails();
  }
  for(const [key,label] of [['limit',L('限制详情高度','Limit height')],['codeWrap',L('执行输出自动换行','Wrap tool output')],['inputOpen',L('展开命令','Expand commands')],['outputOpen',L('展开输出','Expand output')]]){
    const line=node('label','display-option'),box=node('input','');
    box.type='checkbox';line.append(node('span','',label),box);toggles.set(key,box);
    if(key==='limit')options.insertBefore(line,heightLabel);else options.append(line);
    box.onchange=()=>key==='limit'?updateDetail('processHeight',box.checked?24:0):updateDetail(key,box.checked);
  }
  height.oninput=()=>{amount.textContent=height.value+'%';};
  height.onchange=()=>updateDetail('processHeight',Number(height.value));
  function refreshDetails(){
    const pref=window.BridgeAppearance.get().chatLayouts[currentLayout()];
    for(const [key,box] of toggles)box.checked=key==='limit'?!!pref.processHeight:pref[key];
    heightLabel.hidden=height.hidden=!pref.processHeight;
    height.value=pref.processHeight||24;amount.textContent=height.value+'%';
  }
  pages[2].append(options);
  action(2,L('自定义对话样式','Customize chat'),()=>window.BridgeChatCustomization?.open());
  action(2,L('编辑输入工具栏','Edit input toolbar'),()=>toolbar().edit(dialog));
  const tools=node('fieldset','appearance-section');
  tools.append(node('legend','',L('输入工具栏','Input toolbar')));
  const quickTools=new Map();
  for(const [id,label] of [['context',L('上下文使用量','Context usage')],['model',L('模型与思考强度','Model and effort')]]){
    const line=node('label','display-option'),box=node('input','');
    box.type='checkbox';line.append(node('span','',label),box);quickTools.set(id,box);tools.append(line);
    box.onchange=()=>{
      const preferences=toolbar().preferences;
      try{
        if(box.checked)preferences.moveTool(id,id==='model'?'bottomLeft':'bottomRight',1);
        else preferences.setDisplay(id,'hidden');
      }catch(error){box.checked=!box.checked;toast(error.message);}
    };
  }
  pages[2].append(tools);
  const sendLabel=node('label','ca-choice',L('发送方式','Send mode')),send=node('select','');
  sendLabel.append(send);pages[2].append(sendLabel);
  send.onchange=()=>{
    const mode=toolbar().controls.sendMode;
    mode.value=send.value;mode.dispatchEvent(new Event('change',{bubbles:true}));
  };
  action(2,L('发送管理','Manage messages'),()=>by('open-message-management').click());
  const computers=node('div','ca-computers');pages[3].append(computers);
  action(3,L('重新授权私网','Authorize again'),()=>call('reauthorize'));
  action(3,L('清除本机私网身份','Clear private identity'),()=>call('forget'));
  pages[3].lastChild.classList.add('ca-danger');
  note(4,L('管理客户端和接入实例。关闭接入时可选择保留或退出电脑应用。','Manage clients and instances. Disconnecting lets you keep or quit the desktop app.'));
  const apps=node('div','ca-apps'),notice=node('p','ca-note');
  const display=nav.switchPreferences;
  display.querySelector('legend').replaceWith(node('legend','',L('侧栏应用图标','Sidebar app icons')));
  by('appearance-swipe-clients').closest('label').remove();
  pages[4].append(apps,notice,display);
  nav.manager={inline:true,dialog,list:apps,note:notice,open:()=>open(4)};
  note(5,L('尚未配置','Not configured'));
  const permission=node('small',''),alerts=node('input','');
  alerts.type='checkbox';alerts.setAttribute('role','switch');
  alerts.onclick=e=>{e.preventDefault();call('alerts');};
  const reminder=node('label','display-option'),caption=node('span','',L('前台任务提醒','Foreground task alerts'));
  caption.append(permission);reminder.append(caption,alerts);
  pages[6].append(node('h3','',L('系统通知','System notifications')),reminder);
  move(6,'notification-requests','fieldset');
  pages[6].append(node('h3','',L('第三方通知','Notification channels')));
  const master=node('input',''),masterLabel=node('label','display-option');
  master.type='checkbox';master.id='ca-notify-all';master.disabled=true;master.setAttribute('role','switch');
  masterLabel.append(node('span','',L('网关总开关 · 关闭后保留渠道配置','Gateway delivery · keeps channel settings when off')),master);
  pages[6].append(masterLabel);
  move(6,'notification-common-save','fieldset');
  const channels=node('div','notification-channel-list');
  channels.append(...document.querySelectorAll('[data-notification-channel]'));
  pages[6].append(channels);
  const notifications=mountNotificationChannels(dialog,()=>open(6));
  action(7,L('查看离线记录','Offline history'),()=>call('records'));
  const cacheUsage=node('p','ca-note');cacheUsage.setAttribute('role','status');pages[7].append(cacheUsage);
  let usageRevision=0;
  async function siteBytes(){
    const estimate=await navigator.storage?.estimate?.();
    return Number.isSafeInteger(estimate?.usage)&&estimate.usage>=0?estimate.usage:null;
  }
  async function refreshUsage(){
    const revision=++usageRevision;
    cacheUsage.hidden=true;
    try{
      const usage=await siteBytes();
      if(revision!==usageRevision||usage===null)return;
      cacheUsage.textContent=L('本站本地存储估算','Estimated site storage')+' · '+(usage/1048576).toFixed(1)+' MiB';
      cacheUsage.hidden=false;
    }catch{if(revision===usageRevision)cacheUsage.hidden=true;}
  }
  for(const id of ['history-transfer-open','transfer-usage'])move(7,id);
  window.BridgeFileActions?.mountSettings(pages[7],transferRequest,{ready:()=>dialog.open&&!by('app').hidden});
  move(7,'transfer-clear');by('transfer-clear')?.classList.add('ca-danger');
  const about=node('div','ca-about'),version=node('small','');
  about.append(logo(),node('strong','','Code Assitant'),version);pages[8].append(about);
  note(8,L('通过私网连接电脑，继续编程对话。','Continue coding conversations over your private network.'));
  action(8,L('开源许可','Open source licenses'),()=>call('licenses'));
  function refresh(){
    if(!dialog.open)return;
    const snap=native();
    version.textContent=snap.version||'';
    alerts.checked=!!snap.alerts;
    permission.textContent=snap.permission==null?L('权限状态未知','Permission unknown'):snap.permission?L('已允许系统通知','Notifications allowed'):L('未允许系统通知','Notifications not allowed');
    if(selected===2){
      refreshDetails();
      for(const [id,box] of quickTools)box.checked=toolbar().preferences.value.display[id]!=='hidden';
      const mode=toolbar().controls.sendMode;
      send.replaceChildren(...Array.from(mode.options,o=>o.cloneNode(true)));
      send.value=mode.value;send.disabled=mode.disabled;sendLabel.hidden=!send.options.length;
    }
    if(selected===3){refreshHost();computerRows(computers,true);}
    if(selected===4)nav.renderManager();
    sample();
  }
  document.addEventListener('close',event=>{
    if(!dialog.open||event.target===dialog)return;
    if(selected===4||selected===2)refresh();
    if(selected===7)refreshUsage();
  },true);
  // These controls retain their original change handlers and storage
  // owners. No arbitrary DOM ids, commands or notification data cross over.
  const controls=new Map([
    ['theme',by('appearance-theme')],['fontSize',by('appearance-font')],['codeSize',by('appearance-code')],
    ['leading',leading],['startup',startup],['showReasoning',by('appearance-reasoning')],
    ['showProcess',by('appearance-process')],['showToolImages',by('appearance-tool-images')],
    ['showFileThumbnails',by('appearance-file-thumbnails')]
  ]);
  const valueOf=el=>el.type==='checkbox'?String(el.checked):el.value;
  const layoutFields=new Map();
  for(const suffix of ['Narrow','Wide'])for(const field of ['processHeight','fontSize','codeSize','inputOpen','outputOpen','codeWrap','processDefault']){
    layoutFields.set((field==='processHeight'?'process':field)+suffix,{layout:suffix.toLowerCase(),field});
  }
  function snapshot(){
    const data=Object.fromEntries([...controls].map(([key,el])=>[key,valueOf(el)]));
    const mode=localStorage.getItem('ca-start');
    data.startup=['empty','recent'].includes(mode)?mode:'';
    const spacing=localStorage.getItem('ca-leading');
    data.leading=[...leading.options].some(option=>option.value===spacing)?spacing:'1.65';
    const prefs=window.BridgeAppearance.get(),layouts=prefs.chatLayouts;
    for(const key of ['listFontSize','listDensity','listSessionGap','listHeaderGap'])data[key]=String(prefs[key]??'auto');
    for(const [key,{layout,field}] of layoutFields)data[key]=String(layouts[layout][field]??'auto');
    return data;
  }
  async function update(key,expected,value,valid){
    if(['listFontSize','listDensity','listSessionGap','listHeaderGap'].includes(key)){
      if(!valid()||snapshot()[key]!==expected||typeof value!=='string')return 'blocked';
      const automatic=value==='auto'&&['listSessionGap','listFontSize'].includes(key);
      if(key==='listDensity'){
        if(!['compact','standard','relaxed'].includes(value))return 'blocked';
      }else if(!automatic&&(!/^(0|[1-9][0-9]?)$/.test(value)||
        (key==='listFontSize'?Number(value)<10||Number(value)>28:Number(value)>40)))return 'blocked';
      const prefs=window.BridgeAppearance.get();
      prefs[key]=key==='listDensity'?value:automatic?null:Number(value);
      window.BridgeAppearance.commit(prefs);
      if(!valid()||snapshot()[key]!==value)return 'unknown';
      return JSON.parse(localStorage.getItem('bridge-appearance')||'{}')[key]===prefs[key]?'applied':'partial';
    }
    if(layoutFields.has(key)){
      if(!valid()||snapshot()[key]!==expected||typeof value!=='string')return 'blocked';
      const {layout,field}=layoutFields.get(key),prefs=window.BridgeAppearance.get();
      let next;
      if(field==='processHeight'){
        if(!/^(0|[2-5][0-9]|60)$/.test(value))return 'blocked';
        next=Number(value);
      }else if(field==='fontSize'||field==='codeSize'){
        const range=field==='fontSize'?/^(1[0-9]|2[0-9]|3[0-2])$/:/^([89]|1[0-9]|2[0-8])$/;
        if(value!=='auto'&&!range.test(value))return 'blocked';
        next=value==='auto'?null:Number(value);
      }else if(field==='processDefault'){
        if(!['auto','open','closed'].includes(value))return 'blocked';
        next=value;
      }else{
        if(!['true','false'].includes(value))return 'blocked';
        next=value==='true';
      }
      prefs.chatLayouts[layout][field]=next;
      window.BridgeAppearance.commit(prefs);refreshDetails();
      if(!valid()||snapshot()[key]!==value)return 'unknown';
      const saved=JSON.parse(localStorage.getItem('bridge-appearance')||'{}');
      return saved.chatLayouts?.[layout]?.[field]===next?'applied':'partial';
    }
    const el=controls.get(key);
    if(!el||el.disabled||!valid()||snapshot()[key]!==expected||typeof value!=='string')return 'blocked';
    if(el.type==='checkbox'){
      if(!['true','false'].includes(value))return 'blocked';
      el.checked=value==='true';
    }else if(el.type==='range'){
      if(!/^\d{1,2}$/.test(value)||Number(value)<Number(el.min)||Number(value)>Number(el.max))return 'blocked';
      el.value=value;
    }else{
      if(![...el.options].some(option=>option.value===value))return 'blocked';
      if(key==='startup')return writeStartup(value,valid);
      el.value=value;
    }
    if(el.type==='range')el.oninput();else await el.onchange();
    if(!valid()||snapshot()[key]!==value)return 'unknown';
    if(key!=='leading'&&String(JSON.parse(localStorage.getItem('bridge-appearance')||'{}')[key])!==value)return 'partial';
    return 'applied';
  }
  function open(index=0,enter=index!==0,channel){
    if(!Number.isInteger(index)||index<0||index>=items.length)return false;
    if(channel!==undefined&&(index!==6||typeof channel!=='string'||!/^(bark|ntfy|pushplus|webhook:(legacy|[a-f0-9]{32}))$/.test(channel)||
       !notifications.idle()))return false;
    resize();dialog.showModal();show(index,enter);
    if(channel)notifications.editChannel(channel);
    return dialog.open;
  }
  return {dialog,open,back,refresh,snapshot,update,siteBytes,deliveryIdle:notifications.idle};
}
