"""Private listener and real timeline projection, with no live desktop writes."""
import json
from contextlib import ExitStack
import unittest
from unittest.mock import Mock, patch

import private_workspace_http
import test_bridge
from bridge.app.service import LiveSession


def enter_context(case, context):
    # TestCase.enterContext became available in Python 3.11.
    stack = ExitStack()
    case.addCleanup(stack.close)
    return stack.enter_context(context)


class TurnControl(unittest.TestCase):
    setUp = test_bridge.IntegrationTests.setUp
    tearDown = test_bridge.IntegrationTests.tearDown

    def running(self):
        session = LiveSession(test_bridge.THREAD)
        session.connected, session.owner = True, 'original'
        session.state = {'id': session.id, 'cwd': '/example', 'modelProvider': 'fixture',
                         'threadRuntimeStatus': {'type': 'active'}, 'requests': [],
                         'turns': [{'turnId': 'turn-one', 'status': 'inProgress',
                                    'items': [{'id': 'q', 'type': 'userMessage',
                                               'content': [{'type': 'text', 'text': 'hello'}]}]}]}
        self.bridge.live[session.id] = session
        enter_context(self, patch.object(self.bridge, 'session', return_value=session))
        enter_context(self, patch.object(self.bridge, '_draft_account_identity', return_value='c' * 64))
        enter_context(self, patch.object(self.bridge, 'activate', side_effect=AssertionError('no activation')))
        self.rpc = enter_context(self, patch.object(self.bridge, '_call'))
        recent = self.bridge.timeline_read(session.id, 'sync', sync_mode='recent')
        meta = recent['meta']
        self.assertTrue(meta['connected'])
        self.assertTrue(meta['access']['canInterrupt'])
        self.assertEqual(meta['liveActivity']['turnId'], 'turn-one')
        self.assertEqual(meta['draftAccountIdentity'], 'c' * 64)
        self.assertNotIn('original', meta['stopVersion'])
        self.args = [session.id, 'turn-one', meta['stopVersion'], meta['draftAccountIdentity']]
        return session

    def test_live_session_reuses_exact_owner_and_rejects_second_gesture(self):
        session = self.running()
        self.assertEqual(self.bridge.interrupt_turn(*self.args), {'status': 'requested', 'turnId': 'turn-one'})
        with self.assertRaises(ValueError):
            self.bridge.interrupt_turn(*self.args)
        self.rpc.assert_called_once_with(session, 'thread-follower-interrupt-turn',
                                        {'mode': 'user-stop', 'expectedTurnId': 'turn-one'},
                                        expected_owner=('original', 'desktop', 0))

    def test_changed_targets_fenced_before_stop(self):
        session = self.running()
        for field, changed in [('owner', 'new'), ('connected', False), ('runtime', 'cli'),
                               ('connection_epoch', 1), ('attached_parent', 'parent'), ('activating', True)]:
            with self.subTest(field=field), patch.object(session, field, changed), self.assertRaises(ValueError):
                self.bridge.interrupt_turn(*self.args)
        for index, changed in enumerate(['unknown', 'turn-two', '0' * 24, 'd' * 64]):
            args = self.args.copy()
            args[index] = changed
            with self.subTest(index=index), self.assertRaises(ValueError):
                self.bridge.interrupt_turn(*args)
        def switch(_view):
            session.state['turns'][0]['turnId'] = 'turn-two'
            return self.args[-1]
        self.bridge._draft_account_identity.side_effect = switch
        with self.assertRaises(ValueError):
            self.bridge.interrupt_turn(*self.args)
        self.rpc.assert_not_called()

    def test_lost_reply_does_not_replay(self):
        self.running()
        self.rpc.side_effect = TimeoutError
        with self.assertRaises(TimeoutError):
            self.bridge.interrupt_turn(*self.args)
        with self.assertRaises(ValueError):
            self.bridge.interrupt_turn(*self.args)
        self.rpc.assert_called_once()


class PrivateStop(private_workspace_http.WorkspaceEndpoint):
    def test_requires_private_session_csrf_and_exact_body(self):
        headers = self.login()
        path = '/api/sessions/' + test_bridge.THREAD + '/interrupt-turn?host=local'
        action = self.server.bridge.interrupt_turn = Mock(return_value={'status': 'requested'})
        body = {'account': 'a' * 64, 'turnId': 'turn-one', 'version': 'e' * 24}
        self.assertEqual(self.request('POST', path, body, {'Cookie': headers['Cookie']})[0], 403)
        for invalid in [{}, dict(body, version=''), dict(body, account=None), dict(body, extra=1)]:
            self.assertEqual(self.request('POST', path, invalid, headers)[0], 400)
        action.assert_not_called()
        self.assertEqual(self.request('POST', path, body, headers)[0], 200)
        action.assert_called_once_with(test_bridge.THREAD, body['turnId'], body['version'], body['account'])


class NativeApproval(unittest.TestCase):
    setUp = TurnControl.setUp
    tearDown = TurnControl.tearDown
    running = TurnControl.running

    def page(self):
        return self.bridge.timeline_read(test_bridge.THREAD, 'sync', sync_mode='recent')['meta']

    def issue(self, method='item/commandExecution/requestApproval', **params):
        self.session = self.running()
        self.request = {'id': 9, 'method': method, 'params': params or {'command': 'example'}}
        with self.session.condition:
            self.session.state['requests'] = [self.request]
            self.session.changed()
        meta = self.page()
        self.version = meta['approvalVersions'][0]['version']
        self.args = [self.session.id, '9', self.version, meta['draftAccountIdentity']]
        return meta

    def test_permissions_are_taken_from_the_original_request_and_only_for_one_turn(self):
        permissions = {'fileSystem': {'read': ['/example']}}
        self.issue('item/permissions/requestApproval', permissions=permissions)
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'decision': 'accept', 'scope': 'session'})
        self.rpc.assert_not_called()
        self.bridge.reply_request(*self.args, {'decision': 'accept'})
        self.rpc.assert_called_once_with(self.session, 'thread-follower-permissions-request-approval-response',
                                        {'requestId': 9, 'response': {'permissions': permissions, 'scope': 'turn'}},
                                        expected_owner=('original', 'desktop', 0))
        self.assertNotIn('approvalVersions', self.page())

    def test_response_lost_is_never_repeated(self):
        self.issue(availableDecisions=['decline'], command='example')
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'decision': 'accept'})
        self.rpc.side_effect = TimeoutError()
        with self.assertRaises(TimeoutError):
            self.bridge.reply_request(*self.args, {'decision': 'decline'})
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'decision': 'decline'})
        self.rpc.assert_called_once()

    def test_approval_change_or_removal_while_confirming(self):
        self.issue()
        for field, new in [('owner', 'different'), ('runtime', 'cli'), ('connected', False),
                           ('connection_epoch', 12), ('attached_parent', 'other')]:
            with patch.object(self.session, field, new), self.assertRaises(ValueError):
                self.bridge.reply_request(*self.args, {'decision': 'accept'})
        with patch.dict(self.request['params'], command='new'), self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'decision': 'accept'})
        def handled(view):
            self.session.state['requests'] = []
            return self.args[-1]
        self.bridge._draft_account_identity.side_effect = handled
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'decision': 'accept'})
        self.rpc.assert_not_called()

    def test_questions_and_multiple_answers(self):
        self.issue('item/tool/requestUserInput', questions=[{'id': 'q', 'question': 'Choose', 'multiSelect': True}])
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'answers': {'other': ['A']}})
        self.bridge.reply_request(*self.args, {'answers': {'q': ['A', 'B']}})
        self.assertEqual(self.rpc.call_args.args[2]['response'], {'answers': {'q': {'answers': ['A', 'B']}}})

    def test_file_version_tracks_the_linked_diff_and_legacy_controller_shares_claim(self):
        self.issue('item/fileChange/requestApproval', itemId='patch')
        changes = [{'path': 'a.txt', 'diff': '-one\n+two'}]
        with self.session.condition:
            self.session.state['turns'][0]['items'].append({'type': 'fileChange', 'id': 'patch', 'changes': changes})
            self.session.changed()
        page = self.page()
        self.assertEqual(page['requests'][0]['params']['changes'], changes)
        self.args[2] = page['approvalVersions'][0]['version']
        with self.session.condition:
            changes[0]['diff'] = '-one\n+three'
            self.session.changed()
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'decision': 'accept'})
        self.rpc.assert_not_called()
        self.args[2] = self.page()['approvalVersions'][0]['version']
        with patch.object(self.bridge, '_target', return_value=self.session):
            self.bridge.respond(self.session.id, 9, {'decision': 'decline'})
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'decision': 'decline'})
        self.rpc.assert_called_once()

    def test_single_choice_rejects_custom_or_multiple_answers(self):
        self.issue('item/tool/requestUserInput', questions=[{'id': 'q', 'question': 'Choose', 'allowCustom': False,
                           'options': [{'label': 'A'}, {'label': 'B'}]}])
        for values in [['A', 'B'], ['other'], [''], [' ']]:
            with self.assertRaises(ValueError):
                self.bridge.reply_request(*self.args, {'answers': {'q': values}})
        self.rpc.assert_not_called()

    def test_identity_verification_and_ambiguous_ids_never_get_controls(self):
        self.issue()
        for requests in [[{**self.request, 'params': {'openai/userVerification': 'private'}}],
                         [self.request, {**self.request, 'id': '9'}], []]:
            with self.session.condition:
                self.session.state['requests'] = requests
                self.session.changed()
            self.assertNotIn('approvalVersions', self.page())
            with self.assertRaises(ValueError):
                self.bridge.reply_request(*self.args, {'decision': 'accept'})
        self.rpc.assert_not_called()


    def test_partial_or_private_questions_do_not_issue_a_version(self):
        self.issue()
        for invalid in [{'isSecret': True}, {'canSkip': True}, {'readOnly': True}, {'id': '__proto__'},
                        {'allowCustom': False}, {'options': [{'label': 'A'}, {'label': 'A'}]}]:
            with self.session.condition:
                self.request.update(method='item/tool/requestUserInput', params={'questions': [
                    {'id': 'safe', 'question': 'Something'}, {'id': 'q', 'question': 'More', **invalid}]})
                self.session.changed()
            self.assertNotIn('approvalVersions', self.page())

    def test_removed_request_releases_claim_but_not_old_version(self):
        self.issue()
        self.bridge.reply_request(*self.args, {'decision': 'decline'})
        with self.session.condition:
            self.session.state['requests'] = []
            self.session.changed()
            self.session.state['requests'] = [self.request]
            self.session.changed()
        self.assertEqual(self.session.response_attempts, {})
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'decision': 'accept'})
        self.args[2] = self.page()['approvalVersions'][0]['version']
        self.bridge.reply_request(*self.args, {'decision': 'decline'})
        self.assertEqual(self.rpc.call_count, 2)


