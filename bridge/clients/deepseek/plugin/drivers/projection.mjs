import {createHash} from 'node:crypto';

const endings = new Map([
  ['completed', 'completed'], ['aborted', 'interrupted'], ['interrupted', 'interrupted'],
  ['blocked', 'failed'], ['error', 'failed'], ['max-tokens', 'failed'], ['forked', 'failed'],
]);
const validIndex = value => Number.isSafeInteger(value) && value >= 0;

function boundaries(records) {
  const turns = new Map();
  const clocks = new Map();
  for (const {event} of records) {
    const {type, data, seq, time} = event;
    if (type !== 'turn/start' && type !== 'turn/end') continue;
    if (!validIndex(data?.turn) || !validIndex(seq)) continue;
    const turnId = String(data.turn);
    const clock = clocks.get(turnId) || {};
    if (time != null) {
      clock[type === 'turn/start' ? 'turnStartedAt' : 'turnCompletedAt'] = time;
      clocks.set(turnId, clock);
    }
    if (turns.get(turnId)?.sequence >= seq) continue;
    const turn = {turnId, sequence: seq, status: 'inProgress'};
    if (type === 'turn/end') {
      if (!endings.has(data.reason?.kind)) continue;
      turn.endReason = data.reason.kind;
      turn.status = endings.get(turn.endReason);
    }
    turns.set(turnId, turn);
  }
  return {turns, clocks};
}

function messageParts(event) {
  const {type, data, seq, time} = event;
  const message = data.message ?? data;
  const source = message.source ?? {};
  const meta = {};
  if (type === 'user/message' && typeof source.kind === 'string' && source.kind && source.kind !== 'user') {
    Object.assign(meta, {role: 'activity', kind: 'context', activityType: 'context', title: '上下文'});
  }
  if (type === 'assistant/message' && typeof source.provider === 'string' && typeof source.model === 'string' && source.model) {
    meta.model = source.provider ? source.provider + '/' + source.model : source.model;
    const selection = data.modelSelection;
    if (selection?.provider === source.provider && selection.model === source.model && typeof selection.reasoningEffort === 'string') {
      meta.effort = selection.reasoningEffort;
    }
  }
  const content = typeof message.content === 'string' ? [{text: message.content}] : message.content ?? [];
  const rows = [];
  let visible = false;
  for (const [part, block] of content.entries()) {
    const row = {id: seq + ':' + part, role: type.split('/')[0], text: '', ...meta};
    if (block.type === 'image') {
      row.attachments = [{type: 'image', name: block.attachment?.name || '图片', _nativeImage: {seq, part}}];
    } else {
      row.text = block.text || block.thinking;
      if (!row.text) continue;
      if (!meta.role && ['thinking', 'reasoning'].includes(block.type)) row.role = 'reasoning';
    }
    if (!visible && (row.role === 'user' || row.role === 'assistant')) {
      if (time != null) row.timestamp = time;
      visible = true;
    }
    rows.push(row);
  }
  return rows;
}

function activity({type, seq, data}) {
  const tool = data.name || data.toolName;
  const text = JSON.stringify(data, null, 2);
  const row = {id: String(seq), role: 'activity', kind: type, title: tool || type, text};
  if (typeof tool === 'string' && tool) row.toolName = Array.from(tool).slice(0, 160).join('');
  if (type === 'todo/write') {
    row.activityType = 'plan';
  } else {
    // The gateway indexes Unicode code points, including non-BMP characters.
    let size = 0;
    if (type === 'tool/call') {
      for (const character of text) size++;
    } else if (!row.toolName) {
      row.activityType = 'tool-output';
    }
    row.activityInputLength = size;
    row.activityOutputOffset = size;
  }
  return row;
}

export function projectHistory(records) {
  const {turns, clocks} = boundaries(records);
  const messages = [];
  let current;
  let lastAnswer;
  for (const {event} of records) {
    const {type, data, seq} = event;
    if (!validIndex(seq)) throw new TypeError('历史消息序号无效');
    if (validIndex(data?.turn)) current = String(data.turn);
    if (type === 'turn/start') {
      lastAnswer = undefined;
      continue;
    }
    if (type === 'turn/end') {
      if (lastAnswer && data?.reason?.kind === 'completed' && lastAnswer.turnId === current) {
        lastAnswer.forkMessageId = String(seq);
        lastAnswer.phase = 'final_answer';
      }
      lastAnswer = undefined;
      current = undefined;
      continue;
    }
    let rows;
    if (type === 'user/message' || type === 'assistant/message') rows = messageParts(event);
    else if (['tool/call', 'tool/result', 'todo/write'].includes(type)) rows = [activity(event)];
    else continue;
    for (const row of rows) {
      if (current != null) {
        row.turnId = current;
        Object.assign(row, clocks.get(current));
        if (turns.has(current)) {
          row.turnStatus = turns.get(current).status;
          if (row.role === 'assistant') row.phase = 'commentary';
        }
      }
      if (row.role === 'assistant' && row.text) lastAnswer = row;
      messages.push(row);
    }
  }
  return {messages, turns: [...turns.values()].sort((a, b) => a.sequence - b.sequence)};
}

export function projectForms({session, messages, turns}) {
  const state = session.web;
  if (!state) return;
  const {preview} = state;
  delete state.preview;
  if (preview && session.status === 'active') {
    const turnId = String(preview.turn);
    if (!turns.some(turn => turn.turnId === turnId && turn.status !== 'inProgress')) {
      messages.push({id: 'stream:' + preview.id, turnId, turnStatus: 'inProgress',
        role: 'assistant', text: preview.text, phase: 'commentary'});
    }
  }
  state.forms = [];
  state.versions = [];
  for (const raw of session.requests) {
    const params = {...raw.input};
    const method = raw.needsInput ? 'tool/requestUserInput' : 'dsh/approval';
    if (raw.needsInput) {
      params.questions = params.questions.map(q => ({...q, question: (q.question || '') + (q.detail ? '\n' + q.detail : '')}));
    } else {
      params.tool = raw.tool;
    }
    state.forms.push({id: raw.id, method, params, supported: true});
    const version = createHash('sha256').update(JSON.stringify(raw)).digest('hex').slice(0, 24);
    state.versions.push({id: raw.id, version, decisions: ['accept', 'decline']});
  }
  session.notFullyIdle = !state.idle;
}
