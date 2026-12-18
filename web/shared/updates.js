'use strict';

// One subscription for the page. Consumers keep only one pending read.
window.BridgeUpdates=(()=>{
  const listeners=new Set(),path='/api/updates';
  const reservations=new Map();
  let revoking=false,offline=false,privatePaused=false;
  const legacyTopics=['clients','notifications','activity','list','session','queue','agents','terminal'];
  let context,connection,timer,desired='',failures=0,hidden=false,preferStream=false,unsupported=false;
  const visible=()=>context&&!context.denied&&!offline&&!privatePaused&&!hidden&&!document.hidden&&window.BridgeChatForeground!==false&&window.BridgePageLifecycle?.canRead()!==false&&navigator.onLine!==false&&!window.OfflineChatReader?.enabled;
  // Native passive readers may subscribe only while the page has no owner
  // for this exact session. Keep the wire format independent of this key.
  function sessionScope(spec){
    if(spec?.kind!=='session'||typeof spec.entry!=='string')return null;
    const {provider,entry,host,id}=spec;
    if(![provider,host,id].every(value=>typeof value==='string'&&value.length))return null;
    return JSON.stringify([provider,entry,host,id]);
  }
  function revoke(scope,expired=false){
    if(!reservations.size||(scope&&!reservations.has(scope)))return;
    const owners=scope?[reservations.get(scope)]:[...reservations.values()];
    if(scope)reservations.delete(scope);else reservations.clear();
    const previous=revoking;
    revoking=true;
    try{
      for(const owner of owners){
        try{owner.lost(expired);}catch{} // One stale reader cannot block page updates.
      }
    }finally{revoking=previous;}
  }
  function reserveSession(spec,lost){
    const scope=sessionScope(spec);
    if(!scope||typeof lost!=='function'||revoking||!visible()||
        unsupported||!context.topics.has('session')||reservations.has(scope)||
        connection?.sessions.has(scope))return null;
    for(const item of listeners)if(item.scope===scope)return null;
    for(const item of context.reading)if(item.scope===scope)return null;
    for(const key of context.rejectedSpecs)if(sessionScope(JSON.parse(key))===scope)return null;
    const owner={lost};
    reservations.set(scope,owner);
    return ()=>{if(reservations.get(scope)===owner)reservations.delete(scope);};
  }
  function stop(){
    clearTimeout(timer);timer=null;
    for(const listener of listeners){clearTimeout(listener.retry);listener.retry=null;}
    const previous=connection;connection=null;
    clearTimeout(previous?.pollTimer);
    previous?.abort.abort();previous?.socket?.close();
  }
  function dispatch(listener){
    listener.dirty=true;
    if(!visible()||listener.busy===context||listener.retry)return;
    const current=context;
    listener.busy=current;
    if(listener.scope)current.reading.add(listener);
    void (async()=>{
      try{
        while(listener.dirty&&context===current&&listeners.has(listener)&&visible()&&listener.active()){
          listener.dirty=false;
          let error,retry=false;
          try{retry=await listener.changed()===false;}catch(value){error=value;retry=![400,401,403,404,405,410,422].includes(value?.status);}
          if(context!==current||!listeners.has(listener))return;
          if(!visible()||!listener.active()){listener.dirty=true;return;}
          if(error&&!window.BridgePageLifecycle?.cancelled(error))listener.failed?.(error);
          if(context!==current||!listeners.has(listener)||!visible())return;
          if(retry){
            if(listener.dirty)continue; // A newer revision arrived during this read.
            listener.dirty=true;
            listener.retry=setTimeout(()=>{listener.retry=null;if(context===current&&listeners.has(listener)&&visible()&&listener.active())dispatch(listener);},Math.min(30000,1000*2**Math.min(listener.failures||0,5)));
            listener.failures=(listener.failures||0)+1;break;
          }
          listener.failures=0;
        }
      }finally{
        current.reading.delete(listener);
        if(listener.busy===current)listener.busy=null;
      }
    })();
  }
  function invalidate(listener){
    // A newer gateway revision is fresh evidence, not another retry of the
    // failed read. Do not hold it behind an older exponential backoff.
    clearTimeout(listener.retry);listener.retry=null;listener.failures=0;
    dispatch(listener);
  }
  function listen(spec,changed,{active=()=>true,failed}={}){
    const listener={key:JSON.stringify(spec),scope:sessionScope(spec),changed,active,failed};
    listeners.add(listener);
    if(listener.scope)revoke(listener.scope);
    sync();
    return ()=>{clearTimeout(listener.retry);listeners.delete(listener);sync();};
  }
  function sync(){
    const readable=visible();
    if(!readable)revoke();
    const keys=readable?[...new Set([...listeners].filter(item=>item.active()).map(item=>item.key))].sort():[];
    const key=keys.join('\n');
    if(key===desired&&(timer||connection?.key===key))return;
    clearTimeout(timer);timer=null;desired=key;
    if(!keys.length){stop();preferStream=false;return;}
    // Hold the active stream until layout and provider changes settle.
    timer=setTimeout(()=>{stop();void open(key,keys);},80);
  }
  async function open(key,allKeys){
    // The previous stream still owns its scopes during the 80ms debounce,
    // even after the last matching listener has been removed.
    const sessions=new Set();
    const current=context,stream=connection={key,sessions,abort:new AbortController()};
    const activeKeys=allKeys.filter(value=>!current.rejectedSpecs.has(value));
    // The gateway accepts 16 specs per stream; excess topics use the same
    // scoped polling as undeclared topics until subscriptions are removed.
    const keys=activeKeys.filter(value=>{
      const spec=JSON.parse(value),scope=sessionScope(spec);
      if(scope)sessions.add(scope);
      return current.topics.has(spec.kind);
    }).slice(0,16);
    const legacy=activeKeys.filter(value=>!keys.includes(value));
    const body=JSON.stringify({specs:keys.map(value=>JSON.parse(value))});
    const matches=()=>connection===stream&&context===current&&!current.denied&&!stream.abort.signal.aborted;
    // Authentication failure ends this binding, including compatibility
    // polling and policy probes. Only an explicit new bind can restore it.
    const deny=async response=>{
      if(!matches())return;
      current.denied=true;
      revoke(null,true);
      // Read the reason before aborting the response body. A late result
      // must never log out a newer binding or stop its stream.
      const value=response?await response.json().catch(()=>null):null;
      if(context!==current)return;
      stop();
      if(!response||response.status===401||value?.authStatus==='revoked')current.rejected(value?.authStatus);
    };
    const poll=pollKeys=>{
      if(!matches()||!visible())return;
      clearTimeout(stream.pollTimer);
      for(const listener of listeners)if(matches()&&pollKeys.includes(listener.key)&&listener.active())dispatch(listener);
      if(matches()&&visible())stream.pollTimer=setTimeout(()=>poll(pollKeys),3000);
    };
    const pollLegacy=()=>{if(legacy.length&&!stream.pollTimer)poll(legacy);};
    if(unsupported){if(activeKeys.length)poll(activeKeys);return;}
    if(!keys.length){if(legacy.length)poll(legacy);return;}
    const chat=keys.some(key=>JSON.parse(key).kind==='session');
    let watchdog,reader,terminal=false,fallbackOnly=false,reopen=false,firstFrame=true;
    stream.abort.signal.addEventListener('abort',()=>clearTimeout(watchdog),{once:true});
    // The gateway sends a first frame immediately and a heartbeat every 12s.
    // Allow a slow route the full silence budget after two failed handshakes.
    const watch=()=>{clearTimeout(watchdog);watchdog=setTimeout(()=>{
      stream.abort.abort('timeout');stream.socket?.close();
    },chat?(firstFrame&&failures<2?6000:18000):40000);};
    const frameReceived=()=>{if(matches()){firstFrame=false;watch();}};
    const visit=(index,call)=>{
      if(!Number.isInteger(index)||!keys[index])throw Error('Invalid update index');
      for(const listener of listeners)if(matches()&&listener.key===keys[index]&&listener.active())call(listener);
    };
    const receive=text=>{
      if(text.length>4096)throw Error('Update frame too large');
      const event=JSON.parse(text);
      if(event.heartbeat===true){frameReceived();pollLegacy();return;}
      const {changed,unavailable}=event;
      if(!Array.isArray(changed)||!Array.isArray(unavailable))throw Error('Invalid update event');
      if(changed.length)failures=0;
      for(const index of changed)visit(index,invalidate);
      for(const index of unavailable)visit(index,item=>item.failed?.(Object.assign(Error('Update source unavailable'),{code:'source_unavailable'})));
      frameReceived();
      pollLegacy();
    };
    const isolate=async(subset,probe)=>{
      const rejected=[],healthy=[];
      const split=async list=>{
        if(!matches()||!list.length)return true;
        const outcome=await probe(list);
        if(!matches())return false;
        if(outcome==='ok'){healthy.push(...list);return true;}
        if(outcome==='rejected'){
          if(list.length===1){rejected.push(list[0]);return true;}
          const mid=Math.ceil(list.length/2);
          return await split(list.slice(0,mid))&&await split(list.slice(mid));
        }
        return false;
      };
      const mid=Math.ceil(subset.length/2);
      if(!await split(subset.slice(0,mid))||!await split(subset.slice(mid)))return null;
      return {rejected,healthy};
    };
    const probeWs=subset=>new Promise(resolve=>{
      let settled=false;
      const done=(outcome,socket)=>{if(settled)return;settled=true;clearTimeout(probeTimer);socket?.close();resolve(outcome);};
      const address=new URL(path,location.href);
      address.protocol=address.protocol==='https:'?'wss:':'ws:';
      const socket=new WebSocket(address.href,['bridge.updates.v1',current.csrf]);
      const probeTimer=setTimeout(()=>done('error',socket),10000);
      stream.abort.signal.addEventListener('abort',()=>done('abort',socket),{once:true});
      socket.onopen=()=>{if(matches()&&!settled)socket.send(JSON.stringify({specs:subset.map(value=>JSON.parse(value))}));else done('abort',socket);};
      socket.onmessage=()=>done('ok',socket);
      socket.onclose=event=>{
        if(!settled&&event.code===4401)void deny();
        done(event.code===1008?'rejected':'error',socket);
      };
      socket.onerror=()=>done('error',socket);
    });
    const probeHttp=async subset=>{
      const controller=new AbortController(),onAbort=()=>{clearTimeout(timeout);controller.abort();};
      stream.abort.signal.addEventListener('abort',onAbort,{once:true});
      const timeout=setTimeout(onAbort,10000);
      try{
        const res=await fetch(window.BridgeRelayURL?.(path)||path,{
          method:'POST',cache:'no-store',credentials:'same-origin',redirect:'error',signal:controller.signal,
          headers:{'Content-Type':'application/json','X-CSRF-Token':current.csrf},
          body:JSON.stringify({specs:subset.map(value=>JSON.parse(value))}),
        });
        if(res.status===401||res.status===403){await deny(res);return 'error';}
        if(res.status===400)return 'rejected';
        if(res.ok&&res.body&&res.headers.get('Content-Type')?.startsWith('text/event-stream')){
          controller.abort();void res.body.cancel().catch(()=>{});return 'ok';
        }
        return 'error';
      }catch{return 'error';}
      finally{clearTimeout(timeout);stream.abort.signal.removeEventListener('abort',onAbort);controller.abort();}
    };
    const rejectIsolated=(isolated,error)=>{
      for(const bad of isolated.rejected){
        if(current.rejectedSpecs.size>=64)current.rejectedSpecs.delete(current.rejectedSpecs.values().next().value);
        current.rejectedSpecs.add(bad);
        for(const item of listeners)if(item.key===bad&&item.active())item.failed?.(error);
      }
      reopen=true;
    };
    try{
      if(!window.BridgeSharedRelay&&!window.BridgeChannelLink?.alternate&&!preferStream&&typeof WebSocket==='function'){
        // The ordinary gateway gives the browser an upgrade; proxies that
        // cannot upgrade can deliver the same invalidations as a stream.
        let received=false;
        try{
          const address=new URL(path,location.href);
          address.protocol=address.protocol==='https:'?'wss:':'ws:';
          await new Promise((resolve,reject)=>{
            const socket=stream.socket=new WebSocket(address.href,['bridge.updates.v1',current.csrf]);
            watch();
            socket.onopen=()=>{if(matches()&&stream.socket===socket)socket.send(body);};
            socket.onmessage=event=>{
              if(!matches()||stream.socket!==socket)return;
              try{receive(event.data);received=true;}
              catch(error){reject(error);socket.close();}
            };
            socket.onclose=event=>{
              if(event.code===4401&&stream.socket===socket)void deny();
              reject(Object.assign(Error('Update socket closed'),{code:event.code}));
            };
            socket.onerror=()=>reject(Error('Update socket unavailable'));
            stream.abort.signal.addEventListener('abort',resolve,{once:true});
          });
        }catch(error){
          if(!matches())return;
          if(received)throw error;
          if(!received&&error.code===1008){
            clearTimeout(watchdog);stream.socket?.close();stream.socket=null;
            if(keys.length>1){
              const isolated=await isolate(keys,probeWs);
              if(!matches())return;
              if(isolated&&isolated.rejected.length&&isolated.healthy.length){rejectIsolated(isolated,error);return;}
              if(isolated&&isolated.rejected.length&&!isolated.healthy.length){terminal=true;throw error;}
            }else{
              terminal=true;throw error;
            }
          }
          preferStream=true;
        }finally{
          if(connection===stream&&context===current&&!received&&stream.abort.signal.reason==='timeout')preferStream=true;
          clearTimeout(watchdog);stream.socket?.close();stream.socket=null;
        }
        if(!matches())return;
      }
      watch();
      const response=await fetch(window.BridgeRelayURL?.(path)||path,{
        method:'POST',cache:'no-store',credentials:'same-origin',redirect:'error',signal:stream.abort.signal,
        headers:{'Content-Type':'application/json','X-CSRF-Token':current.csrf},body,
      });
      if(!matches())return;
      if([404,405,501].includes(response.status)){
        unsupported=true;terminal=true;fallbackOnly=true;revoke();clearTimeout(watchdog);poll(activeKeys);return;
      }
      if(response.status===401||response.status===403){
        await deny(response);return;
      }
      if(response.status===400&&keys.length>1){
        clearTimeout(watchdog);
        const isolated=await isolate(keys,probeHttp);
        if(!matches())return;
        if(isolated&&isolated.rejected.length&&isolated.healthy.length){
          rejectIsolated(isolated,Object.assign(Error('Update stream unavailable'),{status:400}));
          return;
        }
      }
      if(!response.ok||!response.body||!response.headers.get('Content-Type')?.startsWith('text/event-stream')){
        terminal||=[400,404,405,501].includes(response.status)||response.ok;
        throw Object.assign(Error('Update stream unavailable'),{status:response.status});
      }
      pollLegacy();
      reader=response.body.getReader();
      const decoder=new TextDecoder();
      let buffer='';
      while(matches()){
        // A stalled, partial SSE frame is not evidence of a live subscription.
        const {value,done}=await reader.read();
        if(done)throw Error('Update stream closed');
        if(!matches())return;
        buffer+=decoder.decode(value,{stream:true});
        let end;
        while((end=buffer.indexOf('\n\n'))>=0){
          const line=buffer.slice(0,end);buffer=buffer.slice(end+2);
          if(line.startsWith(':')){frameReceived();continue;}
          if(!line.startsWith('data: '))throw Error('Invalid update event');
          receive(line.slice(6));
        }
        if(buffer.length>4096)throw Error('Update frame too large');
      }
    }catch(error){
      if(connection===stream&&context===current&&(!stream.abort.signal.aborted||stream.abort.signal.reason==='timeout')){
        for(const item of listeners)if(activeKeys.includes(item.key)&&item.active())item.failed?.(error);
      }
    }finally{
      clearTimeout(watchdog);if(reader)void reader.cancel().catch(()=>{});
      if(!fallbackOnly)clearTimeout(stream.pollTimer);
      if(connection===stream&&reopen){
        connection=null;
        if(context===current&&visible())void open(key,allKeys);
      }else if(connection===stream&&!terminal){
        connection=null;
        // A live chat gets one fast retry. Persistent outages keep the cap.
        const delay=chat&&failures===0?250:Math.min(30000,1000*2**Math.min(failures,5));
        failures++;
        if(visible()&&!timer)timer=setTimeout(()=>{timer=null;sync();},delay+Math.random()*500);
      }
    }
  }
  for(const name of ['online','offline','bridge-private-paused','bridge-chat-foreground','pagehide','pageshow']){
    window.addEventListener(name,event=>{
      if(event.type==='offline')offline=true;
      if(event.type==='online')offline=false;
      if(event.type==='bridge-private-paused')privatePaused=true;
      if(event.type==='pagehide')hidden=true;
      if(event.type==='pageshow')hidden=false;
      sync();
    });
  }
  function replaceRoute(event){
    // A new route invalidates the old transport, never the authentication
    // requirement. Reuse only the current page's existing credentials.
    if(event.type==='bridge-private-ready')privatePaused=false;
    revoke();stop();failures=0;preferStream=false;
    if(visible())for(const listener of listeners){
      if(listener.active()&&!context.rejectedSpecs.has(listener.key))invalidate(listener);
    }
    sync();
  }
  window.addEventListener('bridge-channel-changed',replaceRoute);
  window.addEventListener('bridge-private-ready',replaceRoute);
  window.addEventListener('bridge-page-read-state',()=>{
    if(visible())for(const listener of listeners){
      if(listener.active()&&!context.rejectedSpecs.has(listener.key))invalidate(listener);
    }
    sync();
  });
  document.addEventListener('bridge-hot-offline',sync);
  document.addEventListener('visibilitychange',sync);
  function suspend(){
    context=null;revoke(null,true);stop();
    for(const item of listeners){item.dirty=false;item.busy=null;}
  }
  for(const name of ['bridge-logged-out','bridge-auth-lost'])document.addEventListener(name,suspend);
  return {listen,sync,reserveSession,bind(csrf,rejected,topics){
    suspend();
    context={csrf,rejected,topics:new Set(Array.isArray(topics)?topics:legacyTopics),rejectedSpecs:new Set(),reading:new Set()};
    failures=0;preferStream=false;unsupported=false;
    for(const listener of listeners)listener.failures=0;
    sync();
  },suspend};
})();