class NativeFollowUp(unittest.TestCase):
    setUp = TurnControl.setUp
    tearDown = TurnControl.tearDown
    running = TurnControl.running
    page = NativeApproval.page

    def prepare(self, kind='plan', active=False):
        self.session = self.running()
        self.session.question_skips = self.bridge.question_skips
        state = self.session.state
        enter_context(self, patch.object(self.bridge, '_target', side_effect=AssertionError('no owner resolution')))
        with self.session.condition:
            state['latestModel'] = 'fixture-model'
            state['latestReasoningEffort'] = 'high'
            if not active:
                state['threadRuntimeStatus']['type'] = 'idle'
                state['turns'][-1]['status'] = 'completed'
            if kind == 'plan':
                state['requests'] = [{'id': 'p', 'method': 'item/plan/requestImplementation',
                                      'params': {'turnId': 'turn-one', 'planContent': '# Plan\n\n**原文**'}}]
            else:
                state['turns'][-1]['items'].append({'id': 'questions', 'type': 'agentMessage', 'text': 'Check',
                    'questions': [{'title': 'A?', 'options': ['Yes', 'No']}, {'title': 'B?'}]})
            self.session.changed()
        return self.current()

    def current(self):
        meta = self.page()
        request, proof = meta['requests'][0], meta['approvalVersions'][0]
        self.args = [self.session.id, request['id'], proof['version'], meta['draftAccountIdentity']]
        return request['params']

    def completed_proposal(self):
        self.prepare()
        with self.session.condition:
            state = self.session.state
            state['requests'] = []
            state['latestCollaborationMode'] = {'mode': 'plan'}
            state['turns'][-1]['items'] = [{'id': 'proposal', 'type': 'plan', 'text': '## 方案\n\n测试原文'}]
            self.session.changed()
        return state

    def test_terminal_plan_without_desktop_prompt_uses_verified_reply_once(self):
        state = self.completed_proposal()
        self.assertEqual(self.current()['planContent'], '## 方案\n\n测试原文')
        self.assertFalse(state['requests'])
        self.rpc.assert_not_called()
        self.assertEqual(self.bridge.reply_request(*self.args, {'action': 'implement'})['status'], 'submitted')
        request = self.rpc.call_args.args[2]['turnStart']['request']
        self.assertEqual(request['input'][0]['text'], 'Please implement the plan.')
        self.assertEqual(request['turnTrigger'], 'plan_implementation')
        self.assertEqual(request['collaborationMode']['mode'], 'default')
        self.assertFalse(self.page()['requests'])
        self.assertEqual(self.rpc.call_args.kwargs['expected_owner'], ('original', 'desktop', 0))
        self.bridge.reply_request(*self.args, {'action': 'implement'})
        self.rpc.assert_called_once()

    def stored_proposal(self, state, text):
        from bridge.clients.codex.ipc_json import FrameReader, StoredString
        item = {'id': 'proposal', 'type': 'plan', 'text': text}
        record = FrameReader(None, 0, 4096, native_rpc=True).retain_decoded({'params': {'item': item}})
        stored = record['params']['item']
        self.assertIsInstance(stored['text'], StoredString)
        with self.session.condition:
            state['turns'][-1]['items'] = [stored]
            self.session.changed()
        return stored['text']

    def test_stored_proposal_uses_full_text_for_display_version_and_submission(self):
        state = self.completed_proposal()
        body = '# 计划\n\n' + '1. **复查** 🌏\n' * 500
        self.stored_proposal(state, body + '甲')
        self.assertEqual(json.loads(json.dumps(self.current()))['planContent'], body + '甲')
        old = self.args
        self.stored_proposal(state, body + '乙')
        self.assertEqual(self.current()['planContent'], body + '乙')
        self.assertEqual(old[1], self.args[1])
        self.assertNotEqual(old[2], self.args[2])
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*old, {'action': 'implement'})
        self.rpc.assert_not_called()
        edited = {'action': 'implement', 'planContent': body + '丙'}
        for _ in range(2):
            self.bridge.reply_request(*self.args, edited)
        self.rpc.assert_called_once()
        request = self.rpc.call_args.args[2]['turnStart']['request']
        self.assertEqual(request['input'][0]['text'], 'PLEASE IMPLEMENT THIS PLAN:\n' + body + '丙')

    def test_incomplete_or_oversize_stored_proposal_never_grants_approval(self):
        state = self.completed_proposal()
        self.stored_proposal(state, '甲' * 99001)
        self.assertIsNone(self.bridge._live_plan_request(self.session))
        leaf = self.stored_proposal(state, '甲' * 99000)
        self.assertEqual(len(self.current()['planContent']), 99000)
        with leaf.storage.lock:
            leaf.storage.file.seek(leaf.offset + leaf.size - 3)
            leaf.storage.file.write('乙'.encode())
        self.assertIsNone(self.bridge._live_plan_request(self.session))
        with leaf.storage.lock:
            leaf.storage.file.truncate(leaf.offset + 9)
        self.assertIsNone(self.bridge._live_plan_request(self.session))
        self.rpc.assert_not_called()

    def test_reconnected_paginated_owner_keeps_final_plan_after_mode_reset(self):
        state = self.completed_proposal()
        self.current()
        old = self.args
        with self.session.condition:
            self.session.connection_epoch += 1
            state['turnsPagination'] = {'hasLoadedOldest': True}
            state['latestCollaborationMode'] = {'mode': 'default'}
            self.session.changed()
        self.assertEqual(self.current()['planContent'], '## 方案\n\n测试原文')
        self.assertEqual(old[1], self.args[1])
        self.assertNotEqual(old[2], self.args[2])
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*old, {'action': 'implement'})
        self.assertEqual(self.page()['collaborationMode'], 'plan')
        self.assertEqual(state['latestCollaborationMode'], {'mode': 'default'})
        for changes in ({'_itemsComplete': False}, {'itemsComplete': False}, {'status': 'inProgress'},
                        {'items': [{'id': 'p', 'type': 'agentMessage', 'text': '## 方案'}]}):
            with patch.dict(state['turns'][-1], changes):
                self.assertIsNone(self.bridge._live_plan_request(self.session))
        for changes in ({'latestModel': None}, {'latestCollaborationMode': None},
                        {'latestCollaborationMode': {'mode': 'unknown'}}, {'turnsPagination': None}):
            with patch.dict(state, changes):
                self.assertIsNone(self.bridge._live_plan_request(self.session))
        self.rpc.assert_not_called()
        self.bridge.reply_request(*self.args, {'action': 'revise', 'text': '补充验证'})
        self.rpc.assert_called_once()
        request = self.rpc.call_args.args[2]['turnStart']['request']
        self.assertEqual(request['collaborationMode']['mode'], 'plan')
        self.assertEqual(request['turnTrigger'], 'plan_feedback')

    def test_live_paginated_owner_can_recover_a_complete_plan_without_mode(self):
        state = self.completed_proposal()
        del state['latestCollaborationMode']
        self.assertIsNone(self.bridge._live_plan_request(self.session))
        state['turnsPagination'] = {'hasLoadedOldest': False}
        with self.session.condition:
            self.session.changed()
        meta = self.page()
        self.assertEqual(meta['collaborationMode'], 'plan')
        self.assertEqual(meta['requests'][0]['params']['turnId'], 'turn-one')
        self.assertTrue(meta['approvalVersions'])
        self.assertNotIn('latestCollaborationMode', state)
        for patching in ({'_itemsComplete': False}, {'itemsComplete': False}):
            with patch.dict(state['turns'][-1], patching):
                self.assertIsNone(self.bridge._live_plan_request(self.session))
        for field, changed in [('runtime', 'cli'), ('owner', None), ('connected', False),
                               ('activating', True), ('attached_parent', {'id': 'other'})]:
            with patch.object(self.session, field, changed):
                self.assertIsNone(self.bridge._live_plan_request(self.session))
        explicit = {'id': 'original', 'method': 'item/plan/requestImplementation',
                    'params': {'turnId': 'turn-one', 'planContent': 'exact upstream plan'}}
        state['requests'] = [explicit]
        with self.session.condition:
            self.session.changed()
        self.assertEqual([entry['id'] for entry in self.page()['requests']], ['original'])
        self.rpc.assert_not_called()

    def test_terminal_plan_requires_unchanged_live_proposal_and_keeps_revision_in_plan_mode(self):
        state = self.completed_proposal()
        self.current()
        with self.session.condition:
            state['turns'][-1]['items'][0]['text'] += ' changed'
            self.session.changed()
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'action': 'implement'})
        self.rpc.assert_not_called()
        self.current()
        self.bridge.reply_request(*self.args, {'action': 'revise', 'text': '只改第一个步骤'})
        request = self.rpc.call_args.args[2]['turnStart']['request']
        self.assertEqual(request['input'][0]['text'], '只改第一个步骤')
        self.assertEqual(request['collaborationMode']['mode'], 'plan')

    def test_ordinary_markdown_history_running_turns_and_stale_plans_never_offer_execution(self):
        state = self.completed_proposal()
        original = state['turns'][-1]
        for diff in ({'items': [{'id': 'x', 'type': 'agentMessage', 'text': '# 计划'}]},
                     {'status': 'inProgress'}, {'status': 'failed'}, {'turnId': 'history'},
                     {'items': original['items'] + [{'type': 'agentMessage', 'text': 'later'}]},
                     {'items': [{**original['items'][0], 'truncated': True}]}):
            with self.subTest(change=diff), self.session.condition:
                state['turns'][-1] = {**original, **diff}
                self.session.changed()
                self.assertIsNone(self.bridge._live_plan_request(self.session))
        state['turns'][-1] = original
        state['latestCollaborationMode']['mode'] = 'default'
        self.assertIsNone(self.bridge._live_plan_request(self.session))
        self.rpc.assert_not_called()

    def test_plan_reuses_exact_contents_model_owner_and_submission(self):
        self.prepare()
        reply = {'action': 'implement'}
        self.assertEqual(self.bridge.reply_request(*self.args, reply)['status'], 'submitted')
        self.assertEqual(self.rpc.call_args.kwargs['expected_owner'], ('original', 'desktop', 0))
        payload = self.rpc.call_args.args[2]['turnStart']['request']
        self.assertEqual(payload['input'][0]['text'], 'Please implement the plan.')
        self.assertEqual(payload['turnTrigger'], 'plan_implementation')
        self.assertEqual(payload['collaborationMode']['mode'], 'default')
        self.assertEqual(payload['collaborationMode']['settings']['model'], 'fixture-model')
        self.assertEqual(self.bridge.reply_request(*self.args, reply)['status'], 'submitted')
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'action': 'revise', 'text': 'other'})
        self.rpc.assert_called_once()

    def test_edited_plan_is_one_follow_up_with_verbatim_body(self):
        self.prepare()
        for invalid in ('', '  ', None, 'x' * 99001):
            with self.assertRaises(ValueError):
                self.bridge.reply_request(*self.args, {'action': 'implement', 'planContent': invalid})
        edited = '# 修改版\n\n保留换行\n'
        reply = {'action': 'implement', 'planContent': edited}
        self.bridge.reply_request(*self.args, reply)
        self.bridge.reply_request(*self.args, reply)
        self.rpc.assert_called_once()
        request = self.rpc.call_args.args[2]['turnStart']['request']
        self.assertEqual(request['input'][0]['text'], 'PLEASE IMPLEMENT THIS PLAN:\n' + edited)
        self.assertEqual(request['turnTrigger'], 'plan_implementation')
        self.assertEqual(request['collaborationMode']['mode'], 'default')

    def test_plan_revision_cannot_use_mutated_or_active_plan(self):
        self.prepare()
        for text in ['  ', 'x' * 20001]:
            with self.assertRaises(ValueError):
                self.bridge.reply_request(*self.args, {'action': 'revise', 'text': text})
        with self.session.condition:
            self.session.state['requests'][0]['params']['planContent'] = 'Changed'
            self.session.changed()
        reply = {'action': 'revise', 'text': '修改意图\n「第二行」'}
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, reply)
        self.current()
        self.bridge.reply_request(*self.args, reply)
        payload = self.rpc.call_args.args[2]['turnStart']['request']
        self.assertEqual(payload['input'][0]['text'], reply['text'])
        self.assertEqual(payload['turnTrigger'], 'plan_feedback')
        self.assertEqual(payload['collaborationMode']['mode'], 'plan')
        self.rpc.assert_called_once()

    def test_owner_switch_during_ledger_write_never_dispatches(self):
        self.prepare()
        with patch.object(self.bridge, '_save_ledger', side_effect=lambda: setattr(self.session, 'owner', 'other')):
            with self.assertRaises(ValueError):
                self.bridge.reply_request(*self.args, {'action': 'implement'})
        self.rpc.assert_not_called()

    def test_async_skip_only_changes_gateway_then_steers_original_turn_once(self):
        first, second = self.prepare('async', active=True)['questions']
        skip = {'action': 'skip', 'questionId': first['id']}
        self.assertEqual(self.bridge.reply_request(*self.args, skip)['status'], 'submitted')
        self.rpc.assert_not_called()
        self.assertEqual(self.current()['questions'], [second])
        answer = {'answers': {second['id']: ['答复']}}
        self.rpc.side_effect = TimeoutError()
        with self.assertRaises(TimeoutError):
            self.bridge.reply_request(*self.args, answer)
        self.assertEqual(self.bridge.reply_request(*self.args, answer)['status'], 'unknown')
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, {'answers': {second['id']: ['different']}})
        self.rpc.assert_called_once()
        self.assertEqual(self.rpc.call_args.args[1], 'thread-follower-steer-turn')
        text = self.rpc.call_args.args[2]['input'][0]['text']
        self.assertEqual(json.loads(text.splitlines()[1])[0]['questionItemId'], second['id'])

    def test_async_in_flight_new_turn_and_wrong_account_fail_closed(self):
        questions = self.prepare('async', active=True)['questions']
        answer = {'answers': {q['id']: ['yes'] for q in questions}}
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args[:-1], 'b' * 64, answer)
        with self.session.condition:
            self.session.state['turns'].append({'turnId': 'another', 'status': 'inProgress', 'items': []})
            self.session.changed()
        with self.assertRaises(ValueError):
            self.bridge.reply_request(*self.args, answer)
        self.rpc.assert_not_called()

    def test_inactive_async_answers_start_one_turn_without_reopening(self):
        questions = self.prepare('async')['questions']
        answer = {'answers': {q['id']: ['yes'] for q in questions}}
        self.bridge.reply_request(*self.args, answer)
        self.assertEqual(self.rpc.call_args.args[1], 'thread-follower-start-turn')
        self.rpc.assert_called_once()


