"""Sign an authenticated Harmony app locally and replace exactly one enrolled installation."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile

BUNDLE = 'io.github.try2love.codexbridge.harmony.experimental'


def _require(condition):
    if not condition:
        raise ValueError('请核对鸿蒙设备、安装身份及本机签名配置')


def _run(command, *, cwd=None, timeout=20, env=None):
    # Do not forward an HDC dump, signing diagnostics or file paths to a remote user.
    try:
        result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, timeout=timeout, cwd=cwd, env=env, check=True)
        return result.stdout.decode('utf-8', 'replace')
    except (OSError, subprocess.SubprocessError):
        raise ValueError('鸿蒙工具暂不可用，请在电脑核对设备或签名配置') from None


def _digest(file):
    digest = hashlib.sha256()
    with file.open('rb') as fd:
        for block in iter(lambda: fd.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def _paths(config):
    tools, profile, ref = (Path(config[key]) for key in ('tools', 'profile', 'reference'))
    _require(tools.is_absolute() and tools.is_dir() and ref.is_absolute() and ref.is_file() and
             profile.is_absolute() and profile.is_file() and not profile.is_symlink() and
             (os.name == 'nt' or profile.stat().st_uid == os.getuid() and not profile.stat().st_mode & 0o077))
    return tools, profile, ref


def _inspect(config):
    target = config['target']
    _require(re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9.:%_-]{0,150}', target))
    sdk = _paths(config)[0] / 'sdk/default/openharmony/toolchains'
    hdc = sdk / ('hdc.exe' if os.name == 'nt' else 'hdc')
    _require(_run([hdc, 'list', 'targets']).splitlines() == [target])
    prefix = [hdc, '-t', target]
    raw = _run([*prefix, 'shell', 'bm', 'dump', '-n', BUNDLE])
    _require('{' in raw)
    info = json.JSONDecoder().raw_decode(raw[raw.index('{'):])[0]
    app_id = (info.get('signatureInfo') or {}).get('appId') or info.get('appId')
    _require(info.get('name', info.get('bundleName')) == BUNDLE and app_id and
             int(info['installTime']) > 0 and int(info['updateTime']) > 0)
    identity = hashlib.sha256(json.dumps([app_id, info['installTime'], info.get('uid')]).encode()).hexdigest()
    return prefix, identity, int(info['versionCode']), info['versionName'], int(info['updateTime'])


def _signature(tools, file, work):
    jar = tools / 'sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar'
    chain, profile = work / 'chain.cer', work / 'profile.p7b'
    java = tools / 'tool/jre/bin' / ('java.exe' if os.name == 'nt' else 'java')
    if os.name == 'nt' and not java.is_file():
        java = tools/'jbr/bin/java.exe'
    _run([java if java.is_file() else 'java', '-jar', jar, 'verify-app', '-inFile', file,
          '-outCertChain', chain, '-outProfile', profile], timeout=60, cwd=work)
    _require(chain.stat().st_size and profile.stat().st_size)
    return _digest(chain) + _digest(profile)


def _contents(file, asset=None):
    with zipfile.ZipFile(file) as z:
        _require(len(z.infolist()) == len(set(z.namelist())) and
                 z.getinfo('module.json').file_size < 1024 * 1024 and
                 sum(i.file_size for i in z.infolist()) < 1024 ** 3)
        app = json.loads(z.read('module.json'))['app']
        _require(app['bundleName'] == BUNDLE)
        if not asset:
            return app['versionCode'], app['versionName']
        _require(app['versionName'] == asset['version'] and app['versionCode'] == asset['build'])
        return {n: hashlib.sha256(z.read(n)).digest() for n in z.namelist() if not n.endswith('/')}


def enroll(config):
    tools, _, ref = _paths(config)
    version = _contents(ref)
    with tempfile.TemporaryDirectory() as folder:
        signature = _signature(tools, ref, Path(folder))
    _, identity, code, name, _ = _inspect(config)
    _require((code, name) == version)
    # Never persist unrelated fields (such as accidentally pasted credentials).
    return dict(target=config['target'], tools=str(tools), profile=str(config['profile']), reference=str(ref),
                installation=identity, signature=signature)


def enroll_local(directory):
    """Discover the sole HDC target. Never adopt another project's signing keys."""
    local = directory/'harmony'
    profile, reference = local/'build-profile.json5', local/'reference.hap'
    _require(profile.is_file() and reference.is_file() and not reference.is_symlink())
    roots = []
    if os.environ.get('DEVECO_SDK_HOME'):
        roots.append(Path(os.environ['DEVECO_SDK_HOME']).parent)
    if os.name == 'nt':
        studio = os.environ.get('DEVECO STUDIO', '').strip(';')
        if studio:
            roots.append(Path(studio).parent)
        if os.environ.get('ProgramFiles'):
            roots.append(Path(os.environ['ProgramFiles'])/'Huawei/DevEco Studio')
    for tools in roots:
        hdc = tools/'sdk/default/openharmony/toolchains'/('hdc.exe' if os.name == 'nt' else 'hdc')
        if not tools.is_absolute() or not hdc.is_file():
            continue
        targets = _run([hdc, 'list', 'targets']).splitlines()
        _require(len(targets) == 1)
        return enroll(dict(tools=str(tools), target=targets[0], profile=str(profile), reference=str(reference)))
    raise ValueError('缺少鸿蒙 SDK')


