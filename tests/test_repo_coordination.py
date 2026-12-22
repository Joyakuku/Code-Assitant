"""Offline branch routing, assembly and redaction checks."""
from pathlib import Path
from unittest import TestCase, mock, skipIf
import json
import os
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/'scripts'))
import repo
import repo_privacy as privacy
import repo_sync as sync


class Coordination(TestCase):
    def test_environments(self):
        for system, target in [('Windows','windows'), ('Darwin','macos'), ('Linux','linux')]:
            with mock.patch.dict(os.environ,{},clear=True), mock.patch('platform.system',return_value=system), \
                    mock.patch('platform.release',return_value='test'):
                self.assertEqual(repo.host_system(),target)
                self.assertEqual(repo.lines(target),('main','gateway/'+target,'mobile'))
        with mock.patch('platform.system',return_value='Linux'), mock.patch.dict(os.environ,WSL_DISTRO_NAME='d'):
            self.assertEqual(repo.host_system(),'windows')

    def test_scoped_initialization(self):
        for host in repo.ga.HOSTS:
            config = '+refs/heads/*:refs/remotes/origin/*'
            with mock.patch.object(repo,'git',side_effect=lambda *a: config if a[0]=='config' else 'false') as git, \
                    mock.patch.object(repo,'worktrees',return_value={'main':Path.cwd()}), \
                    mock.patch.object(repo,'exists',return_value=True), \
                    mock.patch.object(repo,'reference',return_value='a'*40), \
                    mock.patch.object(repo,'read',return_value=json.dumps({'core':'a'*40})), \
                    mock.patch.object(sync,'report'), mock.patch('subprocess.run',return_value=mock.Mock(returncode=0)):
                with tempfile.TemporaryDirectory() as d:
                    repo.init(host,Path(d))
                calls = [c.args for c in git.call_args_list]
                fetch, = [c for c in calls if c[0]=='fetch']
                self.assertEqual(set(fetch[4:]),{f'+refs/heads/{b}:refs/remotes/origin/{b}' for b in repo.lines(host)})
                self.assertEqual([c[-1] for c in calls if c[:2]==('worktree','add')],['gateway/'+host,'mobile'])

    def test_issue_scope(self):
        self.assertFalse(repo.include_issue({'platform:windows','cross-platform'},'linux'))
        for labels in (set(),{'area:core','platform:windows'},{'platform:android'},{'platform:harmony'},
                       {'platform:linux','platform:macos'}):
            self.assertTrue(repo.include_issue(labels,'linux'))

    def test_private_examples(self):
        for value in ('/ho'+'me/'+'resident/data','example.'+'private.ts'+'.net',
                      '10.'+'42.8.9','ghp_'+'x'*26,'deviceId='+'a'*20,
                      'password="'+'a'*24+'"','person'+'@real.invalid-example.org'):
            self.assertTrue(list(privacy.findings('issue-draft',value.encode())))
        self.assertFalse(list(privacy.findings('issue-draft',b'user@example.com 192.0.2.1')))
        self.assertTrue(list(privacy.findings('.local/x',b'{}')))

    def test_shared_rules_keep_platform_text(self):
        first = sync.rules('local rules',b'public\n')
        self.assertEqual(sync.rules(first,b'public\n'),first)
        self.assertIn('local rules',sync.rules(first,b'changed\n'))
        self.assertRaises(ValueError,sync.rules,sync.START,b'')

    def test_refuse_cross_branch_edits(self):
        self.assertRaises(ValueError,repo.prepare,'linux','gateway/windows')
        with mock.patch.object(sync,'resolve',return_value='1'*40):
            for part in ('rules','core','mirror'):
                self.assertRaises(ValueError,sync.apply,'linux','gateway/windows','1'*40,part)
            with mock.patch.object(sync,'git',return_value='dirty'):
                self.assertRaises(ValueError,sync.apply,'linux','gateway/linux','1'*40,'core')

    def test_debug_overlay_add_delete_and_ignore_foreign(self):
        def assemble(host,source,dest):
            (dest/'bridge/platforms/linux').mkdir(parents=True)
            (dest/'bridge/platforms/linux/old.py').write_bytes(b'old')
        with tempfile.TemporaryDirectory() as td:
            root = Path(td).resolve()
            (root/'bridge/platforms/linux').mkdir(parents=True)
            (root/'bridge/platforms/linux/new.py').write_bytes(b'edit')
            (root/'gateway-version.json').write_bytes(b'{}')
            with mock.patch.object(repo,'ROOT',root), mock.patch.object(repo,'resolve'), \
                    mock.patch.object(repo,'git',return_value=''),mock.patch.object(repo.ga,'assemble',assemble), \
                    mock.patch.object(sync,'owned',return_value={'bridge/platforms/linux/old.py':None}), \
                    mock.patch.object(repo.ga,'git',return_value=b'bridge/platforms/linux/new.py\0bridge/platforms/windows/a.py\0'):
                dest = repo.prepare('linux','gateway/linux')
                self.assertEqual((dest/'bridge/platforms/linux/new.py').read_bytes(),b'edit')
                self.assertFalse((dest/'bridge/platforms/linux/old.py').exists())
                self.assertFalse((dest/'bridge/platforms/windows/a.py').exists())
                self.assertTrue((dest/'DEBUG-ONLY').exists())

    @skipIf(os.name == 'nt','POSIX socket length')
    def test_long_checkout_keeps_real_socket_limit(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(repo.ga,'_contract') as run:
            source = Path(d)/('长'*36)
            source.mkdir()
            (source/'run.py').write_bytes(b'fixture')
            def check(actual):
                self.assertNotEqual(actual,source)
                self.assertEqual((actual/'run.py').read_bytes(),b'fixture')
                self.assertLess(len(os.fsencode(actual.resolve())),70)
            run.side_effect = check
            repo.ga.contract(source)
            run.assert_called_once()

    def test_utf8_rules_with_crlf_checkout(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root/'.agents/governance').mkdir(parents=True)
            (root/sync.MANIFEST).write_text('{"mobileSkills":[],"gatewaySkills":[]}', encoding='ascii')
            body = '三条维护线\n'
            (root/'.agents/governance/coordination.md').write_bytes(body.replace('\n','\r\n').encode())
            rules = sync.rules('本机',body.encode())
            (root/'AGENTS.md').write_bytes(rules.replace('\n','\r\n').encode())
            with mock.patch.object(repo,'ROOT',root):
                repo.verify('windows','main')

    def test_manifest_scope(self):
        config = json.loads((repo.ROOT/sync.MANIFEST).read_bytes())
        self.assertEqual(len(config['labels']),12)
        self.assertIn('project-coordinator',config['gatewaySkills'])
        self.assertFalse(set(config['gatewaySkills']) & set(config['mobileSkills']))
        self.assertEqual(repo.ga.owner('bridge/platforms/windows/wsl.py'),'core')
        self.assertEqual(repo.ga.owner('bridge/platforms/linux/desktop.py'),'linux')
