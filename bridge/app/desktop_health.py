"""Display-only, allowlisted explanations for the Windows control window."""
from dataclasses import dataclass
import time

NAMES = {'codex': 'Codex', 'deepseek': 'DSH', 'claude': 'Claude',
         'zcode': 'ZCode', 'antigravity': 'Antigravity'}
TITLES = dict(NAMES, codex='Codex 桌面端', deepseek='DeepSeek Harness', claude='Claude Code')
PREFIX = {'codex': 'CDX', 'deepseek': 'DSH', 'claude': 'CLD', 'zcode': 'ZCD', 'antigravity': 'AG'}
RUNTIME = {
    'unconfigured': '待登记', 'disabled': '未启用', 'active': '运行中', 'starting': '正在启动',
    'draining': '正在退出', 'exited': '已退出', 'empty': '未启动', 'orphan': '旧进程残留',
    'children': '仍有子进程', 'unknown': '回收待核实', 'unverified': '归属待核验', 'incomplete': '记录不完整',
}
RUNTIME_ISSUES = {
    'orphan': ('需要回收', '原桌面应用和适配器都已退出，旧运行时还在占用写入通道。确认没有未完成的任务后回收，再打开 Codex。'),
    'children': ('任务待核对', '原应用已退出，仍有附属进程。请等待任务结束，再检查连接。网关会保留原运行时。'),
    'incomplete': ('启动记录不完整', '旧记录缺少运行时身份。请检查原应用的退出情况，保留接入目录和启动日志。'),
    'unverified': ('无法核验归属', '应用、配置或进程信息不一致。请用原 Windows 用户检查安装和登记，保留接入文件。'),
    'unknown': ('回收待核实', '网关已请求回收，尚未核实退出。请稍后检查连接，网关不会重复结束进程。'),
}
SETUP = {
    'restart-required': ('待重载', '请先保存工作，在原客户端中重载接入插件，再检查状态。'),
    'recovery-required': ('需恢复', '接入组件需要恢复。请先在原客户端确认任务已完成，再检查插件。'),
    'unconfigured': ('待设置', '请在原客户端完成首次设置和登录，再检查状态。'),
    'needs-first-launch': ('待首次启动', '请先打开原客户端完成首次设置，再回到这里检查。'),
    'needs-initialization': ('待初始化', '客户端还没有建立接入通道，请先在原应用完成初始化。'),
    'needs-permission': ('缺少权限', '请在 Windows 和原客户端中核对本机访问权限，再检查状态。'),
    'needs-trust': ('待信任', '请先在原客户端确认工作区的信任状态。'),
    'needs-developer-mode': ('需开发者模式', '请核对原应用对本机接入的开发者模式要求。'),
    'needs-unlock': ('待解锁', '请回到当前用户的桌面解锁应用，再检查状态。'),
    'needs-desktop': ('等待桌面', '请在当前 Windows 用户会话打开原应用。'),
    'needs-screen-saver': ('桌面不可用', '请核对当前桌面和屏幕保护状态，再检查连接。'),
    'owner-conflict': ('归属冲突', '存在不同的接入来源。请确认使用了原账号和配置目录。'),
    'timeout': ('连接超时', '原应用未及时响应。请核对应用是否就绪，再检查状态。'),
    'failed': ('接入失败', '请检查原应用的安装和登录状态。网关不会自动重启应用。'),
    'needs-retry': ('连接待核对', '上次连接未完成。请先检查当前状态。'),
    'unsupported': ('暂不支持', '请核对该客户端的版本和接入方式。'),
    'history-only': ('仅历史记录', '可以查看已保存的对话，在线操作仍需原应用建立连接。'),
}


@dataclass(frozen=True)
class Card:
    key: str
    title: str
    label: str
    tone: str
    facts: tuple
    detail: str
    code: str = ''
    primary: str = ''
    disable: bool = False

    @property
    def name(self):
        return 'DSH Web' if self.title == 'DSH Web' else NAMES[self.key]


def flag(value, yes, no):
    return yes if value is True else no if value is False else '待核验'


