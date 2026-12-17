import pathlib
import tempfile
import unittest

from remote_control.command_ledger import CommandLedger
from remote_control.coordinator import Coordinator, Outcome
from remote_control.power_policy import Status


class CoordinatorTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.ledger = CommandLedger(pathlib.Path(self.tmp.name) / 'ledger.sqlite')
        self.coordinator = Coordinator(self.ledger)
        self.status = Status('OFF', True, 0, 100)

    def test_session_and_telemetry_are_required(self):
        c = self.coordinator
        self.assertEqual(c.request_power('d', 'c1', True, 101)[0], Outcome.REJECT)
        c.connected('d', 's1')
        self.assertEqual(c.request_power('d', 'c1', True, 101)[0], Outcome.REJECT)
        self.assertFalse(c.observe('d', 'old', self.status))
        self.assertTrue(c.observe('d', 's1', self.status))
        self.assertEqual(c.request_power('d', 'c1', True, 101), (Outcome.SEND_ONCE, 's1'))
        self.assertEqual(c.request_power('d', 'c1', True, 101)[0], Outcome.REPLAY)
        self.assertEqual(c.request_power('d', 'c2', True, 101)[0], Outcome.REJECT)
        self.assertEqual(c.request_power('d', 'c3', False, 101)[0], Outcome.REJECT)

    def test_reconnect_discards_previous_telemetry(self):
        c = self.coordinator
        c.connected('d', 's1')
        c.observe('d', 's1', self.status)
        c.connected('d', 's2')
        c.disconnected('d', 's1')
        self.assertEqual(c.request_power('d', 'c1', True, 101)[0], Outcome.REJECT)
        self.assertFalse(c.observe('d', 's1', self.status))
        c.observe('d', 's2', self.status)
        self.assertEqual(c.request_power('d', 'c1', True, 101), (Outcome.SEND_ONCE, 's2'))

    def test_process_restart_loses_session_but_keeps_reservation(self):
        c = self.coordinator
        c.connected('d', 's1')
        c.observe('d', 's1', self.status)
        c.request_power('d', 'c1', True, 101)
        fresh = Coordinator(self.ledger)
        self.assertEqual(fresh.request_power('d', 'c2', True, 101)[0], Outcome.REJECT)
        fresh.connected('d', 's2')
        fresh.observe('d', 's2', self.status)
        self.assertEqual(fresh.request_power('d', 'c2', True, 101)[0], Outcome.REJECT)


if __name__ == '__main__':
    unittest.main()
