"""Private pipe for delivery.cjs. Only the temporary Unix gateway and desktop fixture."""
from contextlib import ExitStack
import json
from pathlib import Path
import secrets
import sys
import time
from urllib.parse import urlsplit, parse_qs
from uuid import UUID

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT), str(ROOT / 'tests')]
from test_bridge import HttpTests, IntegrationTests, THREAD


def clock():
    return time.monotonic_ns() // 1000


def require(condition):
    if not condition:
        raise ValueError('fixture invariant')


class Trial:
    def __init__(self, stack):
        self.http = http = HttpTests()
        stack.callback(http.doCleanups)
        http.setUp()
        self.desktop = desktop = IntegrationTests()
        stack.callback(desktop.doCleanups)
        desktop.setUp()
        stack.callback(desktop.tearDown)
        http.server.bridge = desktop.bridge
        (desktop.root / 'config.toml').write_text(
            '[model_providers.custom-api]\nbase_url="fixture"\nexperimental_bearer_token="fixture"\n')
        view = desktop.bridge.view(THREAD)
        self.account = desktop.bridge._draft_account_identity(view)
        require(view['connected'] and self.account and view['cwd'] == '/workspace')
        self.headers = http.login()
        self.sync = http.server.auth.session_sync
        self.accepted = []
        fixture = desktop.fixture
        send = fixture.send

        def observe(message):
            if message.get('method') == 'thread-follower-start-turn' and message.get('resultType') == 'success':
                self.accepted.append(clock())
            send(message)

        fixture.send = observe
        self.receipt = None
        self.stage = 0

        self.stream = None
        self.observers = set()
        stack.callback(self.retire)

    def retire(self):
        self.disconnect()
        self.http.server.updates.close()
        for observer in self.observers:
            observer.join(timeout=2)
            require(not observer.is_alive())

    def disconnect(self):
        if self.stream:
            broker = self.http.server.updates
            with broker.lock:
                self.observers.update(source.thread for source in broker.sources.values())
            response, connection = self.stream
            self.stream = None
            response.close()
            connection.close()
        return dict(closed=clock())

    def subscribe(self, packet):
        require(not self.stream and packet['csrf'] == self.headers['X-CSRF-Token'])
        require(packet['subscribe'] == {'specs': [
            dict(kind='session', provider='codex', entry='', host='local', id=THREAD)]})
        connection = self.http.private_connection(4)
        try:
            connection.request('POST', '/api/updates', json.dumps(packet['subscribe']),
                               {**self.headers, 'Origin': self.http.origin, 'Content-Type': 'application/json'})
            response = connection.getresponse()
            require(response.status == 200 and response.getheader('Content-Type') == 'text/event-stream')
            self.stream = response, connection
            return self.event()
        except Exception:
            connection.close()
            raise

    def event(self):
        response, _ = self.stream
        for _ in range(3):
            line = response.readline(130)
            require(response.readline(3) == b'\n')
            if line == b': heartbeat\n':
                continue
            require(line == b'data: {"changed":[0],"unavailable":[]}\n')
            return dict(frame=line.decode('ascii') + '\n', read=clock())
        raise ValueError('no change event')

    def request(self, packet):
        path = packet['path']
        url = urlsplit(path)
        query = parse_qs(url.query)
        base = '/api/sessions/' + THREAD
        require(not url.scheme and not url.netloc and not url.fragment and path.startswith('/api/'))
        route = {'/api/auth': 'auth', '/api/sessions': 'list', base + '/sync': 'sync',
                 base + '/delivery': 'lookup'}[url.path]
        body = packet.get('body')
        if route in ('lookup', 'sync'):
            require(query['host'] == ['local'])
        if route == 'sync':
            route, = query['mode']
            require(route in ('recent', 'body'))
        if route == 'lookup':
            require(query['gatewayId'] == [self.sync['gatewayId']] and query['account'] == [self.account])
            identifier, = query['id']
            require(str(UUID(identifier)) == identifier)
            if self.receipt:
                require(self.receipt == identifier)
        if body is not None:
            require(route == 'lookup' and not self.receipt and body['sessionId'] == THREAD
                    and body['id'] == identifier and body['mode'] == 'send'
                    and packet['csrf'] == self.headers['X-CSRF-Token'])
            self.receipt = identifier
            route = 'post'
        tag = secrets.token_hex(8)
        headers = {'Cookie': self.headers['Cookie'], 'X-Bridge-Sample': tag}
        if body is not None:
            headers['X-CSRF-Token'] = packet['csrf']
        start = clock()
        status, fields, data = self.http.request('POST' if body is not None else 'GET', path, body, headers)
        end = clock()
        require(status == 200)
        token, *sample = fields['X-Bridge-Sample'].split(',')
        require(token == tag)
        received, verified, prepared, raw, encoded = map(int, sample)
        require(start <= received <= verified <= prepared <= end)
        frame = dict(route=route, request=tag, start=start, received=received, verified=verified,
                     prepared=prepared, end=end, raw=raw, encoded=encoded)
        if route == 'post':
            self.check_owner(body)
            require(data['id'] == identifier and data['status'] == 'accepted')
            frame['accepted'] = self.accepted[0]
            require(verified <= frame['accepted'] <= prepared)
        if route == 'lookup':
            require(data['status'] == ('accepted' if self.receipt else 'notFound'))
        return dict(frame=frame, data=data)

    def check_owner(self, body):
        fixture = self.desktop.fixture
        calls = [r for r in fixture.requests if r['method'] == 'thread-follower-start-turn']
        require(len(calls) == len(self.accepted) == 1)
        call, = calls
        turn = call['params']['turnStart']
        request = turn['request']
        require(call['targetClientId'] == 'owner' and call['params']['conversationId'] == THREAD
                and request['threadId'] == THREAD and request['clientUserMessageId'] == self.receipt
                and turn['context']['inheritThreadSettings'] and 'modelProvider' not in request
                and 'model' not in request and [i['text'] for i in request['input']] == [body['text']])
        self.content = request['input']

    def publish(self, final):
        require(len(self.accepted) == 1 and self.stage == int(final))
        self.stage += 1
        fixture = self.desktop.fixture
        text = '首段 🌏 **核对**\n\n' + (('正文 é 🪐\n\n' * 8200) + '```txt\nEND-Ω\n```' if final else '继续')
        fixture.state['turns'] = [{'turnId': 'native', 'status': 'completed' if final else 'inProgress', 'items': [
            {'type': 'userMessage', 'id': 'question', 'clientId': self.receipt, 'content': self.content},
            {'type': 'agentMessage', 'id': 'answer', 'phase': 'final_answer', 'text': text}]}]
        fixture.state['threadRuntimeStatus'] = {'type': 'idle' if final else 'active'}
        fixture.revision += 1
        session = self.desktop.bridge.session(THREAD)
        emitted = clock()
        fixture.snapshot()
        with session.condition:
            require(session.condition.wait_for(lambda: session.revision == fixture.revision, timeout=3))
        return dict(emitted=emitted, applied=clock(), text=text)


