import json
import unittest

from scripts.perf.peer_path import interval, snapshot


class PathSample(unittest.TestCase):
    def test_unique_active_peer_and_local_only_output(self):
        peer = dict(ID='synthetic-identity', HostName='harmony-bridge', Online=True, Active=True,
                    RxBytes=10, TxBytes=20, CurAddr='synthetic-address', Relay='synthetic-region')
        def read(**values):
            return snapshot({'Peer': {'one': dict(peer, **values)}})
        self.assertIsNone(snapshot({'Peer': {'one': peer, 'other': peer}}))
        a = read()
        self.assertEqual(interval(a, read(RxBytes=17, TxBytes=39)), dict(path='direct', rx=7, tx=19))
        self.assertEqual(interval(a, read(CurAddr=''))['path'], 'unknown')
        self.assertEqual(interval(a, read(PeerRelay='synthetic-peer'))['path'], 'unknown')
        self.assertNotIn('synthetic', json.dumps(interval(a, read())))
        for b in [read(ID='another'), read(Active=False), read(Online=False), read(HostName='other'),
                  read(RxBytes=5), read(TxBytes=False), read(TxBytes=-1), None]:
            self.assertEqual(interval(a,b), dict(path='unknown', rx=None, tx=None))
