import json
import pathlib
import tempfile
import threading
import unittest
import urllib.error
import urllib.request

from remote_control.bridge import Bridge
from remote_control.command_ledger import CommandLedger
from remote_control.enrollment import EnrollmentStore
from remote_control.local_api import LocalServer


class LocalAPITests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        path = pathlib.Path(self.tmp.name)
        enrollment = EnrollmentStore(path / 'enrollment.sqlite')
        self.key, claim = enrollment.provision('heater', now=100)
        enrollment.claim('heater', claim, 'alice', now=100)
        self.now = 100.0
        self.token = 'a' * 32
        self.server = LocalServer(Bridge(enrollment, CommandLedger(path / 'ledger.sqlite'), lambda: self.now),
                                  'alice', self.token)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.close_server)

    def close_server(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()

    def post(self, path, value, token=None):
        headers = {'Content-Type': 'application/json'}
        if token:
            headers['Authorization'] = 'Bearer ' + token
        url = f'http://127.0.0.1:{self.server.server_port}{path}'
        request = urllib.request.Request(url, data=json.dumps(value).encode(), headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=3) as response:
                return response.status, json.load(response)
        except urllib.error.HTTPError as error:
            return error.code, json.load(error)

    def test_device_telemetry_and_owner_access(self):
        self.assertEqual(self.post('/owner/status', {'device_id': 'heater'})[0], 403)
        self.assertEqual(self.post('/device/connect', {'device_id': 'heater', 'key': 'wrong'})[0], 403)
        code, result = self.post('/device/connect', {'device_id': 'heater', 'key': self.key})
        self.assertEqual(code, 200)
        session = result['session']
        self.assertEqual(self.post('/device/report', {'device_id': 'heater', 'session': session,
                         'state': 'OFF', 'radio_valid': True, 'radio_age_ms': 0})[0], 200)
        self.assertEqual(self.post('/owner/status', {'device_id': 'heater'}, self.token),
                         (200, {'online': True, 'state': 'OFF'}))
        self.now += 30
        self.assertEqual(self.post('/owner/status', {'device_id': 'heater'}, self.token),
                         (200, {'online': True, 'state': None}))

    def test_command_is_delivered_once_and_never_queued_for_reconnect(self):
        _, result = self.post('/device/connect', {'device_id': 'heater', 'key': self.key})
        session = result['session']
        report = {'device_id': 'heater', 'session': session, 'state': 'OFF',
                  'radio_valid': True, 'radio_age_ms': 0}
        self.post('/device/report', report)
        command = {'device_id': 'heater', 'command_id': 'first', 'desired_on': True}
        self.assertEqual(self.post('/owner/power', command, self.token), (200, {'result': 'send_once'}))
        poll = {'device_id': 'heater', 'session': session}
        self.assertEqual(self.post('/device/poll', poll),
                         (200, {'command': {'id': 'first', 'desired_on': True}}))
        self.assertEqual(self.post('/device/poll', poll), (200, {'command': None}))
        self.assertEqual(self.post('/owner/power', command, self.token), (200, {'result': 'replay'}))
        self.post('/device/disconnect', poll)
        _, reconnected = self.post('/device/connect', {'device_id': 'heater', 'key': self.key})
        self.assertEqual(self.post('/device/poll', {'device_id': 'heater', 'session': reconnected['session']}),
                         (200, {'command': None}))

    def test_expired_command_is_not_delivered(self):
        _, result = self.post('/device/connect', {'device_id': 'heater', 'key': self.key})
        session = result['session']
        self.post('/device/report', {'device_id': 'heater', 'session': session, 'state': 'OFF',
                                   'radio_valid': True, 'radio_age_ms': 0})
        self.post('/owner/power', {'device_id': 'heater', 'command_id': 'first', 'desired_on': True}, self.token)
        self.now += 3
        self.assertEqual(self.post('/device/poll', {'device_id': 'heater', 'session': session}),
                         (200, {'command': None}))

    def test_disconnect_before_poll_discards_command(self):
        _, result = self.post('/device/connect', {'device_id': 'heater', 'key': self.key})
        session = result['session']
        self.post('/device/report', {'device_id': 'heater', 'session': session, 'state': 'OFF',
                                   'radio_valid': True, 'radio_age_ms': 0})
        self.post('/owner/power', {'device_id': 'heater', 'command_id': 'first', 'desired_on': True}, self.token)
        self.post('/device/disconnect', {'device_id': 'heater', 'session': session})
        _, result = self.post('/device/connect', {'device_id': 'heater', 'key': self.key})
        self.assertEqual(self.post('/device/poll', {'device_id': 'heater', 'session': result['session']}),
                         (200, {'command': None}))


if __name__ == '__main__':
    unittest.main()
