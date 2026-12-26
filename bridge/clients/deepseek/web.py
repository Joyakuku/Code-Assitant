"""Harmony projection for a manually bound dsh web profile."""
import hashlib
import json
import re

from bridge.clients.errors import BridgeUnavailable
from bridge.features.sessions import sketch


def bound(adapter):
    if getattr(adapter, 'manual', False) is not True:
        return False
    if getattr(adapter, 'v2', False) is True:
        return adapter.optimistic_lock
    return adapter.binding.get('profile') == 'web'


def stamp(value):
    return hashlib.sha256(json.dumps(value, ensure_ascii=False, sort_keys=True).encode()).hexdigest()


def identity(adapter, detail):
    if getattr(adapter, 'v2', False) is True:
        return detail.get('draftAccountIdentity', '')
    session = detail.get('session') or {}
    channel = (session.get('web') or {}).get('channel')
    model = session.get('model') or ''
    if not isinstance(channel, str) or not re.fullmatch('[a-f0-9]{24}', channel) or '/' not in model:
        return ''
    adapter._connection()
    files = [adapter.home/'.credentials.yaml', adapter.home/'settings.yaml',
             adapter.directory.parent/'cordis.patch.yml']
    revisions = [hashlib.sha256(p.read_bytes()).hexdigest() if p.exists() else None for p in files]
    return stamp(['dsh-web-v1', adapter.binding['instanceId'], adapter.credential, model.split('/', 1)[0],
                  channel, revisions])


def project(detail):
    session = detail['session']
    state = session.get('web')
    if not state:
        return
    preview = state.pop('preview', None)
    if preview and session['status'] == 'active':
        turn = str(preview['turn'])
        if not any(t['turnId'] == turn and t['status'] != 'inProgress' for t in detail['turns']):
            detail['messages'].append({'id': 'stream:' + str(preview['id']), 'turnId': turn,
                'turnStatus': 'inProgress', 'role': 'assistant', 'text': preview['text'], 'phase': 'commentary'})
    requests, versions = [], []
    for raw in session.get('requests', []):
        params = dict(raw.get('input') or {})
        if raw.get('needsInput'):
            method = 'tool/requestUserInput'
            params['questions'] = [{**q, 'question': q.get('question', '') + ('\n' + q['detail'] if q.get('detail') else '')}
                                   for q in params.get('questions', [])]
        else:
            method = 'dsh/approval'
            params['tool'] = raw.get('tool')
        requests.append({'method': method, 'id': raw['id'], 'params': params, 'supported': True})
        versions.append({'id': raw['id'], 'version': stamp(raw)[:24], 'decisions': ['accept', 'decline']})
        if raw.get('sketchCreated') and state.get('sketchV1') and raw.get('needsInput'):
            versions[-1].update(sketch.grant(requests[-1], versions[-1]['version'], session.get('model'), raw['sketchCreated']))
    # Only the native sync projection consumes this form. Web clients keep their original request shape.
    state['forms'] = requests
    state['versions'] = versions
    session['notFullyIdle'] = not state['idle']


def catalog(adapter, sid, section):
    detail = adapter.call('detail', sid, {'historyLimit': 1})
    session = detail['session']
    state = session.get('web') or {}
    owner = identity(adapter, detail)
    if not owner or not state.get('live') or session.get('archived'):
        raise ValueError('请先连接原 DSH 会话')
    if section == 'web-skills':
        return {'skills': [{**row, 'id': stamp(row['id'])} for row in
                adapter.call('catalog', sid, {'section': 'plugins'})['skills']]}
    if section != 'web-models' or not state['idle']:
        raise ValueError('当前不能切换模型')
    return {'web': True, 'account': owner, 'version': state['version'], 'catalog': state['version'], 'fresh': True,
            'model': session['model'], 'effort': session['effort'], 'models': models(adapter, sid)}


def models(adapter, sid):
    return [{**model, 'name': group['name'] + ' · ' + (model.get('name') or model['id'])}
            for group in adapter.call('account', sid).get('groups', []) for model in group['models']]


def prepare(adapter, action, sid, body, detail=None):
    """Re-read the native owner inside the writer lock, before dispatch."""
    detail = detail or adapter.call('detail', sid, {'historyLimit': 1})
    session = detail['session']
    state = session.get('web') or {}
    if (session.get('id') != sid or session.get('archived') or not state.get('version') or
            not body.get('webAccount') or body['webAccount'] != identity(adapter, detail) or
            body.get('webVersion') != state['version']):
        raise BridgeUnavailable('DSH 会话或渠道已变化，请重新核对')
    if action != 'resume' and not state.get('live'):
        raise BridgeUnavailable('请先恢复原 DSH 会话')
    if action == 'respond' and body.get('sketch'):
        if (not state.get('sketchV1') or not any(v['id'] == body.get('requestId') and v.get('sketch') == body['sketch']
                for v in state.get('versions', [])) or len(body.get('resolvedImages', [])) != 1):
            raise ValueError('草图请求已过期')
    data = {**body, 'webCwd': session['cwd'], 'webModel': session['model']}
    data.pop('webAccount')
    if action == 'send' and (data.get('mode', 'send') not in ('send', 'queue', 'steer') or
                             data.get('workMode') == 'goal' or data.get('plugins')):
        raise ValueError('请核对 DSH 发送方式及技能')
    if action == 'access' and (not isinstance(data.get('mode'), str) or not data['mode']):
        raise ValueError('请选择权限预设')
    if action == 'goal' and data.get('operation') == 'set' and (session.get('goal') or not state.get('idle') or
            not isinstance(data.get('objective'), str) or not 1 <= len(data['objective'].strip()) <= 4000):
        raise ValueError('请核对目标和当前状态')
    if action == 'queue-action' and (data.get('operation') not in ('cancel', 'steer', 'edit') or
            not isinstance(data.get('itemVersion'), str) or not re.fullmatch('[0-9a-f]{24}', data['itemVersion'])):
        raise ValueError('请重新读取排队消息')
    if action == 'settings':
        model = next((m for m in models(adapter, sid) if m['id'] == data.get('model')), None)
        if not model or data.get('effort', '') not in (model.get('efforts') or ['']):
            raise ValueError('请选择已配置渠道中的模型和思考强度')
        data.pop('manualModel', None)
        data.pop('manualEffort', None)
    if action == 'send' and data.get('skills'):
        known = {stamp(row['id']): row['id'] for row in adapter.call('catalog', sid, {'section': 'plugins'})['skills']
                 if row.get('selectable') and row.get('kind') == 'skill'}
        selected = data.pop('skills')
        if not isinstance(selected, list) or len(selected) > 8 or not all(isinstance(key, str) and key in known for key in selected):
            raise ValueError('DSH 技能已变化')
        data['plugins'] = [known[key] for key in selected]
    return data
