"""Private child-process entry points. This module never starts a GUI."""
import sys
from pathlib import Path

if __name__ == '__main__':
    sys.dont_write_bytecode = True


def _runtime(role):
    if sys.platform == 'win32':
        from bridge.clients.codex import desktop_runtime_windows as host
        return host.ordinary_run if role == 'codex-desktop-launch' else host.run
    if role != 'codex-desktop-runtime':
        raise ValueError('此平台没有该启动角色')
    from bridge.clients.codex.desktop_runtime_host import run
    from bridge.clients.codex.desktop_host import serve  # also required after the first handshake
    return run


def _serve(directory, *, auto_serve=False):
    import run
    from bridge.app.desktop import Desktop
    from bridge.platforms.host import verify
    verify(run.ROOT)
    if sys.platform == 'win32':
        # Desktop otherwise creates the root with mkdir(0700) before run can
        # establish the protected, user-only DACL required by the gateway.
        run.prepare_windows_root(directory)
    controller = Desktop(directory)
    # The portable app can manage other clients before Codex has a profile.
    if not auto_serve:
        controller.check_startup(controller.preferences())
    parser = run.runtime_parser()
    args = parser.parse_args(controller.argv())
    args.auto_serve = auto_serve
    if args.port == getattr(args, 'serve_port', None):
        raise ValueError('私网转发端口与健康检查端口冲突')
    with run.inherited_listener() or run.nullcontext() as listener:
        return run.start_gateway(args, parser, listener)


def main(argv):
    frozen = getattr(sys, 'frozen', False)
    if frozen and argv[:1] == ['--gateway-run']:
        if len(argv) < 3 or not Path(argv[1]).is_absolute() or not Path(argv[1]).is_file() or argv[2] != '--':
            raise ValueError('缺少受管启动所需的解释器')
        import run
        run.BOOTSTRAP_PYTHON = argv[1]
        sys.argv = [str(run.ROOT / 'run.py'), *argv[3:]]
        return run.main()
    if frozen and argv == ['--check-native-gateway']:
        import run
        from bridge.features.releases.launcher import tree_digest
        from bridge.platforms import desktop, discovery
        desktop(sys.platform)
        discovery(sys.platform)
        from bridge.features.auth.tls import client_context
        from bridge.clients.claude import remote
        from bridge.clients.codex import linux_control
        from bridge.features.accounts import wsl_account_payload
        from bridge.features.workspace import visualize_payload
        from bridge.resources import project_root
        import json
        resources = json.loads((run.ROOT/'scripts/gateway-resources.json').read_bytes())
        for member in resources:
            path = Path(member)
            if path.is_absolute() or '..' in path.parts or (run.ROOT/path).read_bytes() != (project_root()/path).read_bytes():
                raise ValueError('冻结资源和源码不匹配')
        # Produce standalone remote programs but never run or connect to them.
        for code in (remote.worker_source(), linux_control.worker_source({}, inspect=True),
                     wsl_account_payload.worker_source(), visualize_payload.worker_source()):
            compile(code, '<isolated remote payload>', 'exec')
        from bridge.features.network.interfaces import _platform_module
        client_context()
        if _platform_module() is None:
            raise ValueError('缺少网关网络适配器')
        if sys.platform == 'win32':
            from bridge.platforms.windows.creation_owner import ensure_user_owner
            from bridge.platforms.windows.terminal import api
            ensure_user_owner()
            api(conpty=True)
        if (run.ROOT / 'gateway-host.json').exists():
            from bridge.platforms.host import verify
            verify(run.ROOT)
        if not (run.ROOT / 'run.py').is_file():
            raise ValueError('原生包缺少启动入口')
        print(tree_digest(run.ROOT))
        return 0
    if argv == ['--check-codex-runtime']:
        _runtime('codex-desktop-runtime')
        if sys.platform == 'win32':
            _runtime('codex-desktop-launch')
        print('codex-desktop-runtime v1')
        return 0
    if not argv:
        raise ValueError('缺少子进程角色')
    role, args = argv[0], argv[1:]
    if (role in ('codex-desktop-runtime', 'codex-desktop-launch') and len(args) >= 3 and
            args[0] == '--configuration' and Path(args[1]).is_absolute() and args[2] == '--'):
        return _runtime(role)(args[1], args[3:])
    if role == 'serve' and len(args) == 2 and args[0] == '--data-dir' and Path(args[1]).is_absolute():
        return _serve(Path(args[1]))
    if (frozen and sys.platform == 'win32' and role == 'serve-auto' and len(args) == 2
            and args[0] == '--data-dir' and Path(args[1]).is_absolute()):
        return _serve(Path(args[1]), auto_serve=True)
    if (role == 'zcode-pipe-host' and len(args) == 4 and args[::2] == ['--data-dir', '--application']
            and all(Path(p).is_absolute() for p in args[1::2])):
        if sys.platform == 'darwin':
            from bridge.clients.zcode.pipe_host import serve
        else:
            from bridge.clients.zcode.local_pipe_host import serve
        return serve(*args[1::2])
    if (frozen and role == 'antigravity-hook' and len(args) == 3 and args[1] == '--state-dir'
            and Path(args[2]).is_absolute() and args[0] in (
                'session_start', 'pre_tool_use', 'post_tool_use', 'pre_invocation', 'post_invocation', 'stop')):
        from bridge.clients.antigravity.hook_client import main as handle_hook
        return handle_hook(args)
    if role == '--terminal-child' and len(args) == 1 and Path(args[0]).is_absolute():
        if sys.platform == 'win32':
            from bridge.platforms.windows.terminal import child_main
        else:
            from bridge.platforms.posix.terminal import child_main
        return child_main(args[0])
    if (frozen and sys.platform == 'win32' and role not in
            ('serve', 'serve-auto', 'zcode-pipe-host', '--terminal-child', 'codex-desktop-runtime', 'codex-desktop-launch')):
        from bridge.clients.codex.desktop_runtime_windows import inherited_cli
        result = inherited_cli(argv)
        if result is not None:
            return result
    raise ValueError('未知的子进程角色或参数')


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv[1:]))
    except ValueError as error:
        if (sys.platform == 'win32' and len(sys.argv) > 1 and sys.argv[1] in ('codex-desktop-launch', 'codex-desktop-runtime')
                and hasattr(sys.stderr, 'reconfigure')):
            # The Desktop diagnostic pipe decodes UTF-8 even on a legacy code page.
            sys.stderr.reconfigure(encoding='utf-8')
        print(str(error), file=sys.stderr)
        sys.exit(2)
