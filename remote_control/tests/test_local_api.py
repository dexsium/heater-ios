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
        self.assertEqual(self.post('/owner/power', {'device_id': 'heater'}, self.token)[0], 404)


if __name__ == '__main__':
    unittest.main()
