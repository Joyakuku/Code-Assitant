"""Interactive account-wallet enrollment. Only the opaque scope travels over local IPC."""
import getpass
import sys
import warnings

from bridge.app.lifecycle import read_record, request_pairing
from bridge.features.accounts import wallet
from bridge.features.auth.auth import session_file_lock


def command(manager, args, confirm):
    if len(args) != 2 or args[0] not in ('bind', 'status', 'unbind'):
        raise ValueError('用法为 wallet bind|status|unbind codex 或 codex:<接入编号>')
    action, entry = args
    path = wallet.path_for(manager.directory, entry)
    if action == 'unbind':
        confirm('解除此接入的 Wegoo 钱包授权', entry)
        with session_file_lock(manager.directory / 'wallets'):
            path.unlink(missing_ok=True)
        print('已解除本机绑定。若需令牌失效，请在 Wegoo 撤销。')
        return 0
    record = read_record(manager.record)
    if (not isinstance(record, dict) or not record.get('accountsManagement') or
            manager.inspect().get('instance') != record.get('instanceId')):
        raise ValueError('请检查本机网关版本和运行实例')

    def current():
        result = request_pairing(manager.directory, {'action': 'accounts', 'value': {
            'action': 'walletScope', 'entry': entry}}, timeout=20, expected=record)
        scope = result.get('scope') if isinstance(result, dict) else None
        if not isinstance(scope, str) or not wallet.DIGEST.fullmatch(scope):
            raise ValueError('请检查本机网关版本和接入')
        return scope

    identity = current()
    if action == 'status':
        print('已绑定当前账号' if wallet.load(path, identity) else '当前账号未绑定或绑定已变化')
        return 0
    if not sys.stdin.isatty():
        raise ValueError('请在本机交互终端授权')
    confirm('将此接入的当前账号关联到 Wegoo 钱包，已有绑定会被替换。请核对令牌与账号一致', entry)
    with warnings.catch_warnings():
        warnings.simplefilter('error', getpass.GetPassWarning)
        try:
            token = getpass.getpass('输入仅有 profile:read 的账户访问令牌（不回显）> ')
        except getpass.GetPassWarning:
            raise ValueError('无法关闭回显，请换用本机终端') from None
    with session_file_lock(manager.directory / 'wallets'):
        if current() != identity:
            raise ValueError('接入或账号已变化，未修改绑定')
        wallet.save(path, identity, token)
    print('已保存绑定，打开移动端设置时核验余额。')
    return 0