class PrivateApproval(private_workspace_http.WorkspaceEndpoint):
    def test_requires_csrf_and_preserves_exact_scope(self):
        login = self.login()
        path = '/api/sessions/' + test_bridge.THREAD + '/reply-request?host=local'
        action = self.server.bridge.reply_request = Mock(return_value={'status': 'submitted'})
        body = {'requestId': 'abcd', 'account': 'c' * 64, 'version': 'e' * 24, 'response': {'decision': 'decline'}}
        self.assertEqual(self.request('POST', path, body, {'Cookie': login['Cookie']})[0], 403)
        for invalid in [dict(body, version=''), dict(body, response=None), dict(body, id='extra')]:
            self.assertEqual(self.request('POST', path, invalid, login)[0], 400)
        action.assert_not_called()
        self.assertEqual(self.request('POST', path, body, login)[0], 200)
        action.assert_called_once_with(test_bridge.THREAD, 'abcd', 'e' * 24, 'c' * 64, body['response'])


class NativeModel(unittest.TestCase):
    setUp = test_bridge.IntegrationTests.setUp
    tearDown = test_bridge.IntegrationTests.tearDown

    def prepare(self):
        session = LiveSession(test_bridge.THREAD)
        session.connected, session.owner, session.state = True, 'original', test_bridge.state()
        self.bridge.live[session.id] = session
        enter_context(self, patch.object(self.bridge, '_draft_account_identity', return_value='c' * 64))
        enter_context(self, patch.object(self.bridge, 'activate', side_effect=AssertionError('no activation')))
        self.rpc = enter_context(self, patch.object(self.bridge, '_call', return_value={'applied': True}))
        self.models = [{'id': '供应商/模型', 'name': '模型', 'efforts': ['low', 'high']}]
        cache = {'state': 'fresh', 'identity': 'd' * 64}
        self.catalog = enter_context(self, patch.object(self.bridge.catalog_reader, 'get_kind',
            return_value={'cache': cache, 'models': self.models}))
        enter_context(self, patch.object(self.bridge.catalog_reader, 'model_identity', return_value=cache['identity']))
        with patch.object(self.bridge, 'session', return_value=session):
            recent = self.bridge.timeline_read(session.id, 'sync', sync_mode='recent')
        self.version = recent['meta']['modelVersion']
        self.catalog.assert_not_called()
        enter_context(self, patch.object(self.bridge, 'session', side_effect=AssertionError('must reuse owner')))
        self.original = self.bridge.model_choice(session.id, self.version)
        self.choice = dict(account='c' * 64, catalog=self.original['catalog'], model='供应商/模型', effort='high')
        self.rpc.assert_not_called()
        return session

    def test_applies_only_selected_model_and_effort_once_without_starting_any_turn(self):
        session = self.prepare()
        self.assertEqual(self.original['model'], 'same-model')
        self.assertEqual(self.bridge.model_choice(session.id, self.version, self.choice),
                         {'status': 'applied', 'version': self.version})
        with self.assertRaises(ValueError):
            self.bridge.model_choice(session.id, self.version, self.choice)
        self.rpc.assert_called_once_with(session, 'thread-follower-update-thread-settings',
            {'threadSettings': {'model': '供应商/模型', 'effort': 'high'}}, expected_owner=('original', 'desktop', 0))

    def test_owner_account_directory_turn_and_catalog_must_still_match(self):
        session = self.prepare()
        for field, new in [('runtime', 'cli'), ('attached_parent', 'root'), ('owner', 'other'),
                           ('connection_epoch', 1), ('connected', False), ('connecting', True)]:
            with self.subTest(field=field), patch.object(session, field, new), self.assertRaises(ValueError):
                self.bridge.model_choice(session.id, self.version, self.choice)
        for field, new in [('modelProvider', 'other'), ('cwd', '/new'), ('latestModel', 'other'),
                           ('latestReasoningEffort', 'high'), ('threadRuntimeStatus', {'type': 'active'}),
                           ('turns', [{'turnId': 't', 'status': 'completed', 'items': []}])]:
            with self.subTest(field=field), patch.dict(session.state, {field: new}), self.assertRaises(ValueError):
                self.bridge.model_choice(session.id, self.version, self.choice)
        for field, new in [('account', 'a' * 64), ('catalog', 'a' * 24), ('model', 'missing'), ('effort', 'ultra'), ('effort', '')]:
            with self.subTest(field=field), self.assertRaises(ValueError):
                self.bridge.model_choice(session.id, self.version, {**self.choice, field: new})
        with patch.dict(self.catalog.return_value['cache'], state='stale'), self.assertRaises(ValueError):
            self.bridge.model_choice(session.id, self.version, self.choice)
        self.models[0]['name'] = 'different'
        with self.assertRaises(ValueError):
            self.bridge.model_choice(session.id, self.version, self.choice)
        self.rpc.assert_not_called()

    def test_catalog_lookup_cannot_interleave_an_owner_switch(self):
        session = self.prepare()
        def replace(*args, **kwargs):
            session.owner = 'changed'
            return self.catalog.return_value
        self.catalog.side_effect = replace
        with self.assertRaises(ValueError):
            self.bridge.model_choice(session.id, self.version, self.choice)
        self.rpc.assert_not_called()

    def test_settings_unknown_never_replays(self):
        session = self.prepare()
        self.rpc.side_effect = TimeoutError
        with self.assertRaises(TimeoutError):
            self.bridge.model_choice(session.id, self.version, self.choice)
        with self.assertRaises(ValueError):
            self.bridge.model_choice(session.id, self.version, self.choice)
        self.rpc.assert_called_once()


