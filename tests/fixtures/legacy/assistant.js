// Loaded inside WebScriptLoader's origin-bound, top-level closure.
(() => {
  const ask = window.prompt.bind(window);
  const channel = 'codexbridge-assistant:__BRIDGE_CLIPBOARD_TOKEN__';
  const call = (op, key = '') => {
    // The picker already runs inside the verified document. Carry its
    // exclusions through this tap instead of waiting for a second script
    // evaluation behind a busy timeline. Never pass a destination or grant.
    if (op === 'directory' && !key) {
      let hidden;
      try {
        const value = window.assistantUI?.hiddenApplications?.();
        if (typeof value === 'string' && value.length <= 8192) hidden = JSON.parse(value);
      } catch { /* Older documents use the independent read below. */ }
      if (Array.isArray(hidden) && hidden.length <= 128 && hidden.every(id =>
          typeof id === 'string' && /^(?:codex|claude|deepseek|zcode|antigravity|(?:codex|claude|deepseek|wsl|wsl-claude):[a-f0-9]{32})$/.test(id))) {
        try { return JSON.parse(ask(channel.replace('assistant:', 'directory:'), JSON.stringify(hidden)) || 'null'); }
        catch { return null; }
      }
    }
    try { return JSON.parse(ask(channel, JSON.stringify({op, key})) || 'null'); }
    catch { return null; }
  };
  // UI readiness only. Identity is proved independently by OfflineBridge.
  document.addEventListener('DOMContentLoaded',()=>{
    const app=document.getElementById('app'),login=document.getElementById('login');
    if(!app||!login)return;
    const observer=new MutationObserver(check);
    function check(){
      if(!document.documentElement.classList.contains('code-assistant')||(app.hidden&&login.hidden))return;
      if(call('ready'))observer.disconnect();
    }
    for(const el of [app,login])observer.observe(el,{attributes:true,attributeFilter:['hidden']});
    document.addEventListener('bridge-authenticated',check,{once:true});
    window.addEventListener('bridge-private-ready',check);
    check();
  },{once:true});
  // Join the existing page stream, using the exact field order of both
  // session controllers. No content or control state passes through prompt.
  const readers = new Map();
  function detach(key) {
    const reader = readers.get(key);
    if (!reader) return false;
    readers.delete(key);
    reader.queue?.stop?.();
    reader.stop?.();
    if (reader.side && !reader.passive) window.assistantUI?.releaseSide?.(key);
    return true;
  }
  function topic(provider, host, id) {
    const family = provider.split(':')[0];
    const entry = family === 'codex' ? (/^(codex|wsl):[a-f0-9]{32}$/.test(host) ? host : '') :
      (provider === family ? '' : provider);
    return {kind:'session', provider:family, entry, host, id};
  }
  // Reserve only a scope that has no page owner. No credential, message,
  // subscription data or editing permission crosses this handshake.
  function reserve(key, provider, host, id, side = false) {
    if (typeof side !== 'boolean' || !window.BridgeUpdates?.reserveSession || !/^[0-9a-f-]{36}$/.test(key) ||
        !provider || !host || !id || readers.has(key) || document.hidden || navigator.onLine === false ||
        window.assistantUI?.canEditSession?.(provider, host, id) !== false) return false;
    const reader = {side, provider, host, id, reserved:true, passive:true};
    const lost = expired => {
      if (readers.get(key) !== reader) return;
      // A new binding must never inherit the old reader, even if the new
      // page starts listening to a session with exactly the same name.
      if (expired === true) {
        call('readerExpired', key);
        detach(key);
      } else if (call('streamLost', key) !== true) detach(key);
    };
    const release = window.BridgeUpdates.reserveSession(topic(provider, host, id), lost);
    if (typeof release !== 'function') return false;
    for (const [old, item] of readers) if (item.side === side) detach(old);
    reader.stop = release;
    readers.set(key, reader);
    return true;
  }
  function resume(key) {
    const reader = readers.get(key);
    if (!reader?.reserved) return false;
    detach(key);
    return follow(key, reader.provider, reader.host, reader.id, reader.side, true);
  }
  function follow(key, provider, host, id, side = false, passive = false) {
    if (!window.BridgeUpdates?.listen || !/^[0-9a-f-]{36}$/.test(key) ||
        !provider || !host || !id || document.hidden || navigator.onLine === false ||
        typeof side !== 'boolean' || readers.has(key)) return false;
    for (const [old, reader] of readers) if (reader.side === side) detach(old);
    const reader = {side, provider, host, id, passive};
    readers.set(key, reader);
    const signal = op => {
      if (readers.get(key) === reader && call(op, key) !== true) detach(key);
    };
    try {
      reader.stop = window.BridgeUpdates.listen(topic(provider, host, id),
        () => signal('changed'), {failed:() => signal('stale')});
      if (readers.get(key) === reader) return true;
      reader.stop?.();
    } catch { detach(key); }
    return false;
  }
  function expire() {
    for (const key of readers.keys()) {
      call('readerExpired', key);
      detach(key);
    }
  }
  window.addEventListener('offline', () => {
    for (const [key, reader] of readers) {
      if (reader.reserved) {
        call('readerExpired', key);
        detach(key);
      } else call('stale', key);
    }
  });
  for (const event of ['pagehide','bridge-private-paused']) window.addEventListener(event, expire);
  for (const event of ['bridge-logged-out','bridge-auth-lost']) document.addEventListener(event, expire);
  // A queue lease is separate from the session listener. Late cleanup of a
  // covered panel must not remove a newer panel's subscription.
  function watchQueue(key, lease, host, id, enabled) {
    const reader = readers.get(key);
    if (!reader || reader.passive || reader.provider !== 'codex' || reader.host !== 'local' || host !== reader.host ||
        reader.id !== id || !/^[0-9a-f-]{36}$/.test(lease) || typeof enabled !== 'boolean') return false;
    if (!enabled) {
      if (reader.queue?.lease !== lease) return false;
      const old = reader.queue;
      delete reader.queue;
      old.stop?.();
      return true;
    }
    if (document.hidden || navigator.onLine === false) return false;
    if (reader.queue?.lease === lease) return true;
    reader.queue?.stop?.();
    const queue = reader.queue = {lease};
    const active = () => readers.get(key) === reader && reader.queue === queue;
    const signal = op => {
      if (active() && call(op, lease) !== true) watchQueue(key, lease, host, id, false);
    };
    try {
      queue.stop = window.BridgeUpdates.listen({kind:'queue',provider:'codex',host,id,entry:''},
        () => signal('queueChanged'), {active, failed:() => signal('queueStale')});
      if (active()) return true;
      queue.stop?.();
    } catch { if (active()) delete reader.queue; }
    return false;
  }
  function ownsSide(key, host, id) {
    const reader = readers.get(key);
    return !!reader?.side && !reader.passive && reader.provider === 'codex' && reader.host === host && reader.id === id;
  }
  Object.defineProperty(window, 'CodeAssistantNative', {value: Object.freeze({call, follow, reserve, resume, detach, ownsSide, watchQueue, measure: () => call('measure'), canWrite: () => call('transport') === true})});
})();
