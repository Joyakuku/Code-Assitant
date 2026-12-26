"""Project Git on an isolated, unborn branch. No account or remote is needed."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from bridge.features.workspace.workspace import GitWorkspace, Workspace


class GitReliabilityTests(unittest.TestCase):
    def setUp(self):
        scratch = Path(__file__).resolve().parents[1] / '.tmp'
        scratch.mkdir(exist_ok=True)
        temp = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / '项目 root'
        self.root.mkdir()
        env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
        env.update(HOME=temp.name, USERPROFILE=temp.name, XDG_CONFIG_HOME=temp.name,
                   GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull)
        clean = patch.dict(os.environ, env, clear=True)
        clean.start()
        self.addCleanup(clean.stop)
        self.git('init', '-q', '-b', 'main')
        self.git('config', 'core.hooksPath', '.git/no-hooks')
        self.git('config', 'core.autocrlf', 'false')

    def git(self, *args):
        return subprocess.run(['git', *args], cwd=self.root, capture_output=True, check=True).stdout

    def owner(self, path=None):
        owner = GitWorkspace(Workspace(path or self.root))
        owner.environment.update(GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull)
        return owner

    def test_crlf_follows_the_repository_in_a_nested_scope_without_writing_objects(self):
        nested = self.root / '目录 [x]'
        nested.mkdir()
        target = nested / '中文 name.txt'
        for autocrlf, attributes in [('true', ''), ('false', '*.txt text eol=crlf\n')]:
            with self.subTest(autocrlf=autocrlf, attributes=attributes):
                self.git('config', 'core.autocrlf', autocrlf)
                (nested / '.gitattributes').write_bytes(attributes.encode())
                target.write_bytes(b'one\r\ntwo\r\nthree\r\n')
                self.git('add', '--', '.')
                target.write_bytes(b'one\r\nTWO\r\nthree\r\n')
                owner = self.owner(nested)
                state = owner.status()
                self.assertEqual(state['scope'], nested.name)
                self.assertEqual([row['path'] for row in state['entries'] if row['worktree'] == 'M'], [target.name])
                before = self.git('count-objects', '-v')
                delta = owner.diff(target.name, 'unstaged')['text']
                self.assertIn(' one\n-two\n+TWO\n three\n', delta)
                self.assertEqual(self.git('count-objects', '-v'), before)
                self.assertEqual(owner.status()['version'], state['version'])
                self.assertEqual(target.read_bytes(), b'one\r\nTWO\r\nthree\r\n')

    def test_explicitly_unconverted_line_endings_remain_visible(self):
        self.git('config', 'core.autocrlf', 'true')
        (self.root / '.gitattributes').write_bytes(b'*.txt -text\n')
        target = self.root / 'raw.txt'
        target.write_bytes(b'one\ntwo\n')
        self.git('add', '.')
        target.write_bytes(b'one\r\ntwo\r\n')
        delta = self.owner().diff(target.name, 'unstaged')
        self.assertFalse(delta['metadataOnly'])
        self.assertIn('-one\n-two\n+one\r\n+two\r\n', delta['text'])

    def test_two_workers_contend_on_the_same_byte_without_growing_the_lock(self):
        first, second = self.owner(), self.owner()
        first.repository_context()
        second.repository_context()
        with first.mutation_lock():
            with self.assertRaisesRegex(ValueError, '另一个 Git 操作'):
                with second.mutation_lock():
                    self.fail('concurrent write')
        lock = first.gitdir / 'codex-mobile-workbench.lock'
        size = lock.stat().st_size
        for _ in range(3):
            with second.mutation_lock():
                pass
        self.assertEqual(lock.stat().st_size, size)

    def test_staging_checks_one_locked_snapshot_and_one_receipt(self):
        owner = self.owner()
        target = self.root / 'new file.txt'
        target.write_bytes(b'one\n')
        before = owner.status()
        with patch.object(owner, 'status', wraps=owner.status) as inspect:
            result = owner.mutate('stage', before['version'], path=target.name)
            self.assertEqual(inspect.call_count, 2)
        self.assertEqual(result['outcome'], 'success')
        self.assertEqual(result['state']['counts']['staged'], 1)
        with self.assertRaisesRegex(ValueError, '已发生变化'):
            owner.mutate('unstage', before['version'], path=target.name)
        result = owner.mutate('unstage', result['state']['version'], path=target.name)
        self.assertEqual(result['state']['counts']['untracked'], 1)
        self.assertEqual(target.read_bytes(), b'one\n')

    def test_a_replaced_git_directory_cannot_borrow_another_repositories_lock(self):
        owner = self.owner()
        state = owner.status()

        def replaced():
            owner.gitdir = self.root / 'different'
            return state

        with patch.object(owner, 'require_repository', side_effect=replaced):
            with self.assertRaisesRegex(ValueError, '已发生变化'):
                owner.mutate('stage-all', state['version'])

    def test_a_write_with_failed_readback_is_unconfirmed_and_never_replayed(self):
        owner = self.owner()
        (self.root / 'file.txt').write_text('one')
        state = owner.status()
        for fault in [ValueError('读取超时'), OSError('file vanished'), {'available': False}]:
            with self.subTest(fault=fault):
                writes = []
                run = owner.run

                def invoke(args, **kwargs):
                    if kwargs.get('write'):
                        writes.append(args)
                        return 0, b'', False
                    return run(args, **kwargs)

                def status(**kwargs):
                    if not writes:
                        return state
                    if isinstance(fault, Exception):
                        raise fault
                    return fault

                with patch.object(owner, 'run', side_effect=invoke), patch.object(owner, 'status', side_effect=status):
                    with self.assertRaisesRegex(ValueError, '结果未确认'):
                        owner.mutate('stage-all', state['version'])
                self.assertEqual(writes, [['add', '-A', '--', '.']])

    def test_merge_conflicts_beyond_the_first_page_are_still_reported(self):
        owner = self.owner()
        state = owner.status()
        after = {**state, 'operation': 'merge', 'entries': [{'conflict': False}],
                 'counts': {'total': 2, 'conflict': 1}, 'nextOffset': 1}
        writes = []
        run = owner.run

        def invoke(args, **kwargs):
            if kwargs.get('write'):
                writes.append(args)
                return 1, b'', False
            return run(args, **kwargs)

        branches = {'branches': [{'name': 'other', 'id': '1' * 40}]}
        with patch.object(owner, 'run', side_effect=invoke), patch.object(owner, 'branches', return_value=branches), \
                patch.object(owner, 'status', side_effect=lambda **kw: after if writes else state):
            result = owner.mutate('merge', state['version'], branch='other', limit=1)
        self.assertEqual(result['outcome'], 'conflict')
        self.assertEqual(len(writes), 1)