# Let the SDK consume the user's existing DevEco credentials. No key password
# is decoded by the gateway or placed on the command line. Only this fixed,
# dependency-free project is executed. The downloaded HAP is treated as data.
_SIGN_HOOK = """
import { appTasks } from '@ohos/hvigor-ohos-plugin';
import { hvigor } from '@ohos/hvigor';
import fs from 'node:fs';
import path from 'node:path';
hvigor.nodesEvaluated(() => {
  const entry = hvigor.getRootNode().getSubNodeByName('entry');
  const task = entry.getTaskByName('default@SignHap');
  task.beforeRun(() => {
    fs.copyFileSync(path.join(__dirname, 'release.hap'),
      path.join(__dirname, 'entry/build/default/outputs/default/entry-default-unsigned.hap'));
  });
});
export default {system: appTasks, plugins: []};
"""


def _sign(tools, profile, work, app):
    parser = tools / 'hvigor/hvigor-ohos-plugin/node_modules/json5'
    studio = os.name == 'nt' and not parser.is_dir() and (tools/'tools/hvigor').is_dir()
    if studio:
        parser = tools/'tools/hvigor/hvigor-ohos-plugin/node_modules/json5'
    parse = """const fs = require('fs'), json5 = require(process.argv[1]);
      const app = json5.parse(fs.readFileSync(process.argv[2], 'utf8')).app;
      const product = app.products.find(p => p.name === 'default');
      const signer = app.signingConfigs.filter(c => c.name === product.signingConfig);
      if (signer.length !== 1) process.exit(1);
      process.stdout.write(JSON.stringify(signer[0]));"""
    node = tools / 'tool/node' / ('node.exe' if os.name == 'nt' else 'bin/node')
    if studio:
        node = tools/'tools/node/node.exe'
    signer = json.loads(_run([node if node.is_file() else 'node', '-e', parse, parser, profile], cwd=work))
    for name in ('certpath', 'profile', 'storeFile'):
        path = Path(signer['material'][name])
        _require(path.is_absolute() and path.is_file())
    product = dict(name='default', targetSdkVersion='6.0.1(21)', compatibleSdkVersion='6.0.1(21)',
                   runtimeOS='HarmonyOS', signingConfig=signer['name'])
    files = {
        'build-profile.json5': dict(app=dict(signingConfigs=[signer], products=[product],
                                             buildModeSet=[dict(name='debug')]),
                                    modules=[dict(name='entry', srcPath='./entry',
                                                  targets=[dict(name='default', applyToProducts=['default'])])]),
        'hvigor/hvigor-config.json5': dict(modelVersion='6.0.1', dependencies={}),
        'oh-package.json5': dict(modelVersion='6.0.1', dependencies={}),
        'hvigorfile.ts': _SIGN_HOOK,
        'AppScope/app.json5': dict(app=dict(bundleName=BUNDLE, versionCode=app['build'], versionName=app['version'],
                                          vendor='Code Assitant', icon='$media:app_icon', label='$string:app_name')),
        'AppScope/resources/base/element/string.json': dict(string=[dict(name='app_name', value='Code Assitant')]),
        'AppScope/resources/base/media/app_icon.svg': '<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48"><rect width="48" height="48"/></svg>',
        'entry/oh-package.json5': dict(name='entry', version='1.0.0', dependencies={}),
        'entry/hvigorfile.ts': "import { hapTasks } from '@ohos/hvigor-ohos-plugin';\nexport default {system: hapTasks, plugins: []};",
        'entry/build-profile.json5': dict(apiType='stageMode', targets=[dict(name='default')]),
        'entry/src/main/module.json5': dict(module=dict(name='entry', type='entry', deviceTypes=['phone', 'tablet'],
                                                      deliveryWithInstall=True, installationFree=False)),
    }
    for name, value in files.items():
        path = work / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(value if isinstance(value, str) else json.dumps(value), encoding='utf-8')
    hvigor = tools / 'bin' / ('hvigorw.bat' if os.name == 'nt' else 'hvigorw')
    if studio:
        hvigor = tools/'tools/hvigor/bin/hvigorw.bat'
    _run([hvigor, 'assembleHap', '--mode', 'module', '-p', 'module=entry@default',
          '-p', 'product=default', '-p', 'buildMode=debug', '--no-daemon'], cwd=work, timeout=150,
         env=dict(os.environ, DEVECO_SDK_HOME=str(tools / 'sdk')))
    return work / 'entry/build/default/outputs/default/entry-default-signed.hap'


def install(source, asset, config, still_authorized):
    tools, profile, _ = _paths(config)
    _require(still_authorized() and asset['platform'] == 'harmony' and asset['channel'] == 'local')
    before = _inspect(config)
    _require(before[1] == config['installation'] and before[2] < asset['build'])
    with tempfile.TemporaryDirectory() as folder:
        work = Path(folder)
        original = work / 'release.hap'
        shutil.copyfile(source, original)
        _require(original.stat().st_size == asset['size'] and _digest(original) == asset['sha256'])
        contents = _contents(original, asset)
        _require(still_authorized())
        signed = _sign(tools, profile, work, asset)
        _require(_signature(tools, signed, work) == config['signature'])
        # SDK code signing adds the page index to an otherwise identical HAP.
        final = _contents(signed, asset)
        if '.pages.info' not in contents:
            final.pop('.pages.info', None)
        _require(final == contents)
        digest = _digest(signed)
        _require(before == _inspect(config) and digest == _digest(signed) and still_authorized())
        try:
            _run([*before[0], 'install', '-r', signed], timeout=120)
        except ValueError:
            # Even a reported failure may follow a completed replacement.
            pass
        try:
            after = _inspect(config)
            _require(after[1] == before[1] and after[2:4] == (asset['build'], asset['version']) and after[4] > before[4])
        except Exception:
            raise TimeoutError('安装结果待核对，请先检查平板上的版本') from None