class PrivateModel(private_workspace_http.WorkspaceEndpoint):
    def test_private_cookie_scope_csrf_version_and_fields(self):
        action = self.server.bridge.model_choice = Mock(return_value={'models': []})
        headers = self.login()
        path = '/api/sessions/' + test_bridge.THREAD + '/model-choice?host=local&version=' + 'b' * 24
        body = dict(model='demo', effort='medium', catalog='a' * 24, account='d' * 64)
        self.assertEqual(self.request('GET', path)[0], 401)
        self.assertEqual(self.request('POST', path, body, {'Cookie': headers['Cookie']})[0], 403)
        for suffix in ['&host=local', '&side=other', '&refresh=true', '&version=other']:
            self.assertEqual(self.request('POST', path + suffix, body, headers)[0], 400)
        for invalid in [{}, dict(body, account=None), dict(body, catalog=''), dict(body, fastMode=True)]:
            self.assertEqual(self.request('POST', path, invalid, headers)[0], 400)
        action.assert_not_called()
        self.assertEqual(self.request('GET', path + '&refresh=true', headers=headers)[0], 200)
        action.assert_called_once_with(test_bridge.THREAD, 'b' * 24, refresh=True)
        self.assertEqual(self.request('POST', path, body, headers)[0], 200)
        action.assert_called_with(test_bridge.THREAD, 'b' * 24, body)


