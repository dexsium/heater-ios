import pathlib
import tempfile
import unittest

from remote_control.bridge import AccessDenied, Bridge
from remote_control.command_ledger import CommandLedger
from remote_control.coordinator import Outcome
from remote_control.enrollment import EnrollmentStore


class BridgeIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        path = pathlib.Path(self.tmp.name)
        self.enrollment = EnrollmentStore(path / 'enrollment.sqlite')
        self.ledger = CommandLedger(path / 'ledger.sqlite')
        self.now = 100.0
        self.bridge = Bridge(self.enrollment, self.ledger, lambda: self.now)
        self.key, claim = self.enrollment.provision('heater', now=self.now)
        self.enrollment.claim('heater', claim, 'alice', now=self.now)

    def test_owner_device_and_command_flow(self):
        b = self.bridge
        with self.assertRaises(AccessDenied):
            b.connect_device('heater', 'wrong')
        session = b.connect_device('heater', self.key)
        self.assertTrue(b.report('heater', session, 'OFF', True, 0))
        with self.assertRaises(AccessDenied):
            b.request_power('mallory', 'heater', 'cmd', True)
        self.assertEqual(b.request_power('alice', 'heater', 'cmd', True), (Outcome.SEND_ONCE, session))
        self.assertEqual(b.request_power('alice', 'heater', 'cmd', True)[0], Outcome.REPLAY)
        self.assertEqual(b.request_power('alice', 'heater', 'cmd2', False)[0], Outcome.REJECT)

    def test_reconnect_expiry_and_stale_session_fail_closed(self):
        b = self.bridge
        old = b.connect_device('heater', self.key)
        b.report('heater', old, 'OFF', True, 0)
        new = b.connect_device('heater', self.key)
        self.assertFalse(b.report('heater', old, 'OFF', True, 0))
        self.assertEqual(b.request_power('alice', 'heater', 'cmd', True)[0], Outcome.REJECT)
        b.report('heater', new, 'OFF', True, 0)
        self.now += 30
        self.assertEqual(b.request_power('alice', 'heater', 'cmd', True)[0], Outcome.REJECT)
        b.disconnect_device('heater', new)
        self.assertFalse(b.report('heater', new, 'OFF', True, 0))

    def test_bad_telemetry_is_rejected(self):
        b = self.bridge
        session = b.connect_device('heater', self.key)
        for value in (float('nan'), -1, True, 2**32):
            with self.subTest(value=value), self.assertRaises(ValueError):
                b.report('heater', session, 'OFF', True, value)


if __name__ == '__main__':
    unittest.main()
