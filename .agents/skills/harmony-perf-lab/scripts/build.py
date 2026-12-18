"""Private, disposable Harmony builds. Keep all tool output out of reports."""
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
HOME = ROOT / '.local/harmony-perf-lab'
SDK = 'default/openharmony'
PYTHON = [sys.executable, '-B']
PROJECT = runpy.run_path(str(ROOT / 'scripts/build-mobile-harmony.py'))


class Failure(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Failure(reason)


def run(label, args, cwd=ROOT, timeout=600, env=None):
    try:
        result = subprocess.run(args, cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise Failure(label + '-timeout') from None
    except OSError:
        raise Failure(label + '-unavailable') from None
    require(not result.returncode, label + '-failed')
    return result.stdout.decode(errors='replace').strip()


def digest(*parts):
    h = hashlib.sha256()
    for part in parts:
        data = part.read_bytes() if isinstance(part, Path) else str(part).encode()
        h.update(len(data).to_bytes(8, 'big'))
        h.update(data)
    return h.hexdigest()


def tree(folder):
    return digest(*(part for file in sorted(folder.rglob('*')) if file.is_file()
                    for part in (file.relative_to(folder).as_posix(), file)))


def stage(work, paired, key=None):
    """Copy current tracked contents, including edits. Never silently skip new sources."""
    work.mkdir(parents=True, exist_ok=True)
    paths = PROJECT['SOURCE_PATHS']
    require(not run('untracked', ['git', 'ls-files', '--others', '--exclude-standard', '--', *paths]),
            'untracked-build-inputs')
    archive = work / 'source.zip'
    PROJECT['source_archive'](ROOT, archive)
    with zipfile.ZipFile(archive) as src:
        src.extractall(work)
    project = work / 'mobile/harmony'
    generated = project / 'entry/src/main/resources/rawfile/generated'
    runpy.run_path(str(work / 'scripts/prepare-harmony.py'))['prepare'](generated)
    source_id = tree(project)
    if paired:
        run('stage-pairs', [*PYTHON, ROOT / 'scripts/perf/device/stage.py', project, '--pairs'])
        instrument(project, key)
    metadata = json.loads((project / 'AppScope/app.json5').read_text())['app']
    require(metadata['versionName'] == json.loads((work / 'package.json').read_text())['version']
            and re.fullmatch(r'[a-zA-Z][a-zA-Z0-9_.]+', metadata['bundleName']), 'identity')
    return project, generated, metadata, source_id


def patch(file, marker, code):
    source = file.read_text()
    require(source.count(marker) == 1, 'instrument-layout')
    file.write_text(source.replace(marker, code))


def instrument(project, key):
    require(key and re.fullmatch('[0-9a-f]{32}', key), 'batch-key')
    # Test-only launch parameter. Never tap arbitrary UI coordinates or export layouts.
    ets = project / 'entry/src/main/ets'
    ability = ets / 'entryability/EntryAbility.ets'
    patch(ability, 'webview.WebviewController.initializeWebEngine();', """
    const input = want.parameters?.['perfBatch'];
    const command = typeof input === 'string' && input.startsWith('__KEY__') ? input.slice(32) : '';
    if (typeof command === 'string' && /^[a-f0-9]{16}_[1-7]*$/.test(command) && command.length <= 26) {
      AppStorage.setOrCreate<string>('perfBatch', command);
    }
    webview.WebviewController.initializeWebEngine();""".replace("__KEY__", key))
    page = ets / 'pages/WorkspacePage.ets'
    patch(page, 'import { GatewayHttp }', "import { hilog } from '@kit.PerformanceAnalysisKit';\nimport { GatewayHttp }")
    patch(page, '  private showInfo(license:', (HERE / 'batch.ets.in').read_text() + '  private showInfo(license:')
    patch(page, '    this.foreground = true;', """    this.foreground = true;
    const batch = AppStorage.get<string>('perfBatch');
    if (batch) {
      AppStorage.delete('perfBatch');
      this.perfBatch(batch);
    }""")
    patch(page, 'if (!active) { this.stopLab(); }', 'if (!active) { this.perfCancelled = true; this.stopLab(); }')


def cached(file):
    stamp = file.with_suffix('.sha256')
    return file.is_file() and stamp.is_file() and stamp.read_text() == digest(file)


def save(file, source):
    file.parent.mkdir(parents=True, exist_ok=True)
    temp = file.with_suffix('.part')
    shutil.copyfile(source, temp)
    temp.replace(file)
    file.with_suffix('.sha256').write_text(digest(file))


def read_profile(profile):
    raw = profile.read_bytes()
    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        pass
    # Use the repository's locked parser. Never put input or parser errors in argv or logs.
    parse = """try {
      const parser = require('./node_modules/json5');
      process.stdout.write(JSON.stringify(parser.parse(require('fs').readFileSync(0, 'utf8'))));
    } catch { process.exitCode = 1; }"""
    try:
        result = subprocess.run(['node', '-e', parse], cwd=ROOT, input=raw, timeout=8,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True)
        return json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, ValueError):
        raise Failure('signing-json5') from None


def signing(profile, project):
    path = project / 'build-profile.json5'
    current = json.loads(path.read_text())
    config = read_profile(profile)['app']
    product = next(p for p in config['products'] if p['name'] == 'default')
    key = product['signingConfig']
    signer = [c for c in config['signingConfigs'] if c['name'] == key]
    require(len(signer) == 1, 'signing-config')
    material = signer[0]['material']
    for name in ('certpath', 'profile', 'storeFile'):
        require(Path(material[name]).is_absolute() and Path(material[name]).is_file(), 'signing-path')
    current['app']['signingConfigs'] = signer
    next(p for p in current['app']['products'] if p['name'] == 'default')['signingConfig'] = key
    path.write_text(json.dumps(current))
    return digest(path, *(Path(material[name]) for name in ('certpath', 'profile', 'storeFile')))


def signature(sdk, hap, work):
    with tempfile.TemporaryDirectory(dir=work) as temp:
        cert, profile = Path(temp) / 'cert.cer', Path(temp) / 'profile.p7b'
        run('verify-signature', ['java', '-jar', sdk / 'toolchains/lib/hap-sign-tool.jar',
            'verify-app', '-inFile', hap, '-outCertChain', cert, '-outProfile', profile], timeout=60)
        require(cert.stat().st_size and profile.stat().st_size, 'signature-empty')
        return digest(cert, profile)


def check_variant(z, paired=False, media=False, product=False):
    abc = z.read('ets/modules.abc')
    cloud = z.read('libs/arm64-v8a/libbridge_cloud.so')
    tsnet = z.read('libs/arm64-v8a/libbridge_tsnet.so')
    require(not (paired and media) and (b'perfBatch' in abc) == paired and
            (b'BridgeLab' in tsnet) == paired, 'variant-mismatch')
    if media:
        require(b'mediaCaps' in abc and b'mediaCaps' in cloud, 'missing-overlay')
    else:
        markers = (b'mediaTrial', b'mediaCaps', b'mediaTable', b'mediaReset', b'mediaEcho', b'MediaProbe')
        require(all(m not in abc and m not in cloud for m in markers), 'unexpected-media-probe')
    if product:
        # Older trusted backups need not have the new features.
        require(all(m in abc for m in (b'WindowPanel', b'SketchBoard', b'windowPlayer')) and
                all(m in cloud for m in (b'windowPlayer', b'privateNet', b'OH_VideoDecoder_RenderOutputBufferAtTime',
                    b'librcp_c.so', b'libnative_window.so', b'libnative_vsync.so', b'libnative_media_vdec.so')),
                'missing-workbench')


def check_package(sdk, hap, reference, work, meta, generated, paired, *, media=False):
    PROJECT['verify_hap'](hap, meta, generated)
    with zipfile.ZipFile(hap) as z:
        check_variant(z, paired, media, product=not (paired or media))
    require(signature(sdk, hap, work) == reference, 'signature-mismatch')


def hvigor_version(work):
    output = run('hvigor', ['hvigorw', '--version'], work)
    # The wrapper logs a dated JDK selection warning. Keep the selection and version.
    return re.sub(r'(?m)^(\x1b\[[0-9;]*m)?\[\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\](?=WARNING:)', r'\1', output)


def toolchain(sdk, work):
    go = run('go', ['go', 'env', 'GOVERSION'], env=dict(os.environ, GOTOOLCHAIN='local', GOWORK='off'))
    require(go.split('-')[0] == 'go1.27.5', 'go-version')
    clang = sdk / 'native/llvm/bin/clang'
    details = [str(sdk), go, run('clang', [clang, '--version']), clang.stat().st_mtime_ns]
    for folder in (sdk, sdk.parent, sdk / 'native', sdk / 'ets', sdk / 'toolchains'):
        for name in ('oh-uni-package.json', 'sdk-pkg.json', 'source.properties'):
            if (folder / name).is_file():
                details.append(folder / name)
    details.extend(os.getenv(k, '') for k in ('GOFLAGS', 'GOEXPERIMENT', 'CGO_CFLAGS', 'CGO_LDFLAGS'))
    native = digest(*details)
    tool_paths = [shutil.which(tool) for tool in ('ohpm', 'hvigorw', 'java', 'node')]
    require(all(tool_paths), 'build-tools-unavailable')
    tools = [Path(path).resolve() for path in tool_paths]
    return native, digest(native, sdk / 'toolchains/lib/hap-sign-tool.jar', *tools, *(t.as_posix() for t in tools),
                          run('ohpm', ['ohpm', '--version'], work), hvigor_version(work),
                          run('node', ['node', '--version']), os.getenv('HPL_TOOLCHAIN_REV', ''))


def build(work, paired, cache, config, force=False, batch_key=None):
    sdk, profile, reference, native_id, tools = config
    project, generated, meta, source_id = stage(work, paired, batch_key)
    variant = 'pairs' if paired else 'normal'
    source = tree(project)
    signer = signing(profile, project)
    key = digest(variant, source, tools, signer, reference, Path(__file__))
    hap = cache / variant / (key + '.hap')
    hit = not force and cached(hap)
    native_hit = None
    if not hit:
        run('ohpm', ['ohpm', 'install'], project)
        native = cache / variant / (digest(native_id, tree(project / 'tsnet'), Path(__file__)) + '.so')
        output = project / 'entry/libs/arm64-v8a/libbridge_tsnet.so'
        native_hit = not force and cached(native)
        if native_hit:
            output.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(native, output)
        else:
            run('build-tsnet', [*PYTHON, project / 'tsnet/build.py', sdk / 'native', output], project)
            save(native, output)
        run('hvigor', ['hvigorw', '--mode', 'module', '-p', 'module=entry@default', '-p',
                        'product=default', '-p', 'buildMode=debug', 'assembleHap', '--no-daemon'], project)
        output = project / 'entry/build/default/outputs/default/entry-default-signed.hap'
        check_package(sdk, output, reference, work, meta, generated, paired)
        save(hap, output)
    else:
        check_package(sdk, hap, reference, work, meta, generated, paired)
    return hap, meta, dict(variant=variant, hap_hit=hit, native_hit=native_hit,
                            sha256=hashlib.sha256(hap.read_bytes()).hexdigest(), source=source_id)


def configure(work):
    sdk = Path(os.environ['DEVECO_SDK_HOME']).resolve() / SDK
    profile = Path(os.environ['HPL_PROFILE']).resolve(strict=True)
    trusted = Path(os.environ['HPL_TRUSTED_HAP']).resolve(strict=True)
    require(profile.stat().st_uid == os.getuid() and not profile.stat().st_mode & 0o077, 'profile-permissions')
    with zipfile.ZipFile(trusted) as z:
        metadata = json.loads((ROOT / 'mobile/harmony/AppScope/app.json5').read_text())['app']
        app = json.loads(z.read('module.json'))['app']
        require(all(app[k] == metadata[k] for k in ('bundleName', 'versionCode', 'versionName')), 'trusted-package')
        check_variant(z)
    return sdk, profile, signature(sdk, trusted, work), *toolchain(sdk, work)
