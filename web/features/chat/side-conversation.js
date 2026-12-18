'use strict';

// A child is an independently subscribed session. Neither its requests nor its
// composer consult the main chat selection. Shared send receipts survive a hide.
class SideConversation {
  constructor(bench,session,tab,chat){
    const {host}=session,{id}=chat,identity=listIdentity;
    Object.assign(this,{bench,session,tab,chat,host,id});
    this.valid=()=>!this.disposed&&identity===listIdentity&&bench.sessions.get(session.key)===session&&session.files.includes(tab);
    this.controller=new SessionController(id,host,{request:async(...args)=>{
      try{return await api(...args);}
      catch(error){this.checkExpired(error,args[0]);throw error;}
    },url:sessionUrl,current:()=>this.valid()&&!this.expired});
    this.url=this.controller.url;
    this.key=chatKey(id,host);
    const n=el,root=tab.body;
    const button=(name,label,action)=>{
      const item=bench.button(label,action);item.className='plain sc-'+name;return item;
    };
    this.resume=button('resume','重新连接',()=>this.reconnect());this.resume.hidden=true;
    this.status=n('p','wb-status');this.status.setAttribute('role','status');
    this.error=n('p','error');this.error.setAttribute('role','alert');
    const viewport=n('div','timeline sc-timeline'),container=n('div','sc-messages');
    const older=button('older','查看更早内容'),newer=button('newer','有新内容 ↓');
    older.hidden=newer.hidden=true;
    viewport.append(older,container,newer);
    const requests=n('div','sc-requests'),queue=this.queue=n('div','sc-queue');
    const form=n('form','sc-composer'),tools=n('div','sc-tools'),attachmentList=n('div','attachment-list');
    const message=this.input=n('textarea'),file=n('input');
    message.rows=2;message.maxLength=100000;message.placeholder=t('继续这条聊天…');message.setAttribute('aria-label',t('侧边聊天'));
    message.oninput=()=>this.save();
    message.onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing&&(e.metaKey||e.ctrlKey)){e.preventDefault();form.requestSubmit();}};
    file.type='file';file.multiple=true;file.hidden=true;
    const attach=this.attach=button('attach','添加附件');attach.replaceChildren(AssistantSurface.icon('add'));
    this.model=button('model','模型',()=>this.chooseModel());
    this.stop=button('stop','停止',()=>this.interrupt());
    this.send=button('send','发送');this.send.type='submit';this.send.className='primary sc-send';
    this.manage=button('manage','消息管理',()=>this.management.open());
    this.mode=n('select');this.mode.setAttribute('aria-label',t('发送方式'));
    this.mode.append(new Option(t('完成后发送'),'queue'),new Option(t('补充当前任务'),'steer'));
    this.mode.onchange=()=>this.controls();
    tools.append(attach,this.model,this.mode,this.stop,this.send);
    form.append(attachmentList,file,message,tools,this.error);
    form.onsubmit=event=>{event.preventDefault();this.submit();};
    root.append(this.status,this.resume,viewport,requests,queue,form);
    this.attachments=new ChatAttachments({root:attachmentList,button:attach,input:file,paste:message,drop:form,
      preview:(_,upload)=>hostUrl(this.url('uploads/'+encodeURIComponent(upload)+'/preview')),
      canUpload:()=>this.writable(),upload:(_,upload,data,current)=>uploadAttachment(this.key,upload,data,()=>current()&&this.writable()),
      onChange:()=>this.controls()});
    this.quotes=new ComposerQuotes({messages:container,input:message,container:form,scope:()=>this.scope,
      canQuote:()=>this.valid()&&bench.isVisible(session,tab)&&this.writable(),translate:t,
      onChange:()=>this.save(),onError:text=>this.fail(text),onPrompt:text=>{message.value+=text;this.save();message.focus();}});
    this.workModes={selection:'default',render:()=>this.save()};
    this.approvals=createSessionApprovals({id,host,respond:(_,__,body)=>{
      if(!this.valid()||!this.access.canApprove||!this.view.connected)throw Error(t('聊天已切换'));
      return this.request('respond',body);
    }},requests,new Set(),this.workModes,approvalBusyChange);
    this.management=new MessageManagementBinding({target:()=>this.valid()&&this.scope?{scope:this.scope,drafts:composerDrafts,
      temporary:sessionStorage,temporaryKey:'pending:'+this.key,url:this.url('message-management'),sendUrl:this.url('send'),uuid}:null,
      request:(...args)=>{if(!this.valid())throw Error(t('聊天已切换'));return api(...args);},
      notify:toast,translate:t,onChanged:()=>this.renderQueue()});
    const dialog=this.management.panel.dialog,title=dialog.querySelector('h2');
    title.id='side-management-'+uuid();dialog.setAttribute('aria-labelledby',title.id);
    this.controls();
    this.timeline=new ChatTimeline({elements:{viewport,container,older,newer},url:this.url,
      updates:{kind:'session',provider:'codex',entry:isCodexEntry(host)?host:'',host,id},
      active:()=>this.valid()&&bench.current===session&&!this.expired,
      request:this.controller.request,renderMeta:view=>this.render(view),status:text=>this.fail(text),
      canEdit:()=>false,canQuote:()=>!!this.scope&&this.writable(),renderText:(node,text,files,fullText)=>renderMarkdown(node,text,files,file=>this.timeline.fileUrl(file),{fullText})});
    this.timeline.start();
  }
  checkExpired(error,url){
    const missing=error.status===404&&['timeline','changes'].some(action=>url.split('&')[0]===this.url(action));
    if(!this.valid()||!this.chat.temporary||!(missing||/临时侧边聊天已结束/.test(error.message)))return;
    this.expired=true;this.controls();this.approvals.render([]);this.renderQueue();
    this.fail('临时侧边聊天已结束，请返回主聊天');
  }
  writable(){
    return this.valid()&&!this.expired&&!!this.view?.connected&&!this.view.loadingHistory&&!this.view.activating&&this.access.canSend;
  }
  fail(text){this.error.textContent=t(this.expired&&this.chat.temporary?'临时侧边聊天已结束，请返回主聊天':text);}
  async request(action,body){
    if(!this.valid()||this.expired)throw Error(t('聊天已切换'));
    const result=await this.controller.write(action,body);
    if(!this.valid())throw Error(t('聊天已切换'));
    return result;
  }
  save(){
    const {value:text,selectionStart,selectionEnd}=this.input;
    const draft={text,selectionStart,selectionEnd,quotes:this.quotes.quotes,workMode:this.workModes.selection};
    if(this.scope)return composerDrafts.save(this.scope,draft);
    this.session.sideDrafts??=new Map();this.session.sideDrafts.set(this.id,draft);
  }
  render(view){
    if(!this.valid()||this.expired)return;
    const parent=view.attachedParent;
    if(this.chat.temporary&&!view.loadingHistory&&(!view.temporary||view.draftAccountIdentity!=='temporary:'+this.id||!parent)||
       (view.id&&view.id!==this.id)||(view.host&&view.host!==this.host)||
       (parent&&(parent.host!==this.host||parent.id!==(this.chat.parentId||this.session.id)||parent.available===false))||
       (this.scope&&view.draftAccountIdentity!==this.scope.account&&!view.loadingHistory)){
      this.expired=true;this.controls();this.approvals.render([]);this.fail('聊天或账号已切换，请重新打开消息管理');return;
    }
    this.view=view;this.access=sessionAccess(view.access);
    if(view.temporary)this.chat.temporary=true;
    if(!this.bound&&!view.loadingHistory){
      this.bound=true;
      if(draftGateway&&view.draftAccountIdentity)this.scope={provider:'codex',gateway:draftGateway,account:view.draftAccountIdentity,host:this.host,session:this.id};
      const saved=this.scope?composerDrafts.load(this.scope):this.session.sideDrafts?.get(this.id);
      if(saved){
        this.input.value=saved.text;this.input.setSelectionRange(saved.selectionStart,saved.selectionEnd);
        this.quotes.restore(saved.quotes);this.workModes.selection=saved.workMode==='plan'?'plan':'default';
      }
      this.attachments.open(this.scope?composerDrafts.key(this.scope,'side-attachments'):this.key);
      void this.management.reconcile();
    }
    this.status.textContent=t(view.connectionError||(!view.connected?'历史记录':''));
    this.approvals.render(this.access.canApprove&&view.connected?view.requests||[]:[]);
    this.renderQueue();this.controls();
  }
  renderQueue(){
    const rows=this.view?.submissions||[];
    this.queue.replaceChildren();if(this.expired)return;
    if(this.scope&&(rows.length||this.management.records(this.management.current()).length))this.queue.append(this.manage);
    for(const row of rows){
      const card=el('div','queue-card');card.append(el('strong','',t(row.status==='queued'?'等待当前任务完成':'发送结果待确认')),el('p','',row.text));
      if(row.status==='queued')card.append(this.bench.button('撤回待发送消息',async event=>{
        event.currentTarget.disabled=true;
        try{await this.request('queue',{id:row.id});}catch(e){this.fail(e.message);}
      }));
      this.queue.append(card);
    }
  }
  permitsControl(account,temporary,{action,turnId,requestId}){
    const view=this.view;
    if(!this.writable()||this.nativeOwner||this.sending||this.scope?.account!==account||
       view.draftAccountIdentity!==account||!!view.temporary!==temporary||view.status!=='active'||
       view.attachedParent?.id!==this.session.id||view.attachedParent.host!==this.host||
       !view.attachedParent.available||view.liveActivity?.turnId&&view.liveActivity.turnId!==turnId)return false;
    if(action==='interrupt-turn')return !!this.access.canInterrupt&&!this.stop.disabled;
    const matches=view.requests?.filter(r=>String(r.id)===requestId);
    return !!this.access.canApprove&&matches?.length===1&&matches[0].supported===true;
  }
  releaseNative(owner){
    if(this.nativeOwner!==owner)return;
    this.nativeOwner=null;
    this.input.form.inert=false;
    if(this.valid())this.controls();
  }
  nativeEdit(owner,action,data){
    const blocked={status:'blocked'};
    if(!this.valid()||this.expired||owner.gateway!==draftGateway||this.session!==owner.root||
       this.host!==owner.host||this.id!==owner.id||!owner.current())return blocked;
    if(!this.bound||this.view?.loadingHistory)return {status:'loading'};
    const scope=this.scope,parent=this.view?.attachedParent;
    if(!scope||scope.account!==owner.account||scope.gateway!==owner.gateway||scope.session!==owner.id||
       this.view.draftAccountIdentity!==owner.account||this.view.id!==owner.id||this.view.host!==owner.host||
       parent?.id!==this.session.id||parent.host!==this.host||parent.available!==true||
       !!this.view.temporary!==owner.temporary||this.chat.temporary&&owner.account!=='temporary:'+this.id)return blocked;
    const repository=composerDrafts;
    const pending=()=>repository.pendingRecords(scope,{temporary:sessionStorage,temporaryKey:'pending:'+this.key}).length>0;
    const signature=draft=>repository.canonical([draft?.text||'',draft?.quotes||[],draft?.workMode||'default',draft?.skills||[]]);
    const shown=()=>signature({text:this.input.value,quotes:this.quotes.quotes,workMode:this.workModes.selection});
    const files=()=>this.attachments.draftRows().map(({id,name,size,image,status,sha256})=>
      status==='checking'?{id,name,size,status,sha256}:{id,name,size,status,image:image||null});
    const saved=repository.load(scope);
    if(action==='open'||action==='read'){
      if(this.nativeOwner||this.input.form.inert||this.sending||!this.writable()||!this.attachments.transferable()||
         this.attachments.references().length||shown()!==signature(saved)||pending()||
         window.CodeAssistantNative?.canWrite?.()!==true)return pending()?{status:'pending'}:blocked;
      const draft=this.save();
      if(!draft||repository.canonical(repository.load(scope))!==repository.canonical(draft))return blocked;
      this.nativeOwner=owner;this.input.form.inert=true;
      owner.draft=draft;owner.files=files();
      return {status:'ready',draft,files:owner.files};
    }
    if(this.nativeOwner!==owner)return blocked;
    if(action==='status')return owner.attempt&&owner.attempt===data?.attempt?{status:owner.status}:blocked;
    const same=()=>this.nativeOwner===owner&&this.scope===scope&&this.valid()&&!this.expired&&owner.current()&&
      this.view?.draftAccountIdentity===owner.account&&draftGateway===owner.gateway&&
      repository.canonical(repository.load(scope))===repository.canonical(owner.draft)&&shown()===signature(owner.draft)&&
      repository.canonical(files())===repository.canonical(owner.files);
    if(!same()||data?.revision!==owner.draft.revision)return blocked;
    if(['prepareFile','confirmFile','removeFile','checkFile'].includes(action)){
      if(owner.attempt||this.sending||!this.writable()||pending()||window.CodeAssistantNative?.canWrite?.()!==true||
         repository.canonical(data.before)!==repository.canonical(owner.files))return blocked;
      if(action!=='checkFile'&&!this.attachments.changeNativeFile(action,data.file))return blocked;
      owner.files=files();
      return {status:'files',files:owner.files};
    }
    if(action==='model'){
      const {attempt,version,catalog,model,effort,previousModel,previousEffort,parentAccount}=data;
      const current=()=>same()&&this.writable()&&!this.sending&&!pending()&&this.attachments.ready()&&
        this.view.connected&&!this.view.loadingHistory&&!this.view.activating&&!this.view.preview&&
        this.view.status==='idle'&&this.view.requests?.length===0&&this.view.access?.canChangeModel===true&&
        this.view.attachedParent?.available===true&&this.view.attachedParent.id===this.session.id&&
        this.view.attachedParent.host===this.host&&!!this.view.temporary===owner.temporary&&
        (this.view.model??'')===previousModel&&(this.view.effort??'')===previousEffort&&
        window.CodeAssistantNative?.canWrite?.()===true;
      if(owner.attempt||!owner.changeModel||!current()||!/^[0-9a-f-]{36}$/i.test(attempt)||
         !/^[a-f0-9]{24}$/.test(version)||!/^[a-f0-9]{24}$/.test(catalog)||
         typeof model!=='string'||!model||typeof effort!=='string'||(owner.temporary&&!effort)||
         model===previousModel&&(!effort||effort===previousEffort))return blocked;
      const task=owner.changeModel({action:'model-choice',parentAccount,version,catalog,model,effort},current);
      if(!task)return blocked;
      owner.attempt=attempt;owner.status='sending';
      task.then(result=>{
        owner.status=result?.status==='applied'&&result.version===version&&result.host===owner.host&&
          result.id===owner.id&&result.parentId===owner.root.id&&result.temporary===owner.temporary?'applied':'unknown';
      },()=>{owner.status='unknown';});
      return {status:'sending'};
    }
    if(action==='save'){
      const fields=data.fields;
      if(typeof fields?.text!=='string'||fields.text.length>100000||!Array.isArray(fields.quotes)||
         repository.canonical(ComposerQuotes.normalize(fields.quotes))!==repository.canonical(fields.quotes)||
         !Number.isInteger(fields.selectionStart)||!Number.isInteger(fields.selectionEnd)||fields.selectionStart<0||
         fields.selectionStart>fields.selectionEnd||fields.selectionEnd>fields.text.length||fields.text.includes('\r'))return blocked;
      const draft=repository.save(scope,{...owner.draft,...fields,workMode:owner.draft.workMode,skills:owner.draft.skills});
      if(!draft||repository.canonical(repository.load(scope))!==repository.canonical(draft))return blocked;
      this.input.value=draft.text;this.input.setSelectionRange(draft.selectionStart,draft.selectionEnd);
      this.quotes.restore(draft.quotes);owner.draft=draft;
      return {status:'saved',revision:draft.revision};
    }
    const {mode,turn,attempt}=data||{};
    const authorized=owner.draft;
    const permitted=()=>owner.draft===authorized&&same()&&this.writable()&&this.view.access?.canSend===true&&!this.view.readOnly&&
      !this.view.requests?.length&&this.attachments.ready()&&window.CodeAssistantNative?.canWrite?.()===true&&
      this.view.capabilities?.sendModes?.[mode]!==false&&this.view.capabilities?.[mode]!==false&&
      (mode==='send'?this.view.status==='idle'&&!turn:
        ['steer','queue'].includes(mode)&&!!turn&&this.view.status==='active'&&this.view.liveActivity?.turnId===turn);
    if(action!=='submit'||owner.attempt||!/^([0-9a-f-]{36})$/.test(attempt)||!permitted()||pending()||this.sending||
       (!this.quotes.serialize(this.input.value).trim()&&!owner.files.length)||this.quotes.serialize(this.input.value).length>100000||
       (mode==='steer'&&this.workModes.selection==='plan'))return blocked;
    owner.attempt=attempt;owner.status='sending';
    this.submit({mode,permitted,owner}).then(outcome=>{owner.status=outcome||'unknown';},()=>{owner.status='unknown';});
    return {status:'sending'};
  }
  controls(){
    const view=this.view||{},active=view.status==='active',locked=!this.writable()||this.sending;
    this.resume.hidden=!this.bound||!!view.connected||this.expired||this.chat.temporary||!this.access?.canReconnect;
    this.stop.hidden=!active||!view.connected||!this.access?.canInterrupt||this.expired;
    this.mode.hidden=!active;
    for(const option of this.mode.options)option.disabled=view.capabilities?.[option.value]===false||view.capabilities?.sendModes?.[option.value]===false;
    if(this.mode.selectedOptions[0]?.disabled)this.mode.value=[...this.mode.options].find(o=>!o.disabled)?.value||'';
    this.send.disabled=!!locked||!this.attachments.ready()||active&&!this.mode.value;
    this.send.textContent=t(!active?'发送':this.mode.value==='queue'?'排队':'补充');
    this.input.disabled=!this.bound||this.expired||!!this.access?.readOnly;
    this.model.textContent=[view.model||t('模型'),view.effort&&modelEffortName(view.effort)].filter(Boolean).join(' · ');
    this.model.disabled=!view.connected||!this.access?.canChangeModel||this.expired;
    if(this.attachments.locked!==!!locked)this.attachments.setLocked(!!locked);
    this.attach.disabled=!!locked;
  }
  async submit(native=null){
    if(!this.writable()||this.sending||this.send.disabled||
       (native?this.nativeOwner!==native.owner:!!this.nativeOwner))return 'blocked';
    const text=this.quotes.serialize(this.input.value),ids=this.attachments.ids(),scope=this.scope;
    if(!text.trim()&&!ids.length)return;
    if(text.length>100000)return this.fail('消息含引用超过 100000 字符，请缩短后发送');
    const mode=native?.mode||(this.view.status==='active'?this.mode.value:'send');
    const body={text,mode,workMode:mode==='steer'?null:this.workModes.selection,skills:[],attachments:ids,uiLocale:BridgeI18n.locale()};
    const revision=native?native.owner.draft.revision:this.save()?.revision;
    const unchanged=()=>this.quotes.serialize(this.input.value)===text;
    this.sending=true;this.controls();this.fail('');
    try{
      const receipt=await this.controller.send({submittedKey:this.key,scope,revision,body,draftGateway,unchanged,
        strict:!!native,
        beforeSend:()=>{
          if(native&&!native.permitted())throw Object.assign(Error(t('聊天已切换')),{status:400,code:'send_not_submitted'});
          if(!this.writable()||scope!==this.scope)throw Error(t('聊天已切换'));
        },
        wake:()=>this.timeline.wakeSync()});
      if(!this.valid()||this.expired||!receipt.confirmed)return;
      this.attachments.clear(this.attachments.key,ids);
      if(receipt.sameRevision&&unchanged()&&(!native||!composerDrafts.load(scope))){
        this.input.value='';this.quotes.reset();this.session.sideDrafts?.delete(this.id);
      }
      bumpRecency(this.id,this.host);
      return 'confirmed';
    }catch(error){
      this.fail(error.message);if(this.valid()&&!this.expired)await this.management.reconcile();
      return error.code==='send_not_submitted'?'blocked':'unknown';
    }
    finally{this.sending=false;if(this.valid()){this.controls();this.renderQueue();}}
  }
  async reconnect(){
    if(this.resume.hidden||this.resume.disabled||!this.access?.canReconnect)return;
    this.resume.disabled=true;
    try{
      await this.request('reconnect',{activate:true});
      if(this.valid())await this.timeline.start();
    }catch(e){this.fail(e.message);}
    finally{this.resume.disabled=false;}
  }
  async interrupt(){
    if(this.stop.disabled||this.stop.hidden||!this.access.canInterrupt)return;
    this.stop.disabled=true;
    try{await this.request('stop',{});toast('已请求停止');}catch(e){this.fail(e.message);}
    finally{this.stop.disabled=false;}
  }
  async chooseModel(){
    const identity=this.view.modelCatalogIdentity,account=this.view.draftAccountIdentity;
    const current=()=>this.valid()&&!this.expired&&this.access.canChangeModel&&this.view.connected&&
      identity===this.view.modelCatalogIdentity&&account===this.view.draftAccountIdentity&&this.bench.isVisible(this.session,this.tab);
    if(!current()||this.loadingModels)return;
    this.loadingModels=true;
    try{
      const catalog=await this.controller.request(this.url('catalog')+'&kind=models',undefined,this.timeline.abort.signal,this.valid);
      if(!current())return;
      if(identity&&catalog.cache?.identity!==identity)throw Error(t('账号已切换，请重新打开模型设置'));
      const models=(catalog.models||catalog.data||[]).map(m=>typeof m==='string'?{id:m}:{...m,id:m.id||m.model}).filter(m=>m.id);
      if(!models.length)throw Error(t('模型目录返回无效'));
      const dialog=this.dialog=el('dialog','picker ca-panel sc-models'),model=el('select'),effort=el('select');
      model.setAttribute('aria-label',t('模型'));effort.setAttribute('aria-label',t('思考强度'));
      for(const m of models)model.append(new Option(m.name||m.displayName||m.id,m.id,false,m.id===this.view.model));
      model.onchange=()=>{
        const m=models.find(x=>x.id===model.value),options=m.efforts?.length?m.efforts:['','low','medium','high'];
        effort.replaceChildren(...options.map(x=>new Option(x?modelEffortName(x):t('沿用原生默认'),x)));
        effort.value=options.includes(this.view.effort)?this.view.effort:m.defaultEffort||options[0];
      };
      model.onchange();
      const save=this.bench.button('保存',async()=>{
        if(!current())return dialog.close();
        save.disabled=true;
        try{await this.request('settings',{model:model.value,...(effort.value?{effort:effort.value}:{})});dialog.close();}
        catch(e){error.textContent=t(e.message);save.disabled=false;}
      }),error=el('p','error');
      dialog.append(el('h2','',t('模型')),model,effort,error,save,this.bench.button('取消',()=>dialog.close()));
      dialog.onclose=()=>dialog.remove();document.body.append(dialog);dialog.showModal();
    }catch(e){this.fail(e.message);}finally{this.loadingModels=false;}
  }
  relabel(){
    this.input.placeholder=t('继续这条聊天…');
    this.input.setAttribute('aria-label',t('侧边聊天'));
    this.mode.setAttribute('aria-label',t('发送方式'));
    this.mode.options[0].text=t('完成后发送');this.mode.options[1].text=t('补充当前任务');
    if(this.view&&!this.expired)this.render(this.view);
  }
  dispose(){
    if(this.nativeOwner)window.assistantUI?.releaseSide?.(this.nativeOwner.key,this.nativeOwner.handle);
    this.disposed=true;this.timeline.dispose();this.quotes.dispose();this.attachments.reset();
    this.dialog?.close();this.management.panel.dialog.close();this.management.panel.dialog.remove();
  }
}
