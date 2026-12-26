"""Sign only authenticated, aligned release APKs with the enrolled local identity."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess


def _java(name):
    java_home = os.environ.get('JAVA_HOME')
    if java_home:
        path = Path(java_home)/'bin'/(name + ('.exe' if os.name == 'nt' else ''))
        if path.is_absolute() and path.is_file():
            return path
    fallback = shutil.which(name)
    if not fallback or not Path(fallback).is_absolute():
        raise ValueError('未找到 JDK')
    return Path(fallback)


def _build_tools():
    roots = [os.environ.get(key) for key in ('ANDROID_HOME', 'ANDROID_SDK_ROOT')]
    home = Path.home()
    if os.environ.get('LOCALAPPDATA'):
        roots.append(Path(os.environ['LOCALAPPDATA'])/'Android/Sdk')
    roots.extend([home/'Android/Sdk', home/'Library/Android/sdk'])
    settings = Path(os.environ.get('APPDATA') or home)/'.flutter_settings'
    if settings.is_file():
        try:
            data = json.loads(settings.read_text(encoding='utf-8-sig'))
            if isinstance(data, dict) and isinstance(data.get('android-sdk'), str):
                roots.append(data['android-sdk'])
        except (OSError, ValueError):
            pass
    for root in roots:
        if not root or not Path(root).is_absolute():
            continue
        folder = Path(root)/'build-tools'
        if not folder.is_dir():
            continue
        versions = [p for p in folder.iterdir() if re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', p.name)]
        for tools in sorted(versions, key=lambda p: tuple(map(int, p.name.split('.'))), reverse=True):
            if int(tools.name.split('.')[0]) < 35:
                continue
            suffix = '.exe' if os.name == 'nt' else ''
            if ((tools/'lib/apksigner.jar').is_file() and
                    all((tools/(tool + suffix)).is_file() for tool in ('aapt', 'zipalign'))):
                return tools
    raise ValueError('未找到 Android Build Tools')


def _execute(argv, *, debug=False):
    try:
        # The public Android debug convention is only used for the standard
        # debug alias. Never put credentials in process arguments or the DB.
        result = subprocess.run(argv, input=b'android\n' if debug else b'', capture_output=True,
                                timeout=120, creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError('Android 工具不可用') from exc
    if result.returncode:
        raise ValueError('Android 工具执行失败，请核对签名和 SDK')
    return result.stdout


def enroll_debug():
    from cryptography import x509
    tools = _build_tools()
    keystore = Path(os.environ.get('ANDROID_USER_HOME') or Path.home()/'.android')/'debug.keystore'
    if not keystore.is_absolute() or not keystore.is_file() or keystore.is_symlink():
        raise ValueError('找不到原调试签名')
    alias = 'androiddebugkey'
    raw = _execute([_java('keytool'), '-exportcert', '-keystore', keystore, '-alias', alias], debug=True)
    cert = x509.load_der_x509_certificate(raw)
    names = cert.subject.get_attributes_for_oid(x509.NameOID.COMMON_NAME)
    if len(names) != 1 or names[0].value != 'Android Debug' or cert.issuer != cert.subject:
        raise ValueError('不是标准 Android 调试证书')
    return dict(tools=str(tools), keystore=str(keystore), alias=alias, standardDebug=True,
                certificate=hashlib.sha256(raw).hexdigest())


def command(tools, name, *args, debug=False):
    jar = tools/'lib/apksigner.jar'
    if name == 'apksigner' and jar.is_file() and (debug or os.name == 'nt'):
        return _execute([_java('java'), '-jar', jar, *args], debug=debug).decode('utf-8', 'replace')
    program = tools / name
    if not program.exists():
        program = tools / (name + ('.bat' if name == 'apksigner' else '.exe'))
    if not program.is_file():
        raise ValueError('请核对 Android Build Tools')
    return _execute([str(program), *map(str, args)], debug=debug).decode('utf-8', 'replace')


ORIGINAL_PACKAGE = 'io.github.try2love.code_assistant'
OFFICIAL_PACKAGE = ORIGINAL_PACKAGE + '.preview'


def package_name(badging):
    match = re.match(r"package: name='([^']+)' ", badging)
    if not match or match[1] not in (ORIGINAL_PACKAGE, OFFICIAL_PACKAGE):
        raise ValueError('Android 包名不符')
    return match[1]


def identity(tools, apk):
    text = command(tools, 'apksigner', 'verify', '--print-certs', apk)
    values = re.findall(r'^Signer #\d+ certificate SHA-256 digest: ([a-fA-F0-9]{64})$', text.replace('\r',''), re.M)
    if len(values) != 1:
        raise ValueError('无法确认 Android 签名')
    return values[0].lower()


def enroll(config):
    for field in ('tools', 'keystore', 'password', 'reference'):
        if not Path(config[field]).is_absolute() or not Path(config[field]).exists():
            raise ValueError('请提供本机 Android 工具和签名文件绝对路径')
    if not re.fullmatch(r'[a-zA-Z0-9_.-]{1,100}', config['alias']):
        raise ValueError('无效的签名别名')
    tools = Path(config['tools'])
    reference = Path(config['reference'])
    package = package_name(command(tools, 'aapt', 'dump', 'badging', reference))
    return dict({key: config[key] for key in ('tools', 'keystore', 'password', 'reference', 'alias')},
                package=package, certificate=identity(tools, reference))


def sign(source, target, asset, config, authorized):
    tools = Path(config['tools'])
    text = command(tools, 'aapt', 'dump', 'badging', source)
    name = package_name(text)
    if name != asset['package'] or (not config.get('standardDebug') and name != config.get('package', ORIGINAL_PACKAGE)):
        raise ValueError('Android 安装包与授权来源不符')
    package = "package: name='%s' versionCode='%s' versionName='%s'" % (name, asset['build'], asset['version'])
    if not text.startswith(package) or 'application-debuggable' in text or not all(abi in text for abi in ("'arm64-v8a'", "'x86_64'")):
        raise ValueError('Android 正式构建身份不符')
    command(tools, 'zipalign', '-c', '-P', '16', '4', source)
    if not authorized():
        raise PermissionError()
    debug = config.get('standardDebug') is True
    if debug and (enroll_debug()['certificate'] != config['certificate'] or not authorized()):
        raise PermissionError('调试签名已变化')
    command(tools, 'apksigner', 'sign', '--ks', config['keystore'], '--ks-key-alias', config['alias'],
            '--ks-pass', 'stdin' if debug else 'file:' + config['password'],
            '--v4-signing-enabled', 'false', '--out', target, source, debug=debug)
    if identity(tools, target) != config['certificate'] or not authorized():
        target.unlink(missing_ok=True)
        raise ValueError('签名与设备授权不符')
