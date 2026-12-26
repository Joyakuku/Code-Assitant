#!/usr/bin/env python3
"""Prepare an unsigned, offline ArkUI fixture outside the product project."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import runpy
import stat
import tempfile
import zipfile


HERE = Path(__file__).resolve().parent
PRODUCT = HERE.parents[1]
ROOT = PRODUCT.parents[1]
AREA = ROOT / '.tmp' / 'harmony-ui-review'
BUNDLE = 'io.github.try2love.codexbridge.harmony.uireview'
ENTRY = Path('entry/src/main')
SCENARIOS = ('idle', 'lifecycle')
LABEL = 'Code Assitant · UI 验收'


def require(condition, message):
    if not condition:
        raise ValueError(message)


def checked(path, root):
    """No input links, escaped paths or Windows junctions."""
    cursor = root
    for part in path.relative_to(root).parts:
        require(part not in ('', '.', '..'), 'Unsafe path component')
        cursor = cursor / part
        attributes = getattr(cursor.lstat(), 'st_file_attributes', 0)
        require(not cursor.is_symlink() and not attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT,
                'Links and junctions are not supported')
    require(path.resolve(strict=True).is_relative_to(root), 'Path escapes workspace')
    return path


def text(path):
    return checked(path, ROOT).read_text(encoding='utf-8')


def write(path, content):
    path.parent.mkdir(parents=True, exist_ok=True)
    data = content if isinstance(content, bytes) else content.encode('utf-8')
    with path.open('xb') as output:
        output.write(data)


def data(path, value):
    write(path, json.dumps(value, ensure_ascii=False, indent=2) + '\n')


def offline_http():
    # Preserve the real signatures and shared error/diagnostic types. Remove
    # all request implementations, even when a caller bypasses SampleReader.
    src = text(PRODUCT / ENTRY / 'ets/services/GatewayHttp.ets')
    request = src.index('  async request(')
    second = src.index('  async json(', request)
    disabled = "\n    throw new Error('仅支持离线样例');\n  }\n"
    first_end = src.index('Promise<GatewayResponse> {', request, second) + len('Promise<GatewayResponse> {')
    second_end = src.index('Promise<Object> {', second) + len('Promise<Object> {')
    return src[:first_end] + disabled + src[second:second_end] + disabled + '}\n'


def stage_code(out, scenario):
    database = text(PRODUCT / ENTRY / 'ets/services/ArchiveDatabase.ets')
    modules = {
        'pages/Index.ets': text(HERE / 'Index.ets.in').replace('__LIFECYCLE__', str(scenario == 'lifecycle').lower()),
        'entryability/EntryAbility.ets': text(HERE / 'EntryAbility.ets.in'),
        'services/DeviceBinding.ets': text(HERE / 'DeviceBinding.ets.in'),
        'services/ArchiveDatabase.ets': database[database.index('export type ArchiveValue'):database.index('export class RdbArchiveDatabase')],
        'services/PrivateNetwork.ets': """export class PrivateNetwork {
  static get revision(): number { return 0; }
  static endpoint(base: string): string { throw new Error('本地样例没有私网'); }
}
""",
        'services/ReviewNative.ets': text(HERE / 'ReviewNative.ets.in'),
        'services/GatewayHttp.ets': offline_http(),
    }
    # Copy only the ArkUI import graph rooted in our two local entry points.
    source = PRODUCT / ENTRY / 'ets'
    todo = ['pages/Index.ets', 'entryability/EntryAbility.ets']
    done = set()
    while todo:
        name = todo.pop()
        if name in done:
            continue
        done.add(name)
        require(name != 'pages/ConversationWindow.ets', 'External window route is unavailable')
        code = modules[name] if name in modules else text(source / name)
        if name == 'services/WindowLink.ets':
            code = code.replace("from 'libbridge_cloud.so'", "from './ReviewNative'")
        require(not re.search(r"libbridge_cloud\.so|rcp\.createSession|WebCookieManager|AssetStoreKit|getRdbStore|__LIFECYCLE__", code),
                'Unexpected network or credential dependency in ' + name)
        write(out / ENTRY / 'ets' / name, code)
        for relative in re.findall(r"""\bfrom\s+['"](\.[^'"]+)['"]""", code):
            path = (source / name).parent / relative
            key = path.resolve().relative_to(source).as_posix()
            if key + '.ets' in modules or (source / (key + '.ets')).is_file():
                todo.append(key + '.ets')
            else:
                todo.append(key + '.ts')
    require(set(modules) <= done, 'Fixture did not replace every external service')


def stage_project(out, scenario):
    def config(path):
        return json.loads(text(PRODUCT / path))

    app = config('AppScope/app.json5')
    require(BUNDLE != app['app']['bundleName'], 'Review and production must have different bundle names')
    app['app'].update(bundleName=BUNDLE, versionCode=1, versionName='1.0.0')
    data(out / 'AppScope/app.json5', app)
    for folder in [Path('AppScope/resources'), ENTRY / 'resources']:
        for path in (PRODUCT / folder).rglob('*'):
            rel = path.relative_to(PRODUCT)
            if path.is_dir() or 'generated' in rel.parts or 'profile' in rel.parts:
                continue
            if path.suffix not in ('.json', '.svg', '.png', '.html', '.js'):
                continue
            if path.name == 'string.json':
                items = config(rel)
                for item in items['string']:
                    if item['name'] in ('app_name', 'EntryAbility_label', 'EntryAbility_desc'):
                        item['value'] = LABEL
                data(out / rel, items)
            else:
                write(out / rel, checked(path, ROOT).read_bytes())
    module = config(ENTRY / 'module.json5')['module']
    ability = next(item for item in module['abilities'] if item['name'] == 'EntryAbility')
    require(ability['srcEntry'] == './ets/entryability/EntryAbility.ets', 'Unknown entry ability')
    module = {name: module[name] for name in ('name', 'type', 'description', 'mainElement', 'deviceTypes',
              'deliveryWithInstall', 'installationFree', 'pages')}
    ability['skills'] = [dict(entities=['entity.system.home'], actions=['ohos.want.action.home'])]
    data(out / ENTRY / 'module.json5', dict(module=dict(module, abilities=[ability])))
    data(out / ENTRY / 'resources/base/profile/main_pages.json', dict(src=['pages/Index']))
    build = config('build-profile.json5')
    require(not build['app']['signingConfigs'] and not any('signingConfig' in p for p in build['app']['products']),
            'Use the unsigned source project')
    data(out / 'build-profile.json5', build)
    data(out / 'entry/build-profile.json5', dict(apiType='stageMode', targets=[dict(name='default')]))
    data(out / 'oh-package.json5', dict(modelVersion=config('oh-package.json5')['modelVersion'], dependencies={}))
    data(out / 'entry/oh-package.json5', dict(name='entry', version='1.0.0', dependencies={}))
    for name in ['hvigorfile.ts', 'entry/hvigorfile.ts', 'hvigor/hvigor-config.json5']:
        write(out / name, text(PRODUCT / name))
    stage_code(out, scenario)
    # Use the existing offline resource allowlist directly. Never invoke its
    # command-line SDK detection or any native build, package manager or signer.
    prepare = runpy.run_path(str(checked(ROOT / 'scripts/prepare-harmony.py', ROOT)))['prepare']
    prepare(out / ENTRY / 'resources/rawfile/generated')


def inventory(out):
    files = {}
    for path in sorted(out.rglob('*')):
        checked(path, ROOT)
        if path.is_file():
            files[path.relative_to(out).as_posix()] = sha256(path.read_bytes()).hexdigest()
    return files


def inspect_hap(out):
    artifact = checked(out / 'entry/build/default/outputs/default/entry-default-unsigned.hap', out)
    with zipfile.ZipFile(artifact) as package:
        names = package.namelist()
        require(len(set(names)) == len(names) and 'ets/modules.abc' in names and
                all(not name.startswith('META-INF/') and not name.lower().endswith(('.so', '.p12', '.p7b', '.cer'))
                    for name in names), 'Unexpected package payload')
        for name in ('module.json', 'resources/base/profile/main_pages.json'):
            require(package.getinfo(name).file_size < 1024 * 1024, 'Unexpected manifest size')
        info = json.loads(package.read('module.json'))
        routes = json.loads(package.read('resources/base/profile/main_pages.json'))
        module = info['module']
        require(info['app']['bundleName'] == BUNDLE and not module.get('requestPermissions') and
                not module.get('extensionAbilities') and [item['name'] for item in module['abilities']] == ['EntryAbility'] and
                routes['src'] == ['pages/Index'], 'Unexpected packaged privileges, identity or routes')
    return dict(artifact=artifact.relative_to(ROOT).as_posix(), sha256=sha256(artifact.read_bytes()).hexdigest())


def verify(project, compiled=False):
    relative = Path(project)
    require(not relative.is_absolute() and '..' not in relative.parts and len(relative.parts) == 5 and
            relative.parts[:2] == ('.tmp', 'harmony-ui-review') and relative.parts[-2:] == ('mobile', 'harmony') and
            re.fullmatch(r'(?:idle|lifecycle)-[a-z0-9_]{8}', relative.parts[2]), 'Expected an isolated review project')
    out = checked(ROOT / relative, ROOT)
    record = json.loads(text(out.parents[1] / 'ui-review.json'))
    scenario = relative.parts[2].split('-')[0]
    require(record['project'] == relative.as_posix() and record['scenario'] == scenario and
            record['bundleName'] == BUNDLE, 'Unexpected staging metadata')
    if compiled:
        # Hvigor creates caches and build output. Recheck all original inputs
        # and reject additional source files, without walking those caches.
        files = record['files']
        for name, digest in files.items():
            require(sha256(checked(out / name, out).read_bytes()).hexdigest() == digest, 'A staged source file changed')
        for folder in ('AppScope', 'entry/src'):
            for path in checked(out / folder, out).rglob('*'):
                if checked(path, out).is_file():
                    require(path.relative_to(out).as_posix() in files, 'Unexpected source file')
    else:
        require(record['files'] == inventory(out), 'Project changed after staging')
    require(json.loads(text(out / 'AppScope/app.json5'))['app']['bundleName'] == BUNDLE and
            not json.loads(text(out / 'build-profile.json5'))['app']['signingConfigs'] and
            not json.loads(text(out / ENTRY / 'module.json5'))['module'].get('requestPermissions') and
            json.loads(text(out / ENTRY / 'resources/base/profile/main_pages.json'))['src'] == ['pages/Index'],
            'Unexpected privileges or routes in review project')
    report = {k: record[k] for k in ('project', 'scenario', 'bundleName', 'manifest')}
    if compiled:
        report.update(inspect_hap(out))
    return report


def create(scenario):
    for folder in [AREA.parent, AREA]:
        folder.mkdir(exist_ok=True)
        checked(folder, ROOT)
    job = Path(tempfile.mkdtemp(prefix=scenario + '-', dir=AREA))
    out = checked(job, ROOT) / 'mobile/harmony'
    stage_project(out, scenario)
    record = job / 'ui-review.json'
    project = out.relative_to(ROOT).as_posix()
    data(record, dict(project=project, bundleName=BUNDLE, scenario=scenario,
                      manifest=record.relative_to(ROOT).as_posix(), files=inventory(out)))
    return verify(project)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    choices = parser.add_mutually_exclusive_group()
    choices.add_argument('--scenario', choices=SCENARIOS, default='idle')
    choices.add_argument('--verify', metavar='PROJECT')
    choices.add_argument('--verify-hap', metavar='PROJECT')
    args = parser.parse_args()
    try:
        if args.verify_hap is not None:
            report = verify(args.verify_hap, compiled=True)
        elif args.verify is not None:
            report = verify(args.verify)
        else:
            report = create(args.scenario)
        print(json.dumps(report))
    except (ValueError, OSError, KeyError, StopIteration, zipfile.BadZipFile) as error:
        raise SystemExit('Review staging rejected: ' + str(error)) from None