class NativeDraftUpload(unittest.TestCase):
    setUp = TurnControl.setUp
    tearDown = TurnControl.tearDown
    running = TurnControl.running
    identifier = '88b83c85-5a89-4822-b202-f1aeb1994e39'

    def prepare(self):
        session = self.running()
        recent = self.bridge.timeline_read(session.id, 'sync', sync_mode='recent')
        self.args = (session.id, recent['meta']['uploadVersion'], self.identifier)
        self.bridge.session.side_effect = AssertionError('must not reconnect')
        return session

    def test_lost_receipt_reads_only_same_immutable_attachment_without_rpc(self):
        import hashlib
        self.prepare()
        data = b'\x89PNG\r\n\x1a\nfixture'
        stored = self.bridge.draft_upload(*self.args, '说明.png', data)
        with patch.object(self.bridge.uploads, 'put', side_effect=AssertionError('no replay')):
            self.assertEqual(stored, self.bridge.draft_upload(*self.args))
        self.assertEqual(stored, {'id': self.identifier, 'size': len(data), 'name': '说明.png',
                                  'image': 'image/png', 'sha256': hashlib.sha256(data).hexdigest()})
        with self.assertRaises(ValueError):
            self.bridge.draft_upload(*self.args, '说明.png', b'changed')
        self.rpc.assert_not_called()

    def test_account_lookup_cannot_rebind_a_page_to_a_later_owner(self):
        session = self.running()

        def switch_owner(view):
            session.owner = 'replacement'
            session.connection_epoch += 1
            return 'c' * 64

        with patch.object(self.bridge, '_draft_account_identity', side_effect=switch_owner):
            recent = self.bridge.timeline_read(session.id, 'sync', sync_mode='recent')
        with patch.object(self.bridge.uploads, 'put') as put, self.assertRaises(ValueError):
            self.bridge.draft_upload(session.id, recent['meta']['uploadVersion'], self.identifier, 'a', b'x')
        put.assert_not_called()
        self.rpc.assert_not_called()

    def test_same_thread_account_task_owner_and_cwd_required(self):
        session = self.prepare()
        with patch.object(self.bridge.uploads, 'put') as put:
            for key, value in [('owner', 'other'), ('connection_epoch', 2), ('runtime', 'cli'),
                               ('connected', False), ('attached_parent', 'other')]:
                with patch.object(session, key, value), self.assertRaises(ValueError):
                    self.bridge.draft_upload(*self.args, 'a', b'x')
            for key, value in [('cwd', '/other'), ('modelProvider', 'another'), ('turns', [])]:
                with patch.dict(session.state, {key: value}), self.assertRaises(ValueError):
                    self.bridge.draft_upload(*self.args, 'a', b'x')
            self.bridge._draft_account_identity.return_value = 'd' * 64
            with self.assertRaises(ValueError):
                self.bridge.draft_upload(*self.args, 'a', b'x')
            put.assert_not_called()
        self.rpc.assert_not_called()


class PrivateDraftUpload(private_workspace_http.WorkspaceEndpoint):
    def test_side_upload_requires_explicit_child_and_private_post(self):
        headers = {**self.login(), 'Content-Type': 'application/octet-stream'}
        child, marker = '11111111-1111-4111-8111-111111111111', 'a' * 24
        path = '/api/sessions/' + test_bridge.THREAD + '/draft-upload?host=local&version=' + marker + '&id=' + NativeDraftUpload.identifier
        action = self.server.bridge.side_draft_upload = Mock(return_value={})
        base = path + '&child=' + child + '&temporary=true'
        self.assertEqual(self.exchange('POST', base+'&name=a', b'a', {'Cookie': headers['Cookie']})[0], 403)
        for suffix in ['&child='+child, '&temporary=false', '&child='+test_bridge.THREAD+'&temporary=false',
                       '&child='+child+'&temporary=1', '&child='+child+'&temporary=true&temporary=false']:
            self.assertEqual(self.exchange('POST', path+suffix+'&name=a', b'a', headers)[0], 400)
        action.assert_not_called()
        self.assertEqual(self.exchange('POST', base+'&name=a', b'a', headers)[0], 200)
        action.assert_called_once_with(test_bridge.THREAD, child, True, marker, NativeDraftUpload.identifier, 'a', b'a')
        self.assertEqual(self.exchange('GET', base, headers=headers)[0], 200)
        action.assert_called_with(test_bridge.THREAD, child, True, marker, NativeDraftUpload.identifier)

    def test_private_binary_upload_and_read_only_reconciliation(self):
        headers = {**self.login(), 'Content-Type': 'application/octet-stream'}
        marker = 'a' * 24
        file_id = NativeDraftUpload.identifier
        path = '/api/sessions/' + test_bridge.THREAD + '/draft-upload?host=local&version=' + marker + '&id=' + file_id
        action = self.server.bridge.draft_upload = Mock(return_value={'id': file_id})
        self.assertEqual(self.exchange('GET', path)[0], 401)
        self.assertEqual(self.exchange('POST', path+'&name=a', b'a', {'Cookie': headers['Cookie']})[0], 403)
        for suffix in ['', '&name=a&host=', '&name=a&side=x', '&name=a&version=', '&name=a&name=b']:
            self.assertEqual(self.exchange('POST', path+suffix, b'a', headers)[0], 400)
        self.assertEqual(self.exchange('POST', path+'&name=a', b'', headers)[0], 400)
        self.assertEqual(self.exchange('GET', path+'&name=a', headers=headers)[0], 400)
        action.assert_not_called()
        self.assertEqual(self.exchange('POST', path+'&name=a%20b', b'\x00\xff', headers)[0], 200)
        action.assert_called_once_with(test_bridge.THREAD, marker, file_id, 'a b', b'\x00\xff')
        self.assertEqual(self.exchange('GET', path, headers=headers)[0], 200)
        action.assert_called_with(test_bridge.THREAD, marker, file_id)


