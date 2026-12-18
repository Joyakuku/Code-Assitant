'use strict';

// A navigation attempt can be cancelled without a pageshow. A later paint of
// this same, visible document proves it survived; pagehide invalidates that
// proof. Native foreground/route events alone never revive a hidden document.
// Load before other startup scripts: pagehide listeners can settle promises
// between callbacks, so reads must be cancelled before their rejection runs.
window.BridgePageLifecycle=(()=>{
  let phase='active',generation=0,frame=null;
  const reads=new Set();
  const cancelled=error=>error?.code==='page_read_cancelled';
  const cancellation=()=>Object.assign(Error('Page read cancelled'),{name:'AbortError',code:'page_read_cancelled'});
  const visible=()=>!document.hidden&&window.BridgeChatForeground!==false;
  function publish(){window.dispatchEvent(new Event('bridge-page-read-state'));}
  function clearFrame(){if(frame!==null)window.cancelAnimationFrame(frame);frame=null;}
  function pause(next){
    clearFrame();phase=next;generation++;
    for(const read of reads)read.controller.abort(cancellation());
    publish();
  }
  // The new proxy can become available while the old WebView fetch (or its
  // response body) is still pending. Release those readers even on hosts that
  // ignore abort. Never change page visibility or grant an authenticated scope.
  window.addEventListener('bridge-private-ready',()=>{
    // A pending beforeunload paint still owns its navigation generation.
    for(const read of [...reads]){
      const reason=cancellation();
      read.controller.abort(reason);
      read.retire?.(reason);
    }
  });
  function survived(){
    if(phase!=='leaving'||frame!==null||!visible())return;
    const revision=generation;
    frame=window.requestAnimationFrame(()=>{
      frame=null;
      if(revision!==generation||phase!=='leaving'||!visible())return;
      phase='active';publish();
    });
  }
  window.addEventListener('beforeunload',()=>{pause('leaving');survived();});
  window.addEventListener('pagehide',()=>pause('hidden'));
  window.addEventListener('pageshow',()=>{clearFrame();phase='active';publish();});
  for(const name of ['bridge-chat-foreground','bridge-channel-changed','focus'])window.addEventListener(name,survived);
  document.addEventListener('visibilitychange',survived);
  return {
    canRead:()=>phase==='active',cancelled,
    read(upstream){
      if(phase!=='active')throw cancellation();
      const revision=generation,controller=new AbortController();
      const abort=()=>controller.abort(upstream.reason);
      if(upstream?.aborted)abort();else upstream?.addEventListener('abort',abort,{once:true});
      const read={controller};
      reads.add(read);
      return {
        signal:controller.signal,
        wait(task){
          if(controller.signal.aborted)return Promise.race([Promise.reject(controller.signal.reason),task]);
          read.retired??=new Promise((_,reject)=>{read.retire=reject;});
          return Promise.race([task,read.retired]);
        },
        check(){
          if(controller.signal.aborted)throw controller.signal.reason;
          if(revision!==generation)throw cancellation();
        },
        release(){reads.delete(read);upstream?.removeEventListener('abort',abort);},
      };
    },
  };
})();
