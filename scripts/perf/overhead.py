"""Measure optional timing on synthetic requests to an isolated Unix socket only."""
import json
import os
import random
import resource
import sys
import threading
import time
from pathlib import Path

sys.path[:0] = [str(Path.cwd()), str(Path.cwd() / 'tests')]
from test_download_ranges import DownloadHttpTests


def sample():
    DownloadHttpTests.setUpClass()
    case = DownloadHttpTests()
    case.setUp()
    try:
        auth = case.login()
        rng = random.Random(1216)
        for iteration in range(105):
            order = [False, True]
            rng.shuffle(order)
            for detail in order:
                headers = dict(auth)
                if detail:
                    headers['X-Bridge-Sample'] = f'{iteration:016x}'
                start = time.monotonic_ns()
                status, response, data = case.get(headers, '/api/display-preferences')
                elapsed = (time.monotonic_ns() - start) / 1e6
                if status != 200 or ('X-Bridge-Sample' in response) != detail:
                    raise RuntimeError('wrong response')
                if iteration >= 5:
                    print(json.dumps(dict(iteration=iteration-5, detail=detail, elapsed=elapsed,
                                          size=len(data), fds=len(os.listdir('/proc/self/fd')),
                                          threads=threading.active_count(),
                                          rssKiB=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss)))
    finally:
        case.tearDown()
        DownloadHttpTests.tearDownClass()


if __name__ == '__main__':
    sample()
