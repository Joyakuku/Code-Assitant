"""Windows tray connection. Only local, fixed messages cross into the UI."""
import time

from bridge.app import portable_update
from bridge.app.lifecycle import request_pairing
from bridge.clients.deepseek import windows_permissions as permissions


def _failure(stage, error):
    message = str(error)
    if isinstance(error, portable_update.Deferred) or message in (
            '本机实例已变化，未执行操作', '网关已停止', '网关正在切换版本'):
        return '网关实例已变化，请检查网关后再连接 DSH。'
    if isinstance(error, TimeoutError) or message in ('扫码登录操作超时，请重试', 'Harness 连接超时，请检查桌面应用后重试接入'):
        return stage + '超时，请检查 DSH 和网关状态。'
    if isinstance(error, PermissionError):
        return stage + '时 Windows 拒绝访问，请检查网关与 DSH 是否使用同一用户和权限。'
    if message in (permissions.BUSY, permissions.DENIED, permissions.LOCKED,
                   permissions.EXTRA, permissions.CHANGED, permissions.UNVERIFIED,
                   'Windows 拒绝读取 DSH 安装记录或连接配置，请检查文件权限。',
                   '无法读取 DSH 接入插件 mobile-host.mjs，请退出 DSH 后点“连接 DSH”修复权限。',
                   '请在已绑定的第三方客户端中重新加载插件；网关不会重启它'):
        return message
    if message.startswith(('已有 Harness 接入无法验证', 'Harness 接入', 'Harness 来源登记',
                           'Harness 旧接入', 'DSH 接入身份', '本机服务记录')):
        return 'DSH 插件、接入配置或原登记不一致。请检查安装来源和数据目录。'
    if message.startswith('检测到残留 Harness'):
        return '检测到 DSH 后台进程。请保存任务并完全退出 DSH 后重试。'
    if message.startswith(('DeepSeek Harness 应用或数据目录不可用', '未找到 DeepSeek Harness')):
        return '找不到 DSH 程序或数据目录，请检查安装路径。'
    return stage + '失败，请查看网关启动日志。'


def _row(result):
    return next((r for r in result['clients'] if r.get('id') == 'deepseek'), {})


def connect(manager, root, instance, progress):
    """Run one connect, then only poll status while the desktop host initializes."""
    stage, prefix = '核验网关', ''
    try:
        _, record = portable_update.owner(manager, root, instance)

        def command(action, **fields):
            return request_pairing(manager.directory, {'action': 'desktop-sessions',
                                   'value': {'action': action, **fields}}, timeout=90, expected=record)

        stage = '扫描 DSH 安装'
        row = _row(command('scan'))
        if not row.get('installed'):
            return '未发现本机 DeepSeek Harness，请检查安装位置。'
        if not row.get('connected') or not row.get('enabled'):
            stage = '核验 DSH 插件权限'
            if command('repair-deepseek-permissions').get('repaired'):
                prefix = '已修复插件权限。'
            stage = '启动并接入 DSH'
            progress(prefix + '正在连接 DSH…')
            result = (command('connect-deepseek') if row.get('enabled') else
                      command('toggle-client', provider='deepseek', enabled=True))
            row = _row(result)
            stage = '等待 DSH 桌面连接'
            deadline = time.monotonic() + 120
            while not row.get('connected') and row.get('connectionState') in ('starting', 'connecting'):
                if time.monotonic() >= deadline:
                    return prefix + '等待 DSH 连接超时，请检查桌面应用是否已完成首次设置。'
                time.sleep(.5 if result.get('pending') else 1)
                status = command('clients')
                result = status
                if status.get('refreshError'):
                    return prefix + '读取 DSH 状态失败。请检查桌面应用后再次核验连接。'
                if not status.get('pending'):
                    row = _row(status)
        portable_update.owner(manager, root, instance)
        if row.get('enabled') and row.get('connected'):
            return prefix + 'DSH 已连接。'
        if row.get('setupStatus') == 'needs-first-launch':
            return prefix + '请完成 DSH 桌面应用的首次设置，然后再次点击“连接 DSH”。'
        if row.get('setupStatus') == 'restart-required':
            return prefix + 'DSH 需要重新加载插件。请保存任务并完全退出 DSH 后重试。'
        if row.get('connectionState') in ('error', 'timeout'):
            return prefix + _failure('连接 DSH', row.get('reason', ''))
        return prefix + ('DSH 已打开，插件尚未连接。请检查首次设置或重新打开 DSH。'
                         if row.get('running') else 'DSH 尚未启动，请检查安装位置并手动打开一次。')
    except Exception as exc:
        # Native exceptions may include paths, request bodies or credentials.
        return prefix + _failure(stage, exc)
