"""Bounded phone projections. Original desktop state stays authoritative.

Cursors belong to one in-memory timeline epoch. Replacement/reordered desktop
history invalidates them explicitly; appending or editing text does not.
"""
from copy import copy
import hashlib
import json
import uuid
from collections import OrderedDict

from bridge.clients.codex.ipc_json import StoredString

PAGE_BYTES = 192 * 1024
TEXT_PREVIEW = 8000
DETAIL_CHARS = 16000
WIDE_DETAIL_CHARS = 65536


def encoded(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()


def _text_size(value):
    return value.chars if isinstance(value, StoredString) else len(value)


def _text_slice(parts, start, end):
    result = []
    for part in parts:
        size = _text_size(part)
        if start < size and end > 0:
            result.append(part.slice(max(0, start), min(size, end)) if isinstance(part, StoredString)
                          else part[max(0, start):end])
        start -= size
        end -= size
        if end <= 0:
            break
    return ''.join(result)


def _content_identity(value):
    if isinstance(value, StoredString):
        return {'ipcTextSha256': value.digest, 'chars': value.chars}
    if isinstance(value, str) and len(value) > 4096:
        return {'ipcTextSha256': hashlib.sha256(value.encode(errors='surrogatepass')).hexdigest(), 'chars': len(value)}
    if isinstance(value, dict):
        return {key: _content_identity(part) for key, part in value.items()}
    if isinstance(value, (list, tuple)):
        return [_content_identity(part) for part in value]
    return value


def _message_text(message):
    text, output = message.get('text') or '', message.get('output')
    if output and (isinstance(text, StoredString) or isinstance(output, StoredString)):
        return (text, '\n\n', output)
    return text + '\n\n' + output if output else text


def _activity_parts(message):
    """Boundaries in the existing paged body, measured in Unicode characters."""
    if 'activityInputLength' in message and 'activityOutputOffset' in message:
        return {key: message[key] for key in ('activityInputLength', 'activityOutputOffset')}
    if 'output' not in message:
        return {}
    length = _text_size(message.get('text') or '')
    return {'activityInputLength': length,
            'activityOutputOffset': length + (2 if message.get('output') else 0)}


# Retain only plain scalar inputs. Mutable provider objects, IPC storage,
# attachments and processes always go through full projection.
_PLAIN_FIELDS = frozenset(('id', 'kind', 'role', 'text', 'phase', 'status', 'timestamp',
                           'title', 'model', 'effort', 'forkMessageId', 'editMessageId',
                           'revertStepIndex', 'revertMessageId', '_timelineOrdinal', '_firstUser',
                           '_timestampSource', '_nativeOriginal', '_historyCarry', '_syntheticId', 'requestId'))
_TURN_FIELDS = ('id', 'status', 'startedAt', 'completedAt', 'completionKnown', 'actionable', 'model', 'effort')
_SCALARS = frozenset((str, int, bool, type(None)))


def _plain_input(turn, message, first):
    if (message.get('role') not in ('user', 'assistant') or not message.get('id')
            or not _PLAIN_FIELDS.issuperset(message)
            or not isinstance(message.get('text'), str)):
        return None
    # Native normalization always supplies this dict. Snapshot the values,
    # never the mutable mapping, including explicit nulls in saved history.
    label = turn.get('_recordedReplyLabel', turn)
    if not isinstance(label, dict):
        return None
    fields = (*map(turn.get, _TURN_FIELDS), label.get('model'), label.get('effort'),
              turn.get('actionable', True))
    # Distinguish JSON numbers and booleans despite True == 1.
    types = tuple(map(type, (*fields, *message.values(), first)))
    if _SCALARS.issuperset(types):
        return fields, tuple(message.items()), first, types


class Timeline:
    def __init__(self, image_cache=None):
        self.image_cache = image_cache
        self.epoch = uuid.uuid4().hex
        self.sequence = -1
        self.rows = []
        self.image_views = {}
        self.order_origin = 0
        self.details = {}
        self.detail_sources = {}
        self.file_patches = {}
        self.detail_image_evidence = {}
        self.source_attachments = {}
        self.initial_users = set()
        self.initial_positions = {}
        self.conversation_rows = []
        self.conversation_positions = {}
        self.process_groups = {}
        self._prose_index = None
        self.positions = {}
        self.versions = OrderedDict()
        self.meta = {}
        self.limit = None
        self.conversation = False
        self.window_anchor = None
        self.source_anchor = None
        self.window_more = False
        self.partial_turn = None
        self._plain = {}
        self.preview_costs = {}
        self._binding = None
        self._retain_attachments = False

    def update(self, view, limit=None, conversation=False, *, retain_attachments=False):
        binding = encoded([view.get(k) for k in ('id', 'host', 'owner', 'provider', 'auth', 'cwd')])
        if (self.sequence == view['sequence'] and self.limit == limit and self.conversation == conversation
                and self._binding == binding and self._retain_attachments == retain_attachments):
            return
        activation_ids = set(view.get('goalActivationIds') or ())
        entries = []
        for turn in view['turns']:
            occurrences = {}
            first_user = next((m for m in turn['messages'] if m['role'] == 'user'), None)
            for message in turn['messages']:
                if message.get('requestId') and message['requestId'] in activation_ids:
                    continue
                identity = (turn['id'], message.get('id'), message.get('kind'))
                ordinal = message.get('_timelineOrdinal', occurrences.get(identity, 0))
                occurrences[identity] = ordinal + 1
                entries.append((identity + (ordinal,), turn, message, message.get('_firstUser', message is first_user)))
            if turn.get('status') == 'completed' and turn.get('fileChanges'):
                changes = turn['fileChanges']
                added = sum(change['added'] for change in changes)
                removed = sum(change['removed'] for change in changes)
                summary = {'id': 'native-file-changes', 'kind': 'fileChanges', 'role': 'fileChanges',
                           'activityType': 'file-diff',
                           'fileSummary': {'count': len(changes), 'added': added, 'removed': removed, 'basis': turn.get('fileChangesBasis', 'recorded'),
                                           'files': [{k: c[k] for k in ('path', 'added', 'removed')} for c in changes]},
                           'text': '', '_filePatches': [c.get('diff', '') for c in changes]}
                entries.append(((turn['id'], summary['id'], summary['kind'], 0), turn, summary, False))
            if turn.get('error'):
                entries.append(((turn['id'], 'error'), turn, None, False))
        visible = [i for i, entry in enumerate(entries) if entry[2] is None or not process_row(entry[2])]
        start = (visible[-limit] if len(visible) > limit else 0) if conversation and limit else max(0, len(entries) - limit) if limit is not None else 0
        # Keep the loaded prefix while new replies arrive. Expanding history
        # must not hash/copy bodies outside the requested presentation window.
        if self.window_anchor is not None and limit is not None:
            anchor = next((i for i, entry in enumerate(entries) if entry[0] == self.window_anchor), None)
            if anchor is not None:
                start = min(start, anchor)
        self.limit = limit
        self.conversation = conversation
        self.window_more = start > 0 or view.get('historyWindowMore', False)
        self.window_anchor = entries[start][0] if start < len(entries) else None
        # A tool call carried only to interpret a recent result must not expand
        # the next source read to every intervening historical item.
        self.source_anchor = next((entry[0] for entry in entries[start:]
                                   if entry[2] is not None and entry[2].get('kind') != 'fileChanges' and not entry[2].get('_historyCarry')), None)
        rows, details, detail_sources, initial_users = [], {}, {}, set()
        file_patches = {}
        self.source_attachments = {}
        previous = self._plain if binding == self._binding else {}
        prior_origin = self.order_origin
        plain, reused = {}, {}
        for identity, turn, message, first_user in entries[start:]:
            if message is not None:
                source_input = _plain_input(turn, message, first_user)
                old = previous.get(identity) if source_input else None
                if old and old[0] == source_input and old[1]['order'] == self.order_origin + len(rows):
                    # Response annotation must never mutate the template.
                    row = old[1].copy()
                    key = row['key']
                    rows.append(row)
                    details[key] = message['text']
                    if first_user and row['role'] == 'user':
                        initial_users.add(key)
                    plain[identity] = (old[0], row)
                    reused[key] = old[2]
                    continue
                base = hashlib.sha256(encoded(identity[:3])).hexdigest()[:24]
                ordinal = identity[3]
                key = base + '-' + str(ordinal)
                text = _message_text(message)
                parts = text if isinstance(text, tuple) else (text,)
                activity = message['role'] in ('activity', 'fileChanges') and not assistant_output(message)
                preview_limit = 180 if activity else TEXT_PREVIEW
                size = sum(_text_size(part) for part in parts)
                attachments = [{k: str(a[k])[:4096 if k == 'path' else 300] for k in ('type', 'name', 'path', 'desktopId') if k in a}
                               for a in (message.get('attachments') or [])[:20]]
                version_fields = [_content_identity(text), _activity_parts(message), turn.get('model'), turn.get('effort'), attachments, message.get('fileSummary'), message.get('activityFiles'),
                                  _content_identity(message.get('_detailSource')), _content_identity(message.get('_filePatches')), message.get('agentEvent')]
                activity_metadata = {field: message[field] for field in ('toolName', 'activityType', 'commandActions') if field in message}
                if activity_metadata:
                    version_fields.append(activity_metadata)
                version = hashlib.sha256(encoded(version_fields)).hexdigest()[:24]
                row = {k: message[k] for k in ('role', 'kind', 'status', 'title', 'phase', 'requestId', 'interaction', 'toolName', 'activityType', 'commandActions', 'activityFiles', 'agentEvent', 'forkMessageId', 'editMessageId', 'revertStepIndex', 'revertMessageId') if k in message}
                row.update(key=key, turnId=turn['id'], order=len(rows), version=version,
                           text=_text_slice(parts, 0, preview_limit),
                           truncated=(activity and bool(text)) or size > TEXT_PREVIEW, turnStatus=turn.get('status'),
                           editable=turn.get('actionable', True) and first_user and message.get('kind') == 'userMessage' and message.get('interaction') != 'response',
                           forkable=turn.get('actionable', True) and message['role'] == 'assistant' and message.get('phase') != 'commentary' and not message.get('_questionCard') and turn.get('status') == 'completed')
                row.update(_activity_parts(message))
                if message.get('kind') == 'commandExecution' and message.get('_detailSource'):
                    source = message['_detailSource'][0]
                    row.update(_activity_parts({'text': source.get('command'), 'output': source.get('aggregatedOutput')}))
                if turn.get('startedAt') is not None:
                    row['turnStartedAt'] = turn['startedAt']
                if turn.get('completedAt') is not None:
                    row['turnCompletedAt'] = turn['completedAt']
                if turn.get('completionKnown') is False:
                    row['turnCompletionKnown'] = False
                timestamp = message.get('timestamp')
                if timestamp is None and first_user:
                    timestamp = turn.get('startedAt')
                if timestamp is not None:
                    row['timestamp'] = timestamp
                if message['role'] == 'user':
                    row['originalQuestion'] = first_user
                if message.get('fileSummary'):
                    row['fileSummary'] = message['fileSummary']
                    file_patches[key] = message['_filePatches']
                    row['text'] = ''
                    row['truncated'] = False
                if assistant_output(message):
                    recorded = turn.get('_recordedReplyLabel', turn)
                    label = message if message.get('model') else recorded
                    model = label.get('model')
                    effort = label.get('effort')
                    if isinstance(model, str) and model.strip() and model.strip() != '<synthetic>':
                        row['model'] = model.strip()[:160]
                        if isinstance(effort, str) and effort.strip().lower() not in ('', 'off', 'none', 'disabled', 'false', '0', '关闭', '无'):
                            row['effort'] = effort.strip()[:80]
                if attachments:
                    row['attachments'] = attachments
                if retain_attachments and (source := message.get('_transferAttachments') or message.get('attachments')):
                    self.source_attachments[key] = source
                rows.append(row)
                if source_input:
                    plain[identity] = (source_input, row)
                if first_user and row['role'] == 'user' and row.get('interaction') != 'response':
                    initial_users.add(key)
                details[key] = text
                if message.get('_detailSource'):
                    detail_sources[key] = message['_detailSource']
                    row['truncated'] = True
            else:
                key = hashlib.sha256(encoded([turn['id'], 'error'])).hexdigest()[:24] + '-error'
                error = turn['error']
                text = error if isinstance(error, str) else json.dumps(error, ensure_ascii=False)
                if isinstance(error, dict) and isinstance(error.get('message'), str) and error['message'].strip():
                    text = error['message']
                if isinstance(error, dict) and isinstance(error.get('codexErrorInfo'), dict) and 'responseStreamDisconnected' in error['codexErrorInfo'] and error.get('additionalDetails') == 'Connection failed: error sending request':
                    text = '电脑上的 Codex 无法连接模型服务。使用本机 CLI 时，可在聊天详情中检查 CLI 网络。'
                rows.append(dict(key=key, turnId=turn['id'], turnStatus=turn.get('status'), order=len(rows),
                                 role='error', text=text[:TEXT_PREVIEW],
                                 truncated=len(text) > TEXT_PREVIEW, version=hashlib.sha256(text.encode()).hexdigest()[:24]))
                details[key] = text
        old_keys = [row['key'] for row in self.rows]
        new_keys = [row['key'] for row in rows]
        conversation_keys, seen_process, boundary, turn_id = [], set(), 'start', None
        for row in rows:
            if row['turnId'] != turn_id:
                boundary, turn_id = 'start', row['turnId']
            if process_row(row):
                key = process_key(row, boundary)
                if key in seen_process:
                    continue
                seen_process.add(key)
            else:
                key = row['key']
                boundary = key
            conversation_keys.append(key)
        old_conversation = [row['key'] for row in self.conversation_rows]
        previous_keys = set(old_conversation)
        retained = [key for key in conversation_keys if key in previous_keys]
        # Prepending saved turns preserves existing row keys and cursors.
        first = new_keys.index(old_keys[0]) if old_keys and old_keys[0] in new_keys else 0
        if (self._binding is not None and self._binding != binding or
                old_keys != new_keys[first:first + len(old_keys)] and
                not (conversation and old_conversation and retained == old_conversation)):
            self.epoch = uuid.uuid4().hex
            self.versions.clear()
            self.order_origin = 0
        elif old_keys:
            self.order_origin -= first
        # A reset after a prepend can move unchanged rows back to origin 0.
        # The digest includes order even when the content version is stable.
        if self.order_origin != prior_origin:
            reused.clear()
        for index, row in enumerate(rows):
            row['order'] = self.order_origin + index
        self.sequence = view['sequence']
        self.file_patches = file_patches
        # Keep native image evidence separate from response attachments, whose
        # private paths are removed by the authenticated presentation layer.
        self.image_views = {row['key']: [a['path'] for a in row.get('attachments', [])
                                       if a.get('type') == 'localImage' and a.get('path')]
                            for row in rows if row.get('kind') in ('ImageView', 'imageView')}
        for key, sources in detail_sources.items():
            paths = [item['path'] for item in sources
                     if item.get('type') in ('ImageView', 'imageView') and item.get('path')]
            if paths:
                self.image_views[key] = paths
        self.rows, self.details = rows, details
        self.detail_sources, self.initial_users = detail_sources, initial_users
        self.detail_image_evidence.clear()
        self.positions = {row['key']: i for i, row in enumerate(rows)}
        self._prose_index = None
        self._index_conversation(False)
        self.meta = {k: v for k, v in view.items() if k != 'turns'}
        # A native rolling window can start in the *last* turn even when
        # earlier saved turns fill the rest of the requested recent page.
        last = view['turns'][-1] if view['turns'] else {}
        self.partial_turn = (last.get('id') if last.get('itemsComplete') is False
                             and last.get('status') == 'inProgress' else None)
        # The conversation projection can hide a whole process behind a
        # cursor. Carry only its live phase, never its content or permissions.
        if view.get('connected') and view.get('status') == 'active' and view.get('turns'):
            current = view['turns'][-1]
            if current.get('status') == 'inProgress' and current.get('id') not in (None, '', 'history'):
                tail = (current.get('messages') or [{}])[-1]
                role, kind, status = tail.get('role'), tail.get('kind'), tail.get('status')
                phase = 'running'
                if not tail or role == 'user' or (role == 'reasoning' or kind == 'reasoning') and status not in ('failed', 'completed'):
                    phase = 'thinking'
                elif role == 'assistant':
                    phase = 'thinking' if tail.get('phase') == 'commentary' and status == 'completed' else 'output'
                elif role == 'activity' and status in ('inProgress', 'running', 'pending'):
                    phase = 'tool'
                self.meta['liveActivity'] = {'turnId': current['id'], 'phase': phase}
        self.meta['latestUserTurnId'] = next((t['id'] for t in reversed(view['turns'])
                                              if any(m['role'] == 'user'
                                                     and (not m.get('requestId') or m['requestId'] not in activation_ids)
                                                     for m in t['messages'])), None)
        versions = {}
        for row in rows:
            key = row['key']
            versions[key] = (reused[key] if key in reused
                             else hashlib.sha256(encoded(row)).digest())
        for row in self.conversation_rows:
            if row.get('processCursor'):
                versions[row['key']] = hashlib.sha256(encoded(row)).digest()
        self._plain = {identity: (source, row.copy(), versions[row['key']])
                       for identity, (source, row) in plain.items()}
        self._binding = binding
        self._retain_attachments = retain_attachments
        self.preview_costs = {k: v for k, v in self.preview_costs.items() if k in reused}
        self.versions[self.sequence] = versions
        while len(self.versions) > 16:
            self.versions.popitem(last=False)

    def with_prose(self):
        # Same immutable message rows, watch stamp, permissions and body
        # versions. Only the conversation order and process cursors differ.
        # Do not retain a copy of session metadata across control updates.
        view = copy(self)
        if self._prose_index is None:
            view._index_conversation(True)
            self._prose_index = (view.initial_positions, view.conversation_rows,
                                 view.process_groups, view.conversation_positions)
        else:
            (view.initial_positions, view.conversation_rows,
             view.process_groups, view.conversation_positions) = self._prose_index
        return view

    def _index_conversation(self, prose):
        self.initial_positions = {}
        self.conversation_rows, self.process_groups, boundary, turn_id = [], {}, 'start', None
        for row in self.rows:
            if row['turnId'] != turn_id:
                boundary, turn_id = 'start', row['turnId']
            if not process_row(row) or (prose and public_message(row)):
                if row['key'] in self.initial_users:
                    self.initial_positions.setdefault(turn_id, len(self.conversation_rows))
                self.conversation_rows.append(row)
                boundary = row['key']
                continue
            key = process_key(row, 'prose:' + boundary if prose else boundary)
            if key not in self.process_groups:
                summary = {k: row[k] for k in ('turnId', 'turnStatus', 'turnStartedAt', 'turnCompletedAt', 'order') if k in row}
                summary.update(key=key, role='activity', kind='processPage', text='', title='执行过程', processCursor=self.cursor(key))
                self.conversation_rows.append(summary)
                self.process_groups[key] = []
            self.process_groups[key].append(row)
        for row in self.conversation_rows:
            if row.get('processCursor'):
                entries = [(r['key'], r['version'], r.get('status'), r.get('title'), r.get('toolName'),
                            r.get('timestamp'), r.get('model'), r.get('effort'))
                           for r in self.process_groups[row['key']]]
                row['version'] = hashlib.sha256(encoded(entries)).hexdigest()[:24]
                # A collapsed segment may span more than one page. A late
                # failure must stay discoverable even outside the visible slice.
                row['processCount'] = len(entries)
                if prose:
                    row['processStats'] = process_stats(self.process_groups[row['key']])
                    # The task shelf follows the latest plan tool, not the
                    # version of every command in this group. An empty stamp
                    # positively excludes a plan. Absent means legacy.
                    plan = next((step for step in reversed(self.process_groups[row['key']])
                                 if step.get('role') == 'activity' and (step.get('kind') == 'todo/write'
                                 or step.get('toolName') in ('update_plan', 'TodoWrite'))), None)
                    row['planRevision'] = (hashlib.sha256(encoded([
                        plan['key'], plan['version'], plan.get('status')])).hexdigest()[:24] if plan else '')
                # A single page of steps need not represent the whole group.
                # Expose just the split, so a filtered reader can skip groups
                # without fetching hidden reasoning or command bodies.
                row['reasoningCount'] = sum(
                    step.get('role') == 'reasoning' or step.get('kind') == 'reasoning'
                    for step in self.process_groups[row['key']])
                states = {entry[2] for entry in entries if isinstance(entry[2], str)}
                if states.intersection(('pendingApproval', 'waitingForApproval')):
                    row['processAlert'] = 'approval'
                elif states.intersection(('failed', 'error', 'errored')):
                    row['processAlert'] = 'failed'
        self.conversation_positions = {row['key']: i for i, row in enumerate(self.conversation_rows)}

    def cursor(self, key):
        return self.epoch + '.' + key

    def position(self, cursor):
        epoch, _, key = cursor.partition('.')
        if epoch != self.epoch or key not in self.positions:
            return None
        return self.positions[key]

    def page(self, limit=20, before=None, projection=None):
        rows = self.conversation_rows if projection == 'conversation' else self.rows
        positions = self.conversation_positions if projection == 'conversation' else self.positions
        end = positions.get(before.partition('.')[2]) if before and before.partition('.')[0] == self.epoch else None if before else len(rows)
        if end is None:
            return {**self.page(projection=projection), 'reset': True}
        limit = max(1, min(100, limit))
        selected, size = [], 0
        for row in reversed(rows[max(0, end - limit):end]):
            cost = len(encoded(row))
            if selected and size + cost > PAGE_BYTES:
                break
            selected.append(row)
            size += cost
        selected.reverse()
        start = end - len(selected)
        return {'epoch': self.epoch, 'sequence': self.sequence, 'rows': selected,
                'before': self.cursor(selected[0]['key']) if selected else None,
                'hasMore': start > 0 or self.window_more or self.meta.get('savedHistoryMore', False), 'meta': self.meta}

    def changes(self, after, epoch, start, paged=False, through=None, projection=None):
        source = self.conversation_rows if projection == 'conversation' else self.rows
        positions = self.conversation_positions if projection == 'conversation' else self.positions
        position_of = lambda cursor: positions.get(cursor.partition('.')[2]) if cursor and cursor.partition('.')[0] == self.epoch else None
        first = position_of(start) if start else None
        if epoch != self.epoch or (not paged and after not in self.versions) or (start and first is None):
            return {**self.page(projection=projection), 'reset': True}
        previous, current = self.versions.get(after, {}), self.versions[self.sequence]
        rows = [row for row in source[first or 0:]
                if previous.get(row['key']) != current[row['key']]]
        if paged:
            # Revision expiry requires a bounded resync, not replacement of the
            # reader's loaded history. A true source replacement changes epoch.
            position = position_of(through) if through else None
            if through and position is None:
                return {**self.page(projection=projection), 'reset': True}
            if position is not None:
                rows = [row for row in rows if positions[row['key']] > position]
            selected, size = [], 0
            for row in rows:
                cost = len(encoded(row))
                if selected and (len(selected) >= 100 or size + cost > PAGE_BYTES):
                    break
                selected.append(row)
                size += cost
            return {'epoch': self.epoch, 'sequence': self.sequence, 'rows': selected,
                    'next': self.cursor(selected[-1]['key']) if len(selected) < len(rows) else None,
                    'meta': self.meta}
        if len(rows) > 100 or sum(len(encoded(row)) for row in rows) > PAGE_BYTES:
            return {**self.page(projection=projection), 'reset': True}
        return {'epoch': self.epoch, 'sequence': self.sequence, 'rows': rows, 'meta': self.meta}

    def prefix_proof(self, key, points, *, deferred=None):
        # Only already materialized, ordinary messages are eligible. Never
        # normalize tool output or scan unbounded IPC data for a cache hint.
        text = self.details.get(key)
        if not isinstance(text, (str, StoredString)) or not 0 < points < _text_size(text) or points > 1048576:
            return None

        def proof():
            prefix = _text_slice((text,), 0, points)
            return {'key': key, 'points': points, 'length': _text_size(text),
                    'sha256': hashlib.sha256(prefix.encode()).hexdigest()}

        # Capture the immutable string of this exact page. Temporary IPC
        # storage may be released by an update and must stay under the lock.
        if deferred is not None and type(text) is str:
            deferred.append(proof)
            return None
        return proof()

    def detail(self, cursor, offset=0, version=None, fileIndex=None, *, wide=False):
        position = self.position(cursor)
        if position is None:
            raise ValueError('这条内容已更新，请重新打开聊天')
        row = self.rows[position]
        if fileIndex is not None:
            patches = self.file_patches.get(row['key'], ())
            if type(fileIndex) is not int or not 0 <= fileIndex < len(patches):
                raise ValueError('此轮文件补丁不存在')
            text = patches[fileIndex]
            size = _text_size(text)
            offset = max(0, min(offset, size)) if version == row['version'] else 0
            end = min(size, offset + DETAIL_CHARS)
            return {'key': row['key'], 'version': row['version'], 'fileIndex': fileIndex,
                    **{field: row[field] for field in ('activityType', 'commandActions') if field in row},
                    'text': _text_slice((text,), offset, end), 'offset': offset,
                    'next': end if end < size else None, 'available': bool(size)}
        if row['key'] in self.detail_sources:
            from .model import normalize_state
            value = normalize_state({'turns': [{'items': self.detail_sources[row['key']]}]}, image_cache=self.image_cache)['turns'][0]['messages'][0]
            self.details[row['key']] = _message_text(value)
            row.update(_activity_parts(value))
            row.update({field: value[field] for field in ('activityType', 'commandActions') if field in value})
            self.detail_sources.pop(row['key'])
            if value.get('attachments'):
                self.detail_image_evidence[row['key']] = [a for a in value['attachments']
                    if a.get('type') == 'toolImage' and a.get('desktopId') and a.get('data')]
                row['attachments'] = [{k: v for k, v in a.items() if k != 'data'} for a in value['attachments']]
        text = self.details[row['key']]
        parts = text if isinstance(text, tuple) else (text,)
        size = sum(_text_size(part) for part in parts)
        offset = max(0, min(offset, size)) if version == row['version'] else 0
        limit = WIDE_DETAIL_CHARS if wide and row.get('role') in ('assistant', 'user', 'error') else DETAIL_CHARS
        end = min(size, offset + limit)
        return {'key': row['key'], 'version': row['version'], 'text': _text_slice(parts, offset, end),
                'bodyLength': size,
                **{field: row[field] for field in ('activityType', 'commandActions') if field in row},
                **{key: row[key] for key in ('activityInputLength', 'activityOutputOffset') if key in row},
                **({'attachments': row['attachments']} if row.get('attachments') else {}),
                'offset': offset, 'next': end if end < size else None}

    def process(self, cursor, after=None, limit=20, *, before=None, sync=False):
        epoch, _, key = cursor.partition('.')
        if epoch != self.epoch or key not in self.process_groups:
            raise ValueError('过程记录已变化，请重新展开')
        rows = self.process_groups[key]
        # The live preview needs the recent end, including under the byte cap.
        # Historical reads keep their ordinary forward cursors.
        latest = after == 'latest'
        start, end = 0, len(rows)
        if before:
            keys = [row['key'] for row in rows]
            if before not in keys:
                raise ValueError('过程记录已变化，请重新展开')
            end = keys.index(before)
        if after and not latest:
            keys = [row['key'] for row in rows]
            if after not in keys:
                raise ValueError('过程记录已变化，请重新展开')
            start = keys.index(after) + 1
        limit = max(1, min(100, limit))
        backward = latest or before is not None
        candidates = reversed(rows[max(0, end - limit):end]) if backward else rows[start:start + limit]
        selected, size = [], 0
        for row in candidates:
            entry = {field: row[field] for field in ('key', 'version', 'role', 'kind', 'title', 'toolName', 'activityType', 'commandActions', 'status', 'turnId', 'turnStatus', 'timestamp', 'interaction', 'phase', 'originalQuestion', 'model', 'effort', 'turnStartedAt', 'turnCompletedAt', 'turnCompletionKnown', 'agentEvent') if field in row}
            entry['detailCursor'] = self.cursor(row['key'])
            entry.update({field: row[field] for field in ('activityInputLength', 'activityOutputOffset') if field in row})
            key = row['key']
            entry['hasDetail'] = bool(self.details.get(key) or key in self.detail_sources or row.get('attachments'))
            if sync:
                text = self.details.get(key, '')
                sources = self.detail_sources.get(key)
                if sources and row.get('kind') == 'reasoning':
                    item = sources[0]
                    summary = item.get('summary') or item.get('content') or ()
                    if isinstance(summary, list):
                        text = '\n'.join(part for part in summary if isinstance(part, str))
                elif sources and row.get('kind') == 'commandExecution':
                    text = sources[0].get('command') or ''
                plain = row['role'] in ('assistant', 'reasoning', 'user') or row.get('kind') in ('step', 'reasoning', 'todo/write', 'plan')
                cap = 1200 if plain else 180
                preview = text.encode()[:cap].decode(errors='ignore') if isinstance(text, str) else ''
                # Opaque tool bodies, image evidence and large payloads remain
                # on the item detail route. Do not forward unresolved paths.
                complete_summary = sources and row.get('kind') == 'reasoning' and text == preview and bool(text)
                entry.update(order=row['order'] - rows[0]['order'], text=preview,
                             truncated=bool(preview != text or sources and not complete_summary or row.get('attachments')),
                             **({field: row[field] for field in ('phase', 'turnStartedAt', 'turnCompletedAt', 'turnCompletionKnown', 'model', 'effort') if field in row}))
                if assistant_output(row):
                    entry.update(model=row.get('model'), effort=row.get('effort'))
                safe_attachments = [{k: v for k, v in attachment.items() if k != 'path'} for attachment in row.get('attachments', [])
                                    if attachment.get('desktopId') or attachment.get('uploadId')]
                if safe_attachments:
                    entry['attachments'] = safe_attachments
            else:
                entry['text'] = row.get('text', '')[:TEXT_PREVIEW] if row['role'] == 'assistant' else ''

            cost = len(encoded(entry))
            if selected and size + cost > PAGE_BYTES:
                break
            selected.append(entry)
            size += cost
        if sync:
            first = end - len(selected) if backward else start
            last = first + len(selected)
            return {'rows': selected[::-1] if backward else selected,
                    'previous': rows[first]['key'] if selected and first > 0 else None,
                    'next': rows[last - 1]['key'] if selected and last < len(rows) else None}
        if latest:
            return {'epoch': self.epoch, 'sequence': self.sequence, 'rows': selected[::-1],
                    'next': None, 'hasEarlier': len(selected) < len(rows)}
        return {'epoch': self.epoch, 'sequence': self.sequence, 'rows': selected,
                'next': selected[-1]['key'] if selected and start + len(selected) < len(rows) else None}


def assistant_output(row):
    return row.get('role') in ('assistant', 'reasoning') or row.get('kind') == 'reasoning'


def public_message(row):
    # Do not promote reasoning, tool bodies or command metadata. Only the
    # same public messages which the reader could previously read as steps.
    return (row.get('role') == 'assistant' and row.get('kind') == 'agentMessage'
            and row.get('phase') == 'commentary' or
            row.get('role') == 'user' and row.get('kind') == 'userMessage' and row.get('interaction') == 'response')


def process_stats(steps):
    """Keep collapsed clients on the public page without fetching tool bodies."""
    counts = {}
    paths = set()
    for step in steps:
        kind, activity = step.get('kind'), step.get('activityType')
        if activity == 'web-read':
            key = 'pages'
        elif activity == 'web-search' or kind == 'webSearch':
            key = 'searches'
        elif kind in ('imageView', 'ImageView'):
            key = 'images'
        elif kind == 'commandExecution':
            key = 'running' if step.get('status') in ('inProgress', 'started', 'running') else 'commands'
        elif kind in ('fileChange', 'FileChange') or isinstance(activity, str) and activity.startswith('file-'):
            files = step.get('activityFiles')
            if isinstance(files, list) and step.get('status') in (None, '', 'completed', 'success', 'succeeded'):
                for item in files:
                    path = item.get('path') if isinstance(item, dict) else None
                    if isinstance(path, str) and path.strip():
                        paths.add(path)
            continue
        else:
            continue
        counts[key] = counts.get(key, 0) + 1
    if paths:
        counts['files'] = len(paths)
    return counts


def process_row(row):
    if row.get('kind') == 'contextCompaction' or row.get('agentEvent', {}).get('event') in ('started', 'completed', 'interrupted', 'observed'):
        return False
    if row.get('fileSummary') or row.get('role') in ('fileChanges', 'error'):
        return False
    if row.get('kind') == 'imageGeneration' and row.get('attachments'):
        return False
    return (row.get('role') in ('activity', 'reasoning') or row.get('kind') == 'reasoning'
            or row.get('role') == 'user' and row.get('interaction') == 'response'
            or row.get('role') == 'assistant' and row.get('phase') == 'commentary')


def process_key(row, boundary):
    return 'process-' + hashlib.sha256(encoded([row.get('turnId'), boundary])).hexdigest()[:24]
