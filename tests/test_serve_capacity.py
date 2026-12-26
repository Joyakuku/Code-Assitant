"""A fresh TCP owner and live worker are required on every Serve connection."""
from contextlib import nullcontext
import ctypes
from ctypes import wintypes
import socket
import struct
import sys
import unittest
from unittest.mock import Mock, patch

from bridge.platforms.windows import serve


@unittest.skipUnless(sys.platform == 'win32', 'Windows owner table')
class ServeCapacityTests(unittest.TestCase):
    def query(self, replies):
        seen = []
        def read(buf, length, sort, family, table, reserved):
            self.assertEqual((sort, family, table, reserved), (False, socket.AF_INET, 4, 0))
            size = ctypes.cast(length, ctypes.POINTER(wintypes.DWORD)).contents
            seen.append(size.value)
            code, data = replies.pop(0)
            if isinstance(data, bytes):
                self.assertLessEqual(len(data), size.value)
                ctypes.memmove(buf, data, len(data))
                size.value = len(data)
            else:
                size.value = data
            return code
        patcher = patch.object(serve, '_tcp_query', return_value=read)
        patcher.start()
        self.addCleanup(patcher.stop)
        return seen

    @staticmethod
    def table(pid):
        address = socket.inet_aton('127.0.0.1')
        return struct.pack('<I', 1) + serve._ROW.pack(
            5, address, struct.pack('!H', 1234), address, struct.pack('!H', 5678), pid)

    def test_each_connection_rechecks_the_owner_even_for_identical_ports(self):
        seen = self.query([(0, self.table(41)), (0, self.table(42)), (0, self.table(41))])
        conn = Mock(family=socket.AF_INET)
        conn.getpeername.return_value = ('127.0.0.1', 1234)
        conn.getsockname.return_value = ('127.0.0.1', 5678)
        with patch.object(serve, '_control', side_effect=lambda: nullcontext(object())) as opening, \
                patch.object(serve, '_service_pid', return_value=41) as pid, \
                patch.object(serve, 'pipe_alive', side_effect=[True, False]):
            serve.verify_proxy(conn)
            for _ in range(2):
                with self.assertRaises(PermissionError):
                    serve.verify_proxy(conn)
            self.assertEqual((opening.call_count, pid.call_count), (3, 3))
        self.assertEqual(seen, [32768] * 3)

    def test_growing_tables_retry_with_space_but_do_not_keep_a_shared_buffer(self):
        seen = self.query([(122, 50000), (122, 60000), (0, self.table(21)), (0, self.table(22))])
        first = serve._tcp_table()
        self.assertEqual(bytes(serve._tcp_table()), self.table(22))
        self.assertEqual(bytes(first), self.table(21))
        self.assertEqual(seen, [32768, 54096, 64096, 32768])

    def test_invalid_sizes_and_unbounded_growth_are_rejected(self):
        for replies in ([(122, 16 * 1024 * 1024 + 1)], [(122, 32768)], [(5, 30000)],
                        [(0, 0)], [(0, 3)], [(0, 32769)], [(122, n) for n in range(40000, 80000, 10000)]):
            with self.subTest(replies=list(replies)):
                self.query(replies)
                with self.assertRaises(OSError):
                    serve._tcp_table()
                self.assertEqual(replies, [])
