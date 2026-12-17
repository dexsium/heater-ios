import pathlib
import tempfile
import unittest

from aiohttp.test_utils import TestClient, TestServer

from remote_control.cloud_service import CloudService
from remote_control.command_ledger import CommandLedger
from remote_control.enrollment import EnrollmentStore
from remote_control.accounts import AccountStore


class CloudServiceTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        path = pathlib.Path(self.tmp.name)
        self.now = 100.0
        service = CloudService(EnrollmentStore(path / 'enrollment.sqlite'),
                               CommandLedger(path / 'ledger.sqlite'), AccountStore(path / 'accounts.sqlite'),
                               clock=lambda: self.now, wall=lambda: 1800000000.0)
        self.client = TestClient(TestServer(service.app()))
        self.service = service
        await self.client.start_server()
        account = await self.client.post('/v1/accounts')
        self.headers = {'Authorization': 'Bearer ' + (await account.json())['owner_token']}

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
        await ws.send_json({'type': 'status', 'state': 'OFF', 'radio_valid': True, 'radio_age_ms': 0,
                            'radio_seq': 1, 'voltage': 12.6, 'ambient': 9, 'version': 'V2'})
        status_url = '/v1/devices/' + device['device_id'] + '/status'
        for _ in range(20):
            response = await self.client.get(status_url, headers=self.headers)
            data = await response.json()
            if data.get('state') == 'OFF':
                self.assertEqual(data['voltage'], 12.6)
                self.assertEqual(data['ambient'], 9)
                self.assertTrue(data['radioValid'])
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
        self.assertEqual(message, {'type': 'power', 'id': command['command_id'], 'desired_on': True, 'expires_at': 1800000005})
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

    async def test_automatically_created_accounts_are_isolated(self):
        device = await self.register()
        response = await self.client.post('/v1/accounts')
        other_token = (await response.json())['owner_token']
        other_headers = {'Authorization': 'Bearer ' + other_token}
        response = await self.client.get('/v1/devices/' + device['device_id'] + '/status', headers=other_headers)
        self.assertEqual(response.status, 404)
        response = await self.client.post('/v1/devices/' + device['device_id'] + '/power', headers=other_headers,
                                          json={'command_id': 'abcdefgh01234567', 'desired_on': True})
        self.assertEqual(response.status, 404)

    async def test_device_list_is_private_to_authenticated_owner(self):
        module = 'AABBCC112233'
        response = await self.client.post('/v1/devices', headers=self.headers, json={'module_id': module})
        own = await response.json()
        self.assertEqual((await self.client.get('/v1/devices')).status, 401)
        response = await self.client.get('/v1/devices', headers=self.headers)
        self.assertEqual((await response.json())['devices'], [{'device_id': own['device_id'], 'module_id': module}])
        account = await self.client.post('/v1/accounts')
        other = {'Authorization': 'Bearer ' + (await account.json())['owner_token']}
        response = await self.client.get('/v1/devices', headers=other)
        self.assertEqual((await response.json())['devices'], [])

    async def test_module_can_be_found_again_only_by_same_owner(self):
        module_id = 'ABCDEF012345'
        response = await self.client.post('/v1/devices', headers=self.headers, json={'module_id': module_id})
        self.assertEqual(response.status, 200)
        device = await response.json()
        response = await self.client.get('/v1/modules/' + module_id, headers=self.headers)
        self.assertEqual((await response.json())['device_id'], device['device_id'])
        response = await self.client.post('/v1/devices', headers=self.headers, json={'module_id': module_id})
        self.assertEqual(response.status, 409)
        account = await self.client.post('/v1/accounts')
        other = {'Authorization': 'Bearer ' + (await account.json())['owner_token']}
        response = await self.client.get('/v1/modules/' + module_id, headers=other)
        self.assertEqual(response.status, 404)

    async def test_device_quota_limits_an_account(self):
        self.service.device_limit = 1
        await self.register()
        response = await self.client.post('/v1/devices', headers=self.headers)
        self.assertEqual(response.status, 429)

    async def test_owner_registration_is_retryable_without_changing_credentials(self):
        payload = {'module_id': 'ABCDEF012345', 'device_id': 'device_0123456789', 'device_key': 'a' * 43}
        first = await self.client.post('/v1/devices', headers=self.headers, json=payload)
        self.assertEqual(first.status, 200)
        self.assertEqual((await first.json())['device_key'], payload['device_key'])
        self.service.device_limit = 1
        retry = await self.client.post('/v1/devices', headers=self.headers, json=payload)
        self.assertEqual(retry.status, 200)
        self.assertEqual((await retry.json())['device_id'], payload['device_id'])
        self.assertTrue(self.service.enrollment.authenticate_device(payload['device_id'], payload['device_key']))
        changed = dict(payload, device_key='b' * 43)
        self.assertEqual((await self.client.post('/v1/devices', headers=self.headers, json=changed)).status, 409)
        changed = dict(payload, device_id='different_0123456789')
        self.assertEqual((await self.client.post('/v1/devices', headers=self.headers, json=changed)).status, 409)
        malformed = dict(payload, device_key='short')
        self.assertEqual((await self.client.post('/v1/devices', headers=self.headers, json=malformed)).status, 400)
        account = await self.client.post('/v1/accounts')
        other = {'Authorization': 'Bearer ' + (await account.json())['owner_token']}
        self.assertEqual((await self.client.post('/v1/devices', headers=other, json=payload)).status, 409)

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

    async def test_disconnect_keeps_unknown_command_blocked_after_reconnect(self):
        import asyncio
        device = await self.register()
        channel = '/v1/device-channel/' + device['device_id']
        headers = {'Authorization': 'Bearer ' + device['device_key']}
        ws = await self.client.ws_connect(channel, headers=headers)
        await ws.send_json({'type': 'status', 'state': 'OFF', 'radio_valid': True, 'radio_age_ms': 0, 'radio_seq': 1})
        await asyncio.sleep(.02)
        power_url = '/v1/devices/' + device['device_id'] + '/power'
        response = await self.client.post(power_url, headers=self.headers,
                                          json={'command_id': 'abcdefgh01234567', 'desired_on': True})
        self.assertEqual((await response.json())['result'], 'sent_unconfirmed')
        await ws.receive_json(timeout=2)
        await ws.close()
        fresh = await self.client.ws_connect(channel, headers=headers)
        await fresh.send_json({'type': 'status', 'state': 'OFF', 'radio_valid': True, 'radio_age_ms': 0, 'radio_seq': 1})
        await asyncio.sleep(.02)
        response = await self.client.post(power_url, headers=self.headers,
                                          json={'command_id': 'another012345678', 'desired_on': True})
        self.assertEqual((await response.json())['result'], 'reject')
        await fresh.close()

    async def test_new_radio_frame_without_command_ack_does_not_confirm(self):
        import asyncio
        device = await self.register()
        ws = await self.client.ws_connect('/v1/device-channel/' + device['device_id'],
                                          headers={'Authorization': 'Bearer ' + device['device_key']})
        await ws.send_json({'type': 'status', 'state': 'OFF', 'radio_valid': True, 'radio_age_ms': 0, 'radio_seq': 1})
        await asyncio.sleep(.02)
        power_url = '/v1/devices/' + device['device_id'] + '/power'
        response = await self.client.post(power_url, headers=self.headers,
                                          json={'command_id': 'abcdefgh01234567', 'desired_on': True})
        self.assertEqual((await response.json())['result'], 'sent_unconfirmed')
        await ws.receive_json(timeout=2)
        await ws.send_json({'type': 'status', 'state': 'RUNNING', 'radio_valid': True, 'radio_age_ms': 0, 'radio_seq': 2})
        await asyncio.sleep(.02)
        response = await self.client.post(power_url, headers=self.headers,
                                          json={'command_id': 'another012345678', 'desired_on': False})
        self.assertEqual((await response.json())['result'], 'reject')
        await ws.close()

    async def test_remote_adjustment_requires_and_confirms_v2_telemetry(self):
        import asyncio
        device = await self.register()
        ws = await self.client.ws_connect('/v1/device-channel/' + device['device_id'],
                                          headers={'Authorization': 'Bearer ' + device['device_key']})
        state = {'type': 'status', 'state': 'RUNNING', 'radio_valid': True, 'radio_age_ms': 0,
                 'radio_seq': 1, 'version': 'V2', 'mode': 'AUTO', 'setpoint': 20}
        await ws.send_json(state)
        await asyncio.sleep(.02)
        url = '/v1/devices/' + device['device_id'] + '/adjustment'
        command = {'command_id': 'abcdefgh01234567', 'action': 'up'}
        response = await self.client.post(url, headers=self.headers, json=command)
        self.assertEqual((await response.json())['result'], 'sent_unconfirmed')
        message = await ws.receive_json(timeout=2)
        self.assertEqual(message['action'], 'up')
        await ws.send_json({'type': 'command_sent', 'id': command['command_id'], 'radio_seq': 1})
        state.update(radio_seq=2, setpoint=21)
        await ws.send_json(state)
        await asyncio.sleep(.02)
        change_mode = {'command_id': 'another012345678', 'action': 'mode', 'target_mode': 'MANUAL'}
        response = await self.client.post(url, headers=self.headers, json=change_mode)
        self.assertEqual((await response.json())['result'], 'sent_unconfirmed')
        self.assertEqual((await ws.receive_json(timeout=2))['target_mode'], 'MANUAL')
        await ws.close()

    async def test_device_rejection_releases_unexecuted_command(self):
        import asyncio
        device = await self.register()
        ws = await self.client.ws_connect('/v1/device-channel/' + device['device_id'],
                                          headers={'Authorization': 'Bearer ' + device['device_key']})
        await ws.send_json({'type': 'status', 'state': 'OFF', 'radio_valid': True, 'radio_age_ms': 0, 'radio_seq': 1})
        await asyncio.sleep(.02)
        url = '/v1/devices/' + device['device_id'] + '/power'
        response = await self.client.post(url, headers=self.headers,
                                          json={'command_id': 'abcdefgh01234567', 'desired_on': True})
        self.assertEqual((await response.json())['result'], 'sent_unconfirmed')
        await ws.receive_json(timeout=2)
        await ws.send_json({'type': 'command_rejected', 'id': 'abcdefgh01234567'})
        await asyncio.sleep(.02)
        response = await self.client.post(url, headers=self.headers,
                                          json={'command_id': 'another012345678', 'desired_on': True})
        self.assertEqual((await response.json())['result'], 'sent_unconfirmed')
        await ws.close()

    async def test_reconcile_requires_fresh_matching_state_and_device_ack(self):
        import asyncio
        device = await self.register()
        channel = '/v1/device-channel/' + device['device_id']
        auth = {'Authorization': 'Bearer ' + device['device_key']}
        ws = await self.client.ws_connect(channel, headers=auth)
        await ws.send_json({'type': 'status', 'state': 'OFF', 'radio_valid': True, 'radio_age_ms': 0, 'radio_seq': 1})
        await asyncio.sleep(.02)
        prefix = '/v1/devices/' + device['device_id']
        command = {'command_id': 'abcdefgh01234567', 'desired_on': True}
        response = await self.client.post(prefix + '/power', headers=self.headers, json=command)
        self.assertEqual((await response.json())['result'], 'sent_unconfirmed')
        await ws.receive_json(timeout=2)
        await ws.close()
        ws = await self.client.ws_connect(channel, headers=auth)
        await ws.send_json({'type': 'status', 'state': 'OFF', 'radio_valid': True, 'radio_age_ms': 0, 'radio_seq': 1})
        await asyncio.sleep(.02)
        response = await self.client.post(prefix + '/reconcile', headers=self.headers, json={'expected_state': 'RUNNING'})
        self.assertEqual(response.status, 409)
        response = await self.client.post(prefix + '/reconcile', headers=self.headers, json={'expected_state': 'OFF'})
        self.assertEqual((await response.json())['result'], 'sent_unconfirmed')
        msg = await ws.receive_json(timeout=2)
        self.assertEqual(msg['type'], 'reconcile')
        self.assertEqual(msg['id'], command['command_id'])
        await ws.send_json({'type': 'command_reconciled', 'id': command['command_id']})
        await asyncio.sleep(.02)
        response = await self.client.post(prefix + '/power', headers=self.headers,
                                          json={'command_id': 'another012345678', 'desired_on': True})
        self.assertEqual((await response.json())['result'], 'sent_unconfirmed')
        await ws.close()


if __name__ == '__main__':
    unittest.main()
