"""Dispatch terminal actions against the caller's already verified target."""
import uuid

from bridge.features.terminals.manager import directory_root


def dispatch(store, terminals, host, local, thread_id, owner, action, params, *, remote_alias=None, reader=None):
    uuid.UUID(thread_id)
    if remote_alias is not None or reader is not None:
        if not isinstance(remote_alias, str) or not remote_alias or not callable(reader):
            raise ValueError('远程终端目标不完整')
    elif not local and action in ('info', 'open', 'start'):
        raise ValueError('此接入暂不支持手机终端')
    directory = params.get('directory', 'project')
    if directory not in ('project', 'home') or ('directory' in params and action not in ('info', 'open')):
        raise ValueError('无效终端目录范围')

    # Existing terminals must remain addressable after a directory moves.
    # open_session invokes this callback only when starting a new process.
    def root():
        project = store.get(thread_id).get('cwd')
        return directory_root(project, directory, reader=reader)

    if action == 'info':
        from bridge.platforms.posix.terminal import default_shell
        return {'cwd': root(), 'host': host, 'mode': 'pty', 'directory': directory,
                'shell': default_shell() if local else None}
    identifier = params.get('id', '')
    if action == 'open':
        result = terminals.open_session(owner, thread_id, identifier, root, params.get('cols'),
                                        params.get('rows'), remote_alias)
        return {**result, 'host': host, 'mode': 'pty'}
    if action in ('input', 'resize', 'close', 'poll', 'complete'):
        session = terminals.session(owner, thread_id, identifier)
        if action == 'input':
            return session.write(params.get('inputId'), params.get('data'))
        if action == 'resize':
            return session.resize(params.get('cols'), params.get('rows'))
        if action == 'close':
            session.stop()
            return {'closed': True}
        if action == 'complete':
            from bridge.features.terminals.completion import complete_path
            return (session.complete(params.get('text'), params.get('selectionStart'))
                    if hasattr(session, 'complete') else complete_path(session, params.get('text'), params.get('selectionStart')))
        after = params.get('after', 0)
        if type(after) is not int or not 0 <= after <= 10**12:
            raise ValueError('无效输出游标')
        wait_ms = params.get('waitMs', 0)
        if type(wait_ms) is not int or not 0 <= wait_ms <= 1000:
            raise ValueError('无效等待时间')
        return {**session.read(after, wait_ms), 'host': host, 'mode': 'pty'}
    if action == 'start':
        project = store.get(thread_id).get('cwd')
        return terminals.start(owner, thread_id, identifier, project, params.get('command'), remote_alias)
    job = terminals.get(owner, thread_id, identifier)
    if action == 'stop':
        job.stop()
    elif action != 'read':
        raise ValueError('未知终端操作')
    after = params.get('after', 0)
    if not isinstance(after, int) or not 0 <= after <= 10**12:
        raise ValueError('无效输出游标')
    return job.read(after)
