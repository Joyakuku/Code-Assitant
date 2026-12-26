"""Offline contract tests. Never connect to a real window, model or tablet."""
import base64
import hashlib
import json
import io
import select
import socket
import os
import struct
import sys
import zlib
from datetime import datetime, timezone
from pathlib import Path
import subprocess
import tempfile
import time
import threading
import unittest
from unittest.mock import patch, Mock
import uuid

from bridge.features.sessions import app_stream as stream, sketch
from bridge.platforms.linux import window_apps, window_source, window_video, window_release, window_control
from bridge.clients.manager import DesktopSessions
from bridge.clients.uploads import DesktopUploads
from bridge.clients.deepseek import web
import test_native_turn_control as controls
import private_workspace_http

PNG = base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=')
LABELS = [sketch.LABEL, '文字说明', '暂不提供']


class SketchIntegrity(unittest.TestCase):
    @staticmethod
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))

    def test_native_png_split_inside_a_scanline_and_filter_byte(self):
        header = PNG[:8] + self.chunk(b'IHDR', struct.pack('>IIBBBBB', 1, 2, 8, 6, 0, 0, 0))
        payload = zlib.compress(bytes([0, 15, 16, 17, 255, 4, 20, 21, 22, 255]))
        for split in range(len(payload)+1):
            sketch._validate_png(header + self.chunk(b'IDAT', payload[:split]) +
                                 self.chunk(b'IDAT', payload[split:]) + PNG[-12:])

    def test_damaged_and_oversized_images_never_reserve_submission(self):
        store = Mock()
        def image(raw):
            return PNG[:33] + self.chunk(b'IDAT', zlib.compress(raw)) + PNG[-12:]
        for data in (PNG[:33], PNG[:-1], PNG+b'x', PNG[:32]+b'x'+PNG[33:],
                     image(b'\x05ab'), image(b'\x00a'), image(bytes(1024 * 1024)),
                     PNG[:33]+self.chunk(b'IDAT', b'invalid')+PNG[-12:],
                     PNG[:33]+self.chunk(b'acTL', bytes(8))+PNG[33:]):
            with self.assertRaises(ValueError):
                sketch.save(store, 'scope', 'id', data)
        store.put.assert_not_called()

    def test_existing_receipt_needs_valid_pixels_even_with_matching_hash(self):
        store = Mock()
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)/'original.png'
            path.write_bytes(PNG[:33])
            store.get.return_value = dict(name='草图.png', image='image/png', size=33,
                sha256=hashlib.sha256(PNG[:33]).hexdigest(), localPath=str(path))
            with self.assertRaises(ValueError):
                sketch.save(store, 'scope', 'id', None)

    def test_original_question_clocks_can_shorten_but_never_renew_a_grant(self):
        old = int(time.time()) - 3600
        item = dict(type='agentMessage', id='i:1', questions=[{}])
        turn = dict(turnId='t:1', status='inProgress', items=[item], turnStartedAtMs=old*1000)
        with tempfile.TemporaryDirectory() as root:
            for index, value in enumerate((old, old*1000, datetime.fromtimestamp(old, timezone.utc).isoformat())):
                session = str(index)
                item.pop('timestamp', None)
                def seen(turns=()):
                    return sketch.first_seen(root, session, 'async:t:1:i:1', turns)
                self.assertGreater(seen([turn]), old + sketch.TTL)
                item['timestamp'] = value
                self.assertEqual(seen([turn]), old)
                self.assertEqual(seen(), old)
                item['timestamp'] = time.time()
                self.assertEqual(seen([turn]), old)


