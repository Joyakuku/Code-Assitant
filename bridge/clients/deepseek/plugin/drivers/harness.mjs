import {createHash} from 'node:crypto';
import {readFile} from 'node:fs/promises';
import {join} from 'node:path';
import {projectHistory, projectForms} from './projection.mjs';

const digest = data => createHash('sha256').update(data).digest('hex');

export function needsLock(profile) {
  // Only the driver knows the lock policy of legacy Harness profiles.
  return profile.name === 'web' || profile.optimisticLock === true;
}

async function fileRevision(path) {
  try {
    return digest(await readFile(path));
  } catch (error) {
    if (error.code === 'ENOENT') return null;
    throw error;
  }
}

export function harnessDriver(ctx, binding, native) {
  const {home, profileDirectory, optimisticLock} = binding;
  const controller = ctx.sessionController;
  const stateAvailable = () => typeof controller.state === 'function' && typeof controller.projections === 'function';
  const files = [
    join(home, '.credentials.yaml'), join(home, 'settings.yaml'),
    join(home, 'cordis.patch.yml'), join(profileDirectory, 'cordis.patch.yml'),
  ];

  async function catalogRevision() {
    try {
      const revisions = await Promise.all(files.map(fileRevision));
      return digest(JSON.stringify(revisions));
    } catch {
      // History remains readable when the host cannot establish a write identity.
      return '';
    }
  }

  function limits() {
    const prompt = typeof controller.prompt === 'function';
    const models = typeof controller.selectModel === 'function';
    const registry = ctx.workspaceRegistry;
    const archive = typeof registry.archiveSession === 'function' && typeof registry.unarchiveSession === 'function';
    const watch = optimisticLock && stateAvailable() && typeof controller.follow === 'function';
    return {
      optimisticLock, watch, archive, unarchive: archive,
      create: typeof controller.create === 'function' && typeof registry.create === 'function' &&
        typeof registry.resolveByPath === 'function',
      send: prompt, queue: prompt, steer: prompt, attachments: prompt, projectReferences: prompt,
      skills: typeof ctx.sessionSkillCatalog?.list === 'function',
      respond: typeof ctx.on === 'function', sketch: optimisticLock && prompt,
      continue: optimisticLock && prompt, stop: typeof controller.cancel === 'function',
      resume: typeof controller.resolveAgent === 'function',
      models, manualModels: models, effort: models, manualEffort: models,
      permissions: typeof ctx.permissionPresets?.catalog === 'function' && typeof ctx.permissionPresets.set === 'function',
      fork: typeof controller.fork === 'function', rename: typeof ctx.get?.('sessionTitle')?.rename === 'function',
      organization: typeof registry.list === 'function' && typeof registry.get === 'function',
      tasks: !!ctx.get?.('jobs') || !!ctx.get?.('subagents'),
      // These services may only exist in a particular active agent's scope.
      compact: true, plan: true, goal: true, goalEdit: true,
      goalPause: true, goalResume: true, goalPauseStops: true,
    };
  }

  function sessionCapabilities(session) {
    const supported = limits();
    const available = {...session.capabilities, send: supported.send, projectReferences: supported.projectReferences,
      stop: session.status === 'active', respond: session.requests.length > 0,
      continue: session.web?.canContinue === true, optimisticLock, watch: supported.watch,
      sketch: session.web?.sketchV1 === true};
    for (const key of Object.keys(supported)) {
      supported[key] = supported[key] && available[key] === true;
    }
    return supported;
  }

  async function identity(session, catalog) {
    const provider = session.model.split('/')[0].trim();
    if (!catalog || !provider || !session.model.includes('/') || !session.cwd) return '';
    let channel = null;
    if (optimisticLock) {
      if (!stateAvailable() || !session.web) return '';
      try {
        const account = await native.account();
        const route = account.sources.find(source => source.id === provider);
        if (!route) return '';
        channel = [route.credentialSource, route.credentialRef];
      } catch {
        return '';
      }
    }
    return digest(JSON.stringify([catalog, provider, channel]));
  }

  async function project(detail) {
    const {session, records} = detail;
    delete detail.records;
    Object.assign(detail, projectHistory(records));
    projectForms(detail);
    detail.catalogRevision = await catalogRevision();
    detail.ownerRevision = await identity(session, detail.catalogRevision);
    const caps = sessionCapabilities(session);
    if (!detail.ownerRevision) {
      detail.readOnly = true;
      caps.send = false;
    }
    detail.capabilities = session.capabilities = caps;
    return detail;
  }

  async function status(body) {
    const capabilities = limits();
    const result = {
      connected: true, plugin: binding.plugin, capabilities,
      catalogRevision: await catalogRevision(),
      nativeQuit: false, projectDirectories: capabilities.create,
      createModels: capabilities.create && capabilities.models,
      recordLocation: typeof ctx.get?.('sessionPersistence')?.stat === 'function',
    };
    if (capabilities.watch) result.webProtocol = 1;
    if (!body.schemaOnly) {
      try {
        result.configured = (await native.account()).status === 'configured';
      } catch {
        result.configured = false;
      }
    }
    return result;
  }

  async function inspect(sid) {
    const row = await native.find(sid);
    const session = native.normalize(row);
    if (optimisticLock && stateAvailable()) session.web = await native.webState(row);
    session.archived = (ctx.workspaceRegistry.archivedSessionIds || []).includes(sid);
    session.capabilities = sessionCapabilities(session);
    return {session, row};
  }

  async function read(action, sid, body) {
    if (action === 'status') return status(body);
    const result = await native.dispatch(action, sid, body);
    if (action === 'detail') return project(result);
    if (action === 'list') {
      for (const session of result.sessions) session.capabilities = sessionCapabilities(session);
    }
    return result;
  }

  return {limits, read, inspect, identity, catalogRevision, dispatch: native.dispatch};
}
