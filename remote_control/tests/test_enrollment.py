import concurrent.futures
from contextlib import closing
import pathlib
import sqlite3
import tempfile
import unittest

from remote_control.enrollment import EnrollmentError, EnrollmentStore


class EnrollmentTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = pathlib.Path(self.tmp.name) / 'devices.sqlite'
        self.store = EnrollmentStore(self.path)

    def test_claim_once_and_verify_device_and_owner(self):
        key, code = self.store.provision('device', now=100)
        self.assertTrue(self.store.authenticate_device('device', key))
        self.assertFalse(self.store.authenticate_device('device', 'wrong'))
        self.store.claim('device', code, 'alice', now=101)
        self.assertTrue(self.store.is_owner('device', 'alice'))
        self.assertFalse(self.store.is_owner('device', 'bob'))
        with self.assertRaises(EnrollmentError):
            self.store.claim('device', code, 'bob', now=102)
        with self.assertRaises(EnrollmentError):
            self.store.provision('device', now=102)
        with closing(sqlite3.connect(self.path)) as db:
            row = db.execute('SELECT device_key_hash, claim_hash FROM enrolled_devices').fetchone()
        self.assertNotEqual(row[0], key.encode())
        self.assertIsNone(row[1])

    def test_expired_and_invalid_codes(self):
        _, code = self.store.provision('device', now=100, lifetime_seconds=10)
        with self.assertRaises(EnrollmentError):
            self.store.claim('device', 'incorrect', 'alice', now=101)
        with self.assertRaises(EnrollmentError):
            self.store.claim('device', code, 'alice', now=110)
        self.assertFalse(self.store.is_owner('device', 'alice'))

    def test_concurrent_claim_has_one_winner(self):
        _, code = self.store.provision('device', now=100)
        def attempt(owner):
            try:
                self.store.claim('device', code, owner, now=101)
                return True
            except EnrollmentError:
                return False
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            self.assertEqual(sum(pool.map(attempt, ['alice', 'bob'])), 1)


if __name__ == '__main__':
    unittest.main()
