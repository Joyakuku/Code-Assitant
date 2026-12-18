'use strict';

// Presentation only. Request IDs, decision scopes, submission and replay guards
// stay with the owning chat controller.
const ChatApprovalUI=(()=>{
  const node=(tag,cls,text)=>{const n=document.createElement(tag);if(cls)n.className=cls;if(text!==undefined)n.textContent=text;return n;};
  function heading(card,label,question=false){
    const head=node('h3','approval-heading'),icon=window.BridgeProcessIcons.create(question?'question':'permission');
    head.append(icon,node('span','',BridgeI18n.t(label)));card.append(head);return head;
  }
  function question(value,{exclusiveWriteIn=true}={}){
    const field=node('fieldset','approval-question');field.dataset.question=value.id;
    field.append(node('legend','',value.question||value.header||value.id));
    const custom=node('textarea','approval-reply');custom.rows=2;custom.placeholder=BridgeI18n.t('回复…');custom.setAttribute('aria-label',BridgeI18n.t('输入你的回复'));
    const options=value.options||[],multiple=value.multiSelect===true,allowCustom=value.allowCustom!==false;
    let select,skip,region,toggle;const checks=[];
    const setReply=open=>{if(region){region.classList.toggle('is-open',open);region.inert=!open;}if(toggle)toggle.setAttribute('aria-expanded',String(open));};
    const clearSkip=()=>{if(skip)skip.checked=false;};
    if(options.length){
      if(multiple){
        const choices=node('div','approval-options');
        for(const option of options){
          const line=node('label','approval-option'),check=node('input');check.type='checkbox';check.value=option.label;check.onchange=clearSkip;
          line.append(check,node('span','',option.label+(option.description?' — '+option.description:'')));choices.append(line);checks.push(check);
        }
        field.append(choices);
      }else{
        select=node('select','approval-select');select.setAttribute('aria-label',value.question||value.header||value.id);
        select.append(new Option(BridgeI18n.t('请选择…'),''));
        for(const option of options)select.append(new Option(option.label+(option.description?' — '+option.description:''),option.label));
        if(allowCustom&&exclusiveWriteIn)select.append(new Option(BridgeI18n.t('自行填写'),'__custom__'));
        select.onchange=()=>{clearSkip();if(exclusiveWriteIn){setReply(select.value==='__custom__');if(select.value!=='__custom__')custom.value='';}};
        const choice=node('div','approval-choice');choice.append(select);field.append(choice);
      }
      if(allowCustom){
        region=node('div','approval-reply-region');const inner=node('div');inner.append(custom);region.append(inner);region.inert=true;
        if(multiple||!exclusiveWriteIn){
          toggle=node('button','plain approval-add-reply',BridgeI18n.t('补充回答'));toggle.type='button';toggle.setAttribute('aria-expanded','false');toggle.onclick=()=>setReply(region.inert);field.append(toggle);
        }
        field.append(region);
      }
    }else if(allowCustom){custom.required=!value.canSkip;field.append(custom);}
    custom.oninput=()=>{if(custom.value.trim()){clearSkip();if(select&&exclusiveWriteIn){select.value='__custom__';setReply(true);}}};
    if(value.canSkip){
      const line=node('label','approval-option approval-skip');skip=node('input');skip.type='checkbox';
      skip.onchange=()=>{if(skip.checked){if(select)select.value='';for(const check of checks)check.checked=false;custom.value='';setReply(false);}};
      line.append(skip,node('span','',BridgeI18n.t('跳过此题')));field.append(line);
    }
    field.answer=()=>select?(select.value==='__custom__'?custom.value:select.value):custom.value;
    field.read=()=>{
      if(skip?.checked)return {answers:[],skipped:true};
      const answers=select&&select.value&&select.value!=='__custom__'?[select.value]:checks.filter(check=>check.checked).map(check=>check.value);
      if(allowCustom&&custom.value.trim()&&(!select||!exclusiveWriteIn||select.value==='__custom__'))answers.push(custom.value.trim());
      return {answers};
    };
    field.snapshot=()=>({choice:select?.value,checked:checks.filter(check=>check.checked).map(check=>check.value),custom:custom.value,skipped:!!skip?.checked,replyOpen:region?!region.inert:false});
    field.restore=saved=>{
      if(!saved)return;
      if(select)select.value=[...select.options].some(option=>option.value===saved.choice)?saved.choice:'';
      for(const check of checks)check.checked=saved.checked?.includes(check.value)||false;
      if(allowCustom)custom.value=saved.custom||'';
      if(skip)skip.checked=!!saved.skipped;
      setReply(select&&exclusiveWriteIn?select.value==='__custom__':!!saved.replyOpen);
    };
    return field;
  }

  return {heading,question};
})();

