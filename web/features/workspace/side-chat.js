'use strict';

// The parent owns creation and termination. Closing a view never ends a child.
class SideChatPanel {
  constructor(workbench, session, tab) {
    Object.assign(this, {workbench, session, tab});
    this.creationId = uuid();
    this.temporaryCreationId = uuid();
    const n = (...args) => workbench.node(...args);
    this.toolbar = n('div', 'wb-toolbar');
    this.createButton = workbench.button('新建侧边聊天', () => this.create());
    this.temporaryButton = workbench.button('新建临时侧聊', () => this.create(true));
    this.refreshButton = workbench.button('↻', () => this.load(), '刷新');
    this.toolbar.append(this.createButton, this.temporaryButton, this.refreshButton);
    this.help = n('p', 'wb-status', '侧边聊天使用 Codex App 原生方案；临时侧聊在结束或网关重启后清除。');
    this.status = n('p', 'wb-status'); this.status.setAttribute('role', 'status');
    this.list = n('div', 'wb-agents-list');
    tab.body.append(this.toolbar, this.help, this.status, this.list);
    this.load();
  }
  url() { return this.workbench.endpoint(this.session, 'side-chat') + '&view=native'; }
  relabel() { this.paint(); }
  async load() {
    if (this.disposed || this.loading) return;
    const controller = this.controller = new AbortController(); this.loading = true;
    this.refreshButton.disabled = true; this.status.textContent = BridgeI18n.t('正在读取聊天…');
    try {
      const result = await this.workbench.request(this.url(), undefined, controller.signal);
      if (this.disposed) return;
      this.chats = result.chats || []; this.paint();
    } catch (error) {
      if (!this.disposed && !controller.signal.aborted) this.status.textContent = BridgeI18n.t(error.message);
    } finally {
      this.loading = false; this.refreshButton.disabled = false;
    }
  }
  paint() {
    if (this.disposed || !this.chats) return;
    const n = (...args) => this.workbench.node(...args), scroll = this.list.scrollTop;
    this.list.replaceChildren(); this.status.textContent = '';
    for (const chat of this.chats) {
      const row = n('div', 'wb-agent-card wb-side-chat-row'), title = chat.title || '未命名聊天';
      const open = this.workbench.button('', () => this.open(chat), title);
      open.append(this.workbench.raw(n('strong', '', title)));
      if (chat.archived) open.append(n('small', '', '已归档'));
      const more = chat.temporary ? this.workbench.button('结束', () => this.end(chat), '结束临时侧聊') :
        this.workbench.button('⋯', () => this.workbench.openSessionMenu?.(chat, more), '聊天菜单');
      row.append(open, more); this.list.append(row);
    }
    if (!this.chats.length) this.list.append(n('p', 'wb-empty', '此聊天还没有侧边聊天。'));
    this.list.scrollTop = scroll;
  }
  open(chat) {
    if(this.disposed||this.workbench.current!==this.session)return;
    if(this.workbench.rail)return this.workbench.openSideConversation(this.session,chat);
    return this.workbench.openChat(chat.id, chat.host || this.session.host);
  }
  async create(temporary = false) {
    if (this.disposed || this.creating) return;
    this.creating = true; this.createButton.disabled = this.temporaryButton.disabled = true;
    this.status.textContent = BridgeI18n.t('正在创建侧边聊天…');
    try {
      const key = temporary ? 'temporaryCreationId' : 'creationId';
      const result = await this.workbench.request(this.url(), {action: temporary ? 'create-temporary' : 'create', creationId: this[key]});
      this[key] = uuid();
      if (this.disposed) return;
      const selected=!this.workbench.rail||this.workbench.isVisible(this.session,this.tab);
      await this.load();
      if(!this.workbench.rail||selected&&this.workbench.isVisible(this.session,this.tab))
        await this.open({...result,temporary});
    } catch (error) {
      if (!this.disposed) this.status.textContent = BridgeI18n.t(error.message);
    } finally {
      this.creating = false; this.createButton.disabled = this.temporaryButton.disabled = false;
    }
  }
  async end(chat) {
    if (this.creating || this.ending || !confirm(BridgeI18n.t('结束临时侧聊并清除内容？主聊天不受影响。'))) return;
    const cleanup = this.workbench.temporaryCleanup?.(chat.id, chat.host || this.session.host);
    this.ending = true;
    try {
      await this.workbench.request(this.url(), {action: 'close', id: chat.id});
      try {
        const id=(this.workbench.rail?'side:':'child:')+chat.id;
        if(this.workbench.current===this.session)await this.workbench.close(id);
        else {
          const index=this.session.files.findIndex(t=>t.id===id);
          if(index!==-1)this.session.files.splice(index,1)[0].conversation?.dispose();
          if(this.session.active===id){this.session.active='sidechat';this.session.lastToolTab='sidechat';}
        }
      } finally { cleanup?.(); }
      await this.load();
    } catch (error) { if (!this.disposed) this.status.textContent = BridgeI18n.t(error.message); }
    finally { this.ending = false; }
  }
  // Closing a view never sends stop/archive/delete and never destroys history.
  dispose() { this.disposed = true; this.controller?.abort(); }
}
