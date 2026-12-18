"""Only a structured question may offer image continuation. Never parse assistant prose."""
import hashlib
from datetime import datetime
import os
from pathlib import Path
import re
import struct
import threading
import time
import uuid
import zlib

from bridge.features.sessions.store import items_array
from bridge.features.workspace.uploads import MAX_FILE

LABEL = '绘制回答（草图 v1）'
ANNOTATE = '绘制回答（标注上图 v1）'
TTL = 1800
_marker_lock = threading.Lock()


def supports(model, *, codex_desktop=False):
    if codex_desktop and model in ('gpt-6.3-astra', 'gpt-6.2-astra', 'gpt-6.2-sol'):
        return True
    return isinstance(model, str) and bool(re.fullmatch(r'(?:gpt-(?:4o|4\.1|5)(?:[.-][a-zA-Z0-9.-]+)?|o[34](?:-mini)?|'
                             r'claude-(?:sonnet|opus|haiku)-4[\w.-]*|gemini-[23][\w.-]*|'
                             r'deepseek-vl2(?:-small|-tiny)?|qwen[\w.-]*-vl[\w.-]*)', (model or '').split('/')[-1], re.I))


def _seconds(value):
    if isinstance(value, str):
        try:
            stamp = datetime.fromisoformat(value)
            return stamp.timestamp() if stamp.tzinfo else None
        except (ValueError, OverflowError, OSError):
            return None
    if type(value) in (float, int) and 0 < value < 10**14:
        return value / 1000 if value >= 10**12 else value
    return None


def _original_questions(turns, request):
    for turn in reversed(turns):
        prefix = f"async:{turn.get('turnId')}:"
        if not request.startswith(prefix):
            continue
        for item in items_array(turn.get('items')):
            if (item.get('type') != 'agentMessage' or not item.get('questions') or
                    item.get('id') != request[len(prefix):]):
                continue
            yield turn, item


def _question_time(turns, request):
    for turn, item in _original_questions(turns, request):
        yield _seconds(item.get('timestamp'))
        # A question can arrive hours into a running turn. Its completion
        # bounds the issue time even when the item clock is unavailable.
        if turn.get('status') == 'completed':
            yield _seconds(turn.get('turnCompletedAtMs'))
            yield _seconds(turn.get('completedAt'))


def desktop_issue_time(directory, session, public, turns):
    # Answered and skipped questions disappear from the public card. The
    # original owner item must itself be a single, unrestricted question.
    request = public['id']
    matches = iter(_original_questions(turns, request))
    match = next(matches, None)
    if not match or next(matches, None):
        return None
    turn, item = match
    questions = item['questions']
    if (turn.get('status') not in ('inProgress', 'completed') or
            item.get('delivery', 'async') != 'async' or
            not isinstance(questions, list) or len(questions) != 1 or not isinstance(questions[0], dict)):
        return None
    original = questions[0]
    shown = public['params']['questions'][0]
    if (original.get('title') != shown['question'] or
            original.get('options') != [option['label'] for option in shown['options']] or
            original.get('allowCustom', True) is not True or
            any(original.get(key) for key in ('multiSelect', 'isSecret', 'secret', 'canSkip', 'readOnly'))):
        return None
    return first_seen(directory, session, request, turns)


def first_seen(directory, session, request, turns=()):
    # Store only the digest and creation time. Do not refresh an old prompt
    # when the gateway or the desktop owner is restarted.
    name = hashlib.sha256((session+'\0'+request).encode()).hexdigest()
    root = Path(directory)/'sketch-expiry'
    root.mkdir(mode=0o700,exist_ok=True,parents=True)
    marker = root/name
    clocks = [v for v in _question_time(turns, request) if v and v > 0]
    with _marker_lock:
        try:
            marker.touch(mode=0o600, exist_ok=False)
        except FileExistsError:
            pass
        seen = marker.lstat().st_mtime
        if clocks and min(clocks) < seen:
            seen = min(clocks)
            os.utime(marker, (seen, seen), follow_symlinks=False)
        return seen


