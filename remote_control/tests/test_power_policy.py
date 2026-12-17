import unittest

from remote_control.power_policy import Decision, Status, decide_power


class PowerPolicyTests(unittest.TestCase):
    def decide(self, state="OFF", desired_on=True, age=0, received=100,
               now=101, valid=True, connected=True, busy=False):
        return decide_power(desired_on=desired_on,
                            status=Status(state, valid, age, received),
                            now=now, device_connected=connected,
                            command_in_flight=busy)

    def test_only_toggle_when_change_needed(self):
        self.assertEqual(self.decide(), Decision.SEND_TOGGLE)
        self.assertEqual(self.decide(state="RUNNING"), Decision.ALREADY_SET)
        self.assertEqual(self.decide(state="RUNNING", desired_on=False), Decision.SEND_TOGGLE)
        self.assertEqual(self.decide(desired_on=False), Decision.ALREADY_SET)

    def test_no_control_without_confirmed_current_status(self):
        for kwargs in ({"connected": False}, {"busy": True}, {"valid": False},
                       {"age": -1}, {"age": 29000}, {"now": 99},
                       {"state": "STARTUP"}, {"state": "COOLING"},
                       {"state": "UNKNOWN"}):
            with self.subTest(kwargs=kwargs):
                self.assertEqual(self.decide(**kwargs), Decision.REJECT)

    def test_missing_status_is_rejected(self):
        self.assertEqual(decide_power(desired_on=True, status=None, now=1,
                                      device_connected=True, command_in_flight=False),
                         Decision.REJECT)

    def test_non_finite_timestamps_are_rejected(self):
        for kwargs in ({'now': float('nan')}, {'now': float('inf')},
                       {'age': float('nan')}, {'received': float('nan')}):
            with self.subTest(kwargs=kwargs):
                self.assertEqual(self.decide(**kwargs), Decision.REJECT)


if __name__ == "__main__":
    unittest.main()
