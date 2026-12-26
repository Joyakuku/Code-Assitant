"""Shared strict JSON reads and atomic writes of gateway-owned state."""
import json
import os
import tempfile
from pathlib import Path


def read_json(path, default):
    try:
        return json.loads(Path(path).read_text(encoding='utf-8'))
    except FileNotFoundError:
        return default


def private_json(path, value):
    if os.name == 'nt':
        from bridge.platforms.windows.local_service import write_private
        write_private(path, json.dumps(value).encode('utf-8'))
        return
    descriptor, name = tempfile.mkstemp(prefix=path.name + '.', suffix='.tmp', dir=path.parent)
    temporary = Path(name)
    try:
        with os.fdopen(descriptor, 'w', encoding='utf-8') as stream:
            json.dump(value, stream)
            stream.flush()
            os.fsync(stream.fileno())
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)
