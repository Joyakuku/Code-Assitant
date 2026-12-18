"""Alternate two local IPC decoders on byte-identical, fragmented synthetic frames."""
import argparse
import hashlib
from importlib.util import module_from_spec, spec_from_file_location
from io import BytesIO
import json
from pathlib import Path
from time import perf_counter_ns


def decoder(root):
    source = root / 'bridge/clients/codex/ipc_json.py'
    spec = spec_from_file_location('fixture_ipc', source)
    module = module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.FrameReader


def measure(reader, packet, content, fragment):
    class Stream:
        recv = BytesIO(packet).read
    start = perf_counter_ns()
    result = reader(Stream(), len(packet), fragment).read()
    elapsed = perf_counter_ns() - start
    body = result['params']['change']['conversationState']['turns'][0]['items'][0]['text']
    raw = content.encode()
    if (body.chars != len(content) or body.digest != hashlib.sha256(raw).hexdigest() or
            body.slice(0, body.chars) != content or str(body) != content[:1024]):
        raise ValueError('IPC history mismatch')
    return elapsed


def run(base):
    versions = [decoder(base), decoder(Path.cwd())]
    for kind, text, escaped in [('escaped', '正文 é 🪐\n\n' * 8200, True),
                                ('utf8', '正文 é 🪐\n\n' * 8200, False),
                                ('prose', '连续中文与原始字符🪐' * 8200, False),
                                ('sparse', ('x' * 65536 + '\n') * 4, False)]:
        state = {'turns': [{'items': [{'text': text}]}]}
        packet = json.dumps({'params': {'change': {'conversationState': state}}}, ensure_ascii=escaped).encode()
        for fragment in (4093, 1048576):
            for i in range(-1, 20):
                for version in [i % 2, 1 - i % 2]:
                    row = dict(kind=kind, fragment=fragment, iteration=i, version=version, size=len(packet))
                    try:
                        row['ns'] = measure(versions[version], packet, text, fragment)
                    finally:
                        if i >= 0 or 'ns' not in row:
                            print(json.dumps(row), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('base', type=Path, help='trusted baseline checkout or git archive')
    run(parser.parse_args().base)
