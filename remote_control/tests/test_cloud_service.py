import pathlib
import tempfile
import unittest

from aiohttp.test_utils import TestClient, TestServer

from remote_control.cloud_service import CloudService
from remote_control.command_ledger import CommandLedger
from remote_control.enrollment import EnrollmentStore


class CloudServiceTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        path = pathlib.Path(self.tmp.name)
        self.now = 100.0
        service = CloudService(EnrollmentStore(path / 'enrollment.sqlite'),
                               CommandLedger(path / 'ledger.sqlite'), 'x' * 43,
                               clock=lambda: self.now, wall=lambda: 100.0)
        self.client = TestClient(TestServer(service.app()))
        await self.client.start_server()
        self.headers = {'Authorization': 'Bearer ' + 'x' * 43}

    async def asyncTearDown(self):
        await self.client.close()
        self.tmp.cleanup()

    async def register(self):
        response = await self.client.post('/v1/devices', headers=self.headers)
        self.assertEqual(response.status, 200)
        return await response.json()

    async def test_authenticated_live_device_and_once_only_command(self):
        denied = await self.client.post('/v1/devices')
        self.assertEqual(denied.status, 401)
        device = await self.register()
        url = '/v1/device-channel/' + device['device_id']
        ws = await self.client.ws_connect(url, headers={'Authorization': 'Bearer ' + device['device_key']})
        await ws.send_json({'type': 'status', 'state': 'OFF', 'radio_valid': True, 'radio_age_ms': 0, 'radio_seq': 1})
        status_url = '/v1/devices/' + device['device_id'] + '/status'
        for _ in range(20):
            response = await self.client.get(status_url, headers=self.headers)
            if (await response.json()).get('state') == 'OFF':
                break
            import asyncio
            await asyncio.sleep(.01)
        else:
            self.fail('device telemetry not received')
        power_url = '/v1/devices/' + device['device_id'] + '/power'
        command = {'command_id': 'abcdefgh01234567', 'desired_on': True}
        response = await self.client.post(power_url, headers=self.headers, json=command)
        self.assertEqual(response.status, 202)
        self.assertEqual((await response.json())['result'], 'sent_unconfirmed')
        message = await ws.receive_json(timeout=2)
        self.assertEqual(message, {'type': 'power', 'id': command['command_id'], 'desired_on': True})
        response = await self.client.post(power_url, headers=self.headers, json=command)
        self.assertEqual((await response.json())['result'], 'replay')
        response = await self.client.post(power_url, headers=self.headers,
                                          json={'command_id': 'another012345678', 'desired_on': False})
        self.assertEqual((await response.json())['result'], 'reject')
        await ws.send_json({'type': 'command_sent', 'id': command['command_id'], 'radio_seq': 1})
        await ws.send_json({'type': 'status', 'state': 'RUNNING', 'radio_valid': True, 'radio_age_ms': 0, 'radio_seq': 2})
        import asyncio
        for _ in range(20):
            response = await self.client.post(power_url, headers=self.headers,
                                              json={'command_id': 'another012345678', 'desired_on': False})
            if (await response.json())['result'] == 'sent_unconfirmed':
                break
            await asyncio.sleep(.01)
        else:
            self.fail('confirmed radio state did not release command reservation')
        self.assertEqual((await ws.receive_json(timeout=2))['desired_on'], False)
        await ws.close()

    async def test_wrong_device_key_and_unknown_owner(self):
        device = await self.register()
        from aiohttp import WSServerHandshakeError
        with self.assertRaises(WSServerHandshakeError) as error:
            await self.client.ws_connect('/v1/device-channel/' + device['device_id'],
                                         headers={'Authorization': 'Bearer wrong'})
        self.assertEqual(error.exception.status, 401)
        response = await self.client.get('/v1/devices/unknown/status', headers=self.headers)
        self.assertEqual(response.status, 404)

    async def test_repeated_frame_does_not_refresh_radio_age(self):
        import asyncio
        device = await self.register()
        ws = await self.client.ws_connect('/v1/device-channel/' + device['device_id'],
                                          headers={'Authorization': 'Bearer ' + device['device_key']})
        frame = {'type': 'status', 'state': 'OFF', 'radio_valid': True, 'radio_age_ms': 0, 'radio_seq': 1}
        await ws.send_json(frame)
        await asyncio.sleep(.02)
        self.now += 30
        await ws.send_json(frame)
        await asyncio.sleep(.02)
        response = await self.client.get('/v1/devices/' + device['device_id'] + '/status', headers=self.headers)
        self.assertIsNone((await response.json())['state'])
        response = await self.client.post('/v1/devices/' + device['device_id'] + '/power', headers=self.headers,
                                          json={'command_id': 'abcdefgh01234567', 'desired_on': True})
        self.assertEqual((await response.json())['result'], 'reject')
        await ws.close()


if __name__ == '__main__':
    unittest.main()
