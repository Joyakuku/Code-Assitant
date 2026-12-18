'use strict';

// One rail per workbench. Only explicit tab closure may release a tool.
class AssistantRail {
  constructor(bench,{node,button,local,icon,layout}){
    Object.assign(this,{bench,node,button,local,layout,revision:0});
    const {workspaceEntry:trigger,strip,panel,divider}=bench;
    trigger.replaceChildren(icon('right'));
    trigger.classList.add('ca-button','ca-square');
    trigger.setAttribute('aria-expanded','false');
    strip.remove();
    this.root=node('section','ca-rail');this.root.setAttribute('aria-label',local('工作区','Workspace'));
    this.root.inert=true;
    this.shade=node('div','ca-rail-shade');this.shade.onclick=()=>this.hide();
    const header=node('div','ca-rail-head');
    this.close=button(local('收起工作区','Hide workspace'),()=>this.hide(),'right',true);
    this.closeTab=button(local('关闭当前标签','Close current tab'),()=>bench.close(bench.current.active),'close',true);
    this.heading=node('strong','',local('工作区','Workspace'));
    this.toggleTools=button(local('工作区工具','Workspace tools'),()=>this.setFolded(!this.tools.hidden),'down',true);
    this.toggleTools.classList.add('ca-rail-toggle');
    this.closeTab.classList.add('ca-close-tab');
    header.append(this.heading,this.toggleTools,this.closeTab,this.close);
    // WebViews don't always synthesize dblclick for touch. Ignore drags and
    // interactive content so double taps never activate tools or disturb editors.
    const safe=target=>!target.closest('button,a,input,select,textarea,summary,pre,code,[contenteditable],.wb-terminal-screen');
    this.root.addEventListener('dblclick',event=>{
      if(this.tools.hidden&&safe(event.target))this.setFolded(false);
    });
    let start,last;
    this.root.addEventListener('pointerdown',event=>{
      start=event.pointerType==='touch'&&event.isPrimary&&this.tools.hidden&&safe(event.target)?event:null;
      if(!start)last=null;
    });
    this.root.addEventListener('pointerup',event=>{
      const near=(a,b)=>Math.hypot(a.clientX-b.clientX,a.clientY-b.clientY)<22;
      if(!start||event.pointerId!==start.pointerId||!near(start,event)||event.timeStamp-start.timeStamp>300){last=null;return;}
      if(last&&event.timeStamp-last.timeStamp<340&&near(last,event)){this.setFolded(false);last=null;}
      else last=event;
      start=null;
    });
    this.tools=node('nav','ca-rail-tools');
    this.root.append(header,this.tools,bench.tabs,panel);
    divider.after(this.shade,this.root);
    bench.chat.classList.add('ca-workbench');
    // Font scaling may change the minimum widths without a viewport resize.
    this.measure=node('span','ca-rail-measure');this.root.append(this.measure);
    // Docking may resize the very root that triggered the observer. Defer the
    // layout write until the next frame and recheck the active workbench.
    let frame=0;
    const resize=new ResizeObserver(()=>{
      if(!this.open||frame)return;
      frame=requestAnimationFrame(()=>{frame=0;if(this.open&&this.root.isConnected)this.paint();});
    });
    resize.observe(this.measure);resize.observe(this.root);
  }
  setFolded(folded){
    const s=this.bench.current;
    if(!s)return;
    s.toolsFolded=folded;
    this.updateTools();
  }
  updateTools(){
    const s=this.bench.current;
    const compact=AssistantLayout.compactTools();
    const folded=compact&&!!s?.toolsFolded;
    this.tools.hidden=folded;
    this.root.classList.toggle('ca-tools-folded',folded);
    this.toggleTools.hidden=!compact;
    this.toggleTools.setAttribute('aria-expanded',String(!folded));
    const current=this.tools.querySelector('[aria-pressed=true] span');
    const title=s?.files.find(tab=>tab.id===s.active)?.name;
    this.heading.textContent=folded?current?.textContent||title||this.local('工作区','Workspace'):this.local('工作区','Workspace');
    delete this.heading.dataset.caLabel;
  }
  get open(){return !!this.bench.current?.railOpen;}
  canSplit(){return AssistantLayout.canDock(this.bench.chat);}
  ratio(value,remember,width,divider){
    if(!width)return;
    const {main,right}=AssistantLayout.limits(),{current,chat,divider:handle}=this.bench;
    const min=(main+divider/2)/width,max=1-(right+divider/2)/width;
    const ratio=Math.min(max,Math.max(min,value));
    if(remember)current.splitRatio=ratio;
    chat.style.setProperty('--wb-left',(width*ratio-divider/2)+'px');
    for(const [key,n] of [['min',min],['max',max],['now',ratio]])handle.setAttribute('aria-value'+key,String(Math.round(n*100)));
  }
  toggle(){
    const b=this.bench,s=b.current;if(!s)return;
    if(this.open)return this.hide();
    const last=s.files.find(tab=>tab.id===s.lastToolTab&&!tab.chatId);
    if(last)b.select(last.id);else b.files();
    this.close.focus({preventScroll:true});
  }
  hide(){
    if(!this.open)return;
    const b=this.bench;
    b.current.railOpen=false;b.current.active='chat';b.current.splitTab=null;
    b.cancelLocate();this.paint();b.workspaceEntry.focus({preventScroll:true});
  }
  confirmTerminal(){return confirm(this.local('关闭终端并结束其中的进程？','Close the terminal and end its processes?'));}
  navigation(){
    const b=this.bench,s=b.current;if(!s)return;
    const tools=b.tools().filter(t=>!t.unavailable);
    const signature=JSON.stringify([BridgeI18n.language(),tools.map(t=>t.id)]);
    if(this.signature!==signature){
      this.signature=signature;this.tools.replaceChildren();
      for(const {id,label,run} of tools){
        const item=b.button('',()=>{
          run();
          if(this.open&&AssistantLayout.compactTools()){
            this.setFolded(true);
            this.toggleTools.focus({preventScroll:true});
          }
        },label);item.dataset.workspaceTool=id;
        item.append(window.BridgeUIIcons.create(id),b.node('span','',label));this.tools.append(item);
      }
    }
    const category=s.active.startsWith('file:')?'files':s.active.startsWith('side:')?'sidechat':s.active;
    for(const item of this.tools.children)item.setAttribute('aria-pressed',String(item.dataset.workspaceTool.toLowerCase()===category));
    this.updateTools();
    const extra=s.files.filter(tab=>!tab.chatId&&!['files','terminal','git','agents','sidechat'].includes(tab.id));
    const tabsKey=JSON.stringify([s.key,s.active,extra.map(t=>[t.id,t.name])]);
    if(this.tabsKey===tabsKey)return;
    this.tabsKey=tabsKey;b.tabs.replaceChildren();b.tabs.hidden=!extra.length;
    for(const tab of extra){
      const item=b.raw(b.button(tab.name,()=>b.select(tab.id)));item.dataset.tab=tab.id;
      item.setAttribute('role','tab');item.setAttribute('aria-selected',String(tab.id===s.active));b.tabs.append(item);
      if(tab.id===s.active)b.tabs.scrollLeft=item.offsetLeft-b.tabs.offsetLeft;
    }
  }
  paint(){
    const b=this.bench,s=b.current;
    this.layout();
    const active=s?.files.find(t=>t.id===s.active&&!t.chatId),shown=!!active&&this.open;
    const dock=shown&&this.canSplit();b.splitEligible=this.canSplit();
    b.chat.classList.toggle('ca-rail-open',shown);b.chat.classList.toggle('wb-split',dock);
    b.workspaceEntry.setAttribute('aria-expanded',String(shown));
    if(b.mainPane.inert!==(shown&&!dock))b.mainPane.inert=shown&&!dock;
    if(this.root.inert===shown)this.root.inert=!shown;
    if(this.last!==active||this.shown!==shown)this.revision++;
    this.last=active;this.shown=shown;
    if(s)s.splitTab=dock?s.active:null;
    if(dock)b.setRatio(s.splitRatio??.58,false);
    if(shown){
      // Keep inactive views mounted for the current root. Detached roots retain
      // their DOM nodes and controllers without sharing input or scroll state.
      if(this.session!==s){
        this.session=s;b.panel.replaceChildren();this.tabsKey=null;
      }
      this.navigation();
      for(const child of [...b.panel.children])if(!s.files.some(t=>t.body===child))child.remove();
      if(active.body.parentElement!==b.panel)b.panel.append(active.body);
      for(const child of b.panel.children)child.hidden=child!==active.body;
      b.panel.hidden=false;
      this.closeTab.hidden=!!active.review;
    }else if(this.session!==s){this.session=null;b.panel.replaceChildren();this.tabsKey=null;}
    b.refreshThumbnails();window.BridgeUpdates?.sync();
  }
  breadcrumbs(session,tab,path){
    const b=this.bench;
    const address=tab.body.querySelector('.wb-address');
    if(!address||address.contains(document.activeElement))return;
    if(!tab.body.contains(tab.crumbs||null)){
      const nav=tab.crumbs=this.node('nav','ca-crumbs');
      nav.setAttribute('aria-label',this.local('当前路径','Current path'));
      const input=address.querySelector('.wb-path');
      const toggle=editing=>{
        nav.hidden=editing;address.hidden=!editing;
        edit.setAttribute('aria-expanded',String(editing));
        if(editing){input.focus();input.select();}
        else{input.value=session.directory;edit.focus();nav.scrollLeft=nav.scrollWidth;}
      };
      const edit=this.button(this.local('编辑路径','Edit path'),()=>toggle(address.hidden),'edit',true);
      edit.classList.add('ca-edit-path');
      edit.setAttribute('aria-expanded','false');
      address.hidden=true;address.before(nav,edit);
      const filters=tab.body.querySelector('.wb-filters'),summary=tab.body.querySelector('.wb-file-summary');
      const expand=visible=>{
        summary.hidden=!visible;
        options.setAttribute('aria-expanded',String(visible));
      };
      const options=this.button(this.local('筛选与排序','Filter and sort'),()=>expand(summary.hidden),'filter',true);
      summary.prepend(filters.querySelector('label'));
      filters.append(tab.status,options);
      options.classList.toggle('ca-active',session.hidden||!!session.sort&&session.sort!=='name-asc');
      expand(false);
      address.addEventListener('keydown',event=>{
        if(event.key!=='Escape'||event.isComposing)return;
        event.stopPropagation();event.preventDefault();toggle(false);
      });
    }
    tab.crumbs.replaceChildren();
    const parts=[];
    for(let dir=path;dir;dir=b.directoryParent(dir)){
      const target=dir,label=dir.split(/[\\/]/).pop()||dir;
      const item=b.raw(b.button(label,()=>{session.search='';b.directory(session,tab,target);},target));
      if(dir===path)item.setAttribute('aria-current','location');
      parts.unshift(item);
    }
    tab.crumbs.append(...parts);tab.crumbs.scrollLeft=tab.crumbs.scrollWidth;
  }
}
