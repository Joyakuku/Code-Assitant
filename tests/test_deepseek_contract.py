"""Load each exported bundle in an isolated Harness and exercise the Python adapter."""
import json
import shutil
import subprocess
import tarfile
import tempfile
import unittest
import uuid
import zipfile
from pathlib import Path
from unittest.mock import patch

from bridge.clients.manager import DesktopSessions
from bridge.clients.deepseek.manual import export_package, ManualDeepSeek
from bridge.clients.deepseek import contract
from bridge.clients.errors import BridgeUnavailable, ResumePreflightBlocked

ROOT = Path(__file__).resolve().parents[1]

HOST = r"""
import {mkdir, appendFile} from 'node:fs/promises';
import {join} from 'node:path';
import {apply} from './index.mjs';

const home = process.cwd();
const name = process.argv[1];
const dir = join(home, 'profiles', name);
await mkdir(dir, {recursive: true});
const item = {sessionId: 'fixture', cwd: home, running: false, updatedAt: 1,
  projections: {asOfSeq: 4, values: {title: 'Sample', modelSelection: {
    next: {provider: 'deepseek-account', model: 'chat'}
  }}}};
const disposers = [];
const records = [
  {event: {seq: 1, type: 'turn/start', data: {turn: 0}, time: 1}},
  {event: {seq: 2, type: 'user/message', data: {content: 'hello'}}},
  {event: {seq: 3, type: 'assistant/message', data: {content: 'world'}}},
  {event: {seq: 4, type: 'turn/end', data: {turn: 0, reason: {kind: 'completed'}}, time: 2}}
];
await apply({
  profileContext: {home, dir, name},
  sessionController: {
    list: async () => ({items: [item]}),
    events: async () => ({records, hasMore: false}),
    projections: async () => ({asOfSeq: 4}),
    state: async () => ({running: false, active: true, cursor: 4}),
    modelCatalog: async () => ({groups: [{id: 'deepseek-account', models: [{id: 'chat'}]}]}),
    prompt: async req => {
      await appendFile(join(home, 'calls'), req.requestId + '\n');
      if (req.content[0].text === 'uncertain') throw Error('after dispatch');
      return {accepted: true};
    }
  },
  agents: new Map([['fixture', {id: 'fixture'}]]),
  workspaceRegistry: {list: () => []},
  permissionPresets: {catalog: () => ({options: [], defaultPreset: 'default'})},
  sessionSkillCatalog: {},
  get: key => key === 'deepseekAccount' ? {getState: () => ({status: 'credential-stored'})} : undefined,
  on() {}, effect(setup) {disposers.push(setup());}
});
console.log('ready');
process.stdin.once('data', async () => {
  for (const dispose of disposers.reverse()) await dispose();
  process.exit(0);
});
"""