def serve():
    if sys.stdin.isatty() or sys.stdout.isatty() or Path.cwd() != ROOT:
        raise ValueError('use delivery.cjs from repository root')
    with ExitStack() as stack:
        current = None
        for line in sys.stdin:
            packet = json.loads(line)
            if 'begin' in packet:
                stack.close()
                current = Trial(stack)
                reply = dict(id=THREAD, sync=current.sync)
            elif 'subscribe' in packet:
                reply = current.subscribe(packet)
            elif 'disconnect' in packet:
                reply = current.disconnect()
            elif 'event' in packet:
                reply = current.event()
            elif 'final' in packet:
                reply = current.publish(packet['final'])
            elif 'finish' in packet:
                require(current.stage == 2 and len(current.accepted) == 1 and not current.desktop.opened_desktop.called)
                stack.close()
                current = None
                reply = dict(done=True)
            else:
                reply = current.request(packet)
            print(json.dumps(reply, separators=(',', ':')), flush=True)


if __name__ == '__main__':
    try:
        serve()
    except Exception as exc:
        # Do not include HTTP bodies, generated configuration or exception text.
        import traceback
        print(type(exc).__name__, [row.lineno for row in traceback.extract_tb(exc.__traceback__)
                                  if row.filename == __file__], file=sys.stderr)
        sys.exit(1)