class SideControl(unittest.TestCase):
    setUp = TurnControl.setUp
    tearDown = TurnControl.tearDown
    running = TurnControl.running

    def prepare(self, temporary=False):
        import copy
        from test_side_chat import SideChat, RuntimeFixture
        from bridge.features.sessions.temporary_session import TemporarySession
        self.root = self.running()
        self.bridge.session.side_effect = AssertionError('no activation')
        parent = self.root.id
        if temporary:
            session = SideChat('fixture', '/home', parent, '/example',
                               dict(model='fixture', modelProvider='fixture'), RuntimeFixture)
            self.bridge.side_chats.chats[session.id] = session
            session.runtime.emit('turn/started', turn={'id': 'turn', 'status': 'inProgress'})
            source = TemporarySession(self.bridge, session)
        else:
            session = LiveSession('11111111-1111-4111-8111-111111111111')
            session.owner, session.connected = 'child-owner', True
            session.state = dict(copy.deepcopy(self.root.state), id=session.id)
            session.state['turns'][0]['turnId'] = 'turn'
            session.attached_parent = dict(id=parent, host=self.bridge.host, available=True)
            self.bridge.live[session.id] = session
            source = self.bridge
        self.session, self.source = session, source
        original = self.bridge.store.get(parent)
        self.rows = {parent: original, session.id: dict(original, id=session.id, attached_thread_parent_id=parent)}
        enter_context(self, patch.object(self.bridge.store, 'get', side_effect=self.rows.__getitem__))
        self.request = dict(id=7, method='item/commandExecution/requestApproval',
                            params=dict(threadId=session.id, turnId='turn', command='example', availableDecisions=['decline']))
        if temporary:
            session._event(self.request)
        else:
            with session.condition:
                session.state['requests'] = [self.request]
                session.changed()
        meta = self.page()
        self.assertNotIn('stopVersion', meta)
        self.assertNotIn('approvalVersions', meta)
        controls = meta['sideControl']
        self.assertEqual(controls['parentId'], parent)
        self.assertEqual(controls['temporary'], temporary)
        base = dict(id=session.id, temporary=temporary, turnId='turn', parentAccount='c' * 64,
                    account=meta['draftAccountIdentity'])
        self.stop = dict(base, action='interrupt-turn', version=controls['stopVersion'])
        self.reply = dict(base, action='reply-request', version=controls['approvalVersions'][0]['version'],
                          requestId='7', response={'decision': 'decline'})

    def page(self, recent=True):
        with patch.object(self.bridge, 'session', return_value=self.session):
            if recent:
                return self.source.timeline_read(self.session.id, 'sync', sync_mode='recent')['meta']
            return self.source.timeline_read(self.session.id)['meta']

    def perform(self, data):
        return self.bridge.side_chat(self.root.id, 'fixture', data['action'], data)

    def invalid(self, data):
        with self.assertRaises(ValueError):
            self.perform(data)

    def validate(self):
        self.assertNotIn('sideControl', self.page(False))
        for data in (self.stop, self.reply):
            for k, value in [('version', '0' * 24), ('turnId', 'other'), ('account', 'b' * 64),
                             ('parentAccount', 'b' * 64), ('temporary', not data['temporary']), ('id', self.root.id)]:
                self.invalid({**data, k: value})
            for changes in [dict(archived=True), dict(attached_thread_parent_id='another')]:
                with patch.dict(self.rows[self.root.id], changes):
                    self.invalid(data)
            with patch.object(self.root, 'connected', False):
                self.invalid(data)
        self.invalid(dict(self.reply, response={'decision': 'accept'}))
        with patch.dict(self.session.state['requests'][0]['params'], command='different'):
            self.invalid(self.reply)
        self.rpc.assert_not_called()

    def idle_catalog(self, temporary):
        self.prepare(temporary)
        if temporary:
            self.session.runtime.emit('turn/completed', turn={'id': 'turn', 'status': 'completed'})
        with self.session.condition:
            state = self.session.state
            state['requests'] = []
            state['turns'][-1]['status'] = 'completed'
            state['threadRuntimeStatus'] = {'type': 'idle'}
            self.session.changed()
        self.invalid(self.stop)
        self.invalid(self.reply)
        self.assertNotIn('sideControl', self.page(False))
        self.catalog = enter_context(self, patch.object(self.bridge.catalog_reader, 'get_kind', return_value={
            'cache': dict(state='fresh', identity='fixture'),
            'models': [dict(id='next', efforts=['medium', 'high'])]}))
        enter_context(self, patch.object(self.bridge.catalog_reader, 'model_identity', return_value='fixture'))
        meta = self.page()
        self.assertNotIn('modelVersion', meta)
        version = meta['sideControl']['modelVersion']
        self.catalog.assert_not_called()
        query = dict(id=self.session.id, temporary=temporary, version=version)
        data = self.bridge.side_chat(self.root.id, 'fixture', 'models', query)
        self.assertEqual(data['parentId'], self.root.id)
        self.assertEqual(data['account'], self.stop['account'])
        self.assertEqual(data['parentAccount'], self.stop['parentAccount'])
        return dict(query, action='model-choice', account=data['account'], parentAccount=data['parentAccount'],
                    catalog=data['catalog'], model='next', effort='high')

    def test_model_change_requires_original_link_catalog_and_idle_child(self):
        body = self.idle_catalog(False)
        for key, value in [('account', 'a' * 64), ('parentAccount', 'a' * 64), ('version', 'b' * 24),
                           ('catalog', 'a' * 24), ('model', 'other'), ('effort', 'low'), ('temporary', True)]:
            self.invalid({**body, key: value})
        for key, value in [('owner', 'other'), ('runtime', 'cli'), ('connection_epoch', 3)]:
            with patch.object(self.session, key, value):
                self.invalid(body)
        with patch.dict(self.rows[self.session.id], attached_thread_parent_id='changed'):
            self.invalid(body)
        with patch.dict(self.catalog.return_value['cache'], state='stale'):
            self.invalid(body)
        with patch.dict(self.session.state, requests=[self.request]):
            self.invalid(body)
        self.rpc.assert_not_called()
        self.rpc.return_value = {'applied': True}
        self.assertEqual(self.perform(body)['status'], 'applied')
        self.invalid(body)
        self.rpc.assert_called_once_with(self.session, 'thread-follower-update-thread-settings',
            {'threadSettings': {'model': 'next', 'effort': 'high'}}, expected_owner=('child-owner', 'desktop', 0))

    def test_unknown_child_model_result_is_not_retried(self):
        body = self.idle_catalog(False)
        self.rpc.side_effect = TimeoutError()
        with self.assertRaises(TimeoutError):
            self.perform(body)
        self.invalid(body)
        self.rpc.assert_called_once()

    def check_side_upload(self, temporary):
        import hashlib
        import tempfile
        from bridge.features.workspace.uploads import Uploads
        self.idle_catalog(temporary)
        if temporary:
            self.session.uploads = Uploads(enter_context(self, tempfile.TemporaryDirectory()))
        meta = self.page()
        self.assertNotIn('uploadVersion', meta)
        grant = meta['sideControl']['uploadVersion']
        version = hashlib.sha256(f"{grant}:{self.stop['parentAccount']}:{self.stop['account']}".encode()).hexdigest()[:24]
        args = (self.root.id, self.session.id, temporary, version, NativeDraftUpload.identifier)
        upload = self.bridge.side_draft_upload
        with self.assertRaises(ValueError):
            upload(*args[:2], not temporary, *args[3:], 'file', b'other')
        with patch.object(self.bridge, '_draft_account_identity', return_value='f' * 64), self.assertRaises(ValueError):
            upload(*args, 'file', b'other')
        with patch.dict(self.session.state, requests=[self.request]), self.assertRaises(ValueError):
            upload(*args, 'file', b'other')
        row = upload(*args, 'file', b'child')
        self.assertEqual(row['child'], self.session.id)
        self.assertEqual(row['sha256'], hashlib.sha256(b'child').hexdigest())
        self.assertNotIn('path', row)
        store = self.session.uploads if temporary else self.bridge.uploads
        with patch.object(store, 'put', side_effect=AssertionError('no replay')):
            self.assertEqual(upload(*args), row)
        with self.assertRaises(ValueError):
            upload(*args, 'file', b'other')
        self.assertFalse((self.bridge.uploads.root / self.root.id / args[-1]).exists())
        if temporary:
            self.assertFalse((self.bridge.uploads.root / self.session.id / args[-1]).exists())
            with patch.dict(self.bridge.side_chats.chats, {}, clear=True), self.assertRaises(ValueError):
                upload(*args)
        else:
            with patch.object(self.session, 'owner', 'changed'), self.assertRaises(ValueError):
                upload(*args)
        self.rpc.assert_not_called()

    def check_queue(self, temporary):
        import uuid
        self.prepare(temporary)
        target, other = str(uuid.uuid4()), str(uuid.uuid4())
        child = self.session.id
        ledger = self.session.submissions if temporary else self.bridge.submissions
        prefix = '' if temporary else child + ':'
        for identifier in (target, other):
            ledger[prefix + identifier] = dict(status='queued', text=identifier, attachments=[], mode='queue')
        key = self.root.id + ':' + target
        self.bridge.submissions[key] = dict(status='queued', text='主聊', attachments=[], mode='queue')
        query = dict(action='queue-view', id=child, temporary=temporary, receipts=[target],
                     version=self.page()['sideControl']['queueVersion'])
        account = self.stop['account']
        with patch.object(self.session, 'view', side_effect=AssertionError('do not project history')), \
                patch.object(self.root, 'view', side_effect=AssertionError('do not project history')):
            page = self.perform(query)['page']
            self.assertEqual(page['draftAccountIdentity'], account)
            self.assertEqual([row['id'] for row in page['queue']], [target, other])
            change = dict(action='edit', version=page['version'], expectedAccount=account, id=target,
                          editId=str(uuid.uuid4()), text='修改')
            body = dict(query, action='queue-change', change=change, account=account, parentAccount='c' * 64)
            body.pop('receipts')
            for old in [dict(version='a'*24), dict(id=self.root.id), dict(temporary=not temporary),
                        dict(account='f'*64), dict(parentAccount='a'*64), dict(change=dict(change, version='d'*64))]:
                self.invalid(dict(body, **old))
            with patch.dict(self.session.state, cwd='/changed'):
                self.invalid(body)
            with patch.dict(self.session.state, threadRuntimeStatus={}):
                self.invalid(body)
                self.invalid(query)
            with patch.object(self.session, 'ready' if temporary else 'connected', False):
                self.invalid(body)
                self.invalid(query)
            with patch.object(self.root, 'connected', False):
                self.invalid(body)
            if temporary:
                with patch.dict(self.bridge.side_chats.chats, {}, clear=True):
                    self.invalid(body)
                with patch.object(self.session, 'closed', True):
                    self.invalid(body)
            else:
                with patch.dict(self.rows[child], attached_thread_parent_id='other'):
                    self.invalid(body)
                with patch.object(self.session, 'owner', 'other'):
                    self.invalid(body)
            self.assertEqual(ledger[prefix + target]['text'], target)
            updated = self.perform(body)
            self.assertEqual(updated['page']['queue'][0]['text'], '修改')
            self.invalid(body)
            self.assertEqual(self.perform(query)['page']['receipts'][0]['edit']['id'], change['editId'])
            body['change'] = dict(action='withdraw', id=other, expectedAccount=account, version=updated['page']['version'])
            self.assertEqual(len(self.perform(body)['page']['queue']), 1)
            self.assertEqual(self.bridge.submissions[key]['text'], '主聊')
        self.rpc.assert_not_called()

    def test_formal_queue_requires_original_live_child_without_attaching(self):
        self.check_queue(False)

    def test_temporary_queue_requires_existing_runtime_without_attaching(self):
        self.check_queue(True)

    def test_formal_child_upload_scope(self):
        self.check_side_upload(False)

    def test_temporary_child_upload_scope(self):
        self.check_side_upload(True)

    def test_temporary_model_only_updates_next_turn_on_the_same_runtime(self):
        body = self.idle_catalog(True)
        with patch.dict(self.bridge.side_chats.chats, {}, clear=True):
            self.invalid(body)
        with patch.dict(self.session.submissions, pending={'status': 'unknown', 'text': 'pending'}):
            self.invalid(body)
        calls = list(self.session.runtime.calls)
        # Other threads (the queue worker) may also hold actions. Track
        # only callbacks invoked by this operation inside the critical section.
        settings = self.session.settings

        def guarded_settings(*args, **callbacks):
            with patch.object(self.bridge.side_chats, 'find', side_effect=AssertionError('directory after actions')):
                return settings(*args, **callbacks)

        with patch.object(self.session, 'settings', side_effect=guarded_settings):
            self.assertEqual(self.perform(body)['status'], 'applied')
        self.invalid(body)
        self.assertEqual(self.page()['model'], 'next')
        self.assertEqual(self.page()['effort'], 'high')
        self.assertEqual(self.session.runtime.calls, calls)
        self.rpc.assert_not_called()

    def test_formal_control_only_targets_verified_child_and_turn(self):
        self.prepare()
        self.validate()
        for key, value in [('owner', 'different'), ('connection_epoch', 4), ('attached_parent', None),
                           ('connected', False), ('activating', True), ('runtime', 'cli')]:
            with patch.object(self.session, key, value):
                self.invalid(self.reply)
                self.invalid(self.stop)
        for changes in [dict(archived=True), dict(attached_thread_parent_id='other')]:
            with patch.dict(self.rows[self.session.id], changes):
                self.invalid(self.stop)
        self.rpc.assert_not_called()
        self.assertEqual(self.perform(self.reply)['status'], 'submitted')
        self.invalid(self.reply)
        self.assertEqual(self.perform(self.stop)['status'], 'requested')
        self.invalid(self.stop)
        self.assertEqual(self.rpc.call_count, 2)
        for call in self.rpc.call_args_list:
            self.assertIs(call.args[0], self.session)
            self.assertEqual(call.kwargs['expected_owner'], ('child-owner', 'desktop', 0))
        self.assertEqual(self.rpc.call_args.args[2]['expectedTurnId'], 'turn')

    def test_temporary_control_only_targets_original_runtime(self):
        self.prepare(True)
        self.validate()
        with patch.object(self.session, 'error', 'disconnected'):
            self.invalid(self.stop)
        with patch.dict(self.bridge.side_chats.chats, {}, clear=True):
            self.invalid(self.reply)
        self.assertEqual(self.perform(self.reply)['status'], 'submitted')
        self.invalid(self.reply)
        self.assertEqual(self.session.runtime.responses, [{'id': 7, 'result': {'decision': 'decline'}}])
        self.session._event(self.request)
        self.invalid(self.reply)
        self.assertEqual(self.perform(self.stop)['status'], 'requested')
        self.invalid(self.stop)
        self.assertEqual(self.session.runtime.calls[2:], [('turn/interrupt', dict(threadId=self.session.id, turnId='turn'))])
        self.rpc.assert_not_called()

    def test_unknown_formal_controls_cannot_replay_through_old_entry(self):
        self.prepare()
        self.rpc.side_effect = TimeoutError()
        for data in (self.reply, self.stop):
            with self.assertRaises(TimeoutError):
                self.perform(data)
            self.invalid(data)
        with patch.object(self.bridge, '_target', return_value=self.session):
            with self.assertRaises(ValueError):
                self.bridge.interrupt(self.session.id)
            with self.assertRaises(ValueError):
                self.bridge.respond(self.session.id, '7', self.reply['response'])
        self.assertEqual(self.rpc.call_count, 2)

    def test_unknown_temporary_controls_cannot_replay_through_old_entry(self):
        self.prepare(True)
        for data, method, retry in [(self.reply, 'write', lambda: self.session.respond('7', self.reply['response'])),
                                    (self.stop, 'request', self.session.stop)]:
            with patch.object(self.session.runtime, method, side_effect=TimeoutError()) as rpc:
                with self.assertRaises(TimeoutError):
                    self.perform(data)
                self.invalid(data)
                with self.assertRaises(ValueError):
                    retry()
                rpc.assert_called_once()
        self.rpc.assert_not_called()