@unittest.skipUnless(shutil.which('node'), 'Node is required for the plugin bundle smoke test')
class ExportedContractTests(unittest.TestCase):
    def test_real_export_and_gateway(self):
        (ROOT/'.tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT/'.tmp') as directory:
            root = Path(directory).resolve()
            exports = export_package(str(root))
            with zipfile.ZipFile(exports['path']) as archive:
                archive.extractall(root)
            with tarfile.open(exports['tarPath']) as archive:
                archive.extractall(root, filter='data')
            for name, profile in [('dsh-codex-mobile-bridge', 'desktop'), ('package', 'web')]:
                with self.subTest(profile=profile):
                    self.exercise(root/name, profile)

    def exercise(self, directory, profile):
        process = subprocess.Popen(['node', '--input-type=module', '-e', HOST, profile],
                                   cwd=directory, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, text=True)
        try:
            self.assertEqual(process.stdout.readline().strip(), 'ready')
            path = directory/'profiles'/profile/'codex-mobile-bridge'/'binding.json'
            manager = DesktopSessions(directory/'gateway', gateway_running=True)
            try:
                manager.config['enabled'] = {'deepseek': False, 'claude': False, 'codex': False}
                manager.control({'action': 'bind-deepseek-plugin', 'file': str(path)})
                manager.config['enabled']['deepseek'] = True
                adapter = manager.adapters['deepseek']
                self.assertTrue(adapter.v2)
                self.assertEqual(adapter.optimistic_lock, profile == 'web')
                self.assertEqual(adapter.call('list')['sessions'][0]['id'], 'fixture')
                original = Path.read_bytes

                def read_bytes(file):
                    if file.name in ('.credentials.yaml', 'settings.yaml', 'cordis.patch.yml'):
                        self.fail('private DSH configuration read in gateway')
                    return original(file)

                with patch.object(Path, 'read_bytes', read_bytes), \
                        patch('bridge.clients.deepseek.adapter.messages', side_effect=AssertionError):
                    with patch.object(adapter, '_handshake', wraps=adapter._handshake) as handshake:
                        page = manager.call('deepseek', 'detail', 'fixture')
                        self.assertEqual(handshake.call_count, 1)
                    self.assertEqual(page['modelCatalogIdentity'], manager._model_identity('deepseek', 'fixture'))
                    self.assertTrue(page['modelCatalogIdentity'])
                    self.assertTrue(page['capabilities']['send'])
                    self.assertEqual([m['text'] for m in page['messages']], ['hello', 'world'])
                    self.assertEqual(page['messages'][-1]['forkMessageId'], '4')
                    self.assertEqual(page['turns'][0]['status'], 'completed')
                    self.assertTrue(set(page).isdisjoint({'ownerRevision', 'catalogRevision', 'instanceId',
                                                          'generation', 'records', 'contractVersion'}))
                    account = page['draftAccountIdentity']
                    self.assertRegex(account, r'^[0-9a-f]{64}$')
                    if profile == 'web':
                        with self.assertRaises(ResumePreflightBlocked):
                            adapter.call('send', 'fixture', {'text': 'missing lock'})
                    text, expected = ('uncertain', 'unknown') if profile == 'web' else ('hello', 'accepted')
                    rid = str(uuid.uuid4())
                    body = {'text': text, 'id': rid, 'mode': 'send'}
                    reply = manager.offline_delivery('deepseek', 'fixture', rid, account, body)
                    self.assertEqual(reply['status'], expected, reply)
                    again = manager.offline_delivery('deepseek', 'fixture', rid, account, body)
                    self.assertEqual(again['status'], expected)
                    self.assertEqual((directory/'calls').read_text().splitlines().count(rid), 1)
                # Reopening the same plugin keeps account and instance identity.
                self.assertEqual(ManualDeepSeek(path).call('detail', 'fixture')['draftAccountIdentity'], account)
                (directory/'settings.yaml').write_text('channel: changed')
                self.assertNotEqual(manager.call('deepseek', 'detail', 'fixture')['draftAccountIdentity'], account)
                with self.assertRaises(ResumePreflightBlocked):
                    adapter.call('send', 'fixture', {'text': 'stale'}, expected_account=account)
                binding = json.loads(path.read_text())
                binding['plugin']['contractVersion'] = 3
                path.write_text(json.dumps(binding))
                with self.assertRaises(ValueError):
                    ManualDeepSeek(path)
            finally:
                manager.close()
        finally:
            stdout, stderr = process.communicate('stop\n', timeout=10)
            self.assertEqual(process.returncode, 0, stderr[-800:])


class WireTests(unittest.TestCase):
    def test_projected_form_matches_original_before_sketch_grant(self):
        item = {'id': 'q', 'question': 'Question', 'detail': 'Detail'}
        request = {'id': 'r', 'needsInput': True, 'input': {'questions': [item]}, 'sketchCreated': 1}
        form = {'id': 'r', 'method': 'tool/requestUserInput', 'supported': True,
                'params': {'questions': [{**item, 'question': 'Question\nDetail'}]}}
        state = {'live': True, 'idle': False, 'sketchV1': True, 'version': 'a' * 24,
                 'forms': [form], 'versions': [{'id': 'r', 'version': 'b' * 24, 'decisions': ['accept', 'decline']}]}
        session = {'requests': [request], 'web': state}
        with patch.object(contract.sketch, 'grant', return_value={}) as grant:
            contract._check_web(session)
            for invalid in ['bad input', {'questions': [{**item, 'question': 'Changed'}]}]:
                request['input'] = invalid
                with self.assertRaises(BridgeUnavailable):
                    contract._check_web(session)
            grant.assert_called_once()

    def test_wrong_scope_and_raw_events(self):
        envelope = {'contractVersion': 2, 'generation': 'new', 'instanceId': 'a'}
        for change in [{'generation': 'old'}, {'sid': 'other'}, {'records': []},
                       {'contractVersion': True}, {'instanceId': 'b'}]:
            with self.assertRaises(BridgeUnavailable):
                contract.check_envelope({**envelope, 'sid': 's', **change}, envelope, 's', 'detail')

    def test_capabilities_and_mutation_receipts_fail_closed(self):
        caps = contract.capabilities({'attachments': True, 'steer': True}, {'attachments': True})
        self.assertFalse(caps['send'])
        self.assertFalse(caps['steer'])
        with self.assertRaises(BridgeUnavailable):
            contract.capabilities({'send': 'yes'})
        for action in ('create', 'send', 'fork', 'respond'):
            with self.assertRaises(BridgeUnavailable):
                contract.result(action, {'status': 'ready'}, 'fixture', {}, caps)