def codex(status, runtime, row):
    state = runtime.get('state')
    state = state if type(state) is str and state in RUNTIME else ''
    entry = flag(status.registered, '已登记', '未登记')
    connection = status.desktop if status.desktop in ('已连接', '未连接', '正在连接', '未启用') else '待核验'
    facts = (('启动入口', entry), ('共享运行时', RUNTIME.get(state, '待核验')), ('桌面通道', connection))

    def card(label, detail, tone='neutral', code='', action='', disable=False):
        return Card('codex', TITLES['codex'], label, tone, facts, detail,
                    'CDX-' + code if code else '', action, disable and bool(row.get('target')))

    if not status.instance:
        return card('待核验', '连接到本机网关后，可以检查桌面接入。')
    if state in RUNTIME_ISSUES:
        label, note = RUNTIME_ISSUES[state]
        return card(label, note, 'warning', state.upper(),
                    'reclaim' if state == 'orphan' and runtime.get('confirmation') else '')
    if state == 'draining':
        return card('正在退出', '正在等待上一代桌面进程关闭。稍后会自动核对。', 'pending', 'DRAIN')
    if status.desktop == '未启用':
        return card('未启用', '桌面接入已关闭。启用后可在手机查看本机对话。', action=(
            'enable' if row.get('target') and row.get('enabled') is False else ''))
    if status.desktop == '需退出 Codex':
        return card('需退出 Codex', '原入口仍由另一版本占用。请在工作结束后退出 Codex，再检查连接。', 'warning', 'LIVE')
    if status.desktop == '等待迁移':
        facts = (('启动入口', '等待迁移'), facts[1], ('桌面通道', '暂不可用'))
        if state in ('active', 'starting'):
            return card('等待退出', '电脑上的会话可以继续。工作结束后正常退出 Codex，'
                        '等这里显示“等待启动”再打开，手机才能重新接入。', 'pending')
        return card('正在迁移', '网关会在原进程和任务结束后更新入口。等显示“等待启动”再打开 Codex。', 'pending')
    if status.can_register:
        if status.desktop == '已连接':
            return card('已连接', '本次已接入。登记启动入口后，下次打开 Codex 时会自动连接。',
                        'ok', action='register', disable=row.get('enabled') is True)
        repair = status.desktop == '需重新登记'
        return card('需重新登记' if repair else '等待登记',
                    '请先正常退出 Codex，登记完成后从开始菜单打开。' if repair else
                    '登记一次启动入口，以后从开始菜单打开 Codex 就能接入。', 'warning' if repair else 'neutral',
                    'REGISTER' if repair else '', 'register')
    if runtime.get('adapter') == 'failed':
        return card('接入更新待核验', '旧入口已保留。请检查原安装目录和登记状态，应用空闲时重新核验。', 'warning', 'UPDATE')
    pending = runtime.get('adapter') == 'pending'
    if status.desktop == '已连接':
        return card('已连接', '当前对话可继续使用。正常退出 Codex 后，网关会更新桌面接入。' if pending else
                    '桌面通道已就绪。下次打开 Codex 时会自动接入。' if status.registered else
                    '本次桌面通道已就绪。', 'ok', disable=row.get('enabled') is True)
    if pending:
        return card('等待更新', '旧入口仍然有效，网关将等待本机任务和应用退出后更新接入。', 'pending')
    if state == 'starting' or status.desktop == '正在连接':
        return card('正在连接', '桌面应用正在建立通道。请稍候，无需重复登记。', 'pending')
    if status.watch_seconds:
        return card('等待启动', '请从 Windows 开始菜单打开 Codex，网关会自动核对连接。', 'pending')
    if state == 'active':
        return card('通道待核验', '原运行时仍在运行。请检查连接，网关不会再开一个运行时。', 'warning', 'CHANNEL')
    if status.registered:
        return card('等待启动', '启动入口已登记。从开始菜单打开 Codex 即可。已打开时请点“检查连接”。',
                    disable=row.get('enabled') is True)
    return card('待核验', '暂时无法核实登记和桌面连接。请检查本机网关，再检查连接。', 'warning', 'STATUS')


