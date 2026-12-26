#!/usr/bin/env python3
"""Local gateway manager. No installation or restart operation is exposed over HTTP."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import zipfile

from bridge.app.upgrade import Coordinator, validate_version
from bridge.features.auth.auth import session_file_lock
from bridge.features.releases import launcher, managed


def confirm(message, expected):
    print(message, expected)
    if not sys.stdin.isatty():
        raise ValueError('请在本机交互终端确认')
    if input('输入上方确认值，直接回车取消 > ').strip() != expected:
        raise ValueError('已取消，网关保持原状')


def prepare(directory):
    if os.name == 'nt':
        from bridge.platforms.windows.local_service import directory as private
        private(directory)
        private(directory / 'managed', create=True)
        return
    for path in (directory, directory / 'managed'):
        if path != directory:
            path.mkdir(mode=0o700, exist_ok=True)
        if path.resolve() != path or path.stat().st_uid != os.geteuid() or path.stat().st_mode & 0o022:
            raise ValueError('请使用当前用户拥有且其他用户不可写的配置目录')


def run(argv=None):
    parser = argparse.ArgumentParser(description='私网网关本机管理', allow_abbrev=False)
    parser.add_argument('--native', action='store_true', help='选择本机系统和架构的已签名独立发行')
    parser.add_argument('--config', type=Path, default=Path(__file__).resolve().parent / '.local/config.json')
    parser.add_argument('--service', help='迁移已运行的 Linux 用户服务，例如 bridge-private.service')
    parser.add_argument('--from-stopped', type=Path, help='已完整停止且没有升级命令的旧源码目录')
    parser.add_argument('action', choices=('tray', 'register-desktop', 'release-desktop', 'start', 'stop', 'restart', 'status', 'devices', 'wallet', 'check', 'download', 'preflight',
                                           'migrate', 'install', 'rollback', 'recover'))
    parser.add_argument('args', nargs=argparse.REMAINDER, help='设备或钱包授权子命令')
    args = parser.parse_args(argv)
    action = args.action
    if args.native and action not in ('check', 'download', 'install'):
        parser.error('--native 仅用于托管版检查、下载或安装')
    if sys.platform == 'win32' and action != 'status':
        from bridge.platforms.windows.creation_owner import ensure_user_owner
        ensure_user_owner()
    manager = Coordinator(args.config)
    directory = manager.directory
    if args.from_stopped and action not in ('preflight', 'migrate'):
        parser.error('--from-stopped 仅用于首次迁移和预检')
    if args.args and action not in ('devices', 'wallet') and not args.from_stopped:
        parser.error('请将 --config 和 --service 放在操作名之前')
    if action == 'tray':
        try:
            from bridge.app.tray import run as run_tray
        except ImportError as exc:
            raise ValueError('请在独立 Python 环境安装 PySide6-Essentials') from exc
        if sys.platform == 'win32':
            from bridge.app.windows_tray import WindowsTray
            return run_tray(manager, factory=WindowsTray)
        return run_tray(manager)
    if action not in ('status', 'register-desktop'):
        prepare(directory)
    if action in ('start', 'stop', 'restart'):
        from bridge.app.console import lifecycle
        lifecycle(manager, action, confirm, args.service)
        print('已完成', action)
        return 0
    if action == 'register-desktop':
        from bridge.app.console import register_desktop
        register_desktop(manager)
        print('已登记。下次从已登记入口打开 Codex 时自动接入，当前窗口不受影响。')
        return 0
    if action == 'release-desktop':
        from bridge.app.lifecycle import read_record, request_pairing
        record = read_record(manager.record) or {}
        if not record.get('accountsManagement') or manager.inspect()['instance'] != record.get('instanceId'):
            raise ValueError('请先核对已启动的本机网关与原配置目录')
        confirm('只解除本机 Codex 桌面接管。保留应用、任务和已保存账号', action)
        request_pairing(directory, {'action': 'accounts', 'value': {
            'action': 'releaseDesktopRuntime', 'confirmed': True}}, timeout=140, expected=record)
        print('已停用接管。请在任务安全结束后正常退出并重新打开桌面应用。')
        return 0
    if action == 'wallet':
        from bridge.app.wallet import command
        return command(manager, args.args, confirm)
    if action == 'devices':
        from bridge.features.releases.desktop import devices
        return devices(directory, args.args)
    if action in ('check', 'download', 'install', 'migrate'):
        from bridge.features.releases.desktop import gateway_release
        release = gateway_release(directory, download=action != 'check', native_host=args.native)
        if action in ('check', 'download'):
            print(release['tag'], release['size'], 'bytes', release['sha256'])
            if action == 'download':
                print(release['path'])
            return 0
    if action == 'status':
        state = manager.state()
        print('登记版本', (state.get('current') or {}).get('tag', '源码版'))
        print('上一版本', (state.get('previous') or {}).get('tag', '无'))
        if state.get('pending') or state.get('activation'):
            print('切换未完成，请核对后运行 recover')
        if manager.record.exists():
            info = manager.inspect()
            print('运行实例', info['instance'], info['root'], '等待核验' if info['trial'] else '就绪')
            from bridge.app.console import Status, desktop_status
            desktop, registered = desktop_status(manager, info)
            print('Codex', Status('', '', desktop=desktop, registered=registered).desktop_detail)
        else:
            print('无运行实例')
        return 0
    with session_file_lock(manager.file):
        state = manager.state()
        if action == 'recover':
            confirm('核对未完成的版本切换，恢复已验收版本', 'recover')
            manager.recover(state)
            print('已恢复已验收的网关')
            return 0
        if state.get('pending') or state.get('activation'):
            raise ValueError('存在未完成的切换，请运行 recover')
        if action == 'migrate' and state or action in ('install', 'rollback') and not state.get('current'):
            raise ValueError('源码版首次使用 migrate，已迁移的网关请使用 install 或 rollback')
        if action == 'rollback':
            version = state.get('previous')
            if not version:
                raise ValueError('没有已验收的上一版本')
            launcher.checked_root(manager.base, version)
        elif action != 'preflight':
            version = managed.stage(manager.base, release)
        if action != 'preflight':
            validate_version(state, version, rollback=action == 'rollback')
        if args.from_stopped:
            if state:
                raise ValueError('只允许迁移一次')
            import run as gateway
            runtime = gateway.runtime_parser()
            options = runtime.parse_args(args.args)
            if options.config != gateway.ROOT / '.local/config.json':
                parser.error('请在操作名之前指定唯一的 --config')
            origin = gateway.local_origin()
            if options.origin and options.origin != origin:
                raise ValueError('原网关私网来源不匹配')
            info = manager.stopped(args.from_stopped, args.service, gateway.launch_args(options), origin,
                                   options.port, getattr(options, 'serve_port', None))
            print('旧实例已停止，请确认原有任务和写入已完成核对')
        else:
            info = manager.preflight(state, args.service)
            print('未发现阻塞任务，切换前会再次核对')
        print('当前目录', info['root'], '配置', manager.config, '实例', info['instance'] or '已停止')
        if action == 'preflight':
            return 0
        print('目标包 SHA-256', version['sha256'])
        if sys.platform == 'win32':
            print('成功切换或回退后将恢复目标端口的前台 Serve 转发', info['servePort'])
        confirm('确认' + {'migrate': '迁移', 'install': '安装', 'rollback': '回退'}[action] +
                '并重启网关，目标版本', version['tag'])
        instance = manager.change(state, info, version, rollback=action == 'rollback')
        print('已验收', version['tag'], '实例', instance, '启动器', manager.boot)
        return 0


if __name__ == '__main__':
    # Redirected streams can default to a legacy Windows code page.
    sys.stdout.reconfigure(encoding='utf-8')
    sys.stderr.reconfigure(encoding='utf-8')
    os.umask(0o077)
    try:
        sys.exit(run())
    except (ValueError, OSError, RuntimeError, subprocess.SubprocessError, zipfile.BadZipFile,
            EOFError, KeyboardInterrupt) as error:
        print(str(error) or '操作已中断，请运行 status 核对实际结果', file=sys.stderr)
        sys.exit(1)
