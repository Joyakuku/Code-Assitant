'use strict';
// Native adapters supply identifiers; each chat surface supplies its authorized
// preview route. Keep attachment markup and the existing image viewer shared.
function renderChatAttachments(node,items,{url,fileUrl,showToolImages=true,offlineTurnId,deferOriginals=false}={}){
  if(!items?.length)return;
  node.__refreshAttachmentLinks=()=>renderChatAttachments(node,items,{url,fileUrl,showToolImages,offlineTurnId,deferOriginals});
  node.querySelector?.('.timeline-attachments')?.remove();
  const t=value=>BridgeI18n.t(value),attachments=document.createElement('div');attachments.className='timeline-attachments';
  const offline=()=>globalThis.window?.OfflineChatReader?.enabled;
  const originalLinks=new Map();
  const bodyLinks=[...(node.querySelectorAll?.('.message-body a[href]')||[])];
  const hasBodyLink=(item,name)=>bodyLinks.some(link=>{
    const href=fileUrl?.(item),mapped=link.dataset?.chatFilePath,mappedName=link.dataset?.chatFileName;
    return !!link.textContent.trim()&&((href&&link.getAttribute('href')===href)||
      (item.path&&mapped===item.path)||(!item.path&&mapped&&mappedName===name));
  });
  const openOffline=(target,item)=>target.addEventListener('click',event=>{
    if(!offline())return;
    event.preventDefault();
    const label=target.textContent,button=target.localName==='button';
    if(button){if(target.disabled)return;target.disabled=true;target.textContent=t('正在读取本机附件…');}
    window.OfflineChatReader.openAttachment(item,offlineTurnId,target).catch(error=>{
      if(button)target.textContent=error.message;
    }).then(()=>{
      if(button){target.disabled=false;if(target.textContent===t('正在读取本机附件…'))target.textContent=label;}
    });
  });
  for(const item of items){
    const kind=item.type||item.kind;
    if(kind==='toolImage'&&!showToolImages)continue;
    if(!['localImage','image','toolImage'].includes(kind)&&!(kind==='file'&&item.desktopId))continue;
    if(offline())continue;
    const source=url(item);if(!source)continue;
    const link=document.createElement('a');link.href=source.original;link.target='_blank';link.rel='noopener';
    link.dataset.imagePreview=source.original;link.dataset.imageName=item.name||t('图片附件');
    if(offlineTurnId)openOffline(link,item);
    if(deferOriginals&&(!item.thumb||source.preview===source.original)){
      link.textContent=link.dataset.imageName;originalLinks.set(item,link);continue;
    }
    const caption=document.createElement('a');caption.href=source.original;caption.target='_blank';caption.rel='noopener';caption.dataset.imagePreview=source.original;caption.dataset.imageName=link.dataset.imageName;caption.textContent=link.dataset.imageName;if(offlineTurnId)openOffline(caption,item);originalLinks.set(item,caption);
    const image=document.createElement('img');image.className='attachment-image';image.alt=item.name||t('图片附件');
    image.loading='lazy';image.decoding='async';if(globalThis.window?.BridgeCloudImageSource)window.BridgeCloudImageSource(image,source.preview);else image.src=source.preview;
    link.append(image);attachments.append(link);
    if(globalThis.window?.AssistantSurface?.online)window.AssistantSurface.thumbnail(link,image);
    else image.onerror=()=>link.remove();
  }
  const label=document.createElement('small');label.className='muted';
  const prefix=document.createElement('span');prefix.className='attachment-caption-prefix';prefix.textContent=t('附件：');label.append(prefix);
  let count=0;
  items.forEach(item=>{
    const kind=item.type||item.kind,name=item.name||item.path?.split(/[\\/]/).pop()||kind||t('文件');
    if(kind==='toolImage'&&!showToolImages)return;
    if(!offline()&&hasBodyLink(item,name))return;
    if(count++)label.append(document.createTextNode('、'));
    if(originalLinks.has(item)&&kind!=='file'){label.append(originalLinks.get(item));return;}
    if(offline()&&offlineTurnId){
      const button=document.createElement('button');
      button.type='button';button.className='plain';button.textContent=name;
      openOffline(button,item);label.append(button);return;
    }
    if(kind!=='file'||!item.path){label.append(document.createTextNode(name));return;}
    const href=fileUrl?.(item);
    if(!href){label.append(document.createTextNode(name));return;}
    const link=document.createElement('a');link.textContent=name;link.href=href;
    if(offlineTurnId)openOffline(link,item);
    if(globalThis.window?.AssistantSurface?.online)window.AssistantSurface.file(link,item);
    label.append(link);
    const player=href && window.BridgeChatMedia?.create(name,href);
    if(player)attachments.append(player);
  });
  if(count)attachments.append(label);
  // Keep the thumbnail and its caption inside the same native disclosure,
  // including when a delayed detail response replaces the original row.
  const disclosure=globalThis.window?.AssistantSurface?.enabled&&node.classList?.contains('tool-images')
    ?node.querySelector('details.activity'):null;
  if(attachments.children.length)(disclosure||node).append(attachments);
}
class ChatAttachments {
  static async uploadBinary(url,data,type,csrf,onUnauthorized,current=()=>true){
    const controller=new AbortController();let expired=false,timer;
    const interrupted=()=>Object.assign(Error(BridgeI18n.t('附件上传中断，请重试')),{name:'AbortError',retryable:false});
    const deadline=new Promise((_,reject)=>{timer=setTimeout(()=>{expired=true;controller.abort();reject(interrupted());},45000);});
    const upload=async()=>{
      // ArkWeb cannot reliably stream picker-backed Blobs. Other hosts retain
      // their streaming body so large attachments do not need an extra copy.
      const materialize=typeof BridgeHost!=='undefined'&&BridgeHost.kind()==='harmony'&&typeof Blob!=='undefined'&&data instanceof Blob;
      const payload=materialize?await data.arrayBuffer():data;
      if(expired||!current())throw interrupted();
      if(globalThis.window?.CodeAssistantNative?.canWrite?.()===false)throw Error(BridgeI18n.t('连接已中断，请重新连接'));
      const response=await fetch(url,{method:'POST',credentials:'same-origin',headers:{'Content-Type':type||'application/octet-stream','X-CSRF-Token':csrf},body:payload,signal:controller.signal});
      const result=await response.json();
      if(!response.ok){
        if(response.status===401)onUnauthorized?.();
        throw Object.assign(Error(result.error||BridgeI18n.t('附件上传失败，请重试')),{retryable:response.status>=500||response.status===429});
      }
      return result;
    };
    try{return await Promise.race([upload(),deadline]);}
    catch(error){
      if(error?.name==='AbortError')throw interrupted();
      if(error instanceof TypeError||error instanceof SyntaxError)throw Error(BridgeI18n.t('附件上传结果待确认，请核对后重试'));
      throw error;
    }
    finally{clearTimeout(timer);}
  }
  constructor({root,button,input,upload,onChange,onDraftChange,preview,paste,drop,thumbnail,chooseReference,canReference=()=>true,menuChoices=()=>[],canUpload=()=>true,anchor=()=>button}){
    Object.assign(this,{root,button,input,upload,onChange,onDraftChange,preview,thumbnail,canUpload});this.key=null;this.storageKey=null;this.rows=[];this.drafts=new Map();this.locked=false;this.held=false;
    // The system picker can outlive the account, editor and current chat.
    let picking=null;
    input.onclick=()=>{picking=this.rows;};
    input.oncancel=()=>{picking=null;};
    button.onclick=()=>{
      if(!this.key||this.held||this.locked)return;
      const rows=this.rows,valid=action=>(...args)=>{if(this.rows===rows&&!this.held&&!this.locked)action(...args);};
      const extra=window.BridgeFileActions?menuChoices():[];
      if(window.BridgeFileActions&&(chooseReference||extra.length)){
        const upload=this.canUpload()?valid(source=>{if(source&&window.BridgeUploadSource&&!window.BridgeUploadSource(source,input.accept))return;input.click();}):null;
        const reference=chooseReference&&canReference()?valid(chooseReference):null;
        const choices=extra.map(choice=>({...choice,action:valid(choice.action)}));
        window.BridgeFileActions.attach(anchor(),upload,reference,choices);
      }else if(this.canUpload())input.click();
    };
    input.onchange=()=>{
      const current=picking===this.rows;
      picking=null;
      if(current)this.add([...input.files]);
      input.value='';
    };
    paste?.addEventListener('paste',event=>{
      const files=[...event.clipboardData?.files||[]];
      if(files.length){event.preventDefault();this.add(files);}
    });
    drop?.addEventListener('dragover',event=>event.preventDefault());
    drop?.addEventListener('drop',event=>{
      event.preventDefault();
      const files=[...event.dataTransfer?.files||[]];
      if(files.length)this.add(files);
    });
  }
  // The URL only needs a route. A draft in memory or session storage also
  // needs the verified gateway and account. Do not guess who owns legacy rows.
  open(key,storageKey=key){
    this.key=key;this.storageKey=storageKey;this.error='';
    if(!storageKey){
      // A cold offline editor only uses the authenticated archive.
      this.rows=[];this.render();return;
    }
    if(!this.drafts.has(storageKey)){
      let saved=[];
      try{saved=JSON.parse(sessionStorage.getItem('attachments:'+storageKey)||'[]');}catch{}
      const rows=Array.isArray(saved)?saved.filter(row=>typeof row?.id==='string'&&typeof row.name==='string').slice(0,10):[];
      this.drafts.set(storageKey,rows.map(row=>row.status==='checking'?
        {id:row.id,name:row.name,size:row.size,status:'checking',sha256:row.sha256}:{...row,status:'ready'}));
    }
    this.rows=this.drafts.get(storageKey);this.render();
  }
  save(storageKey,rows){
    if(!storageKey)return false;
    const value=JSON.stringify(rows.filter(r=>r.status==='ready'||r.status==='checking')
      .map(({id,name,size,image,thumb,thumbWidth,thumbHeight,reference,kind,status,sha256})=>
        status==='checking'?{id,name,size,status,sha256}:{id,name,size,image,thumb,thumbWidth,thumbHeight,reference,kind}));
    try{
      sessionStorage.setItem('attachments:'+storageKey,value);
      return sessionStorage.getItem('attachments:'+storageKey)===value;
    }catch{return false;}
  }
  // Commit the journal before native code can transmit bytes. A checking
  // row has no File handle and cannot enter the web retry path.
  changeNativeFile(action,file){
    if(!this.storageKey||!this.transferable()||this.locked||!file||this.references().length)return false;
    const {id,name,size,sha256,image}=file;
    const next=this.rows.slice(),index=next.findIndex(row=>row.id===id);
    if(action==='removeFile'){
      if(index<0)return false;
      next.splice(index,1);
    }else if(action==='prepareFile'){
      if(index>=0||next.length>=10||!/^([a-f0-9]{8})(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(id)||
         typeof name!=='string'||!name||/[\\/\x00-\x1f\x7f]/.test(name)||['.','..'].includes(name)||
         new TextEncoder().encode(name).length>200||!Number.isSafeInteger(size)||size<1||size>20971520||
         next.reduce((total,row)=>total+row.size,size)>104857600||!/^[a-f0-9]{64}$/.test(sha256)||
         next.some(row=>row.status==='checking'&&row.sha256===sha256))return false;
      next.push({id,name,size,sha256,status:'checking'});
    }else if(action==='confirmFile'){
      const prior=next[index];
      if(prior?.status!=='checking'||prior.name!==name||prior.size!==size||prior.sha256!==sha256||
         image!=null&&!['image/png','image/jpeg','image/gif','image/webp'].includes(image))return false;
      next[index]={id,name,size,image,status:'ready'};
    }else return false;
    if(!this.save(this.storageKey,next))return false;
    if(action==='removeFile')this.releaseFile(this.rows[index]);
    this.rows.splice(0,this.rows.length,...next);this.render();return true;
  }
  draftRows(){
    return this.rows.map(({id,name,size,image,thumb,thumbWidth,thumbHeight,reference,kind,status,sha256})=>
      status==='checking'?{id,name,size,status,sha256}:
        {id,name,size,image,thumb,thumbWidth,thumbHeight,reference,kind,status:status==='ready'?'ready':'reselect'});
  }
  releaseFile(row){
    if(row.objectUrl&&typeof URL?.revokeObjectURL==='function')URL.revokeObjectURL(row.objectUrl);
    delete row.objectUrl;delete row.file;
  }
  restoreDraftRows(snapshot){
    if(!this.key||!Array.isArray(snapshot))return;
    const existing=new Map(this.rows.map(row=>[row.id,row]));
    const restored=snapshot.filter(row=>typeof row?.id==='string'&&typeof row.name==='string').slice(0,10).map(row=>{
      const {id,name,size,image,thumb,thumbWidth,thumbHeight,reference,kind}=row;
      const draft={id,name,size,image,thumb,thumbWidth,thumbHeight,reference,kind};
      if(row.status==='checking'&&/^[a-f0-9]{64}$/.test(row.sha256||'')&&!reference){
        return {id,name,size,sha256:row.sha256,status:'checking'};
      }
      const prior=existing.get(id);
      if(prior&&prior.status!=='checking')return prior;
      return row.status==='ready'?{...draft,status:'ready'}:{
        ...draft,status:'failed',needsReselect:true,error:'文件尚未上传，请重新选择后上传。',
      };
    });
    for(const row of this.rows){
      if(!restored.includes(row))this.releaseFile(row);
    }
    this.rows.splice(0,this.rows.length,...restored);
    this.save(this.storageKey,this.rows);this.render();
  }
  addReference(info){
    if(!this.key||this.held||this.locked||!['file','directory'].includes(info.kind)||!info.path||!info.absolutePath)return false;
    if(this.rows.some(row=>row.reference?.absolutePath===info.absolutePath))return true;
    if(this.rows.length>=10){this.error='每条消息最多添加 10 个不同附件';this.render();return false;}
    this.rows.push({id:uuid(),name:info.name,size:info.size,kind:info.kind,status:'ready',reference:{path:info.path,absolutePath:info.absolutePath,...(info.scope==='host'?{scope:'host'}:{})}});
    this.error='';this.save(this.storageKey,this.rows);this.render();this.onDraftChange?.();return true;
  }
  add(files){
    if(!this.key||this.held||this.locked||!this.canUpload())return;
    if(this.rows.length+files.length>10){this.error='每条消息最多添加 10 个不同附件';this.render();return;}
    if(files.some(f=>!f.size||f.size>20*1024*1024)){this.error='每个附件需为 1 字节至 20 MB';this.render();return;}
    if([...this.rows.filter(row=>!row.reference),...files].reduce((n,f)=>n+f.size,0)>100*1024*1024){this.error='每条消息的附件总计不能超过 100 MB';this.render();return;}
    this.error='';const key=this.key,rows=this.rows;
    for(const file of files){
      const row={id:uuid(),name:file.name,size:file.size,file,status:'pending'};
      if(typeof File!=='undefined'&&file instanceof File&&typeof URL?.createObjectURL==='function')row.objectUrl=URL.createObjectURL(file);
      rows.push(row);
    }
    this.render();this.onDraftChange?.();this.uploadPending(key,rows);
  }
  async uploadPending(key,rows,storageKey=this.storageKey){
    for(const row of rows.filter(r=>r.status==='pending')){
      if(this.drafts.get(storageKey)!==rows)break;
      if(row.status!=='pending'||!rows.includes(row))continue;
      row.status='uploading';if(this.rows===rows)this.render();
      const current=()=>this.drafts.get(storageKey)===rows&&rows.includes(row);
      const selected=()=>current()&&this.rows===rows&&!this.held&&!this.locked;
      try{
        if(!selected())throw Error(BridgeI18n.t('聊天已切换，请核对后重试'));
        const result=await this.upload(key,row.id,row.file,selected);
        if(!current())continue;
        if(result?.id!==row.id||result.name!==row.name||result.size!==row.size){
          throw Error(BridgeI18n.t('上传回执与所选文件不符，请核对后重试'));
        }
        row.image=result.image||null;
        row.status='ready';
        if(row.image&&this.thumbnail&&selected()){
          try{
            const thumb=await this.thumbnail(key,row.id,row.file,selected);
            if(!current())continue;
            if(thumb?.id===row.id&&thumb.thumb){
              row.thumb=thumb.thumb;row.thumbWidth=thumb.thumbWidth;row.thumbHeight=thumb.thumbHeight;
            }
          }catch{}
        }
        this.releaseFile(row);
      }
      catch(error){if(!current())continue;row.status='failed';row.error=error.message;}
      if(!current())continue;
      this.save(storageKey,rows);if(this.rows===rows){this.render();this.onDraftChange?.();}
    }
  }
  transferable(){return this.rows.every(r=>r.status==='ready'||r.status==='checking');}
  ready(){return this.rows.every(r=>r.status==='ready');}
  ids(){return this.rows.filter(r=>!r.reference).map(r=>r.id);}
  references(){return this.rows.filter(r=>r.reference).map(r=>({...r.reference}));}
  setLocked(value){this.locked=value;this.render();}
  clear(key,ids){
    const rows=key?this.drafts.get(key)||[]:this.storageKey?[]:this.rows;
    for(let i=rows.length-1;i>=0;i--)if(ids.includes(rows[i].id)){
      this.releaseFile(rows[i]);
      rows.splice(i,1);
    }
    if(key&&this.drafts.get(key)===rows)this.save(key,rows);
    if(this.rows===rows)this.render();
  }
  forget(matches){
    for(const [key,rows] of this.drafts)if(matches(key)){for(const row of rows)this.releaseFile(row);rows.splice(0);this.drafts.delete(key);try{sessionStorage.removeItem('attachments:'+key);}catch{}}
    try{for(let i=sessionStorage.length-1;i>=0;i--){const key=sessionStorage.key(i);if(key?.startsWith('attachments:')&&matches(key.slice(12)))sessionStorage.removeItem(key);}}catch{}
    if(this.storageKey&&matches(this.storageKey)){this.key=null;this.storageKey=null;this.rows=[];this.error='';this.render();}
  }
  reset(){
    for(const rows of this.drafts.values())for(const row of rows)this.releaseFile(row);
    this.key=null;this.storageKey=null;this.rows=[];this.drafts.clear();this.error='';this.render();
  }
  async thumbnailBlob(file){
    let width,height,source,objectUrl;
    try{
      if(typeof createImageBitmap==='function'){
        source=await createImageBitmap(file);width=source.width;height=source.height;
      }else if(typeof Image==='function'&&typeof URL?.createObjectURL==='function'){
        source=await new Promise((resolve,reject)=>{const image=new Image();image.onload=()=>resolve(image);image.onerror=()=>reject(new Error('无法解码图片'));objectUrl=URL.createObjectURL(file);image.src=objectUrl;});
        width=source.naturalWidth;height=source.naturalHeight;
      }else throw Error('无法生成缩略图');
      const scale=Math.min(1,640/Math.max(width,height)),canvas=document.createElement('canvas');
      canvas.width=Math.max(1,Math.round(width*scale));canvas.height=Math.max(1,Math.round(height*scale));
      const context=canvas.getContext('2d');context.drawImage(source,0,0,canvas.width,canvas.height);
      const encode=type=>canvas.convertToBlob
        ?canvas.convertToBlob({type,quality:.8})
        :new Promise((resolve,reject)=>canvas.toBlob(value=>value?resolve(value):reject(new Error('无法生成缩略图')),type,.8));
      let blob=await encode('image/webp');
      if(blob.type!=='image/webp')blob=await encode('image/jpeg');
      return {data:blob,width:canvas.width,height:canvas.height,mime:blob.type||'image/jpeg'};
    }finally{
      source?.close?.();
      if(objectUrl)URL.revokeObjectURL(objectUrl);
    }
  }
  render(){
    const t=BridgeI18n.t,node=(tag,text,cls)=>{const n=document.createElement(tag);if(text)n.textContent=text;if(cls)n.className=cls;return n;};
    this.root.replaceChildren();this.button.disabled=!this.key||this.locked;
    if(this.error)this.root.append(node('p',t(this.error),'error'));
    for(const row of this.rows){
      const card=node('div',null,'attachment-chip'),info=node('div',null,'attachment-info');
      if(row.image){
        const image=node('img',null,'attachment-thumb');image.alt='';image.decoding='async';
        const imageSource=(row.status==='ready'&&this.preview&&this.key)?this.preview(this.key,row.id):(row.objectUrl||'');
        if(globalThis.window?.BridgeCloudImageSource)window.BridgeCloudImageSource(image,imageSource);else image.src=imageSource;
        if(row.status==='ready'&&this.preview&&this.key){const preview=this.preview(this.key,row.id);image.dataset.imagePreview=preview+(preview.includes('?')?'&':'?')+'variant=original';image.dataset.imageName=row.name;image.tabIndex=0;image.setAttribute('role','button');image.setAttribute('aria-label',t('图片附件')+' '+row.name);}
        image.onerror=()=>image.remove();card.append(image);
      }
      info.append(node('strong',row.name));
      const status=row.reference?t('电脑项目引用'):row.status==='ready'?t('已上传'):row.status==='checking'?t('上传结果待确认，请在原生编辑器核对'):row.status==='failed'?t(row.error):t('正在上传…');
      info.append(node('small',(row.kind==='directory'?t('文件夹'):row.size/1024/1024>=1?(row.size/1024/1024).toFixed(1)+' MB':Math.ceil(row.size/1024)+' KB')+' · '+status,row.status==='failed'||row.status==='checking'?'error':''));card.append(info);
      if(row.status==='failed'&&!row.needsReselect){
        const retry=node('button',t('重试'),'plain');retry.type='button';retry.disabled=this.locked||!this.canUpload();
        retry.onclick=()=>{if(this.held||this.locked||!this.canUpload()||row.status!=='failed'||!this.rows.includes(row))return;row.status='pending';this.uploadPending(this.key,this.rows);};card.append(retry);
      }
      const remove=node('button','×','attachment-remove');remove.type='button';remove.disabled=this.locked&&!globalThis.window?.OfflineChatReader?.enabled;remove.setAttribute('aria-label',t('移除附件')+' '+row.name);
      remove.onclick=()=>{const index=this.rows.indexOf(row);if(this.held||index<0||remove.disabled||this.locked&&!globalThis.window?.OfflineChatReader?.enabled)return;
        this.releaseFile(row);
        this.rows.splice(index,1);this.error='';this.save(this.storageKey,this.rows);this.render();this.onDraftChange?.();};card.append(remove);this.root.append(card);
    }
    this.root.hidden=!this.rows.length&&!this.error;this.onChange?.();
  }
}
if(typeof module!=='undefined')module.exports={ChatAttachments};