class PrivateSideControl(private_workspace_http.WorkspaceEndpoint):
    def test_queue_over_private_listener_requires_parent_scope_and_csrf(self):
        headers = self.login()
        child = '11111111-1111-4111-8111-111111111111'
        path = '/api/sessions/' + test_bridge.THREAD + '/side-chat?host=local'
        action = self.server.bridge.side_chat = Mock(return_value={})
        query = path + '&view=queue&id=' + child + '&temporary=true&version=' + 'a' * 24
        for suffix in ['&temporary=false', '&host=other', '&side=x', '&version=1', '&receipt=x', '&id=' + child]:
            self.assertEqual(self.request('GET', query + suffix, None, headers)[0], 400)
        body = dict(action='queue-change', id=child, temporary=True, account='temporary:' + child,
                    parentAccount='c' * 64, version='a' * 24,
                    change=dict(action='withdraw', version='d' * 64, expectedAccount='temporary:' + child, id=child))
        self.assertEqual(self.request('POST', path, body, {'Cookie': headers['Cookie']})[0], 403)
        for changes in [dict(extra=True), dict(temporary=False), dict(parentAccount=''), dict(change=None),
                        dict(change=dict(body['change'], action='send')), dict(change=dict(body['change'], expectedAccount=''))]:
            self.assertEqual(self.request('POST', path, dict(body, **changes), headers)[0], 400)
        action.assert_not_called()
        self.assertEqual(self.request('GET', query + '&receipt=' + child, None, headers)[0], 200)
        self.assertEqual(action.call_args.args[2:], ('queue-view', dict(id=child, temporary=True,
                         version='a' * 24, receipts=[child])))
        self.assertEqual(self.request('POST', path, body, headers)[0], 200)
        self.assertEqual(action.call_args.args[2:], ('queue-change', body))


    def test_model_catalog_scope_and_submission(self):
        headers = self.login()
        child = '11111111-1111-4111-8111-111111111111'
        path = '/api/sessions/' + test_bridge.THREAD + '/side-chat?host=local'
        action = self.server.bridge.side_chat = Mock(return_value={})
        query = path + '&view=models&id=' + child + '&temporary=true&version=' + 'a' * 24
        for suffix in ['&temporary=false', '&refresh=false', '&host=other', '&side=x', '&version=1']:
            self.assertEqual(self.request('GET', query + suffix, None, headers)[0], 400)
        body = dict(action='model-choice', id=child, account='temporary:' + child, parentAccount='c' * 64,
                    temporary=True, version='a' * 24, catalog='b' * 24, model='next', effort='high')
        self.assertEqual(self.request('POST', path, body, {'Cookie': headers['Cookie']})[0], 403)
        for changes in [dict(turnId='unexpected'), dict(parentAccount=''), dict(catalog=''), dict(temporary=False)]:
            self.assertEqual(self.request('POST', path, dict(body, **changes), headers)[0], 400)
        action.assert_not_called()
        self.assertEqual(self.request('GET', query + '&refresh=true', None, headers)[0], 200)
        self.assertEqual(action.call_args.args[2:], ('models', dict(id=child, temporary=True, version='a' * 24, refresh=True)))
        self.assertEqual(self.request('POST', path, body, headers)[0], 200)
        self.assertEqual(action.call_args.args[2:], ('model-choice', body))

    def test_exact_root_and_private_csrf_scope(self):
        headers = self.login()
        child = '11111111-1111-4111-8111-111111111111'
        path = '/api/sessions/' + test_bridge.THREAD + '/side-chat?host=local'
        action = self.server.bridge.side_chat = Mock(return_value={'status': 'requested'})
        body = dict(action='interrupt-turn', id=child, turnId='test', account='temporary:' + child,
                    temporary=True, version='a' * 24, parentAccount='c' * 64)
        self.assertEqual(self.request('POST', path, body, {'Cookie': headers['Cookie']})[0], 403)
        for patch_ in [dict(temporary=False), dict(temporary=1), dict(extra=None), dict(parentAccount=''),
                       dict(id=test_bridge.THREAD), dict(action='reply-request'), dict(turnId='')]:
            self.assertEqual(self.request('POST', path, {**body, **patch_}, headers)[0], 400)
        for suffix in ['&host=local', '&side=x', '&view=native']:
            self.assertEqual(self.request('POST', path + suffix, body, headers)[0], 400)
        action.assert_not_called()
        self.assertEqual(self.request('POST', path, body, headers)[0], 200)
        self.assertEqual(action.call_args.args[2:], ('interrupt-turn', body))


