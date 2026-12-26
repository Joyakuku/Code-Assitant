"""SSH stdio for an explicitly selected host in the desktop's SSH configuration."""

from bridge.features.network.retry import ConnectionUnavailable


def ssh_command(alias):
    if not isinstance(alias, str) or not alias or alias.startswith('-') or any(c.isspace() for c in alias):
        raise ConnectionUnavailable('SSH 别名无效')
    # Each adapter may replace the final argument with its own worker.
    return ['ssh', '-T', '-o', 'BatchMode=yes', '-o', 'ClearAllForwardings=yes',
            '-o', 'ConnectTimeout=8', '-o', 'StrictHostKeyChecking=yes',
            '-o', 'UpdateHostKeys=no', alias, 'exec "$SHELL" -lc "exec python3 -"']
