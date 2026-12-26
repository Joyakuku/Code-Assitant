import {timingSafeEqual} from 'node:crypto';
import {createServer} from 'node:http';
import {harnessDriver} from '../drivers/harness.mjs';

const reads = new Set(['status', 'account', 'list', 'lifecycle', 'projects', 'detail', 'catalog',
  'archive-state', 'web-watch', 'image', 'open', 'record-location', 'tasks']);
const writes = new Map(Object.entries({
  send: 'send', 'queue-action': 'queue', continue: 'continue', stop: 'stop', respond: 'respond',
  'stop-task': 'tasks', goal: 'goal', 'work-mode': 'plan', settings: 'models', access: 'permissions',
  compact: 'compact', resume: 'resume', rename: 'rename', archive: 'archive', fork: 'fork',
  organization: 'organization', create: 'create',
}));
const unversioned = new Set(['create', 'rename', 'organization', 'archive', 'fork']);
const validId = value => typeof value === 'string' && value.length > 0 && value.length <= 512;
const object = value => !!value && typeof value === 'object' && !Array.isArray(value);

class Refusal extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

function check(valid, message, code = 'conflict') {
  if (!valid) throw new Refusal(code, message);
}

function writeAction(action, body) {
  if (reads.has(action)) return false;
  if (action === 'access') return Object.hasOwn(body, 'mode');
  if (action === 'organization' && (!body.operation || body.operation === 'read')) return false;
  check(writes.has(action), '此接入不支持该操作', 'unsupported');
  return true;
}

function checkAction(action, body, caps) {
  check(caps[writes.get(action)], '当前会话不支持此操作', 'unsupported');
  if (action === 'send') {
    const mode = body.mode ?? 'send';
    check(['send', 'queue', 'steer'].includes(mode) && caps[mode], '不支持该发送方式', 'unsupported');
    check(!body.resolvedImages?.length || caps.attachments, '不支持图片', 'unsupported');
    check(!body.plugins?.length || caps.skills, '不支持技能', 'unsupported');
  }
  if (action === 'respond' && body.sketch) check(caps.sketch, '不支持草图', 'unsupported');
  if (action === 'archive' && body.archived === false) check(caps.unarchive, '不支持恢复归档', 'unsupported');
}

async function prepare(driver, request, action, sid, body) {
  const catalog = await driver.catalogRevision();
  check(catalog && request.expectedCatalogRevision === catalog, '模型目录已变化');
  if (action === 'create') {
    check(sid == null && validId(body.id), '新建对话标识无效');
    checkAction(action, body, driver.limits());
    return;
  }
  check(validId(sid), '会话标识无效');
  const {session, row} = await driver.inspect(sid);
  const owner = await driver.identity(session, catalog);
  check(session.id === sid && owner && request.ownerRevision === owner &&
    request.expectedCwd === session.cwd && request.expectedModel === session.model, '会话或渠道已变化');
  const caps = session.capabilities;
  checkAction(action, body, caps);
  if (caps.optimisticLock && !unversioned.has(action)) {
    check(session.web && body.webVersion === session.web.version && body.webCwd === session.cwd &&
      body.webModel === session.model, '会话版本已变化');
  }
  if (action === 'send') {
    const ready = session.runtimeKnown && !session.archived && session.connectionState === 'ready';
    const idle = session.status === 'idle' && !session.requests.length;
    check(ready && ((body.mode ?? 'send') === 'send' ? idle : session.status === 'active'),
      '会话当前无法发送', 'busy');
  }
  return row;
}

function authenticate(req, expected) {
  if (req.method !== 'POST' || req.url !== '/mobile' || req.headers.origin !== undefined) return false;
  const supplied = Buffer.from(req.headers.authorization || '');
  return supplied.length === expected.length && timingSafeEqual(supplied, expected);
}

async function readRequest(req, maxRequestBytes) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    check(size <= maxRequestBytes, '请求过大');
    chunks.push(chunk);
  }
  try {
    return JSON.parse(Buffer.concat(chunks));
  } catch {
    throw new Refusal('conflict', '无效的请求内容');
  }
}

function reply(res, status, value) {
  const data = JSON.stringify(value);
  if (Buffer.byteLength(data) > 32 * 1024 * 1024) throw new Error('响应过大');
  res.writeHead(status, {'content-type': 'application/json', 'cache-control': 'no-store'});
  res.end(data);
}

export function createContractServer(ctx, binding, native) {
  const {token, generation, maxRequestBytes} = native;
  const {instanceId} = binding;
  const expected = Buffer.from('Bearer ' + token);
  const envelope = {contractVersion: 2, generation, instanceId};
  const driver = harnessDriver(ctx, binding, native);
  const server = createServer(async (req, res) => {
    if (!authenticate(req, expected)) {
      res.writeHead(403);
      res.end();
      return;
    }
    let dispatched = false;
    try {
      const request = await readRequest(req, maxRequestBytes);
      check(object(request), '请求无效');
      const {action, sid = null, body = {}} = request;
      check(validId(action) && object(body) && (sid === null || validId(sid)), '请求参数无效');
      for (const [key, expectedValue] of Object.entries(envelope)) {
        if (action === 'status' && !Object.hasOwn(request, key)) continue;
        check(request[key] === expectedValue, '插件实例或契约已变化');
      }
      let value;
      if (writeAction(action, body)) {
        const row = await prepare(driver, request, action, sid, body);
        check(server.listening, '插件正在重新加载', 'busy');
        dispatched = true;
        value = await driver.dispatch(action, sid, body, row);
      } else {
        if (action === 'web-watch') check(driver.limits().watch, '不支持实时观察', 'unsupported');
        value = await driver.read(action, sid, body);
      }
      reply(res, 200, {...value, ...envelope, ...(action === 'status' ? {} : {sid})});
    } catch (error) {
      if (error?.code === 'DSH_SESSION_NOT_FOUND' && !dispatched) {
        reply(res, 404, {code: 'not_found', error: '会话不存在', notSent: true});
      } else if (error instanceof Refusal && !dispatched) {
        reply(res, 400, {code: error.code, error: error.message, notSent: true});
      } else {
        // A native write may have been accepted before an exception was raised.
        // Keep private host paths and unconfirmed receipts on this side.
        reply(res, 500, {code: 'internal', internal: true,
          error: dispatched ? '写入结果待核对，请检查原会话' : '无法读取 Harness 状态'});
      }
    }
  });
  return server;
}