class SideLifecycle(unittest.TestCase):
    setUp = TurnControl.setUp
    tearDown = TurnControl.tearDown
    running = TurnControl.running

    def prepare(self):
        from test_side_chat import SideChat, RuntimeFixture
        import uuid
        root = self.running()
        self.parent = root.id
        root.state['latestModel'] = 'fixture'
        with root.condition:
            root.changed()
        meta = self.bridge.timeline_read(root.id, 'sync', sync_mode='recent')['meta']
        self.create = dict(version=meta['sideVersion'], account=meta['draftAccountIdentity'], creationId=str(uuid.uuid4()))
        self.bridge.session.side_effect = AssertionError('no parent activation or rebinding')
        self.bridge.side_chats.factory = lambda *args: SideChat(*args, runtime_factory=RuntimeFixture)
        enter_context(self, patch('bridge.features.sessions.side_chat.check_runtime'))
        return root

    def perform(self, action, body):
        return self.bridge.side_chat(self.parent, 'fixture', action, body)

    def test_changed_root_cannot_fork_or_replace_with_temporary(self):
        root = self.prepare()
        with patch('bridge.app.service.fork_attached') as fork:
            for action in ('create', 'create-temporary'):
                for field, value in [('owner', 'other'), ('connection_epoch', 2), ('connected', False),
                                     ('attached_parent', {'id': 'nested'}), ('activating', True)]:
                    with patch.object(root, field, value), self.assertRaises(ValueError):
                        self.perform(action, self.create)
                for key, value in [('cwd', '/moved'), ('latestModel', 'different'), ('modelProvider', 'other'),
                                   ('currentPermissions', {'approvalPolicy': 'never'})]:
                    with patch.dict(root.state, {key: value}), self.assertRaises(ValueError):
                        self.perform(action, self.create)
                with self.assertRaises(ValueError):
                    self.perform(action, dict(self.create, account='f' * 64))
            fork.assert_not_called()
        self.assertFalse(self.bridge.side_chats.chats)
        self.rpc.assert_not_called()

    def test_created_child_is_bound_to_same_intent_and_settings(self):
        self.prepare()
        child = '11111111-1111-4111-8111-111111111111'
        with patch('bridge.app.service.fork_attached', return_value=child) as fork:
            for _ in range(2):
                self.assertEqual(self.perform('create', self.create)['id'], child)
            fork.assert_called_once()
            self.assertEqual(fork.call_args.args[2:4], ('/example', self.parent))
            self.assertEqual(fork.call_args.args[5]['model'], 'fixture')
        self.rpc.assert_not_called()

    def test_multiple_temporary_children_keep_legacy_default_and_distinct_receipts(self):
        import uuid
        self.prepare()
        first = self.perform('create-temporary', self.create)
        create = dict(self.create, creationId=str(uuid.uuid4()), newTemporary=True)
        second = self.perform('create-temporary', create)
        self.assertNotEqual(first['id'], second['id'])
        self.assertEqual(self.perform('create-temporary', create), second)
        listing = self.perform('list', {})
        self.assertTrue(listing['multipleTemporary'])
        self.assertEqual(listing['chats'][0]['id'], first['id'])
        other, = listing['additionalTemporary']
        self.assertEqual(other['id'], second['id'])
        self.assertEqual(self.perform('read', {})['id'], first['id'])
        self.assertEqual(self.perform('create-temporary', dict(self.create, creationId=str(uuid.uuid4()))), first)
        earlier = self.bridge.side_chats.find(first['id'])
        later = self.bridge.side_chats.find(second['id'])
        self.assertIsNot(earlier.uploads, later.uploads)
        end = dict(account=create['account'], version=create['version'], id=second['id'],
                   closeVersion=listing['chats'][0]['closeVersion'])
        with self.assertRaises(ValueError):
            self.perform('end-temporary', end)
        self.assertFalse(later.closed)
        self.assertTrue(self.perform('end-temporary', dict(end, closeVersion=other['closeVersion']))['closed'])
        self.assertTrue(later.closed)
        self.assertFalse(earlier.closed)
        with self.assertRaises(ValueError):
            self.perform('create-temporary', create)
        self.assertEqual(self.perform('list', {})['chats'][0]['id'], first['id'])

    def test_only_unchanged_idle_instance_may_be_ended(self):
        self.prepare()
        result = self.perform('create-temporary', self.create)
        chat = self.bridge.side_chats.find(result['id'])
        self.assertEqual(self.perform('create-temporary', self.create), result)
        def closing():
            row = self.perform('list', {})['chats'][0]
            return dict(account=self.create['account'], version=self.create['version'], id=chat.id,
                        closeVersion=row.get('closeVersion'))
        before = closing()
        self.assertTrue(before['closeVersion'])
        for status in ['queued', 'unknown']:
            with patch.dict(chat.submissions, {'pending': {'status': status}}):
                self.assertIsNone(closing()['closeVersion'])
                with self.assertRaises(ValueError):
                    self.perform('end-temporary', before)
        chat.runtime.emit('turn/started', turn={'id': 'turn', 'status': 'inProgress'})
        self.assertIsNone(closing()['closeVersion'])
        with self.assertRaises(ValueError):
            self.perform('end-temporary', before)
        self.assertFalse(chat.closed)
        chat.runtime.emit('turn/completed', turn={'id': 'turn', 'status': 'completed'})
        with self.assertRaises(ValueError):
            self.perform('end-temporary', before)
        after = closing()
        self.assertNotEqual(after['closeVersion'], before['closeVersion'])
        self.assertTrue(self.perform('end-temporary', after)['closed'])
        self.assertTrue(chat.closed)
        self.assertIsNone(self.bridge.side_chats.find(chat.id))
        with self.assertRaises(ValueError):
            self.perform('end-temporary', after)
        self.assertEqual([m for m, _ in chat.runtime.calls], ['thread/fork', 'thread/inject_items'])
        self.rpc.assert_not_called()


class PrivateSideLifecycle(private_workspace_http.WorkspaceEndpoint):
    def test_exact_creation_and_end_scope(self):
        headers = self.login()
        child = '11111111-1111-4111-8111-111111111111'
        path = '/api/sessions/' + test_bridge.THREAD + '/side-chat?host=local'
        handler = self.server.bridge.side_chat = Mock(return_value={'id': child})
        for action in ('create', 'create-temporary', 'end-temporary'):
            args = dict(id=child, closeVersion='c' * 24) if action == 'end-temporary' else dict(creationId=child)
            body = dict(action=action, version='a' * 24, account='b' * 64, **args)
            self.assertEqual(self.request('POST', path, body, {'Cookie': headers['Cookie']})[0], 403)
            for changes in [dict(version=''), dict(account=None), dict(extra=True), dict(closeVersion='invalid')]:
                self.assertEqual(self.request('POST', path, dict(body, **changes), headers)[0], 400)
            for suffix in ['&host=local', '&side=x', '&view=native']:
                self.assertEqual(self.request('POST', path + suffix, body, headers)[0], 400)
            handler.assert_not_called()
            self.assertEqual(self.request('POST', path, body, headers)[0], 200)
            self.assertEqual(handler.call_args.args[2:], (action, body))
            handler.reset_mock()