class ImageAnswer(unittest.TestCase):
    setUp = controls.TurnControl.setUp
    tearDown = controls.TurnControl.tearDown
    running = controls.TurnControl.running
    page = controls.NativeApproval.page
    prepare = controls.NativeFollowUp.prepare
    current = controls.NativeFollowUp.current

    def test_late_open_uses_original_completed_turn_and_preserves_text(self):
        self.prepare('question', False)
        old = int(time.time()) - sketch.TTL - 60
        with self.session.condition:
            state = self.session.state
            state['latestModel'] = 'gpt-6.3-astra'
            turn = state['turns'][-1]
            turn['items'][-1]['questions'] = [{'title':'形状？','options':LABELS}]
            turn['turnCompletedAtMs'] = old * 1000
            self.session.changed()
        page = self.page()
        proof = page['approvalVersions'][0]
        self.assertEqual(proof['expires'], old + sketch.TTL)
        self.assertFalse(proof['imageMessage'])
        self.assertNotIn('sketch', proof)
        self.assertTrue(page['requests'][0]['supported'])
        self.rpc.assert_not_called()

    def test_skipping_another_question_cannot_convert_a_multi_question_card(self):
        params = self.prepare('question', False)
        with self.session.condition:
            state = self.session.state
            state['latestModel'] = 'gpt-6.3-astra'
            item = state['turns'][-1]['items'][-1]
            item['questions'][0] = dict(title='形状？', options=LABELS)
            self.session.changed()
        self.current()
        self.bridge.reply_request(*self.args, dict(action='skip', questionId=params['questions'][1]['id']))
        page = self.page()
        self.assertEqual(len(page['requests'][0]['params']['questions']), 1)
        self.assertNotIn('sketch', page['approvalVersions'][0])
        self.rpc.assert_not_called()

    def test_desktop_checks_original_flags_before_image_upload(self):
        self.prepare('question', False)
        state = self.session.state
        item = state['turns'][-1]['items'][-1]
        with self.session.condition:
            state['latestModel'] = 'gpt-6.3-astra'
            item.update(delivery='async', questions=[dict(title='形状？', options=LABELS)])
            self.session.changed()
        proof = self.page()['approvalVersions'][0]
        grant = proof['sketch']
        sid, _, _, account = self.args
        for flags in (dict(multiSelect=True), dict(secret=True), dict(isSecret=True),
                      dict(readOnly=True), dict(canSkip=True), dict(allowCustom=False), {}):
            with self.subTest(flags=flags), self.session.condition:
                item.update(delivery='async' if flags else 'sync', questions=[dict(title='形状？', options=LABELS, **flags)])
                self.session.changed()
                self.assertNotIn('sketch', self.page()['approvalVersions'][0])
                with self.assertRaises(ValueError):
                    self.bridge.sketch_upload(sid, grant, account, str(uuid.uuid4()), PNG)
        self.rpc.assert_not_called()

    def test_desktop_sketch_model_scope(self):
        question = dict(question='图形？', options=[dict(label=label) for label in LABELS])
        request = dict(id='pending', params=dict(questions=[question]))
        for model in ('gpt-6.3-astra', 'gpt-6.2-astra', 'gpt-6.2-sol'):
            with self.subTest(model=model):
                self.assertIn('sketch', sketch.grant(request, 'v', model, time.time(), codex_desktop=True))
                self.assertNotIn('sketch', sketch.grant(request, 'v', model, time.time()))
        for model in ('gpt-6.3-astra-text', 'other/gpt-6.3-astra', 'gpt-6', None):
            self.assertNotIn('sketch', sketch.grant(request, 'v', model, time.time(), codex_desktop=True))

    def test_image_is_attached_to_the_original_question_once(self):
        self.prepare('question', True)
        with self.session.condition:
            state = self.session.state
            state['latestModel'] = 'gpt-6.3-astra'
            state['turns'][-1]['items'][-1]['questions'] = [{'title':'形状？','options':LABELS}]
            self.session.changed()
        params = self.current()
        sid, _, _, account = self.args
        proof = self.page()['approvalVersions'][0]
        self.assertFalse(proof['directImageResult'])
        grant, submission = proof['sketch'], str(uuid.uuid4())
        identifier = sketch.upload_id(grant,'device',account,submission)
        row = self.bridge.sketch_upload(sid,grant,account,identifier,PNG)
        self.assertEqual(row,self.bridge.sketch_upload(sid,grant,account,identifier,None))
        self.assertEqual(row['sha256'],hashlib.sha256(PNG).hexdigest())
        with self.assertRaises(ValueError):
            self.bridge.sketch_upload(sid,grant,'0'*64,identifier,PNG)
        body = dict(sketch=grant,submission=submission,answers={params['questions'][0]['id']:['见图 '+grant]})
        with self.assertRaises((ValueError,FileNotFoundError)):
            self.bridge.reply_request(*self.args,body,sketch_device='foreign')
        self.rpc.assert_not_called()
        self.assertEqual(self.bridge.reply_request(*self.args,body,sketch_device='device')['status'],'submitted')
        text, picture = self.rpc.call_args.args[2]['input']
        self.assertIn(grant,text['text'])
        self.assertIn('questionItemId',text['text'])
        self.assertEqual(picture['type'],'localImage')
        self.assertEqual(Path(picture['path']).read_bytes(),PNG)
        self.assertEqual(self.rpc.call_args.kwargs['expected_owner'],('original','desktop',0))
        try:
            self.bridge.reply_request(*self.args,body,sketch_device='device')
        except ValueError:
            pass
        self.rpc.assert_called_once()

    def test_private_listener_upload_confirm_and_dispatch(self):
        self.prepare('question',False)
        with self.session.condition:
            state = self.session.state
            state['latestModel'] = 'gpt-5.4'
            state['turns'][-1]['items'][-1]['questions'] = [
                {'title':'如何移动？','options':[sketch.ANNOTATE,*LABELS[1:]]}]
            self.session.changed()
        params = self.current()
        sid, request, version, account = self.args
        proof = self.page()['approvalVersions'][0]
        self.assertEqual(proof['baseImage'],'last-user-image')
        endpoint = private_workspace_http.workspace_fixture(self,self.bridge)
        login = endpoint.login()
        grant, submission = proof['sketch'], str(uuid.uuid4())
        path = (f'/api/sketch-upload?grant={grant}&account={account}&submission={submission}'
                f'&client=codex&sid={sid}&host=local')
        headers = {**login,'Content-Type':'application/octet-stream'}
        self.assertEqual(endpoint.exchange('POST',path,PNG,{**headers,'X-CSRF-Token':'missing'})[0],403)
        self.assertEqual(endpoint.exchange('POST',path,PNG,headers)[0],200)
        receipt = endpoint.request('GET',path,headers=login)
        self.assertEqual(receipt[2]['sha256'],hashlib.sha256(PNG).hexdigest())
        self.assertEqual(set(receipt[2]), {'sha256','size','image'})
        self.assertNotEqual(endpoint.request('GET',path,headers=endpoint.login())[0],200)
        self.rpc.assert_not_called()
        body = dict(requestId=request,version=version,account=account,response=dict(sketch=grant,
                    submission=submission,answers={params['questions'][0]['id']:['见图']}))
        result = endpoint.request('POST',f'/api/sessions/{sid}/reply-request?host=local',body,login)
        self.assertEqual(result[2]['status'],'submitted')
        data = self.rpc.call_args.args[2]['turnStart']['request']['input']
        self.assertEqual(Path(data[1]['path']).read_bytes(),PNG)
        self.rpc.assert_called_once()

    def test_private_stream_auth_and_scope(self):
        endpoint = private_workspace_http.workspace_fixture(self,self.bridge)
        endpoint.server.streams = stream.Streams(self.root)
        login = endpoint.login()
        path = '/api/app-stream'
        self.assertEqual(endpoint.request('GET',path,headers=login)[0],403)
        headers = {**login,'User-Agent':'BridgeMobile/2.2.3-HarmonyOS BridgeBuild/144'}
        with patch.object(window_source,'installed',return_value=[1,2,3,4]), \
                patch.object(window_source,'choose',side_effect=AssertionError('unexpected start')), \
                patch.object(window_source,'worker',side_effect=AssertionError('unexpected media')):
            self.assertEqual(endpoint.request('GET',path,headers=headers)[0],200)
            record = dict(action='register',app='mpv')
            self.assertEqual(endpoint.request('POST',path,record,{**headers,'X-CSRF-Token':''})[0],403)
            if not endpoint.server.streams.capabilities.watch:
                # The unsupported host advertises no media and refuses even
                # authenticated actions before any native command is examined.
                self.assertEqual(endpoint.request('POST',path,record,headers)[0],403)
                self.assertEqual(endpoint.request('GET',path+'/media',headers=headers)[0],403)
                self.assertEqual(endpoint.request('GET',path+'/input',headers=headers)[0],403)
                return
            self.assertEqual(endpoint.request('POST',path,record,headers)[0],400)
            endpoint.server.streams.registry.register('mpv')
            self.assertEqual([a['app'] for a in endpoint.request('GET',path,headers=headers)[2]['apps']],['mpv'])
            for extra in [dict(args=[]),dict(executable='/x'),dict(action='capture'),dict(action='input')]:
                self.assertEqual(endpoint.request('POST',path,dict(record,**extra),headers)[0],400)
            self.assertEqual(endpoint.request('GET',path+'/media',headers=headers)[0],403)
            permit = dict(action='permit',scope='fit',ticket='fake',width=1000,height=700)
            event = dict(action='pointer',access='fake',ticket='fake',seq=1,kind='move',x=1,y=0,deadline=1)
            for bad in [dict(permit,width=True),dict(permit,width=20000),dict(permit,scope='mouse'),
                        dict(event,x=1.5),dict(event,y=False),dict(event,seq=0),dict(event,id=20)]:
                self.assertEqual(endpoint.request('POST',path,bad,headers)[0],400)
            for valid in [permit,event]:
                self.assertEqual(endpoint.request('POST',path,valid,headers)[0],403)

    def test_private_listener_dsh_image_and_idempotent_receipt(self):
        endpoint = private_workspace_http.workspace_fixture(self,self.bridge)
        login = endpoint.login()
        # TurnControl.tearDown removes self.root before unittest cleanups.
        # Keep the connector database alive until its owner has closed.
        gateway_dir = tempfile.TemporaryDirectory(dir='.tmp')
        self.addCleanup(gateway_dir.cleanup)
        manager = DesktopSessions(Path(gateway_dir.name),gateway_running=True)
        self.addCleanup(manager.close)
        manager.config['enabled'] = {'deepseek': True}
        endpoint.server.desktop_sessions = manager
        endpoint.server.desktop_uploads = DesktopUploads(self.root/'dsh-uploads')
        adapter = Mock(manual=True,home=self.root,directory=self.root/'profiles/web/bridge',receipts_path=None,
                       credential='fixture',binding={'profile':'web','instanceId':'fixture'})
        manager.adapters['deepseek'] = adapter
        q = dict(id='q',question='标记位置',options=[{'label':s} for s in LABELS])
        raw = dict(id='r',sketchCreated=int(time.time()),needsInput=True,input=dict(questions=[q]))
        state = dict(version='a'*24,channel='b'*24,idle=False,live=True,sketchV1=True)
        detail = dict(session=dict(web=state,model='fixture/gpt-4o',id='s',requests=[raw],
                                   cwd=str(self.root),status='active'),messages=[],turns=[])
        web.project(detail)
        writes=[]
        def call(action,sid,body):
            self.assertEqual(sid,'s')
            if action=='detail':
                return detail
            self.assertEqual(action,'respond')
            writes.append(body)
            return {'status':'accepted'}
        adapter.call.side_effect=call
        account = web.identity(adapter,detail)
        grant, submission = state['versions'][0]['sketch'], str(uuid.uuid4())
        path = (f'/api/sketch-upload?grant={grant}&account={account}&submission={submission}'
                '&client=deepseek&sid=s&host=local')
        headers = {**login,'Content-Type':'application/octet-stream'}
        rid = str(uuid.uuid4())
        req = dict(id=rid,sketch=grant,submission=submission,webVersion=state['version'],webAccount=account,
                   requestId='r',sessionId='s',answers={'q':{'answers':['图中位置']}})
        with patch.object(manager,'_model_identity',return_value='fixture'):
            self.assertEqual(endpoint.exchange('POST',path,PNG,headers)[0],200)
            self.assertEqual(writes,[])
            for _ in range(2):
                result=endpoint.request('POST','/api/desktop-sessions/deepseek/respond',req,login)
                self.assertEqual(result[2],{'id':rid,'status':'accepted'})
        self.assertEqual(len(writes),1)
        self.assertEqual(writes[0]['sketch'],grant)
        self.assertEqual(base64.b64decode(writes[0]['resolvedImages'][0]['url'].split(',')[1]),PNG)

    def test_dsh_projection_and_scoped_content(self):
        state = {'live':True,'sketchV1':True,'idle':False,'version':'d'*24}
        question = dict(id='q',question='如何布置？',options=[{'label':label} for label in LABELS])
        raw = dict(id='r',sketchCreated=int(time.time()),needsInput=True,input=dict(questions=[question]))
        detail = dict(session=dict(web=state,model='fixture/gpt-4o',id='s',requests=[raw],cwd='/tmp'))
        web.project(detail)
        grant = state['versions'][0]['sketch']
        store = DesktopUploads(self.root)
        identifier = sketch.upload_id(grant,'client','a'*64,str(uuid.uuid4()))
        sketch.save(store.store,store.scope('deepseek','s'),identifier,PNG)
        with self.assertRaises((ValueError,FileNotFoundError)):
            store.resolve('deepseek','wrong',[identifier])
        images,files = store.resolve('deepseek','s',[identifier])
        self.assertFalse(files)
        self.assertEqual(base64.b64decode(images[0]['url'].split(',')[1]),PNG)
        body = dict(sketch=grant,webAccount='x',webVersion='d'*24,requestId='r',resolvedImages=images)
        with patch.object(web,'identity',return_value='x'):
            self.assertEqual(web.prepare(None,'respond','s',body,detail)['resolvedImages'],images)
            with self.assertRaises(ValueError):
                web.prepare(None,'respond','s',dict(body,requestId='other'),detail)
        for model,stamp in [('text-only',time.time()),('gpt-4o',time.time()-1801)]:
            result = sketch.grant(state['forms'][0],'v',model,stamp)
            self.assertNotIn('sketch',result)
            self.assertFalse(result['imageMessage'])
        question['options'] = ['not an option']
        self.assertFalse(sketch.grant(dict(id='r',params=raw['input']),'v','gpt-4o',time.time()))


