"""Measure private member lookup while a different synthetic rollout grows."""
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT), str(ROOT / 'tests')]
from test_session_management import SessionManagementHttp


def measure():
    test = SessionManagementHttp('test_member_projection_is_after_the_same_authorized_host_page')
    try:
        test.setUp()
        headers = test.login()
        query = '/api/sessions?scope=host&host=local&source=all&archived=false&offset=0'
        directory = test.home/'sessions'
        directory.mkdir()
        trigger = directory/'growing.jsonl'
        with closing(sqlite3.connect(test.home/'state_5.sqlite')) as db, db:
            db.execute('ALTER TABLE threads ADD COLUMN rollout_path TEXT')
            for n in range(49, 150):
                path = trigger if n == 149 else directory/f'{n}.jsonl'
                event = dict(type='event_msg', timestamp='2026-01-01T00:00:00Z', payload=dict(type='user_message'))
                path.write_text(json.dumps(event)+'\n')
                db.execute('UPDATE threads SET rollout_path=? WHERE updated_at=?', (str(path), n))
        with trigger.open('a') as stream:
            stream.write(json.dumps(dict(type='response_item', payload='a'*(2**21)))+'\n')
            stream.write((json.dumps(dict(type='response_item', payload='b'*4000))+'\n')*1024)
        page = test.request('GET', query, headers=headers)[2]
        member = page['sessions'][3]
        assert member['lastUserInputAt'] == '2026-01-01T00:00:00Z'
        store = test.bridge.store
        original = store.last_user_input
        reads = []

        def timed(path, identifier):
            start = time.monotonic_ns()
            value = original(path, identifier)
            reads.append(time.monotonic_ns()-start)
            return value

        store.last_user_input = timed
        for pair in range(20):
            for change in [True, False]:
                if not change:
                    assert test.request("GET", query, headers=headers)[2]["sessions"] == page["sessions"]
                for projection in [pair % 2, 1 - pair % 2]:
                    if change:
                        with trigger.open('a') as stream:
                            stream.write('{"type":"response_item"}\n')
                    path = query + ('&member=' + member['id'] if projection else '')
                    reads.clear()
                    start = time.monotonic_ns()
                    status, fields, data = test.request('GET', path, headers=headers)
                    elapsed = time.monotonic_ns()-start
                    assert status == 200 and page['complete'] == data['complete']
                    assert data['sessions'] == ([member] if projection else page['sessions'])
                    print(json.dumps(dict(pair=pair, projection=projection, changed=change, visits=len(reads),
                                          scan_us=sum(reads)//1000, elapsed_us=elapsed//1000,
                                          size=int(fields['Content-Length']))))
    finally:
        test.doCleanups()


if __name__ == '__main__':
    measure()