def grant(public, version, model, created, *, codex_desktop=False):
    questions = public.get('params', {}).get('questions') or []
    if not isinstance(questions, list) or len(questions) != 1 or not isinstance(questions[0], dict):
        return {}
    q = questions[0]
    options = q.get('options')
    if (not isinstance(options, list) or not all(isinstance(o, dict) for o in options) or
            not isinstance(q.get('question'), str) or q.get('multiSelect') or q.get('allowCustom') is False or q.get('isSecret') or q.get('secret') or
            not q.get('question') or len(q['question']) > 4000 or
            len(options) != 3 or options[0].get('label') not in (LABEL, ANNOTATE) or
            [o.get('label') for o in options[1:]] != ['文字说明', '暂不提供']):
        return {}
    unavailable = dict(sketchRequest=True,imageMessage=False,directImageResult=False)
    if not supports(model, codex_desktop=codex_desktop):
        return unavailable
    if callable(created):
        created = created()
    if type(created) not in (int,float) or not 0 < created <= time.time()+5:
        return {}
    expiry = int(created) + TTL
    if expiry <= time.time():
        return dict(unavailable,expires=expiry)
    return {'sketch': str(uuid.uuid5(uuid.NAMESPACE_OID, 'sketch-v1:'+version+':'+str(public['id']))),
            'expires': expiry, 'imageMessage': True, 'sketchRequest': True, 'directImageResult': False,
            'baseImage': 'last-user-image' if options[0]['label']==ANNOTATE else ''}


def upload_id(grant_id, device, account, submission):
    if not all(isinstance(v,str) for v in (grant_id, device, account, submission)) or not device or not re.fullmatch('[a-f0-9]{64}', account) or str(uuid.UUID(submission)) != submission:
        raise ValueError('草图归属无效')
    return str(uuid.uuid5(uuid.UUID(grant_id), device + account + submission))


def _validate_png(data):
    """Validate the native canvas's flat, 8-bit PNG before immutable storage."""
    if not 45 <= len(data) <= MAX_FILE or not data.startswith(b'\x89PNG\r\n\x1a\n'):
        raise ValueError('需要 PNG 草图')
    offset, remaining, stride, column = 8, 0, 0, 0
    pixels = zlib.decompressobj()
    started = ended = False
    view = memoryview(data)
    while offset + 12 <= len(data):
        size, kind = struct.unpack_from('>I4s', data, offset)
        end = offset + 8 + size
        if end + 4 > len(data) or zlib.crc32(view[offset+4:end]) != struct.unpack_from('>I', data, end)[0]:
            raise ValueError('草图数据损坏')
        chunk = view[offset+8:end]
        if offset == 8:
            if kind != b'IHDR' or size != 13:
                raise ValueError('草图头无效')
            w, h, depth, color, compression, filtering, interlace = struct.unpack('>IIBBBBB', chunk)
            channels = {0: 1, 2: 3, 4: 2, 6: 4}.get(color)
            if not 0 < w*h <= 4000000 or max(w, h) > 4096:
                raise ValueError('草图尺寸超出限制')
            if not channels or depth != 8 or compression or filtering or interlace:
                raise ValueError('不支持的草图格式')
            stride = 1 + w * channels
            remaining = h * stride
        elif kind == b'IDAT' and not ended:
            started = True
            try:
                # Bound output even if a small IDAT claims a tiny canvas.
                raw = pixels.decompress(chunk, remaining + 1)
            except zlib.error as error:
                raise ValueError('草图像素数据损坏') from error
            if len(raw) > remaining or pixels.unused_data or any(v > 4 for v in raw[column::stride]):
                raise ValueError('草图像素数据无效')
            remaining -= len(raw)
            column = (column - len(raw)) % stride
        elif kind == b'IEND':
            if size or remaining or not pixels.eof or end + 4 != len(data):
                raise ValueError('草图数据不完整')
            return
        elif not kind[0] & 32 or kind in (b'acTL', b'fcTL', b'fdAT'):
            raise ValueError('草图块无效')
        elif started:
            ended = True
        offset = end + 4
    raise ValueError('草图数据不完整')


def verify(store, scope, identifier, *, validated=None):
    row = store.get(scope, identifier)
    if (row.get('image') != 'image/png' or row['name'] != '草图.png' or
            not 0 < row['size'] <= MAX_FILE or Path(row['localPath']).stat().st_size != row['size']):
        raise ValueError('草图附件无效')
    data = Path(row['localPath']).read_bytes()
    if hashlib.sha256(data).hexdigest() != row['sha256']:
        raise ValueError('草图附件无效')
    if data != validated:
        _validate_png(data)
    return {key: row[key] for key in ('size', 'image', 'sha256')}


def save(store, scope, identifier, data):
    if data is not None:
        _validate_png(data)
        store.put(scope, identifier, '草图.png', data)
    return verify(store, scope, identifier, validated=data)
