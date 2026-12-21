"""Independent host inventory, bound to a signed v1 release at the same tag."""
from contextlib import closing
import hashlib
import json
import platform
import re
import sys

from bridge.platforms.host import ARCHES, SYSTEMS, TARGETS
from . import manifest
from .cache import read_small

INSTALLER = 1


def filename(host):
    return f'Code-Assitant-Gateway-{host}-{TARGETS[host]}.zip'


def validate(raw):
    doc = json.loads(raw.decode(), object_pairs_hook=manifest.unique)
    def number(value):
        return type(value) is int and 0 < value < 2**31
    def matches(pattern, value):
        return isinstance(value, str) and re.fullmatch(pattern, value)
    if (not isinstance(doc, dict) or doc.get('schema') != 2 or type(doc['schema']) is not int or
            doc.get('repository') != manifest.REPO or doc.get('keyId') != 'v1' or
            not matches(r'v\d+\.\d+\.\d+', doc.get('tag')) or not number(doc.get('seq')) or
            not matches('[a-f0-9]{64}', doc.get('compatibility')) or not isinstance(doc.get('hosts'), list)):
        raise ValueError('平台清单无效')
    seen = set()
    for item in doc['hosts']:
        host = item.get('host') if isinstance(item, dict) else None
        if (not isinstance(host, str) or host not in TARGETS or host in seen or item.get('arch') != TARGETS[host] or
                item.get('name') != filename(host) or item.get('channel') != 'native' or
                not matches(r'v\d+\.\d+\.\d+', item.get('version')) or
                not all(matches('[a-f0-9]{40}', item.get(k)) for k in ('source', 'core')) or
                not matches('[a-f0-9]{64}', item.get('sha256')) or
                item.get('url') != manifest.ROOT + doc['tag'] + '/' + filename(host) or
                not all(number(item.get(k)) for k in ('build', 'size', 'minProtocol', 'maxProtocol', 'dataSchema', 'minInstaller')) or
                item['minProtocol'] > item['maxProtocol'] or item['size'] > 512 * 1024**2 or
                not isinstance(item.get('notes'), str) or len(item['notes']) > 12000):
            raise ValueError('平台包身份、来源、体积或协议无效')
        seen.add(host)
    return doc


def verify(raw, signature):
    manifest.authenticate(raw, signature)
    return validate(raw)


def accept(cache, first, raw, signature):
    doc = verify(raw, signature)
    if (doc['tag'] != first[0]['tag'] or doc['seq'] != first[0]['seq'] or
            doc['compatibility'] != hashlib.sha256(first[1]).hexdigest()):
        raise ValueError('两个签名清单不属于同一发行')
    with closing(cache.db()) as db:
        db.execute('BEGIN IMMEDIATE')
        db.execute('CREATE TABLE IF NOT EXISTS native_current (id INTEGER PRIMARY KEY, raw BLOB, sig BLOB)')
        if db.execute('SELECT raw FROM current WHERE id=1').fetchone() != (first[1],):
            raise ValueError('检查期间稳定版本已变化')
        saved = db.execute('SELECT raw,sig FROM native_current WHERE id=1').fetchone()
        if saved and saved[0] != raw:
            previous = verify(*saved)
            if doc['seq'] <= previous['seq']:
                raise ValueError('平台清单序号回退或内容变化')
            hosts = {r['host']:r for r in doc['hosts']}
            for old in previous['hosts']:
                new = hosts.get(old['host'])
                if not new or new['build'] < old['build'] or (new['build'] == old['build'] and
                        any(new[k] != old[k] for k in old if k not in ('url', 'notes'))):
                    raise ValueError('平台构建缺失、回退或同序替换')
        db.execute('INSERT OR REPLACE INTO native_current VALUES (1,?,?)', (raw, signature))
        db.commit()
    return doc


def entry(cache):
    first = cache.refresh(manual=True)
    base = manifest.ROOT + first[0]['tag'] + '/update-v2.json'
    raw, _ = read_small(base, manifest.LIMIT)
    signature, _ = read_small(base + '.sig', 64)
    doc = accept(cache, first, raw, signature)
    for item in doc['hosts']:
        if item['host'] == SYSTEMS.get(sys.platform) and item['arch'] == ARCHES.get(platform.machine()):
            return dict(item, tag=item['version'], seq=doc['seq'],
                        compatible=(item['minProtocol'] <= manifest.PROTOCOL <= item['maxProtocol']
                                    and item['dataSchema'] == 1 and item['minInstaller'] <= INSTALLER))
    raise ValueError('此系统尚无已验原生版本，请继续使用兼容版')