// Bind every form to its own session, including delayed and partial answers.
function createSessionApprovals(route, root, submittedRequestIds, workModes, busyChange) {
  function renderApprovals(requests) {
    const stamp = JSON.stringify([BridgeI18n.language(), requests]);
    if (stamp === route.approvalStamp) return;
    route.approvalStamp = stamp;
    const container = root,
      previous = new Map([...container.children].map((card) => [card.dataset.request, card])),
      kept = new Set();
    // IDs are scoped to a pending request, not the entire chat lifetime.
    for (const card of previous.values()) {
      const prior = card.approvalRequest;
      if (prior && !requests.some(item => item.id === prior.id && JSON.stringify(item) === JSON.stringify(prior))) {
        submittedRequestIds.delete(prior.id);
      }
    }
    let position = 0;
    for (const request of requests) {
      const old = previous.get(String(request.id)),
        requestStamp = JSON.stringify([BridgeI18n.language(), request]),
        mount = (card) => {
          card.approvalRequest = request;
          card.requestStamp = requestStamp;
          kept.add(card);
          const before = container.children[position++];
          if (before !== card) container.insertBefore(card, before || null);
        };
      if (old?.requestStamp === requestStamp) {
        mount(old);
        continue;
      }
      if (request.method === 'bridge/requestUserInputAsync' && request.supported) {
        mount(renderAsyncApproval(request, old));
        continue;
      }
      if (request.supported && request.params?.computerUse) {
        mount(renderComputerApproval(request));
        continue;
      }
      if (request.method === 'item/plan/requestImplementation' && request.supported) {
        mount(renderPlanApproval(request));
        continue;
      }
      const card = el('section', 'approval');
      card.dataset.request = String(request.id);
      const params = request.params || {},
        method = request.method;
      const heading = method.includes('requestUserInput')
        ? t('Codex 需要你的回复')
        : method.includes('fileChange')
          ? t('允许修改文件？')
          : method.includes('commandExecution')
            ? t('允许运行此命令？')
            : method.includes('permissions')
              ? t('允许本轮权限？')
              : t('待确认请求');
      ChatApprovalUI.heading(
        card,
        method.includes('requestUserInput') ? '问题' : heading,
        method.includes('requestUserInput')
      );
      const controls = Object.create(null);
      if (!request.supported) {
        card.append(el('p', '', params.message || t('请在桌面 App 处理此请求')));
        mount(card);
        continue;
      }
      if (params.reason) card.append(el('p', '', params.reason));
      if (params.command) card.append(el('pre', '', jsonPretty(params.command)));
      if (params.cwd) card.append(el('p', 'muted', params.cwd));
      for (const key of ['changes', 'grantRoot', 'permissions', 'networkApprovalContext'])
        if (params[key]) card.append(el('pre', '', jsonPretty(params[key])));
      const form = el('form');
      if (method.includes('requestUserInput')) {
        for (const question of params.questions || []) {
          const field = ChatApprovalUI.question(question);
          form.append(field);
          controls[question.id] = field.read;
        }
      } else if (method === 'mcpServer/elicitation/request') {
        if (params.message) form.append(el('p', '', params.message));
        const schema = params.requestedSchema || {};
        for (const [key, field] of Object.entries(schema.properties || {})) {
          const label = el('label', '', field.title || key);
          let input;
          if (field.enum) {
            input = el('select');
            input.append(new Option(t('请选择…'), ''));
            for (const [i, value] of field.enum.entries())
              input.append(new Option(field.enumNames?.[i] || String(value), String(value)));
          } else {
            input = el('input');
            input.type =
              field.type === 'boolean'
                ? 'checkbox'
                : ['number', 'integer'].includes(field.type)
                  ? 'number'
                  : 'text';
            if (input.type === 'number') input.step = field.type === 'integer' ? '1' : 'any';
          }
          input.required = (schema.required || []).includes(key) && input.type !== 'checkbox';
          if (field.description) label.append(el('p', 'muted', field.description));
          label.append(input);
          form.append(label);
          controls[key] = () =>
            input.type === 'checkbox'
              ? input.checked
              : input.value === ''
                ? undefined
                : ['number', 'integer'].includes(field.type)
                  ? Number(input.value)
                  : input.value;
        }
      }
      const actions = el('div', 'actions'),
        error = el('p', 'error');
      async function submit(response) {
        if (card.submitting || submittedRequestIds.has(request.id) || card.parentNode !== container) return;
        card.submitting = true;
        const id = route.id,
          host = route.host;
        busyChange(1);
        const buttons = card.querySelectorAll('button');
        buttons.forEach((b) => (b.disabled = true));
        error.textContent = '';
        try {
          await route.respond(id, host, { requestId: request.id, response });
          if (id !== route.id || host !== route.host || card.parentNode !== root) return;
          submittedRequestIds.add(request.id);
          bumpRecency(id, host);
          toast('已发送回应');
          card.append(el('p', 'muted', t('已发送，等待桌面确认…')));
        } catch (e) {
          error.textContent = t(e.message);
          card.submitting = false;
          buttons.forEach((b) => (b.disabled = false));
        } finally {
          busyChange(-1);
        }
      }
      const isInput = method.includes('requestUserInput'),
        isMcp = method === 'mcpServer/elicitation/request';
      const yes = el('button', 'primary', isInput ? t('发送') : t('本次允许'));
      yes.type = 'submit';
      const available = params.availableDecisions;
      const canAccept = !available || available.includes('accept');
      if (isInput || isMcp || canAccept) actions.append(yes);
      if (!isInput) {
        const no = el('button', 'secondary', t('拒绝'));
        no.type = 'button';
        no.onclick = () => submit(isMcp ? { action: 'decline' } : { decision: 'decline' });
        if (!available || available.includes('decline')) actions.append(no);
        if (method.includes('commandExecution') || method.includes('fileChange') || isMcp) {
          const cancel = el('button', 'secondary', t('取消'));
          cancel.type = 'button';
          cancel.onclick = () => submit(isMcp ? { action: 'cancel' } : { decision: 'cancel' });
          if (!available || available.includes('cancel')) actions.append(cancel);
        }
      }
      form.onsubmit = (event) => {
        event.preventDefault();
        if (isInput) {
          const answers = Object.create(null);
          for (const [key, get] of Object.entries(controls)) {
            const {answers: values} = get();
            if (!values.length || values.some(value => !value.trim())) {
              error.textContent = t('请回答所有问题');
              return;
            }
            answers[key] = values;
          }
          submit({ answers });
        } else if (isMcp) {
          const content = {};
          for (const [key, get] of Object.entries(controls)) {
            const value = get();
            if (value !== undefined) content[key] = value;
          }
          submit({ action: 'accept', content });
        } else submit({ decision: 'accept' });
      };
      form.append(actions, error);
      card.append(form);
      if (submittedRequestIds.has(request.id)) {
        card.querySelectorAll('button').forEach((button) => (button.disabled = true));
        card.append(el('p', 'muted', t('已发送，等待桌面确认…')));
      }
      mount(card);
    }
    for (const card of [...container.children]) if (!kept.has(card)) card.remove();
  }
  function renderAsyncApproval(request, previous) {
    const id = route.id,
      host = route.host,
      card = el('section', 'approval'),
      form = el('form'),
      error = el('p', 'error');
    card.dataset.request = String(request.id);
    ChatApprovalUI.heading(card, '问题', true);
    const controls = {},
      fields = new Map(
        [...(previous?.querySelectorAll('[data-question]') || [])].map((node) => [node.dataset.question, node])
      );
    let busy = submittedRequestIds.has(request.id);
    function setBusy(value) {
      busy = value;
      form.querySelectorAll('button,input,select,textarea').forEach((node) => (node.disabled = value));
    }
    async function submit(response) {
      if (busy || card.submitting || submittedRequestIds.has(request.id)) return;
      setBusy(true);
      error.textContent = '';
      busyChange(1);
      try {
        const result = await route.respond(id, host, { requestId: request.id, response });
        if (id !== route.id || host !== route.host) return;
        if (response.action === 'skip') {
          if (result.status !== 'skipped') throw Error('跳过结果尚未确认，请刷新后重试');
          // A late receipt must not replace newer SSE state or another card's result.
          const remaining = [...root.children].flatMap((node) => {
            const current = node.approvalRequest;
            if (!current) return [];
            if (current.id !== request.id) return [current];
            const questions = current.params.questions.filter((question) => question.id !== response.questionId);
            return questions.length ? [{ ...current, params: { ...current.params, questions } }] : [];
          });
          renderApprovals(remaining);
          toast('已在远程跳过');
        } else {
          submittedRequestIds.add(request.id);
          bumpRecency(id, host);
          toast('已发送回应');
          card.append(el('p', 'muted', t('已发送，等待桌面确认…')));
        }
      } catch (e) {
        if (id === route.id && host === route.host) {
          error.textContent = t(e.message);
          setBusy(false);
        }
      } finally {
        busyChange(-1);
      }
    }
    for (const question of request.params.questions) {
      let field = fields.get(question.id);
      if (!field) {
        field = ChatApprovalUI.question(question);
        const actions = el('div', 'actions'),
          skip = el('button', 'secondary', t('跳过'));
        skip.type = 'button';
        skip.dataset.action = 'skip-question';
        actions.append(skip);
        field.append(actions);
      }
      field.querySelector('button[type="submit"]')?.remove();
      const select = field.querySelector('select');
      if (select) {
        select.options[0].textContent = t('请选择…');
        select.options[select.options.length - 1].textContent = t('自行填写');
      }
      const reply = field.querySelector('textarea');
      reply.placeholder = t('回复…');
      reply.setAttribute('aria-label', t('输入你的回复'));
      field.querySelector('[data-action="skip-question"]').textContent = t('跳过');
      field.querySelector('[data-action="skip-question"]').onclick = () =>
        submit({ action: 'skip', questionId: question.id });
      controls[question.id] = field.answer;
      form.append(field);
    }
    const singleQuestion = request.params.questions.length === 1;
    const actions = singleQuestion ? form.querySelector('[data-question] .actions') : el('div', 'actions'),
      send = el('button', 'primary', t('发送'));
    send.type = 'submit';
    actions.append(send);
    form.onsubmit = (event) => {
      event.preventDefault();
      const answers = {};
      for (const [key, get] of Object.entries(controls)) {
        const value = get();
        if (!value.trim()) {
          error.textContent = t('请回答所有问题');
          return;
        }
        answers[key] = [value];
      }
      submit({ answers });
    };
    if (!singleQuestion) form.append(actions);
    form.append(error);
    card.append(form);
    setBusy(busy);
    if (busy) card.append(el('p', 'muted', t('已发送，等待桌面确认…')));
    return card;
  }

  function renderComputerApproval(request) {
    const id = route.id,
      host = route.host,
      card = el('section', 'approval'),
      computer = request.params.computerUse;
    card.dataset.request = String(request.id);
    ChatApprovalUI.heading(card, '允许使用电脑应用？');
    card.append(el('p', '', computer.app));
    if (request.params.message) card.append(el('p', '', request.params.message));
    const actions = el('div', 'actions'),
      error = el('p', 'error');
    card.append(actions, error);
    let busy = submittedRequestIds.has(request.id);
    async function submit(response) {
      if (busy || card.submitting || submittedRequestIds.has(request.id)) return;
      busy = true;
      busyChange(1);
      actions.querySelectorAll('button').forEach((b) => (b.disabled = true));
      error.textContent = '';
      try {
        await route.respond(id, host, { requestId: request.id, response });
        bumpRecency(id, host);
        if (id === route.id && host === route.host) submittedRequestIds.add(request.id);
        card.append(el('p', 'muted', t('已发送，等待桌面确认…')));
      } catch (e) {
        error.textContent = t(e.message);
        busy = false;
        actions.querySelectorAll('button').forEach((b) => (b.disabled = false));
      } finally {
        busyChange(-1);
      }
    }
    function choice(label, response, primary = false) {
      const button = el('button', primary ? 'primary' : 'secondary', t(label));
      button.type = 'button';
      button.disabled = busy;
      button.onclick = () => submit(response);
      actions.append(button);
    }
    if (computer.persistModes.includes('always')) choice('始终允许', { action: 'accept', persist: 'always' });
    choice('拒绝', { action: 'decline' });
    if (computer.persistModes.includes('session'))
      choice('允许此对话', { action: 'accept', persist: 'session' }, true);
    else choice('本次允许', { action: 'accept' }, true);
    return card;
  }
  function renderPlanApproval(request) {
    const id = route.id,
      host = route.host,
      key = chatKey(id, host),
      card = el('section', 'approval plan-approval');
    card.dataset.request = String(request.id);
    ChatApprovalUI.heading(card, '计划已就绪');
    const details = el('details'),
      summary = el('summary', '', t('查看计划')),
      content = el('div', 'plan-content');
    if (window.AssistantSurface?.enabled) {
      details.open = true;
      content.classList.add('message-body');
      content.tabIndex = 0;
    }
    renderMarkdown(content, request.params.planContent || '', [], () => null);
    details.append(summary, content);
    card.append(details);
    const label = el('label', '', t('修改意见（可选）')),
      input = el('textarea');
    input.rows = 2;
    input.maxLength = 20000;
    label.append(input);
    card.append(label);
    const actions = el('div', 'actions'),
      yes = el('button', 'primary', t('按照当前规划结果执行')),
      revise = el('button', 'secondary', t('按照修改意见继续规划')),
      error = el('p', 'error');
    yes.type = revise.type = 'button';
    actions.append(yes, revise);
    card.append(actions, error);
    let busy = submittedRequestIds.has(request.id);
    function updateActions() {
      const hasFeedback = !!input.value.trim();
      yes.disabled = busy || card.submitting || hasFeedback;
      revise.disabled = busy || card.submitting || !hasFeedback;
      yes.className = hasFeedback ? 'secondary' : 'primary';
      revise.className = hasFeedback ? 'primary' : 'secondary';
    }
    input.oninput = updateActions;
    updateActions();
    async function submit(action) {
      if (busy || card.submitting || submittedRequestIds.has(request.id)) return;
      if (action === 'implement' && input.value.trim()) {
        updateActions();
        return;
      }
      if (action === 'revise' && !input.value.trim()) {
        error.textContent = t('请填写修改意见');
        return;
      }
      const response = action === 'implement' ? { action } : { action, text: input.value };
      busy = true;
      busyChange(1);
      yes.disabled = revise.disabled = true;
      error.textContent = '';
      try {
        const result = await route.respond(id, host, { requestId: request.id, response });
        if (route.id !== id || route.host !== host) return;
        bumpRecency(id, host);
        submittedRequestIds.add(request.id);
        if (result.status === 'unknown') {
          error.textContent = t('发送结果尚未确认，请查看会话后再操作。');
          return;
        }
        workModes.selection = action === 'implement' ? 'default' : 'plan';
        sessionStorage.setItem('work-mode:' + key, workModes.selection);
        workModes.render();
        card.append(el('p', 'muted', t('已发送，等待桌面确认…')));
      } catch (e) {
        if (route.id === id && route.host === host) {
          error.textContent = t(e.message);
          busy = false;
          updateActions();
        }
      } finally {
        busyChange(-1);
      }
    }
    yes.onclick = () => submit('implement');
    revise.onclick = () => submit('revise');
    return card;
  }
  return { render: renderApprovals, plan: renderPlanApproval };
}
