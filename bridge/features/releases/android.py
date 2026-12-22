"""Sign only authenticated, aligned release APKs with the enrolled local identity."""
from pathlib import Path
import re
import subprocess


def command(tools, name, *args):
    program = tools / name
    if not program.exists():
        program = tools / (name + ('.bat' if name == 'apksigner' else '.exe'))
    if not program.is_file():
        raise ValueError('请核对 Android Build Tools')
    result = subprocess.run([str(program), *map(str, args)], stdin=subprocess.DEVNULL,
                            capture_output=True, timeout=120)
    if result.returncode:
        raise ValueError('Android 工具执行失败，请核对签名和 SDK')
    return result.stdout.decode('utf-8', 'replace')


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
    if "package: name='io.github.try2love.code_assistant'" not in command(tools, 'aapt', 'dump', 'badging', reference):
        raise ValueError('原 APK 身份不符')
    return dict({key: config[key] for key in ('tools', 'keystore', 'password', 'reference', 'alias')},
                certificate=identity(tools, reference))


def sign(source, target, asset, config, authorized):
    tools = Path(config['tools'])
    text = command(tools, 'aapt', 'dump', 'badging', source)
    package = "package: name='io.github.try2love.code_assistant' versionCode='%s' versionName='%s'" % (asset['build'], asset['version'])
    if not text.startswith(package) or 'application-debuggable' in text or not all(abi in text for abi in ("'arm64-v8a'", "'x86_64'")):
        raise ValueError('Android 正式构建身份不符')
    command(tools, 'zipalign', '-c', '-P', '16', '4', source)
    if not authorized():
        raise PermissionError()
    command(tools, 'apksigner', 'sign', '--ks', config['keystore'], '--ks-key-alias', config['alias'],
            '--ks-pass', 'file:' + config['password'], '--v4-signing-enabled', 'false', '--out', target, source)
    if identity(tools, target) != config['certificate'] or not authorized():
        target.unlink(missing_ok=True)
        raise ValueError('签名与设备授权不符')
