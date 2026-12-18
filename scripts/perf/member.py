"""Compare representations on a private fixture, never using a real workspace."""
import json
from pathlib import Path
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
        page = test.request('GET', query, headers=headers)[2]
        assert len(page['sessions']) == 101
        member = page['sessions'][3]
        for pair in range(20):
            for projection in (pair % 2, 1 - pair % 2):
                path = query + ('&member=' + member['id'] if projection else '')
                start = time.monotonic_ns()
                status, fields, data = test.request('GET', path, headers=headers)
                elapsed = (time.monotonic_ns() - start) / 1e6
                assert status == 200 and page['complete'] == data['complete']
                assert data['sessions'] == ([member] if projection else page['sessions'])
                size = int(next(v for k, v in fields.items() if k.lower() == 'content-length'))
                print(json.dumps(dict(pair=pair, projection=projection, count=len(data['sessions']),
                                      bytes=size, elapsed_ms=round(elapsed, 3))))
    finally:
        test.doCleanups()


if __name__ == '__main__':
    measure()
