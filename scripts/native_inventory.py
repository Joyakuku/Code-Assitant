"""Check only data and digests from platform candidates. Never run candidate code."""
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from bridge.features.releases import manifest, native


def generate(folder, rows):
    compat = (folder/'update.json').read_bytes()
    v1 = manifest.validate(compat)
    assets = []
    expected = set(manifest.ASSETS.values()) | {'SHA256SUMS', 'update.json'}
    for item in rows:
        name = native.filename(item['host'])
        path = folder / name
        if path.is_symlink() or path.stat().st_size != item['size'] or manifest.digest(path) != item['sha256']:
            raise ValueError('Candidate bytes differ from review')
        assets.append(dict(item, name=name, url=manifest.ROOT+v1['tag']+'/'+name))
        expected.add(name)
    doc = dict(schema=2, keyId='v1', repository=manifest.REPO, tag=v1['tag'], seq=v1['seq'],
               compatibility=hashlib.sha256(compat).hexdigest(), hosts=assets)
    raw = json.dumps(doc, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode()
    if len(raw) > manifest.LIMIT:
        raise ValueError('Inventory too large')
    native.validate(raw)
    return expected, raw


def main():
    action, path = sys.argv[1:]
    folder = Path(path)
    rows = json.loads((ROOT/'scripts/gateway-candidates.json').read_bytes(), object_pairs_hook=manifest.unique)
    expected, raw = generate(folder, rows)
    if action == 'verify':
        expected.update(('update.json.sig', 'update-v2.json', 'update-v2.json.sig'))
        if (folder/'update-v2.json').read_bytes() != raw:
            raise ValueError('Native inventory has changed')
        native.verify(raw, (folder/'update-v2.json.sig').read_bytes())
    if {p.name for p in folder.iterdir()} != expected:
        raise ValueError('Draft asset set differs from reviewed sources')
    if action == 'generate':
        (folder/'update-v2.json').write_bytes(raw)


if __name__ == '__main__':
    main()
