"""Opt-in, per-user registration for the current Windows tray executable."""
import subprocess


def login_start(executable, enabled=None):
    import winreg
    name = 'Code Assitant Gateway'
    path = r'Software\Microsoft\Windows\CurrentVersion\Run'
    command = subprocess.list2cmdline([executable, '--login'])
    access = winreg.KEY_QUERY_VALUE | (winreg.KEY_SET_VALUE if enabled is not None else 0)
    try:
        key = winreg.OpenKey(winreg.HKEY_CURRENT_USER, path, 0, access)
    except FileNotFoundError:
        if not enabled:
            return False
        key = winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, path, 0, access)
    with key:
        try:
            current, kind = winreg.QueryValueEx(key, name)
        except FileNotFoundError:
            if enabled:
                winreg.SetValueEx(key, name, 0, winreg.REG_SZ, command)
            return bool(enabled)
        if kind != winreg.REG_SZ or current != command:
            raise ValueError('已有其他入口使用此启动项。')
        if enabled is False:
            winreg.DeleteValue(key, name)
            return False
        return True