def application(key, row, inventory, online):
    manual = key == 'deepseek' and (row.get('manual') is True or row.get('webProfile') is True)
    title = 'DSH Web' if key == 'deepseek' and row.get('webProfile') is True else TITLES[key]
    installed, enabled, connected = (row.get(k) for k in ('installed', 'enabled', 'connected'))
    target = bool(row.get('target'))
    fresh = inventory.get('state') == 'fresh'
    last = row.get('lastConnected')
    channel = (flag(connected, '已连接', '未连接') if fresh or type(last) is not bool else
               '上次已连接' if last else '上次未连接')
    native = ('本机安装', flag(installed, '已安装', '未发现'))
    if installed is True and fresh and type(row.get('running')) is bool:
        native = ('本机应用', '运行中' if row['running'] else '尚未启动')
    facts = (('接入方式', '手动绑定') if manual else native,
             ('手机访问', flag(enabled, '已启用', '未启用')), ('应用通道', channel))

    def card(label, note, tone='neutral', code='', action='', disable=True):
        return Card(key, title, label, tone, facts, note, PREFIX[key] + '-' + code if code else '',
                    action, disable and target and enabled is True)

    if not online:
        return card('待核验', '连接到本机网关后，可以查看应用状态。', disable=False)
    if inventory.get('state') == 'failed':
        return card('检查失败', '本次未能更新应用状态。请检查原应用，再点“检查应用”。', 'warning', 'CHECK')
    if enabled is False and (installed is True or manual):
        return card('未启用', '启用后，已获授权的移动端可以访问这项接入。', action='enable' if target else '')
    if installed is False and not manual:
        return card('未发现', '本机尚未发现应用。安装或更新应用后，点击“检查应用”重新核对。', code='MISSING')
    if not fresh:
        if inventory.get('state') == 'unavailable':
            return card('状态不可用', '请核对网关与托盘版本和本机权限，再检查应用。', 'warning',
                        'STATUS', disable=False)
        if inventory.get('state') == 'pending':
            return card('检查中', '正在等待本机应用状态，完成后会自动刷新。', 'pending')
        age = inventory.get('ageSeconds')
        if type(age) is int and age >= 0 and type(last) is bool:
            when = f'{age} 秒前' if age < 60 else f'{age // 60} 分钟前' if age < 3600 else '较早前'
            return card('上次已连接' if last else '上次未连接',
                        f'上次检查在{when}，点击“检查应用”获取最新结果。')
        return card('待核验', '暂无可核验的状态。点击“检查应用”获取本机应用信息。')
    setup = row.get('setupStatus')
    phase = row.get('connectionState')
    can_connect = (not manual and target and enabled is True and installed is True and
                   connected is False and phase not in ('starting', 'connecting', 'needs-initialization')
                   and key in ('deepseek', 'claude'))
    if phase == 'needs-initialization' and setup not in SETUP:
        setup = 'needs-initialization'
    if setup == 'session-access' and key == 'zcode':
        return card('会话可用', '可以继续已有的原生会话。其他功能取决于应用通道状态。')
    if setup in SETUP:
        label, note = SETUP[setup]
        retry = can_connect and setup in ('timeout', 'failed', 'needs-retry')
        if retry:
            note += ' 也可以重新连接，可能启动本机应用。'
        return card(label, note, 'warning', setup.upper(), 'connect' if retry else '')
    if phase in ('starting', 'connecting') or setup in ('starting', 'connecting'):
        return card('正在连接', '正在等待应用响应，请稍候。', 'pending')
    if connected is True and enabled is True and (manual or installed is True):
        return card('已连接', '接入插件已连接，重载和更新由原客户端管理。' if manual else
                    '应用通道已就绪，可以在移动端查看对话。', 'ok')
    if manual:
        return card('插件待核验', '请在原客户端确认插件已加载，再检查状态。网关不会重启手动绑定的应用。', 'warning', 'PLUGIN')
    if connected is False or phase in ('timeout', 'error', 'disconnected'):
        action = 'connect' if can_connect else ''
        note = ('可以在这里重新连接。连接时可能启动本机应用。' if action else '请打开原应用并核对登录状态，再检查连接。')
        return card('连接超时' if phase == 'timeout' else '未连接', note, 'warning',
                    'TIMEOUT' if phase == 'timeout' else 'OFFLINE', action)
    return card('待核验', '检查应用安装、登录和授权状态后重试。', 'neutral', 'STATUS')


def cards(status, overview):
    inventory = overview.get('inventory') or {}
    rows = {row['id']: row for row in inventory.get('rows', []) if type(row) is dict and
            type(row.get('id')) is str and row['id'] in NAMES}
    result = [codex(status, overview.get('runtime') or {}, rows.get('codex', {}))]
    for key in tuple(NAMES)[1:]:
        if key in rows or key in ('deepseek', 'claude'):
            result.append(application(key, rows.get(key, {}), inventory, bool(status.instance)))
    return result


def network_issue(status):
    if status.origin:
        return '', ''
    if not status.instance:
        if status.label == '正在检查网关':
            return '', '正在核验本机网关…'
        if status.label == '正在验收新版本':
            return 'GW-TRIAL', '新版正在核验，请等待切换完成。'
        if status.label == '未发现运行实例':
            return 'GW-OFFLINE', '本机网关未运行。请检查安装后启动网关。'
        return 'GW-STATUS', '暂时无法核验本机网关，请检查当前用户和运行实例。'
    if '443' in status.detail or 'Funnel' in status.detail:
        return 'NET-443', '端口 443 已有转发。请在 Tailscale 中核对，原有规则已保留。'
    if '登录' in status.detail or '安装' in status.detail:
        return 'NET-LOGIN', '请检查 Tailscale 是否已安装并登录，设备是否获准访问。'
    if '正在建立' in status.detail or '正在核验' in status.detail:
        return '', '正在建立私网连接，本机应用可以继续使用。'
    if '过期' in status.detail:
        return 'NET-STALE', '上次核验已过期，请重新核验后复制地址。'
    return 'NET-SERVE', '私网转发尚未核验。请检查 Tailscale 状态与 Serve 授权。'


class Journal:
    """One process lifetime. Only fixed application strings are accepted by callers."""
    def __init__(self):
        self.events = []
        self.last = {}

    def record(self, area, code, label, note, *, repeat=False):
        if not repeat and self.last.get(area) == (code, label):
            return
        self.last[area] = (code, label)
        stamp = time.strftime('%H:%M:%S')
        self.events.insert(0, (stamp, area, code, label, note))
        del self.events[30:]

    def entries(self, area=''):
        return tuple(row for row in self.events if not area or row[1] == area)

    def summary(self, area=''):
        return '\n\n'.join(f'{stamp}   {area}   {label}' + (f'  [{code}]' if code else '') +
                           (f'\n{note}' if note else '') for stamp, area, code, label, note in self.entries(area))