@unittest.skipUnless(sys.platform == 'linux' and Path('/usr/bin/openssl').exists(),'Linux signing fixture')
class SignedWindow(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir='.tmp')
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.client = 'a'*64
        self.s = stream.Streams(tmp.name)
        self.addCleanup(self.s.close)
        self.key = self.root/'fixture'
        subprocess.run(['/usr/bin/openssl','genpkey','-algorithm','EC','-pkeyopt','ec_paramgen_curve:P-256',
                        '-out',self.key],check=True)
        self.pub = subprocess.check_output(['/usr/bin/openssl','pkey','-in',self.key,'-pubout','-outform','DER'])
        self.pin = [1,2,3,1234567890123456789]
        for name,value in [('installed',self.pin),('choose',[([1,2,3,'4'],'title')]),('worker',None)]:
            mock = patch.object(window_source,name,return_value=value)
            setattr(self,name,mock.start())
            self.addCleanup(mock.stop)
        self.data = dict(key=base64.b64encode(self.pub).decode(),operation=str(uuid.uuid4()),
                         app='mpv',levels=[0,2,5,7],codec='hevc',window='')
        self.s.registry.register('mpv')
        self.choose.assert_not_called()
        self.worker.assert_not_called()

    def request(self):
        row=self.s.challenge(self.client,'gateway',self.data)
        signature=subprocess.check_output(['/usr/bin/openssl','dgst','-sha256','-sign',self.key],
                                          input=row['message'].encode())
        self.assertEqual(json.loads(row['message'])[4],stream.pin_id(self.pin))
        return dict(challenge=row['challenge'],signature=base64.b64encode(signature).decode())

    def test_first_view_needs_no_device_record_and_leaves_old_records_untouched(self):
        root = self.s.registry.root
        def snapshot():
            return {f.name: f.read_bytes() for f in root.iterdir()}
        before = snapshot()
        self.assertEqual(set(before), {'apps.json', '.edit.lock', 'revision-mpv.json'})
        row = self.s.challenge(self.client, 'gateway', self.data)
        self.assertEqual(set(row), {'challenge', 'message'})
        self.assertEqual(before, snapshot())
        self.choose.assert_not_called()
        self.worker.assert_not_called()
        for name in ('tablet-'+self.client, 'pending-'+hashlib.sha256(self.pub).hexdigest()):
            (root/name).write_bytes(b'legacy')
        before = snapshot()
        self.s.start(self.client, self.request(), lambda: True)
        self.assertEqual(before, snapshot())
        self.worker.assert_not_called()

    def test_compositor_failure_reports_only_safe_reason_to_owner(self):
        self.choose.side_effect = window_source.WindowUnavailable('compositor', 'private path')
        with self.assertRaises(window_source.WindowUnavailable):
            self.s.start(self.client, self.request(), lambda: True)
        query = dict(action='status', operation=self.data['operation'])
        self.assertEqual(self.s.control(self.client, query), dict(state='closed', reason='compositor'))
        self.assertEqual(self.s.control('other', query), dict(state='unknown'))
        self.assertIsNone(self.s.live)
        self.worker.assert_not_called()

    def test_restart_impact_tracks_only_the_current_operation(self):
        req = self.request()
        self.assertEqual(self.s.restart_impact(), {})
        opening = []
        def choose(*_):
            opening.append(self.s.restart_impact())
            return [([1, 2, 3, '4'], 'private title')]
        self.choose.side_effect = choose
        self.s.start(self.client, req, lambda: True)
        expected = {'应用串流': [self.data['operation']]}
        self.assertEqual(opening, [expected])
        self.assertEqual(self.s.restart_impact(), expected)
        self.s.close()
        self.assertEqual(self.s.restart_impact(), {})
        self.worker.assert_not_called()

    def interaction(self, ticket, scope='mouse', width=0, height=0):
        req = self.s.control(self.client,dict(action='permit',ticket=ticket,scope=scope,width=width,height=height))
        fields = json.loads(req['message'])
        self.assertEqual(fields[:12],['interact-v1','gateway',self.client,'mpv',stream.pin_id(self.pin),
                         self.data['operation'],self.s.live['generation'],stream.pin_id([1,2,3,'4']),
                         scope,width,height,req['challenge']])
        signature = subprocess.check_output(['/usr/bin/openssl','dgst','-sha256','-sign',self.key],
                                            input=req['message'].encode())
        return dict(action='grant',ticket=ticket,challenge=req['challenge'],signature=base64.b64encode(signature).decode())

    def test_input_upgrade_ack_replay_and_disconnect_keep_video(self):
        endpoint = private_workspace_http.workspace_fixture(self)
        endpoint.server.streams = self.s
        login = endpoint.login()
        self.client = endpoint.server.auth.key(login['Cookie'].split('=',1)[1])
        ticket = self.s.start(self.client,self.request(),lambda:True)['ticket']
        proc = self.s.live['proc'] = Mock()
        proc.poll.return_value = None
        headers = {**login, 'User-Agent':'BridgeMobile/2.2.3-HarmonyOS BridgeBuild/144',
                   'Origin':private_workspace_http.gateway.ORIGIN,
                   'Connection':'Upgrade', 'Upgrade':'websocket', 'Sec-WebSocket-Version':'13',
                   'Sec-WebSocket-Key':base64.b64encode(os.urandom(16)).decode(),
                   'Sec-WebSocket-Protocol':'cmb-input-v1, '+login['X-CSRF-Token'],
                   'X-Stream-Ticket':ticket}
        path = '/api/app-stream/input'
        with patch.object(window_control,'enable') as enable, patch.object(window_control,'send') as send:
            grant = self.s.control(self.client,self.interaction(ticket))
            self.assertEqual(grant['inputProtocol'],1)
            headers['X-Stream-Access'] = grant['access']
            for field in ('X-CSRF-Token','X-Stream-Ticket','X-Stream-Access','Origin','Sec-WebSocket-Protocol'):
                self.assertEqual(endpoint.exchange('GET',path,headers={**headers,field:'invalid'})[0],403,field)
            conn = private_workspace_http.PrivateConnection(endpoint.socket_path)
            self.addCleanup(conn.close)
            conn.request('GET',path,headers=headers)
            reader = conn.sock.makefile('rb')
            self.addCleanup(reader.close)
            self.assertIn(b' 101 ',reader.readline())
            while True:
                line = reader.readline()
                self.assertTrue(line)
                if line == b'\r\n':
                    break
            def write(op,data):
                mask = b'1234'
                conn.sock.sendall(bytes([128+op,128+len(data)])+mask+
                                  bytes(v^mask[i%4] for i,v in enumerate(data)))
            self.assertEqual(reader.read(5),b'\x81\x030,0')
            self.assertEqual(endpoint.exchange('GET',path,headers=headers)[0],403)
            with self.assertRaises(PermissionError):
                self.s.control(self.client,dict(action='pointer',ticket=ticket,access=grant['access']))
            write(9,b'ping')
            self.assertEqual(reader.read(6),b'\x8a\x04ping')
            move = json.dumps([1,'move',3,-4,int(time.time()*1000)+240]).encode()
            write(1,move)
            op,n = reader.read(2)
            self.assertEqual(op,129)
            self.assertRegex(reader.read(n),rb'^1,[0-9]+$')
            write(1,move)
            self.assertEqual(reader.read(1),b'')
            send.assert_called_once()
            self.assertIsNotNone(self.s.live)
            self.assertNotIn('channel', self.s.live)
            self.assertEqual(endpoint.exchange('GET',path,headers=headers)[0],403)
            enable.return_value.close.assert_called_once()

    def test_mouse_io_does_not_block_renew_or_revocation(self):
        ticket = self.s.start(self.client,self.request(),lambda:True)['ticket']
        proc = self.s.live['proc'] = Mock()
        proc.poll.return_value = None
        proc.stdin.write.side_effect = len
        with patch.object(window_control,'enable'), patch.object(window_source,'metrics',return_value={}):
            access = self.s.control(self.client,self.interaction(ticket))['access']
            proc.poll.return_value = 1
            with self.assertRaises(PermissionError):
                self.s.attach_input(self.client,ticket,access)
            proc.poll.return_value = None
            disconnect = Mock()
            item, pointer = self.s.attach_input(self.client,ticket,access,disconnect)
            entered, resume = threading.Event(),threading.Event()
            def stalled(*args, **kwargs):
                entered.set()
                resume.wait(2)
            errors = []
            def run():
                try:
                    self.s.input_event(item,pointer,1,'move',1,1,int(time.time()*1000)+240)
                except PermissionError:
                    errors.append('revoked')
            with patch.object(window_control,'send',side_effect=stalled):
                thread = threading.Thread(target=run)
                thread.start()
                try:
                    self.assertTrue(entered.wait(1))
                    self.assertTrue(self.s.lock.acquire(timeout=.3))
                    self.s.lock.release()
                    result = self.s.control(self.client,dict(action='renew-control',ticket=ticket,
                        access=access,slow=False,idr=False,displayHz=120,decoded=1))
                    self.assertTrue(result['controlling'])
                    self.s.control(self.client,dict(action='release',ticket=ticket,access=access))
                    disconnect.assert_called_once()
                finally:
                    resume.set()
                    thread.join(1)
            self.assertEqual(errors,['revoked'])
            self.assertIs(item,self.s.live)
            self.assertFalse(self.s.input_current(item,pointer))

    def test_mouse_deadline_and_focus_failure(self):
        ticket = self.s.start(self.client,self.request(),lambda:True)['ticket']
        proc = self.s.live['proc'] = Mock()
        proc.poll.return_value = None
        with patch.object(window_control,'enable'), patch.object(window_control,'send',side_effect=PermissionError) as send:
            for delta in (-50,800,230):
                access = self.s.control(self.client,self.interaction(ticket))['access']
                item, pointer = self.s.attach_input(self.client,ticket,access)
                with self.assertRaises(PermissionError):
                    self.s.input_event(item,pointer,1,'move',1,1,int(time.time()*1000)+delta)
                self.s.detach_input(item,pointer)
                self.assertIs(item,self.s.live)
                self.assertNotIn('access',item)
            send.assert_called_once()

    def test_congestion_cuts_bitrate_first_and_active_input_holds_promotion(self):
        q = stream.Quality.startup([0,2,5,7])
        q.interactive = True
        for _ in range(10):
            q.observe(False,120,60,1,dict(sampled=120,encoded=60))
        self.assertEqual((q.level,q.rate),(5,10000))
        q.observe(False,120,60,1,dict(sampled=120,encoded=60),congested=True)
        self.assertEqual((q.level,q.rate),(5,7500))
        self.assertIn('发送阻塞',q.reason)
        q.interactive = False
        for _ in range(5):
            q.observe(False,120,60,1,dict(sampled=120,encoded=60))
        self.assertEqual(q.level,2)

    def test_control_requires_active_media_fresh_key_and_one_use_consent(self):
        view = self.request()
        ticket = self.s.start(self.client,view,lambda:True)['ticket']
        with self.assertRaises(PermissionError):
            self.interaction(ticket)
        proc = self.s.live['proc'] = Mock()
        proc.poll.return_value = None
        with patch.object(window_control,'enable') as enable, patch.object(window_control,'send') as send:
            request = self.interaction(ticket)
            with self.assertRaises(PermissionError):
                self.s.control(self.client,dict(request,signature=view['signature']))
            enable.assert_not_called()
            request = self.interaction(ticket)
            with self.assertRaises(PermissionError):
                self.s.control('other',request)
            access = self.s.control(self.client,request)['access']
            with self.assertRaises(PermissionError):
                self.s.control(self.client,request)
            event = dict(action='pointer',ticket=ticket,kind='left',x=0,y=0,seq=1,
                         deadline=int(time.time()*1000)+600,access=access)
            with self.assertRaises(PermissionError):
                self.s.control(self.client,dict(event,access=ticket))
            self.assertEqual(self.s.control(self.client,event),dict(seq=1))
            for bad in [event,dict(event,seq=2)]:
                with self.assertRaises(PermissionError):
                    self.s.control(self.client,bad)
            enable.return_value.close.assert_called_once()
            send.assert_called_once()
            self.assertIsNotNone(self.s.live)

    def test_pointer_expiry_release_unknown_and_session_end(self):
        ticket = self.s.start(self.client,self.request(),lambda:True)['ticket']
        proc = self.s.live['proc'] = Mock()
        proc.poll.return_value = None
        proc.stdin.write.side_effect = len
        with patch.object(window_control,'enable') as enable, patch.object(window_control,'send') as send:
            for reason in ('expired','pause','release','lost','stop'):
                access = self.s.control(self.client,self.interaction(ticket))['access']
                feedback = dict(action='renew-control',ticket=ticket,access=access,decoded=2,
                                displayHz=60,slow=False,idr=False)
                self.assertTrue(self.s.control(self.client,feedback)['controlling'])
                event = dict(action='pointer',ticket=ticket,kind='move',seq=1,x=-5,y=6,
                             deadline=int(time.time()*1000)+600,access=access)
                if reason=='expired':
                    event['deadline'] -= 800
                elif reason=='pause':
                    self.s.live['access_until'] = 0
                    self.assertFalse(self.s.control(self.client,feedback)['controlling'])
                elif reason=='release':
                    self.s.control(self.client,dict(action='release',ticket=ticket,access=access))
                elif reason=='lost':
                    send.side_effect = BrokenPipeError()
                else:
                    self.s.close()
                with self.assertRaises(PermissionError):
                    self.s.control(self.client,event)
            send.assert_called_once()
            self.assertEqual(enable.return_value.close.call_count,5)

    def test_tracking_consumes_one_key_per_stable_size_and_preserves_mouse(self):
        ticket = self.s.start(self.client,self.request(),lambda:True)['ticket']
        proc = self.s.live['proc'] = Mock()
        proc.poll.return_value = None
        with patch.object(window_control,'enable'), patch.object(window_control,'resize',return_value=((900,600),False)) as resize:
            mouse = self.s.control(self.client,self.interaction(ticket))['access']
            req = dict(action='resize',ticket=ticket,width=900,height=600,
                       deadline=int(time.time()*1000)+1000,resizeKey=mouse)
            with self.assertRaises(PermissionError):
                self.s.control(self.client,req)
            key = self.s.control(self.client,self.interaction(ticket,'follow',600,900))['resizeKey']
            self.assertEqual(self.s.live['access'],mouse)
            self.s.live['resized'] -= 1
            reply = self.s.control(self.client,dict(req,resizeKey=key))
            self.assertNotEqual(reply['resizeKey'],key)
            for bad in [key,mouse]:
                with self.assertRaises(PermissionError):
                    self.s.control(self.client,dict(req,resizeKey=bad))
            self.s.control(self.client,dict(ticket=ticket,action='unfollow',resizeKey=reply['resizeKey']))
            with self.assertRaises(PermissionError):
                self.s.control(self.client,dict(req,resizeKey=reply['resizeKey']))
            key = self.s.control(self.client,self.interaction(ticket,'follow',600,900))['resizeKey']
            self.s.live['resized'] -= 1
            with self.assertRaises(PermissionError):
                self.s.control(self.client,dict(req,resizeKey=key,deadline=0))
            self.assertNotIn('resize_key',self.s.live)
            self.assertEqual(resize.call_count,3)

    def test_window_fit_and_restore_never_use_current_focus_or_change_other_ids(self):
        ticket = self.s.start(self.client,self.request(),lambda:True)['ticket']
        proc = self.s.live['proc'] = Mock()
        proc.poll.return_value = None
        row = dict(id=2,pid=3,app_id='mpv',workspace_id=9,is_focused=False,is_floating=False,
                   layout=dict(window_size=[1262,1374]))
        actions = []
        def request(sock,reader,body):
            if isinstance(body,dict):
                actions.append(body['Action'])
                return 'Handled'
            return {body:{'Windows':[row],'Workspaces':[dict(id=9,output='head')],
                          'Outputs':{'head':dict(logical=dict(width=2560,height=1440))},
                          'OverviewState':dict(is_open=False)}[body]}
        with patch.object(window_source,'compositor',side_effect=lambda:(socket.socket(socket.AF_UNIX),1)), \
             patch.object(window_source,'unlocked'), patch.object(window_source,'process',return_value=('4',self.pin)), \
             patch.object(window_control,'_request',side_effect=request), patch.object(window_control,'enable') as enable:
            fit = self.interaction(ticket,'fit',1600,1000)
            self.assertEqual(self.s.control(self.client,fit),dict(width=2198,height=1374,restoreWidth=1262,restoreHeight=1374))
            self.assertEqual(actions,[dict(SetWindowWidth=dict(id=2,change=dict(SetFixed=2198)))])
            with self.assertRaises(PermissionError):
                self.s.control(self.client,fit)
            row['layout']['window_size'] = [2198,1374]
            self.s.control(self.client,self.interaction(ticket,'fit',1000,1600))
            row['layout']['window_size'] = [859,1374]
            self.s.close()
            self.s = stream.Streams(self.root)
            self.addCleanup(self.s.close)
            self.data['operation'] = str(uuid.uuid4())
            opened = self.s.start(self.client,self.request(),lambda:True)
            ticket = opened['ticket']
            self.assertEqual((opened['restoreWidth'],opened['restoreHeight']),(1262,1374))
            proc = self.s.live['proc'] = Mock()
            proc.poll.return_value = None
            self.assertFalse(actions[-1].get('FocusWindow'))
            self.assertEqual(len(actions),2)
            result = self.s.control(self.client,self.interaction(ticket,'restore'))
            self.assertEqual(result['restoreWidth'],1262)  # app has not acknowledged it
            self.assertEqual(actions[-1],dict(SetWindowWidth=dict(id=2,change=dict(SetFixed=1262))))
            row['layout']['window_size'] = [1262,1374]
            result = self.s.control(self.client,self.interaction(ticket,'restore'))
            self.assertEqual(result['restoreWidth'],0)
            self.assertIsNone(self.s.registry.window_size('mpv',self.pin,[1,2,3,'4']))
            with self.assertRaises(ValueError):
                self.interaction(ticket,'restore')
            row['pid'] = 99
            with self.assertRaises(ValueError):
                self.s.control(self.client,self.interaction(ticket,'fit',300,500))
            self.assertEqual(len(actions),3)
            enable.assert_not_called()

    def test_original_dimensions_are_bound_to_single_window_and_registration(self):
        registry = self.s.registry
        identity = [1,2,3,'4']
        with patch.object(window_source,'boot_id',return_value='boot') as boot:
            registry.window_size('mpv',self.pin,identity,save=(900,600))
            self.assertEqual(registry.window_size('mpv',self.pin,identity,save=(450,700)),(900,600))
            for other in ([2,2,3,'4'],[1,3,3,'4'],[1,2,5,'4'],[1,2,3,'5']):
                self.assertIsNone(registry.window_size('mpv',self.pin,other))
            boot.return_value = 'new boot'
            self.assertIsNone(registry.window_size('mpv',self.pin,identity))
            boot.return_value = 'boot'
            registry.register('mpv',remove=True)
            registry.register('mpv')
            self.assertIsNone(registry.window_size('mpv',self.pin,identity))

    def test_pointer_packet_is_relative_and_releases_buttons_in_same_write(self):
        def packets(kind,x=0,y=0):
            data = window_control.Pointer.gesture(kind,x,y)
            result = []
            while data:
                obj,tag = struct.unpack_from('=II',data)
                length = tag>>16
                self.assertEqual(obj,5)
                result.append((tag&65535,struct.unpack('='+'i'*((length-8)//4),data[8:length])))
                data = data[length:]
            return result
        for kind,button in [('left',272),('right',273),('drag',272)]:
            parts = packets(kind,10,-10) if kind=='drag' else packets(kind)
            self.assertEqual([a[1:] for op,a in parts if op==2],[(button,1),(button,0)])
            self.assertEqual(parts[-1],(4,()))
        self.assertEqual(packets('move',-3,4)[0][1][1:],(-768,1024))
        self.assertEqual(packets('scroll',0,-2)[1][1][1:],(0,-7680,-2))
        self.assertEqual(packets('center')[0][1][1:],(1,1,2,2))
        for bad in [('down',0,0),('key',0,0),('left',1,0),('scroll',0,9),('move',0,4097)]:
            with self.assertRaises(ValueError):
                packets(*bad)

    def test_renew_uses_elapsed_time_and_cumulative_decode_counts(self):
        result = self.s.start(self.client, self.request(), lambda: True)
        item = self.s.live
        item['proc'] = Mock()
        item['proc'].poll.return_value = None
        item['proc'].stdin.write.side_effect = len
        with patch.object(window_source, 'metrics', return_value=dict(sampled=120, encoded=60)), \
             patch.object(time, 'monotonic_ns') as clock:
            for n in range(1, 8):
                clock.return_value = n * 1500000000
                item['proc'].window_span = ((n-2)*1500000, (n-1)*1500000)
                item['last'] = window_source.lease_clock() - 1.5
                status = self.s.control(self.client, dict(action='renew', ticket=result['ticket'],
                    decoded=60*n, displayHz=120, slow=False, idr=False))
                if n <= 3:
                    self.assertEqual(status['rate'], 10000)
                if n == 4:
                    self.assertLess(status['rate'], 10000)
                    self.assertEqual(status['level'], 5)
        self.assertEqual(status['level'], 7)
        self.assertIn('接收或解码不足', status['reason'])
        self.assertEqual(self.s.restart_impact(), {'应用串流': [self.data['operation']]})
        self.choose.assert_called_once()
        self.worker.assert_not_called()

    def test_renew_matches_previous_window_and_ignores_delayed_feedback(self):
        result = self.s.start(self.client, self.request(), lambda: True)
        item = self.s.live
        proc = item['proc'] = Mock()
        proc.poll.return_value = None
        proc.stdin.write.side_effect = len
        counts = [0, 60, 0, 60, 0, 0, 0]
        with patch.object(window_source, 'metrics') as meter, patch.object(time, 'monotonic_ns') as clock:
            for n, delta in enumerate(counts, 1):
                clock.return_value = n * 1000000000
                item['last'] = window_source.lease_clock() - 1
                proc.window_span = ((n-2)*1000000, (n-1)*1000000) if n < 6 else (1,1000001)
                meter.return_value = dict(sampled=160, encoded=60) if n in (3,5,6,7) else {}
                response = self.s.control(self.client, dict(action='renew', ticket=result['ticket'],
                    decoded=sum(counts[:n]), displayHz=120, slow=False, idr=False))
                self.assertEqual(response['rate'], 10000)
                self.assertEqual(item['quality'].bad, 0)
                if n == 5:
                    self.assertEqual(item['quality'].good, 2)

    def test_signature_and_lease(self):
        req=self.request()
        self.choose.assert_not_called()
        with self.assertRaises(PermissionError):
            self.s.start(self.client,dict(req,signature='AAAA'),lambda:True)
        with self.assertRaises(PermissionError):
            self.s.start(self.client,req,lambda:True)
        self.choose.assert_not_called()
        req=self.request()
        result=self.s.start(self.client,req,lambda:True)
        with self.assertRaises(PermissionError):
            self.s.start(self.client,req,lambda:True)
        self.choose.assert_called_once()
        with self.assertRaises(PermissionError):
            self.s.media('other',result['ticket'])
        self.worker.assert_not_called()
        item=self.s.live
        item['until']=window_source.lease_clock()+4
        self.s.operations[item['op']]['until']=0
        self.s._expire()
        self.assertEqual(self.s.control(self.client,dict(action='status',operation=item['op']))['state'],'ready')
        item['until']=0
        with self.assertRaises(PermissionError):
            self.s.control(self.client,dict(action='renew',ticket=result['ticket']))
        self.s.close()
        with self.assertRaises(ValueError):
            self.request()

    def test_workbench_authorization_is_rechecked_before_media(self):
        allowed = Mock(return_value=True)
        result = self.s.start(self.client, self.request(), allowed)
        allowed.return_value = False
        with self.assertRaises(PermissionError):
            self.s.media(self.client, result['ticket'])
        self.worker.assert_not_called()
        self.assertIsNone(self.s.live)

    def test_revoked_during_verification_or_wrong_owner_cannot_open(self):
        req = self.request()
        with self.assertRaises(PermissionError):
            self.s.start('other', req, lambda: True)
        allowed = Mock(return_value=True)
        original = stream.verify
        def delayed(*args):
            allowed.return_value = False
            return original(*args)
        with patch.object(stream, 'verify', side_effect=delayed), self.assertRaises(ValueError):
            self.s.start(self.client, req, allowed)
        self.assertFalse(self.s.pending)
        self.choose.assert_not_called()
        self.worker.assert_not_called()

    def test_removal_during_verification_cannot_revive_after_registration(self):
        req = self.request()
        original = stream.verify
        def delayed(*args):
            self.s.registry.register('mpv',remove=True)
            self.s.registry.register('mpv',mode='add')
            return original(*args)
        with patch.object(stream, 'verify', side_effect=delayed):
            with self.assertRaises(ValueError):
                self.s.start(self.client, req, lambda: True)
        self.assertFalse(self.s.pending)
        self.assertIsNone(self.s.live)
        self.choose.assert_not_called()
        self.worker.assert_not_called()

    def test_verifying_challenge_cannot_be_claimed_twice_or_after_stop(self):
        req = self.request()
        original = stream.verify
        def delayed(*args):
            with self.assertRaises(PermissionError):
                self.s.start(self.client, req, lambda: True)
            self.s.control(self.client, dict(action='stop', operation=self.data['operation']))
            return original(*args)
        with patch.object(stream, 'verify', side_effect=delayed) as verify:
            with self.assertRaises(ValueError):
                self.s.start(self.client, req, lambda: True)
        verify.assert_called_once()
        self.choose.assert_not_called()
        self.worker.assert_not_called()

    def test_sleep_counts_against_lease_and_delayed_renew_cannot_reopen(self):
        result = self.s.start(self.client, self.request(), lambda: True)
        item = self.s.live
        expired = item['until'] + 10
        with patch.object(window_source, 'lease_clock', return_value=expired):
            self.assertFalse(self.s.valid(item))
            with self.assertRaises(PermissionError):
                self.s.control(self.client, dict(action='renew', ticket=result['ticket'],
                    slow=False, idr=False, displayHz=120, decoded=0))
            with self.assertRaises(PermissionError):
                self.s.media(self.client, result['ticket'])
        self.worker.assert_not_called()

    def test_renewal_expiring_while_authorization_is_checked_stays_closed(self):
        result = self.s.start(self.client, self.request(), lambda: True)
        item = self.s.live
        def delayed():
            item['until'] = 0
            return True
        item['allowed'] = delayed
        with self.assertRaises(PermissionError):
            self.s.control(self.client, dict(action='renew', ticket=result['ticket'],
                slow=False, idr=False, displayHz=120, decoded=0))
        self.assertIsNone(self.s.live)
        self.worker.assert_not_called()

    def test_wall_deadline_protects_signed_challenge_across_suspend(self):
        req = self.request()
        expiry = self.s.pending[req['challenge']]['expires']
        with patch.object(time, 'time', return_value=expiry):
            with self.assertRaises(ValueError):
                self.s.start(self.client, req, lambda: True)
        self.assertFalse(self.s.pending)
        self.choose.assert_not_called()

    def test_selection_requires_same_workbench_key_and_installation(self):
        self.choose.return_value = [([5, 7, 1, 'old'], 'A'), ([5, 8, 2, 'new'], 'B')]
        options = self.s.start(self.client, self.request(), lambda: True)['windows']
        self.data.update(window=options[0]['window'], operation=str(uuid.uuid4()))
        other = subprocess.check_output(['/usr/bin/openssl','genpkey','-algorithm','EC',
                                         '-pkeyopt','ec_paramgen_curve:P-256'])
        pub = subprocess.check_output(['/usr/bin/openssl','pkey','-pubout','-outform','DER'], input=other)
        with self.assertRaises(ValueError):
            self.s.challenge(self.client, 'gateway', dict(self.data, key=base64.b64encode(pub).decode()))
        with self.assertRaises(ValueError):
            self.s.challenge('other', 'gateway', self.data)
        self.installed.return_value = [1, 2, 3, 4]
        self.s.registry.register('mpv')
        with self.assertRaises(ValueError):
            self.request()
        self.choose.assert_called_once()
        self.worker.assert_not_called()

    def test_signed_selection_opens_only_the_requested_identity(self):
        rows = [([5, 7, 1, 'old'], 'A'), ([5, 8, 2, 'new'], 'B')]
        self.choose.return_value = rows
        options = self.s.start(self.client, self.request(), lambda: True)['windows']
        self.data.update(window=options[1]['window'], operation=str(uuid.uuid4()))
        self.choose.return_value = rows[1:]
        result = self.s.start(self.client, self.request(), lambda: True)
        self.assertIn('ticket', result)
        self.assertEqual(self.choose.call_args.args[2], rows[1][0])
        self.worker.assert_not_called()

    def test_media_private_listener_streams_before_eof_then_revokes(self):
        self.media_listener(False)

    def test_static_window_disconnect_invalidates_renewal_immediately(self):
        self.media_listener(True)

    def test_logout_before_first_frame_wakes_media_even_with_open_pipe(self):
        self.media_listener(False, mode='logout')

    def test_shutdown_before_first_frame_wakes_media_even_with_open_pipe(self):
        self.media_listener(False, mode='shutdown')

    def test_moving_stream_preserves_frames_and_concurrent_passive_chat(self):
        self.media_listener(False, mode='moving')

    def test_stalled_reader_does_not_queue_chat_or_stop_behind_media(self):
        self.media_listener(False, mode='stalled')

    def media_listener(self, disconnect, mode='static'):
        endpoint = private_workspace_http.workspace_fixture(self)
        endpoint.server.streams = self.s
        login = endpoint.login()
        self.client = endpoint.server.auth.key(login['Cookie'].split('=',1)[1])
        headers = {**login,'User-Agent':'BridgeMobile/2.2.3-HarmonyOS BridgeBuild/144'}
        root = '/api/app-stream'
        challenge = endpoint.request('POST',root,dict(self.data,action='challenge'),headers)[2]
        signed = subprocess.check_output(['/usr/bin/openssl','dgst','-sha256','-sign',self.key],
                                         input=challenge['message'].encode())
        proof = dict(action='start',challenge=challenge['challenge'],signature=base64.b64encode(signed).decode())
        result = endpoint.request('POST',root,proof,headers)[2]
        read, write = os.pipe()
        feedback, control = os.pipe()
        self.addCleanup(os.close,write)
        self.addCleanup(os.close,feedback)
        proc = Mock(stdout=os.fdopen(read,'rb',0),stdin=os.fdopen(control,'wb',0))
        closed = threading.Event()
        proc.terminate.side_effect = closed.set
        proc.poll.return_value = None
        self.worker.return_value = proc
        released = threading.Event()
        original_close = self.s.host.close_media
        def close_media(fd):
            original_close(fd)
            released.set()
        closer = patch.object(self.s.host, 'close_media', side_effect=close_media)
        close_fd = closer.start()
        self.addCleanup(closer.stop)
        request = {**headers, 'X-Stream-Ticket':result['ticket'], 'Origin':private_workspace_http.gateway.ORIGIN}
        if disconnect:
            request['X-Window-Geometry'] = '1'
        client = private_workspace_http.PrivateConnection(endpoint.socket_path)
        self.addCleanup(client.close)
        client.request('GET',root+'/media',headers=request)
        response = client.getresponse()
        self.addCleanup(response.close)
        self.assertEqual(response.status,200)
        self.assertEqual(response.getheader('Content-Type'),'application/octet-stream')
        self.assertEqual(self.worker.call_args.kwargs['geometry'], disconnect)
        def assert_released():
            self.assertTrue(released.wait(2))
            self.assertTrue(closed.wait(2))
            with self.s.lock:
                self.assertIsNone(self.s.live)
                self.assertTrue(proc.stdout.closed and proc.stdin.closed)
            close_fd.assert_called_once()
            proc.terminate.assert_called_once()
            self.worker.assert_called_once()
            with self.assertRaises(PermissionError):
                self.s.control(self.client,dict(action='renew',ticket=result['ticket'],
                    slow=False,idr=False,decoded=0,displayHz=120))
        if disconnect:
            response.close()
            client.close()
            assert_released()
            return
        if mode in ('logout', 'shutdown'):
            if mode == 'logout':
                endpoint.server.auth.logout(login['Cookie'].split('=',1)[1])
            else:
                endpoint.server.server_close()
            assert_released()
            self.assertEqual(response.read(), b'')
            return
        def frame(seq):
            body = bytes([seq % 256]) * (4096 - window_video.HEADER.size)
            return window_video.frame_header(result['generation'], 1, seq, seq * 1000,
                                              (2560,1440,120), 'hevc', seq == 1, len(body)) + body
        payload = frame(1)
        os.write(write,payload)
        self.assertEqual(response.read(len(payload)),payload)
        if mode == 'stalled':
            # Leave the real private socket unread. Fill the bounded send
            # buffer until backpressure also reaches the worker's pipe.
            os.set_blocking(write, False)
            for seq in range(2, 514):
                if not select.select([], [write], [], .05)[1]:
                    break
                self.assertEqual(os.write(write, frame(seq)), 4096)
            else:
                self.fail('media pipe never reached backpressure')
        # Chat must make progress without draining the video response.
        sid = '11111111-1111-4111-8111-111111111111'
        target = endpoint.server.bridge
        target.timeline_read = Mock(return_value=dict(meta=dict(id=sid, host='local', cwd='/fixture'),
                                                      rows=[], index=[], unchanged=[]))
        target.activate = Mock(side_effect=AssertionError('passive read activated a session'))
        reads = 1 if mode == 'stalled' else 12
        for seq in range(2, 2 + reads):
            if mode == 'moving':
                self.assertEqual(os.write(write, frame(seq)), 4096)
            status, _, page = endpoint.request('GET', f'/api/sessions/{sid}/sync?host=local&mode=recent&limit=50',
                                               headers=headers)
            self.assertEqual(status, 200)
            self.assertEqual(page['meta']['id'], sid)
            if mode == 'moving':
                self.assertEqual(response.read(4096), frame(seq))
        self.assertEqual(target.timeline_read.call_count, reads)
        target.activate.assert_not_called()
        proc.terminate.assert_not_called()
        self.assertEqual(endpoint.exchange('GET',root+'/media',headers=request)[0],403)
        self.assertEqual(endpoint.request('POST',root,dict(action='stop',operation=self.data['operation']),headers)[0],200)
        assert_released()
        if mode != 'stalled':
            self.assertEqual(response.read(),b'')

    def test_only_one_media_reader_and_revocation_reaps_the_worker(self):
        req = self.request()
        result = self.s.start(self.client,req,lambda:True)
        read, write = os.pipe()
        feedback, control = os.pipe()
        proc = Mock(stdout=os.fdopen(read,'rb',0),stdin=os.fdopen(control,'wb',0))
        proc.poll.return_value = None
        self.worker.return_value = proc
        self.addCleanup(os.close,write)
        self.addCleanup(os.close,feedback)
        ticket = result['ticket']
        item = self.s.media(self.client,ticket)
        self.addCleanup(os.close,item['media_fd'])
        with self.assertRaises(PermissionError):
            self.s.media(self.client,ticket)
        payload = window_video.HEADER.pack(b'CMB1',result['generation'],1,1,1000,2560,1440,120,1,1,7)
        os.write(write,payload)
        self.assertEqual(os.read(item['media_fd'],40),payload)
        self.s.control(self.client,dict(action='renew',ticket=ticket,slow=False,idr=True,decoded=1,displayHz=120))
        self.assertEqual(json.loads(os.read(feedback,512)),[1920,1080,60,10000,True])
        self.s.control(self.client,dict(action='remove',app='mpv'))
        proc.terminate.assert_called_once()
        self.assertFalse(self.s.valid(item))
        self.worker.assert_called_once()

    def test_broken_control_channel_closes_both_pipes(self):
        result = self.s.start(self.client,self.request(),lambda:True)
        read, write = os.pipe()
        feedback, control = os.pipe()
        os.close(feedback)
        self.addCleanup(os.close,write)
        proc = Mock(stdout=os.fdopen(read,'rb',0),stdin=os.fdopen(control,'wb',0))
        proc.poll.return_value = None
        self.worker.return_value = proc
        item = self.s.media(self.client,result['ticket'])
        self.addCleanup(os.close,item['media_fd'])
        with self.assertRaises(ValueError):
            self.s.control(self.client,dict(action='renew',ticket=result['ticket'],
                           slow=False,idr=False,decoded=0,displayHz=120))
        self.assertTrue(proc.stdin.closed and proc.stdout.closed)
        self.assertIsNone(self.s.live)

    def test_revoked_stale_and_cancelled_requests(self):
        req=self.request()
        self.s.pending[req['challenge']]['until']=0
        with self.assertRaises(PermissionError):
            self.s.start(self.client,req,lambda:True)
        req=self.request()
        with self.assertRaises(ValueError):
            self.s.start(self.client,req,lambda:False)
        req=self.request()
        self.s.control(self.client,dict(action='stop',operation=self.data['operation']))
        with self.assertRaises(PermissionError):
            self.s.start(self.client,req,lambda:True)
        self.choose.assert_not_called()
        self.worker.assert_not_called()

    def test_multiple_windows_require_a_second_signature_and_exact_owner(self):
        self.choose.return_value=[([5,7,1,'old'],'A'),([5,8,2,'new'],'B')]
        options=self.s.start(self.client,self.request(),lambda:True)['windows']
        self.worker.assert_not_called()
        self.data.update(window=options[1]['window'],operation=str(uuid.uuid4()))
        self.choose.return_value=[([5,8,2,'new'],'B')]
        self.s.start(self.client,self.request(),lambda:True)
        self.assertEqual(self.choose.call_args.args[2],[5,8,2,'new'])
        self.s.control(self.client,dict(action='remove',app='mpv'))
        self.assertIsNone(self.s.live)
        self.worker.assert_not_called()


class WindowContract(unittest.TestCase):
    @unittest.skipUnless(sys.platform == 'linux', 'Linux local niri')
    def test_local_compositor_checks_digest_permissions_and_replacement(self):
        with tempfile.TemporaryDirectory(dir='.tmp') as temp:
            home = Path(temp).resolve()
            folder = home/'.local/lib/niri-fixture'
            folder.mkdir(parents=True, mode=0o700)
            exe, manifest = folder/'niri', folder/'versions.sha256'
            exe.write_bytes(b'\x7fELFfixture')
            exe.chmod(0o700)
            row = hashlib.sha256(exe.read_bytes()).hexdigest()+'  '+str(exe)+'\n'
            manifest.write_text(row)
            manifest.chmod(0o600)
            with patch.object(Path, 'home', return_value=home):
                check = lambda: window_source._local_niri(exe, os.getuid())
                self.assertEqual(check()[1], exe.stat().st_ino)
                manifest.chmod(0o666)
                with self.assertRaises(ValueError):
                    check()
                manifest.chmod(0o600)
                manifest.write_text(row+row)
                with self.assertRaises(ValueError):
                    check()
                manifest.write_text(row)
                exe.rename(folder/'prior')
                exe.symlink_to(folder/'prior')
                with self.assertRaises(ValueError):
                    check()
                exe.unlink()
                exe.write_bytes(b'\x7fELFchanged')
                exe.chmod(0o700)
                with self.assertRaises(ValueError):
                    check()

    @unittest.skipUnless(sys.platform == 'linux', 'Linux local niri')
    def test_mismatched_niri_service_cannot_authorize_local_binary(self):
        with patch.object(Path, 'samefile', return_value=False), patch.object(subprocess, 'check_output',
                return_value='MainPID=1\nActiveState=active\n'), patch.object(window_source, '_local_niri') as local:
            with self.assertRaisesRegex(ValueError, '服务不匹配'):
                window_source._verify_compositor(os.getpid(), os.getuid())
            local.assert_not_called()

    def test_bounded_startup_and_recovery(self):
        for levels in ([0,1,2,5,6,7], [0,3,1,4,2,5,6,7]):
            q = stream.Quality.startup(levels)
            self.assertEqual((q.level, q.rate), (5, 10000))
            for _ in range(20):
                q.observe(False, 120, 0, 1, {})
            self.assertEqual((q.level, q.rate), (5, 10000))
            for expected in ([2,1,0] if levels[1] == 1 else [4,3,0]):
                old = q.rate
                fps = stream.LEVELS[q.level][2]
                for _ in range(q.cooldown):
                    q.observe(False, 120, fps, 1, dict(sampled=160, encoded=fps))
                self.assertEqual(q.level, expected)
                self.assertLessEqual(q.rate, old * 3 // 2)
            self.assertLess(q.rate, 50000)
            old = q.rate
            q.observe(True, 120, 1, 1, {}, lost=True)
            self.assertLess(q.rate, old)
            self.assertIn('等待关键帧', q.reason)
        self.assertEqual(stream.Quality.startup([0, 2]).level, 2)
        self.assertEqual(stream.Quality.startup([7]).rate, 4000)

    def test_short_scroll_pause_and_recovery_without_extra_source_fps(self):
        q = stream.Quality.startup([0,1,2,5,6,7])
        # Recorded source deltas. Decoder is simulated at parity, not measured.
        for seconds, frames, encoded in [(1.012541,115,45), (1.131309,174,65),
                                          (1.019675,151,58), (1.011698,162,61),
                                          (1.144998,141,53), (1.051851,0,0)]:
            q.observe(False,120,encoded,seconds,dict(sourceHz=160,
                sampled=round(frames/seconds),encoded=round(encoded/seconds)))
        self.assertEqual((q.level,q.rate), (5,10000))
        q = stream.Quality.startup([0,1,2,5,6,7])
        for n in range(q.cooldown):
            if n == 3:
                for _ in range(3):
                    q.observe(False,120,0,1,dict(sampled=0,encoded=0))
            q.observe(False,120,60,1,dict(sampled=150,encoded=60))
        self.assertEqual(q.level,2)
        q.rate = 8000
        for _ in range(q.cooldown):
            q.observe(False,120,60,1,dict(sampled=60,encoded=60))
        self.assertEqual((q.level,q.rate),(2,10000))
        for _ in range(4):
            q.observe(False,120,0,1,{})
        self.assertEqual((q.good,q.recover),(0,0))

    def test_motion_after_idle_does_not_spend_idle_frame_budget(self):
        for fps in (30,60,90,120):
            gate = window_video.Cadence()
            self.assertTrue(gate.accept(0, fps))
            accepted = [n for n in range(160) if gate.accept(3000000000 + n*6250000, fps)]
            self.assertEqual(len(accepted), fps)
            self.assertEqual(accepted[0], 0)
            self.assertEqual(gate.dropped, 160-fps)
            self.assertTrue(gate.accept(4000000000, 120))
            self.assertLessEqual(window_video.gop_frames(fps), fps/4)

    def test_quality_does_not_infer_headroom_from_static_or_low_cadence_content(self):
        q = stream.Quality([0, 1, 2, 5, 6])
        for n in range(5):
            q.observe(False, 120, 60, 1, dict(sampled=120, encoded=60))
        self.assertEqual(q.level, 1)
        self.assertIn('编码输出不足', q.reason)
        for count in (0, 1, 30, 60, 90):
            for _ in range(q.cooldown+1):
                q.observe(False, 120, count, 1, dict(sampled=count, encoded=count))
            self.assertEqual(q.level, 1)
        for _ in range(q.cooldown):
            q.observe(False, 120, 90, 1, dict(sampled=120, encoded=90))
        self.assertEqual(q.level, 0)
        for _ in range(6):
            q.observe(False, 120, 114, 1, dict(sampled=120, encoded=114))
        self.assertEqual(q.rate, 50000)
        for _ in range(6):
            q.observe(False, 120, 0, 1, {})
        self.assertEqual(q.level, 0)

    def test_smooth_mode_pressure_never_increases_pixel_throughput(self):
        smooth = [0, 3, 1, 4, 2, 5, 6, 7]
        for start in range(len(smooth)):
            for hz in (30, 60, 90, 120):
                q = stream.Quality(smooth[start:])
                w, h, f, _ = stream.LEVELS[q.level]
                for _ in range(5):
                    q.tick(True, hz)
                width, height, fps, _ = stream.LEVELS[q.level]
                self.assertLessEqual(fps, min(hz, f))
                if start + 1 < len(smooth):
                    self.assertLess(width * height * fps, w * h * f)
        q = stream.Quality(smooth)
        for expected in [3, 4, 5, 6, 7]:
            for _ in range(5):
                q.tick(True)
            self.assertEqual(q.level, expected)

    def test_quality_and_window_identity(self):
        q=stream.Quality([0,2,6])
        for _ in range(2):
            q.tick(True)
        self.assertLess(q.rate,50000)
        self.assertEqual(q.level,0)
        for _ in range(3):
            q.tick(True)
        self.assertEqual(q.level,2)
        for _ in range(q.cooldown):
            q.tick(False)
        self.assertEqual(q.level,0)
        rows=[dict(id=5,info=dict(props={'object.serial':99,'media.name':'niri-screen-cast-src','client.id':7})),
              dict(id=7,info=dict(props={'pipewire.sec.pid':8}))]
        self.assertEqual(window_video.serial_for(rows,5,8),99)
        with self.assertRaises(ValueError):
            window_video.serial_for(rows,5,9)
        with patch.object(window_source,'unlocked'),patch.object(window_source,'windows',return_value=[]), \
                patch.object(subprocess,'Popen',side_effect=AssertionError('launch')):
            with self.assertRaises(ValueError):
                window_source.choose('mpv',[],[1,2,3,'closed'],lambda:True)
            with self.assertRaises(ValueError):
                window_source.installed('/bin/sh')

    def test_idle_link_allows_buffer_replacement_but_never_follows_a_new_source(self):
        link = {'output-node-id':5,'input-node-id':9,'state':'paused'}
        rows = [dict(id=5,info=dict(props={'object.serial':99,'media.name':'niri-screen-cast-src','client.id':7})),
                dict(id=7,info=dict(props={'pipewire.sec.pid':8})),
                dict(id=9,info=dict(props={'client.id':10})),
                dict(id=10,info=dict(props={'pipewire.sec.pid':os.getpid()})),
                dict(id=11,type='PipeWire:Interface:Link',info=link)]
        watch = window_video.LinkWatch(5,99,8)
        with patch.object(subprocess,'check_output',side_effect=lambda *a,**k:json.dumps(rows)) as dump:
            self.assertTrue(watch.alive(0,0))
            self.assertTrue(watch.alive(3,1))
            self.assertTrue(watch.alive(4,2))
            dump.assert_not_called()
            self.assertTrue(watch.alive(4,3))
            link['state'] = 'active'
            self.assertTrue(watch.alive(4,3.5))
            self.assertTrue(watch.alive(4,25))
            rows[3]['info']['props']['pipewire.sec.pid'] += 1
            self.assertTrue(watch.alive(4,27))
            self.assertFalse(watch.alive(4,27.5))
            rows[0]['info']['props']['object.serial'] += 1
            with self.assertRaises(ValueError):
                watch.alive(4,28)

    def test_versioned_pipewire_identity_requires_matching_serial(self):
        identify = window_video.node_identity
        v2 = 'PipeWireStreamAddedV2'
        self.assertEqual(identify('PipeWireStreamAdded',(5,)),(5,None))
        self.assertEqual(identify(v2,({'node-id':5,'node-serial':99},)),(5,99))
        for bad in ((),(5,),({'node-id':5},),({'node-id':True,'node-serial':99},),
                    ({'node-id':5,'node-serial':0},),({'node-id':5,'node-serial':99},9)):
            with self.assertRaises(ValueError):
                identify(v2,bad)
        rows=[dict(id=5,info=dict(props={'object.serial':99,'media.name':'niri-screen-cast-src','client.id':7})),
              dict(id=7,info=dict(props={'pipewire.sec.pid':8}))]
        self.assertEqual(window_video.serial_for(rows,5,8,99),99)
        for snapshot,serial in [(rows,98),(rows+rows,99)]:
            with self.assertRaises(ValueError):
                window_video.serial_for(snapshot,5,8,serial)

    def test_window_clock_forwards_distinct_frames_with_frozen_or_reset_pts(self):
        try:
            import gi
            gi.require_version('Gst', '1.0')
            gi.require_version('GstVideo', '1.0')
            from gi.repository import Gst, GstVideo
        except (ImportError, ValueError):
            self.skipTest('GStreamer not installed')
        Gst.init(None)
        if not all(Gst.ElementFactory.find(n) for n in ('appsrc', 'appsink', 'videorate')):
            self.skipTest('GStreamer video elements not installed')
        pipe = Gst.parse_launch(
            'appsrc name=source is-live=true format=time caps="video/x-raw,format=RGBA,'
            'width=16,height=16,framerate=0/1,max-framerate=120/1" '
            '! videorate name=pace drop-only=true skip-to-first=true '
            '! video/x-raw,framerate=120/1 ! appsink name=out sync=false')
        self.addCleanup(pipe.set_state, Gst.State.NULL)
        src, sink = pipe.get_by_name('source'), pipe.get_by_name('out')
        # Virtual arrival clock, including a long pause and a burst.
        times = [0, 1000, 9000000, 20000000, 2000000000, 2020000000, 2040000000]
        stop = threading.Event()
        clock = window_video.WindowClock(Gst, iter(times).__next__, stop)
        self.assertTrue(clock.attach(src))
        self.assertNotEqual(pipe.set_state(Gst.State.PLAYING), Gst.StateChangeReturn.FAILURE)
        for i, pts in enumerate([0, 0, 0, 0, 0, 9000000, 0]):
            buf = Gst.Buffer.new_wrapped(bytes([i]) * 1024)
            GstVideo.buffer_add_video_meta(buf, GstVideo.VideoFrameFlags.NONE, GstVideo.VideoFormat.RGBA, 16, 16)
            buf.pts = buf.dts = pts
            buf.offset = i
            self.assertEqual(src.emit('push-buffer', buf), Gst.FlowReturn.OK)
        self.assertEqual(src.emit('end-of-stream'), Gst.FlowReturn.OK)
        received = []
        while sample := sink.emit('try-pull-sample', 500000000):
            buf = sample.get_buffer()
            self.assertIsNotNone(GstVideo.buffer_get_video_meta(buf))
            received.append((buf.extract_dup(0, 1)[0], buf.pts))
        self.assertTrue(sink.get_property('eos'))
        self.assertFalse(stop.is_set())
        self.assertEqual((clock.inputs, clock.invalid), (7, 5))
        self.assertEqual(received, [(i, times[i]) for i in (0, 2, 3, 4, 5, 6)])

    def test_offline_vfr_caps_change_keeps_one_source_and_drops_only(self):
        try:
            import gi
            gi.require_version('Gst','1.0')
            from gi.repository import Gst
        except (ImportError,ValueError):
            self.skipTest('GStreamer not installed')
        Gst.init(None)
        if not all(Gst.ElementFactory.find(n) for n in ('appsrc','appsink','videorate','videoconvertscale')):
            self.skipTest('GStreamer video elements not installed')
        levels = [(32,24,120),(24,18,60)]
        spec = ('appsrc name=src is-live=true format=time caps="video/x-raw,format=RGBA,width=16,height=16,'
                'framerate=0/1,max-framerate=120/1" ! videorate name=pace drop-only=true skip-to-first=true '
                '! videoconvertscale ! capsfilter name=target caps="' + window_video.output_caps(*levels[0],False) +
                '" ! appsink name=out sync=false max-buffers=1')
        pipe = Gst.parse_launch(spec)
        source = pipe.get_by_name('src')
        sink = pipe.get_by_name('out')
        upstream = []
        def record(pad, info):
            upstream.append(info.get_event().type)
            return Gst.PadProbeReturn.OK
        source.get_static_pad('src').add_probe(Gst.PadProbeType.EVENT_UPSTREAM, record)
        self.assertTrue(window_video.isolate_capture(pipe, Gst))
        stop = threading.Event()
        self.assertTrue(window_video.Cadence().attach(pipe, Gst, stop))
        self.addCleanup(pipe.set_state,Gst.State.NULL)
        self.assertNotEqual(pipe.set_state(Gst.State.PLAYING),Gst.StateChangeReturn.FAILURE)
        for i in range(8):
            if i==3:
                upstream.clear()
                pipe.get_by_name('target').set_property('caps',
                    Gst.Caps.from_string(window_video.output_caps(*levels[1],False)))
            # Resizing the actual source is independent of output changes.
            width = 12 if 1 <= i < 5 else 16
            if i in (1,5):
                source.set_property('caps',Gst.Caps.from_string(
                    f'video/x-raw,format=RGBA,width={width},height=16,framerate=0/1,max-framerate=120/1'))
            buf = Gst.Buffer.new_allocate(None,width*16*4,None)
            buf.pts,buf.duration = i*8333334,8333334
            self.assertEqual(source.emit('push-buffer',buf),Gst.FlowReturn.OK)
            if i not in (4,6):
                sample = sink.emit('try-pull-sample',500000000)
                self.assertIsNotNone(sample)
                self.assertEqual(sample.get_buffer().pts,buf.pts)
                self.assertTrue(window_video.matches(sample,levels[int(i>=3)]))
                self.assertFalse(window_video.matches(sample,levels[int(i<3)]))
        self.assertFalse(stop.is_set())
        self.assertNotIn(Gst.EventType.RECONFIGURE, upstream)
        self.assertTrue(sink.get_static_pad('sink').push_event(Gst.Event.new_latency(10000000)))
        self.assertIn(Gst.EventType.LATENCY, upstream)
        self.assertEqual(source.emit('end-of-stream'),Gst.FlowReturn.OK)
        self.assertIsNone(sink.emit('try-pull-sample',500000000))
        self.assertTrue(sink.get_property('eos'))

    def test_inactive_release_guard_only_stops_its_own_session(self):
        path = window_video.ROOT+'/Session/u17'
        with patch.object(subprocess,'run') as command:
            window_release.watch(':1.29',path,io.BytesIO(b'1'))
            for name,bad in [(window_video.BUS,path),(':1.29',path+'/Stream/u18')]:
                with self.assertRaises(ValueError):
                    window_release.watch(name,bad,io.BytesIO())
            command.assert_not_called()
            window_release.watch(':1.29',path,io.BytesIO())
            command.assert_called_once()
            args = command.call_args.args[0]
            self.assertIn(':1.29',args)
            self.assertIn(path,args)
            self.assertIn(window_video.BUS+'.Session.Stop',args)
        # Exercise only the normal acknowledged exit, without a bus call.
        child = window_release.guard(':1.29',path)
        with child:
            child.communicate(input=b'1',timeout=3)
            self.assertEqual(child.returncode,0)

    def test_private_sampling_feedback_and_known_refresh_ceiling(self):
        left,right = socket.socketpair()
        with left, right:
            left.setblocking(False)
            proc = Mock(stdin=left,window_feedback=bytearray(),window_stats={},window_prior=None)
            now = time.monotonic_ns()//1000
            packet = window_source.FEEDBACK.pack(now-1000000,6,5,60)
            right.sendall(packet[:11])
            self.assertEqual(window_source.metrics(proc),{})
            right.sendall(packet[11:]+window_source.FEEDBACK.pack(now,65,58,60))
            self.assertEqual(window_source.metrics(proc),dict(sampled=59,encoded=53,sourceHz=60))
            self.assertEqual(proc.window_span,(now-1000000,now))
            self.assertEqual(window_source.metrics(proc),{})
            self.assertIsNone(proc.window_span)
            right.sendall(window_source.FEEDBACK.pack(now+1000,66,59,60))
            with patch.object(time,'monotonic_ns',return_value=(now+3000000)*1000):
                self.assertEqual(window_source.metrics(proc),{})
            right.shutdown(socket.SHUT_WR)
            with self.assertRaises(BrokenPipeError):
                window_source.metrics(proc)
        q=stream.Quality([0,1,2,6])
        for _ in range(6):
            q.tick(False,120,False,60)
        self.assertEqual(q.level,0)
        for _ in range(5):
            q.tick(False,120,True,60)
        self.assertEqual(q.level,2)
        self.assertIn('采集源',q.reason)
        for _ in range(q.cooldown):
            q.tick(False,120,True,60)
        self.assertEqual(q.level,2)

    def test_worker_control_fragmentation_coalescing_and_close(self):
        parent, child = socket.socketpair()
        with parent, child:
            channel = window_video.ControlChannel(child.fileno())
            parent.sendall(b'[1]\n[2]\n[3')
            self.assertEqual(channel.initial(), [1])
            self.assertEqual(channel.read(), [2])
            self.assertIsNone(channel.read())
            parent.sendall(b']\n')
            self.assertEqual(channel.read(), [3])
            parent.shutdown(socket.SHUT_WR)
            with self.assertRaises(EOFError):
                channel.read()
        parent, child = socket.socketpair()
        with parent, child:
            parent.sendall(b'x'*1024)
            with self.assertRaises(ValueError):
                window_video.ControlChannel(child.fileno()).read()

    def test_nvenc_segments_preserve_time_across_reconfiguration(self):
        # Both samples refer to the same clock, even when their segments
        # have different PTS origins and reach appsink at different times.
        gst = Mock(CLOCK_TIME_NONE=2**64-1)
        segment = Mock()
        segment.format = gst.Format.TIME
        sample = Mock()
        sample.get_segment.return_value = segment
        buf = Mock(pts=3600000000000000)
        segment.to_running_time.return_value = 1000000000
        first = window_video.sample_time(sample,buf,5000000000,gst)
        segment.to_running_time.assert_called_with(gst.Format.TIME,buf.pts)
        segment.to_running_time.return_value = 8333000
        self.assertEqual(window_video.sample_time(sample,buf,6000000000,gst)-first,8333)
        segment.to_running_time.return_value = gst.CLOCK_TIME_NONE
        with self.assertRaises(ValueError):
            window_video.sample_time(sample,buf,6000000000,gst)

    def test_only_niri_drm_formats_reach_source_caps(self):
        caps = window_video.window_caps([
            dict(format='BGRx', modifier={'default':0, 'alt1':0, 'alt2':0x0300000000000012}),
            dict(format='BGRA', modifier=0),
            dict(format='NV12', modifier=42),
            dict(format='BGRA', modifier='untrusted ! fakesink'),
        ])
        self.assertIn('framerate=0/1', caps)
        self.assertTrue(caps.endswith('{XR24,XR24:0x0300000000000012,AR24}'))
        self.assertTrue(window_video.window_caps([]).endswith('{XR24,AR24}'))
        with self.assertRaises(ValueError):
            window_video.window_caps([dict(format='BGRx', modifier=i) for i in range(65)])

    def test_packet_contract(self):
        self.assertEqual(window_video.HEADER.size,40)
        for codec in ('avc','hevc'):
            for gpu in (True,False):
                spec=window_video.pipeline_spec(9,codec,2560,1440,120,50000,gpu)
                for key in ('target-object=9 ','drop-only=true','node.dont-fallback','max-size-buffers=1',
                            'resend-last=false','bframes=0','rc-lookahead=0','on-disconnect=none','node.dont-reconnect=(boolean)true'):
                    self.assertIn(key,spec)
                self.assertNotIn('ximagesrc',spec)


class LauncherTests(unittest.TestCase):
    def test_agent_catalog_pins_and_local_only_commands(self):
        import runpy
        import contextlib
        main = runpy.run_path('scripts/stream-app.py')['main']
        with tempfile.TemporaryDirectory() as root, patch.object(window_source,'installed',return_value=[1,2,3,4]) as installed, \
                patch.object(window_source,'choose',side_effect=AssertionError), \
                patch.object(window_source,'worker',side_effect=AssertionError), \
                patch.object(window_apps,'icon',return_value='icon'):
            r = stream.Registry(root)
            self.assertEqual(r.catalog(),[])
            self.assertEqual(main(r,['add','mpv'])['status'],'已新增')
            revision = r.revision('mpv')
            self.assertEqual(main(r,['add','mpv'])['status'],'已登记')
            self.assertEqual(r.revision('mpv'),revision)
            self.assertEqual([row['app'] for row in r.catalog()],['mpv'])
            installed.return_value = [2,3,4,5]
            with contextlib.redirect_stderr(io.StringIO()):
                for args in [['add','mpv'],['start','mpv'],['watch','mpv'],['add','/bin/sh'],['add','mpv','--args'],['add','https://x']]:
                    with self.assertRaises(SystemExit):
                        main(r,args)
            self.assertFalse(r.catalog()[0]['available'])
            self.assertEqual(main(r,['update','mpv'])['status'],'已更新')
            self.assertNotEqual(revision,r.revision('mpv'))
            installed.side_effect = FileNotFoundError()
            self.assertFalse(r.catalog()[0]['available'])
            self.assertEqual(main(r,['remove','mpv'])['status'],'已移除')
            self.assertEqual(r.catalog(),[])

    def test_quality_change_reorders_only_negotiated_levels_without_switching_stream(self):
        q=stream.Quality.startup([0,1,2,3,5,7])
        before=q.level,q.rate
        q.prefer('motion')
        self.assertEqual(q.levels,[0,3,1,2,5,7])
        self.assertEqual(before,(q.level,q.rate))
        q.prefer('clarity')
        self.assertEqual(q.levels,[0,1,2,3,5,7])
        with self.assertRaises(ValueError):
            q.prefer('new-codec')


    def test_system_desktop_candidates_reject_conflicts_and_untrusted_arguments(self):
        apps = window_apps
        with tempfile.TemporaryDirectory() as root, patch.object(apps,'DESKTOP',Path(root)), \
                patch.object(apps,'system_file',side_effect=lambda path,*args:path.resolve(strict=True)), \
                patch.dict(apps.EXTRA,{'test':('Fixture',root+'/gui',('a','b'))}):
            folder = Path(root)
            (folder/'gui').touch()
            entry = '[Desktop Entry]\nType=Application\nExec=gui %F\nIcon=fixture\n'
            (folder/'a.desktop').write_text(entry)
            self.assertEqual(apps.desktop('test'),('a','fixture'))
            (folder/'b.desktop').write_text(entry)
            with self.assertRaises(ValueError):
                apps.desktop('test')
            (folder/'b.desktop').unlink()
            for old,new in [('gui %F','gui --profile'),('gui %F','sh wrapper'),('fixture','../icon'),('fixture','https://invalid')]:
                (folder/'a.desktop').write_text(entry.replace(old,new))
                with self.assertRaises(ValueError):
                    apps.desktop('test')

    def test_mapped_frame_handles_short_writes_and_detailed_source_counters(self):
        data = bytearray()
        def short(fd, chunks):
            block = b''.join(chunks)[:3]
            data.extend(block)
            return len(block)
        with patch.object(os,'writev',side_effect=short):
            window_video.write_frame(1,b'12345',b'abcdefg')
        self.assertEqual(data,b'12345abcdefg')
        left,right = socket.socketpair()
        with left,right:
            left.setblocking(False)
            proc = Mock(stdin=left,window_feedback=bytearray(),window_detail=True,window_prior=None)
            now = time.monotonic_ns()//1000
            right.sendall(window_source.DETAIL.pack(now-1000000,10,5,120,14,2,0,0,0)+
                          window_source.DETAIL.pack(now,95,65,120,134,8,9000,12000,5000))
            self.assertEqual(window_source.metrics(proc),dict(sampled=85,encoded=60,sourceHz=120,
                arrivalHz=120,invalidPts=6,sourceGapUs=9000,pipelinePeakUs=12000,pipeWaitUs=5000))
            self.assertEqual(window_source.metrics(proc),{})
