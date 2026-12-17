import concurrent.futures
import pathlib
import tempfile
import unittest

from remote_control.command_ledger import CommandConflict, CommandLedger, DeviceBusy


class CommandLedgerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = pathlib.Path(self.tmp.name) / 'ledger.sqlite'
        self.ledger = CommandLedger(self.path)

    def test_replay_never_dispatches_even_after_reopen_and_resolution(self):
        self.assertTrue(self.ledger.reserve_dispatch('cmd1', 'heater', True))
        reopened = CommandLedger(self.path)
        self.assertFalse(reopened.reserve_dispatch('cmd1', 'heater', True))
        self.assertTrue(reopened.resolve('cmd1'))
        self.assertFalse(reopened.reserve_dispatch('cmd1', 'heater', True))
        self.assertTrue(reopened.reserve_dispatch('cmd2', 'heater', False))

    def test_unresolved_command_blocks_subsequent_command(self):
        self.ledger.reserve_dispatch('cmd1', 'heater', True)
        with self.assertRaises(DeviceBusy):
            self.ledger.reserve_dispatch('cmd2', 'heater', False)
        with self.assertRaises(CommandConflict):
            self.ledger.reserve_dispatch('cmd1', 'heater', False)

    def test_simultaneous_replays_only_reserve_once(self):
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(lambda _: self.ledger.reserve_dispatch('cmd1', 'heater', True), range(8)))
        self.assertEqual(results.count(True), 1)
        self.assertEqual(results.count(False), 7)

    def test_inputs(self):
        with self.assertRaises(ValueError):
            self.ledger.reserve_dispatch('', 'heater', True)
        with self.assertRaises(ValueError):
            self.ledger.reserve_dispatch('cmd', 'heater', 1)
        self.assertFalse(self.ledger.resolve('missing'))


if __name__ == '__main__':
    unittest.main()
