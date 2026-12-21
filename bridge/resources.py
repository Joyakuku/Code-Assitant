"""Source and bundled data locations shared by entrypoints and SSH adapters.

PyInstaller keeps this module under <bundle>/bridge, preserving the same
package-relative layout as the source checkout. Callers supply trusted paths.
"""
from pathlib import Path
import sys

PACKAGE_ROOT = Path(__file__).resolve().parent


def project_root():
    """Repository root in source mode, resource root in a frozen runtime."""
    return PACKAGE_ROOT.parent


def source_text(relative_path):
    """Read an actual bridge source payload, not an import wrapper for SSH."""
    return (PACKAGE_ROOT / relative_path).read_text(encoding='utf-8')


def native_gateway_command(root):
    # Keep the installer/rollback interpreter in the startup record. The pipe
    # peer is always the frozen image, not an arbitrary Python process.
    if sys.platform != 'win32' or getattr(sys, 'frozen', False):
        return None
    executable = root / 'native' / 'codex-mobile-gateway.exe'
    if not executable.exists() and not executable.is_symlink():
        return None
    if not executable.is_file() or executable.resolve() != executable:
        raise ValueError('原生网关程序路径已变化')
    return [str(executable), '--gateway-run', sys.executable, '--']


def gateway_resources_ready(root):
    """Check the local deployment only. Never import or execute payloads for a status query."""
    import json
    from pathlib import PurePosixPath

    try:
        root = Path(root).resolve(strict=True)
        index = root / 'scripts/gateway-resources.json'
        if index.resolve(strict=True) != index or index.stat().st_size > 512 * 1024:
            return False
        entries = json.loads(index.read_text(encoding='utf-8'))
        if (not isinstance(entries, list) or not all(isinstance(name, str) for name in entries)
                or len(entries) != len(set(entries))
                or not {'desktop.py', 'bridge/features/sessions/store.py'}.issubset(entries)):
            return False
        for name in ['run.py', 'bridge/api/httpd.py', *entries]:
            parts = PurePosixPath(name).parts
            if (not parts or '..' in parts or parts[0] not in ('run.py', 'desktop.py', 'bridge', 'LICENSE', 'NOTICE')
                    or '\\' in name or ':' in name or '/'.join(parts) != name):
                return False
            file = root / name
            if file.resolve(strict=True) != file or not file.is_file() or not file.stat().st_size:
                return False
        return True
    except (OSError, RuntimeError, ValueError, RecursionError):
        return False
