'use strict';
(() => {
  // One packaged screen. No session id, URL, cookie or command dispatcher.
  const ask = window.prompt.bind(window);
  const screen = document.getElementById('screen');
  const term = new Terminal({
    fontFamily:'Menlo, Consolas, monospace',fontSize:14,scrollback:2000,disableStdin:true,
    cursorBlink:false,cursorStyle:'block',cursorInactiveStyle:'block',allowProposedApi:false,
    theme:{background:'#11151b',foreground:'#e2e8f0',green:'#85c98f',cursor:'#ffffff',cursorAccent:'#11151b'},
    linkHandler:{activate:()=>{}}
  });
  const fit = new FitAddon.FitAddon();
  term.loadAddon(fit);
  for (const code of [0,1,2,52]) term.parser.registerOscHandler(code,()=>true);
  term.open(screen);
  term.textarea.setAttribute('aria-label','终端直接输入');
  let token='',enabled=false,direct=false,rendering=false,frame=0,touch=null;
  function emit(kind,value){
    if(!token)return false;
    try{return ask('terminal:'+token,JSON.stringify({kind,value}))==='ok';}catch{return false;}
  }
  function lock(){
    enabled=false;
    term.options.disableStdin=true;
    term.textarea.readOnly=true;
    term.blur();
  }
  function layout(){
    frame=0;
    if(!token||document.hidden||!screen.clientWidth||!screen.clientHeight)return;
    const size=fit.proposeDimensions();
    if(!size||!Number.isFinite(size.cols)||!Number.isFinite(size.rows))return;
    const cols=Math.min(500,Math.max(2,Math.floor(size.cols)));
    const rows=Math.min(300,Math.max(2,Math.floor(size.rows)));
    if(cols!==term.cols||rows!==term.rows)term.resize(cols,rows);
    emit('size',[cols,rows]);
  }
  const schedule=()=>{if(!frame)frame=requestAnimationFrame(layout);};
  const observer=new ResizeObserver(schedule);
  observer.observe(screen);
  document.addEventListener('visibilitychange',()=>{if(document.hidden)lock();else schedule();});
  window.addEventListener('pagehide',()=>{token='';lock();observer.disconnect();cancelAnimationFrame(frame);});
  term.onData(data=>{
    if(enabled&&direct&&data&&!document.hidden&&!emit('input',data))lock();
  });
  // xterm translates wheel events according to the foreground application's mouse mode.
  screen.addEventListener('touchstart',event=>{
    const point=event.touches[0];
    touch=event.touches.length===1?{id:point.identifier,y:point.pageY}:null;
  },{passive:true,capture:true});
  screen.addEventListener('touchmove',event=>{
    const point=event.touches[0];
    if(!touch||event.touches.length!==1||point.identifier!==touch.id){touch=null;return;}
    const deltaY=touch.y-point.pageY;touch.y=point.pageY;
    if(!enabled||!direct||!deltaY||term.modes.mouseTrackingMode==='none'||term.hasSelection())return;
    term.element.dispatchEvent(new WheelEvent('wheel',{bubbles:true,cancelable:true,deltaY,
      deltaMode:WheelEvent.DOM_DELTA_PIXEL,clientX:point.clientX,clientY:point.clientY}));
    event.preventDefault();event.stopPropagation();
  },{passive:false,capture:true});
  for(const event of ['touchend','touchcancel'])screen.addEventListener(event,()=>{touch=null;},{passive:true});
  lock();
  Object.defineProperty(window,'TerminalScreen',{value:Object.freeze({
    bind(key){
      if(token||typeof key!=='string'||!/^[0-9a-f-]{36}$/i.test(key))return false;
      token=key;layout();return true;
    },
    configure(ready,mode,size){
      if(!token||typeof ready!=='boolean'||typeof mode!=='boolean'||!Number.isInteger(size)||size<10||size>28)return false;
      enabled=ready&&!document.hidden;direct=mode;
      if(!enabled||!direct)lock();
      else {term.options.disableStdin=false;term.textarea.readOnly=false;}
      if(term.options.fontSize!==size)term.options.fontSize=size;
      schedule();return true;
    },
    write(seq,reset,data){
      if(!token||rendering||!Number.isSafeInteger(seq)||seq<1||typeof reset!=='boolean'||
         typeof data!=='string'||data.length>524288)return false;
      rendering=true;
      if(reset){term.reset();if(!enabled||!direct)lock();}
      term.write(data,()=>{rendering=false;emit('rendered',seq);});
      return true;
    },
    clear(){if(!token)return false;term.clear();return true;},
    pasteMode(){return !token||rendering||document.hidden?-1:term.modes.bracketedPasteMode?1:0;}
  })});
})();
