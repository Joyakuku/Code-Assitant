'use strict';

// The route is immutable per operation, including when the selected chat changes
// while draft storage, a model picker or the transport is waiting.
class SessionController {
  constructor(id,host,{request,url,current}){
    this.id=id;
    this.host=host;
    this.current=current;
    this.request=request;
    this.url=action=>url(id,action,host);
  }
  write(action,body,onlineOnly=false){
    if(!this.current())throw Error(t('聊天已切换'));
    if(onlineOnly)return this.request(this.url(action),body,undefined,this.current,true);
    return this.request(this.url(action),body,undefined,this.current);
  }
  send(options){
    return submitSessionMessage({...options,submit:body=>this.write('send',body,options.strict)});
  }
}

// Shared by every Codex composer. Capture the route before awaiting storage.
async function submitSessionMessage({submittedKey,scope,revision,body,draftGateway,beforeSend,submit,wake,unchanged,strict=false}){
  if(globalThis.window?.CodeAssistantNative?.canWrite?.()===false)throw Error(t('连接已中断，请重新连接'));
  const legacyKey='pending:'+submittedKey;
  function readPending(){
    try{
      const saved=JSON.parse(sessionStorage.getItem(legacyKey));
      if(saved)return saved;
    }catch{}
    return composerDrafts.temporaryPending.get(legacyKey);
  }
  function persist(record){
    if(record)composerDrafts.temporaryPending.set(legacyKey,record);
    else composerDrafts.temporaryPending.delete(legacyKey);
    try{
      if(record)sessionStorage.setItem(legacyKey,JSON.stringify(record));
      else sessionStorage.removeItem(legacyKey);
    }catch{}
  }
  const legacy=readPending();
  const matchingLegacy=legacy?.id&&legacy.gateway===draftGateway&&legacy.target===submittedKey&&(!legacy.account||legacy.account===scope?.account);
  const sameLegacy=matchingLegacy&&['text','mode','workMode','skills','attachments','references','uiLocale'].every(field=>JSON.stringify(legacy[field])===JSON.stringify(body[field]));
  const attempt=uuid();
  let pending,usedDurable=false;
  try{
    if(matchingLegacy&&legacy.text===body.text&&!sameLegacy){throw Error(t('上次发送结果尚未确认，请检查聊天记录或先处理未确认记录。'));}
    if(scope&&composerDrafts){
      pending=await composerDrafts.beginSend(scope,body,sameLegacy?legacy.id:uuid(),attempt,!!sameLegacy,strict);
      usedDurable=!!pending;
      if(!pending&&composerDrafts.pendingSend(scope))pending={blocked:true};
      if(usedDurable&&sameLegacy&&!pending.blocked)persist(null);
    }
    if(pending?.blocked)throw Error(t('上次发送结果尚未确认，请检查聊天记录或先处理未确认记录。'));
    if(strict&&!usedDurable)throw Object.assign(Error(t('未保存发送记录')),{status:400,code:'send_not_submitted'});
    if(!pending){
      const previous=sameLegacy&&Array.isArray(legacy.attempts)?legacy.attempts:[];
      const record=sameLegacy?legacy:{id:uuid(),gateway:draftGateway,target:submittedKey,account:scope?.account||'',...body};
      pending={...record,attempts:[...previous,attempt],untracked:!!(sameLegacy&&(legacy.untracked||!Array.isArray(legacy.attempts)))};
      persist(pending);
    }
    beforeSend();
    const result=await submit({...body,id:pending.id});
    wake();
    if(result.status==='ignored')throw Error(t('这条未确认记录已忽略，请刷新后重新编辑消息。'));
    if(result.status==='unknown')throw Error(t('消息可能已送达，请检查聊天记录。再次点击不会重复提交。'));

    if(strict&&((result.id!==undefined&&result.id!==pending.id)||!['accepted','queued'].includes(result.status)))throw Error(t('发送结果待确认'));
    const sameRevision=usedDurable?composerDrafts.load(scope)?.revision===revision:unchanged();
    let confirmed=usedDurable?await composerDrafts.settleSend(scope,pending.id,attempt,'confirm',revision):false;
    if(!usedDurable){
      const saved=readPending();
      confirmed=saved?.id===pending.id&&saved.attempts?.includes(attempt);
      if(confirmed)persist(null);
    }
    return {result,confirmed,sameRevision,usedDurable};
  }catch(error){
    // Only an explicit pre-submission rejection permits changing this request.
    // Unknown delivery and network failures retain their original pending ID.
    if(pending&&error.status===400&&error.code==='send_not_submitted'){
      if(usedDurable)await composerDrafts.settleSend(scope,pending.id,attempt,'reject');
      else{
        const saved=readPending();
        if(saved?.id===pending.id&&saved.attempts?.includes(attempt)){
          saved.attempts=saved.attempts.filter(value=>value!==attempt);
          persist(!saved.untracked&&!saved.attempts.length?null:saved);
        }
      }
    }
    throw error;
  }
}
