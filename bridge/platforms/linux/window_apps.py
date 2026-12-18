"""Local system desktop metadata. Never parse a launch line as a command."""
import base64
import configparser
from functools import lru_cache
import os
from pathlib import Path
import re
import stat
import subprocess

# Deliberate trust boundary. Each new family needs a reviewed GUI binary
# and niri app IDs. In particular arbitrary system utilities are not GUI apps.
EXTRA = {
    'blender': ('Blender', '/usr/bin/blender', ('blender', 'org.blender.Blender')),
    'krita': ('Krita', '/usr/bin/krita', ('krita', 'org.kde.krita')),
    'inkscape': ('Inkscape', '/usr/bin/inkscape', ('org.inkscape.Inkscape', 'inkscape')),
    'kdenlive': ('Kdenlive', '/usr/bin/kdenlive', ('org.kde.kdenlive', 'kdenlive')),
    'calculator': ('计算器', '/usr/bin/gnome-calculator', ('org.gnome.Calculator',)),
    'loupe': ('图像查看器', '/usr/bin/loupe', ('org.gnome.Loupe',)),
    'papers': ('文档查看器', '/usr/bin/papers', ('org.gnome.Papers',)),
    'obs': ('OBS Studio', '/usr/bin/obs', ('com.obsproject.Studio', 'obs')),
}
ICONS = {'firefox':'firefox', 'mpv':'mpv', 'mousepad':'org.xfce.mousepad',
         'files':'org.gnome.Nautilus', 'clocks':'org.gnome.clocks', 'calendar':'org.gnome.Calendar'}
DESKTOP = Path('/usr/share/applications')
THEME = Path('/usr/share/icons/hicolor')


def system_file(path, root, maximum):
    actual = path.resolve(strict=True)
    if not actual.is_relative_to(root):
        raise ValueError('应用资源越界')
    for parent in (actual, *actual.parents):
        info = parent.stat()
        if info.st_uid or info.st_mode & 0o022:
            raise ValueError('应用来源无法核实')
    info = actual.stat()
    if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= maximum:
        raise ValueError('应用资源无效')
    return actual


def desktop(app):
    name, exe, ids = EXTRA[app]
    path = system_file(Path(exe), Path('/usr/bin'), 1024**3)
    if path != Path(exe):
        raise ValueError('应用程序路径变化')
    matches = []
    for key in ids:
        try:
            file = system_file(DESKTOP/(key+'.desktop'), DESKTOP, 262144)
        except FileNotFoundError:
            continue
        data = configparser.ConfigParser(interpolation=None, strict=True)
        data.optionxform = str
        try:
            data.read_string(file.read_text())
            entry = data['Desktop Entry']
        except (KeyError, configparser.Error) as exc:
            raise ValueError('桌面入口无效') from exc
        line = entry.get('Exec','').split()
        if (entry.get('Type') != 'Application' or entry.get('Terminal','false').lower() != 'false'
                or entry.get('Hidden','false').lower() != 'false' or not line
                or line[0] not in (exe, path.name) or line[1:] not in ([], ['%F'], ['%f'], ['%U'], ['%u'])):
            raise ValueError('桌面入口含未核验的参数')
        icon = entry.get('Icon','')
        if not re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9._-]{0,95}', icon):
            raise ValueError('图标来源无效')
        matches.append((key, icon))
    if len(matches) != 1:
        raise ValueError('桌面入口缺失或冲突')
    return matches[0]


@lru_cache(maxsize=48)
def _render(path, stamp):
    # No caller-supplied SVG, base URL, scripts or network loaders. Rasterize
    # trusted local theme files via stdin and return only a bounded PNG.
    data = path.read_bytes()
    if path.suffix == '.svg':
        if re.search(rb'<!DOCTYPE|<!ENTITY|<(?:\w+:)?(?:image|script|foreignObject)\b|@import|href\s*=\s*["\'](?!#)',data,re.I):
            return ''
        data = subprocess.run(['/usr/bin/rsvg-convert','-w','96','-h','96','-a'],input=data,
                              stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=1,check=True).stdout
    if (not data.startswith(b'\x89PNG\r\n\x1a\n') or len(data)>49152
            or any(not 1<=int.from_bytes(data[i:i+4],'big')<=256 for i in (16,20))):
        return ''
    return 'data:image/png;base64,'+base64.b64encode(data).decode('ascii')


def icon(app):
    try:
        key = ICONS[app] if app in ICONS else desktop(app)[1]
        for size in ('96x96','128x128','scalable','64x64','48x48','256x256'):
            suffix = '.svg' if size=='scalable' else '.png'
            try:
                path = system_file(THEME/size/'apps'/(key+suffix),THEME,1048576)
                result = _render(path,path.stat().st_ctime_ns)
                if result:
                    return result
            except (OSError,ValueError,subprocess.SubprocessError):
                continue
    except (OSError,ValueError,KeyError):
        pass
    return ''
