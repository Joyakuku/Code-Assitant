"""Run the gateway POST SSE handler on an in-memory request from ArkTS."""
import io
import json
import sys
import threading
from email.message import Message
from types import SimpleNamespace
from unittest.mock import patch
from urllib.parse import urlsplit

from bridge.api import updates
from bridge.api.httpd import private_target
from bridge.features.network.updates import UpdateBroker


request = json.load(sys.stdin)
expected, scenario = request['expected'], request['scenario']
url = urlsplit(request['url'])
assert request['method'] == 'POST' and private_target(url.path) == updates.PATH and not url.query
headers = Message()
for name, value in request['headers'].items():
    headers[name] = value
headers['Host'] = url.netloc
headers['Content-Length'] = str(len(request['content'].encode('utf-8')))
assert headers['Origin'] == 'https://' + url.netloc == 'https://fixture.example.ts.net'
assert headers['Cookie'] == 'session=fixture' and headers['X-CSRF-Token'] == 's' * 32
assert headers['Content-Type'] == 'application/json' and headers['Accept-Encoding'] == 'identity'
assert headers['Cache-Control'] == 'no-store'

auth = {'csrf': headers['X-CSRF-Token']}
step = 0
targets = []
resolved = []
family = request.get('family')
temporary = SimpleNamespace(id=family['temporary'], sequence=7359) if family else None
is_temporary = temporary is not None and temporary.id == expected['id']
broker = UpdateBroker(streams=1, sources=3 if family else 1)


# The gateway selects its real session probe. No desktop, CLI or stored login
# is available in this fixture. Only the expected passive calls can succeed.
def resolve_instance(provider, entry):
    assert provider == expected['provider'] and entry == expected['entry']
    resolved.append(entry)
    return manager


def enabled(client):
    assert client == (expected['entry'] or 'codex' if expected['provider'] == 'codex' else expected['provider'])


def for_host(host):
    assert host == expected['host']
    resolved.append(host)

    def find(sid):
        assert sid == expected['id']
        if is_temporary:
            targets.append(['temporary', sid])
            return temporary

    return SimpleNamespace(sync_watch_source=lambda sid: probe('codex', sid), host=host,
                           host_label='fixture', closed=False, side_chats=SimpleNamespace(find=find))


def probe(provider, sid):
    targets.append([provider, sid])
    assert provider == expected['provider'] and sid == expected['id']
    return lambda: 'private-version-never-sent', None, 1


manager = SimpleNamespace(require_enabled=enabled, resolve_instance=resolve_instance, sync_watch_source=probe)
server = SimpleNamespace(updates=broker, updates_closed=threading.Event(), hosts={url.netloc},
                         bridge=SimpleNamespace(for_host=for_host), desktop_sessions=manager,
                         auth=SimpleNamespace(config={'mode': 'password'}, key=lambda token: token, permitted=lambda ip: True,
                                              get=lambda token: None if scenario == 'revoke' and step == 1 else auth))


class Handler:
    path = private_target(url.path)
    wfile = io.BytesIO()
    response_headers = {}
    slots = 0
    connection = SimpleNamespace(settimeout=lambda seconds: None)

    def read_json(self):
        return json.loads(request['content'])

    def token(self):
        return 'fixture'

    def client(self):
        return {'ip': '127.0.0.1'}

    def send_response(self, status):
        self.status = status

    def headers_common(self):
        pass

    def send_header(self, key, value):
        self.response_headers[key] = value

    def end_headers(self):
        pass

    def release_request_slot(self):
        self.slots += 1

    def output(self, status, body):
        self.status = status
        self.wfile.write(json.dumps(body).encode('ascii'))


handler = Handler()
handler.headers = headers
handler.server = server
server.release_request_slot = handler.release_request_slot


# Step the same broker Source state that serve() observes, without spinning
# up workers or sleeping for real heartbeats. No sockets are opened.
class Clock:
    def wait(self, _delay):
        global step
        step += 1
        assert step <= 5
        source, = broker.sources.values()
        if step == 1:
            if is_temporary:
                server.auth.config['mode'] = 'none'
                try:
                    source.factory()
                except PermissionError:
                    assert targets.pop() == ['temporary', temporary.id]
                    assert resolved.pop() == expected['host']
                else:
                    raise AssertionError('Temporary source allowed without password protection')
                server.auth.config['mode'] = 'password'
            read, wait, _ = source.factory()
            if is_temporary:
                assert callable(wait) and read() == temporary.sequence
                temporary.sequence += 1
                assert read() == temporary.sequence
            else:
                assert read() == 'private-version-never-sent'
            source.publish()
        elif step == 2:
            source.publish(failed=True)
        elif step == 3:
            source.publish()
        elif step == 4 and family:
            # The other two topics change while this one remains silent.
            # Only a heartbeat can be emitted on the current connection.
            other = [dict(expected, id=sid) for sid in family.values() if sid != expected['id']]
            listener = threading.Event()
            peers = broker.acquire(other, lambda spec: None, listener, owner='fixture')
            try:
                assert len(broker.sources) == 3 and len(peers) == 2
                for _, peer in peers:
                    assert peer is not source and self not in peer.listeners
                    peer.publish()
                    assert listener.is_set() and not self.awake
                    listener.clear()
            finally:
                broker.release(peers, listener)
        elif step == 5:
            server.updates_closed.set()

    def clear(self):
        self.awake = False

    def set(self):
        self.awake = True


if scenario == 'capacity':
    assert broker.streams.acquire(blocking=False)
with patch.object(threading.Thread, 'start', autospec=True), \
        patch.object(updates, 'threading', SimpleNamespace(Event=Clock)), \
        patch.object(updates, 'time', SimpleNamespace(monotonic=lambda: 13 * step)), \
        patch.object(updates, '_has_input', lambda _: scenario == 'disconnect' and step == 1):
    updates.serve(handler, True, auth)
assert handler.close_connection and not broker.sources
if scenario == 'capacity':
    assert handler.status == 429 and not targets and not handler.slots
    broker.streams.release()
else:
    assert handler.status == 200 and handler.slots == 1
    assert handler.response_headers['Content-Type'] == 'text/event-stream'
    assert handler.response_headers['Connection'] == 'close'
    assert targets == [['temporary' if is_temporary else expected['provider'], expected['id']]]
    assert resolved == [expected['host'] if expected['provider'] == 'codex' else expected['entry']]
assert broker.streams.acquire(blocking=False)
broker.streams.release()
print(json.dumps({'status': handler.status, 'body': handler.wfile.getvalue().decode('ascii')}))
