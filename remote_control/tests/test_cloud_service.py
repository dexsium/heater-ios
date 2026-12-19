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


    async def test_adjustment_on_confirmed_v1(self):
        config = await self.register()
        device = config['device_id']
        path = '/v1/devices/' + device
        ws = await self.client.ws_connect('/v1/device-channel/' + device,
            headers={'Authorization': 'Bearer ' + config['device_key']})
        async def sample(seq, level, age=0, mode='MANUAL'):
            await ws.send_json(dict(type='status', state='RUNNING', version='V1', radio_valid=True,
                       radio_age_ms=0, radio_seq=seq, v1AgeMs=dict(control=age), v1Page=44,
                       mode=mode, powerLevel=level, setpoint=32, errorName='NORMAL',
                       fw=dict(version='1.9.0', build=28, paired=True, ready=True, confirmed=True, status_ack=True)))
            self.assertEqual((await ws.receive_json(timeout=3))['type'], 'status_ack')
            return await (await self.client.get(path + '/status', headers=self.headers)).json()

        async def adjust(number, action='up', mode='MANUAL'):
            return await self.client.post(path + '/adjustment', headers=self.headers,
                json=dict(action=action, command_id='v1-adjustment-000' + str(number) + action,
                          expected_version='V1', expected_mode=mode, expected_value=number, target_mode='AUTO'))
        self.assertNotIn('v1Control', await sample(1, 3, 30000))
        self.assertEqual((await adjust(3)).status, 409)
        self.assertTrue((await sample(2, 6))['v1Control'])
        self.assertEqual((await (await adjust(6)).json())['result'], 'reject')
        await sample(3, 3)
        self.assertEqual((await adjust(4)).status, 409)
        self.assertEqual((await adjust(3)).status, 202)
        msg = await ws.receive_json(timeout=2)
        self.assertEqual(msg['expected_v1'], 3)
        self.assertFalse(msg['expected_auto'])
        await ws.send_json(dict(type='command_sent', id=msg['id'], radio_seq=3))
        self.assertTrue((await sample(4, 2))['commandPending'])
        self.assertFalse((await sample(5, 4))['commandPending'])
        self.assertEqual((await adjust(4, 'mode')).status, 202)
        msg = await ws.receive_json(timeout=2)
        await ws.send_json(dict(type='command_sent', id=msg['id'], radio_seq=5))
        self.assertFalse((await sample(6, None, mode='AUTO'))['commandPending'])
        self.assertEqual((await adjust(32, 'down', 'AUTO')).status, 202)
        self.assertEqual((await ws.receive_json(timeout=2))['expected_v1'], 32)
        await ws.close()

    async def test_local_key_scoped_and_not_public(self):
        import hmac, hashlib
        item = await self.register()
        path = '/v1/devices/' + item['device_id'] + '/local'
        self.assertEqual((await self.client.post(path)).status, 401)
        other = (await (await self.client.post('/v1/accounts')).json())['owner_token']
        self.assertEqual((await self.client.post(path, headers={'Authorization': 'Bearer ' + other})).status, 404)
        key = (await (await self.client.post(path, headers=self.headers)).json())['key']
        expected = hmac.digest(hashlib.sha256(item['device_key'].encode()).digest(),
                               ('heater-lan-v1|' + item['device_id']).encode(), 'sha256')
        self.assertEqual(bytes.fromhex(key), expected)

    async def test_jobs_one_shot_stale_cancel_and_window(self):
        item = await self.register()
        device = item['device_id']
        path = '/v1/devices/' + device
        ws = await self.client.ws_connect('/v1/device-channel/' + device,
            headers={'Authorization': 'Bearer ' + item['device_key']})
        async def sample(seq):
            await ws.send_json(dict(type='status', state='OFF', version='V1', radio_valid=True,
                radio_age_ms=1, radio_seq=seq, errorName='NORMAL',
                fw=dict(version='1.9.0', build=28, paired=True, ready=True, confirmed=True, status_ack=True)))
            await ws.receive_json(timeout=3)
        async def job(revision, at):
            return await self.client.post(path+'/schedule', headers=self.headers, json=dict(
                kind='start', at=at, revision=revision, confirmed=True))
        self.assertEqual((await job(0, 1800000100)).status, 409)
        await sample(1)
        self.assertEqual((await job(0, 1800000100)).status, 200)
        self.assertEqual((await job(0, 0)).status, 409)
        self.assertEqual((await job(1, 0)).status, 200)
        self.assertEqual((await job(2, 1800000100)).status, 200)
        self.service.wall = lambda: 1800000120
        await self.service.tick()
        self.assertFalse(self.service.pending)
        self.assertEqual((await job(4, 1800000220)).status, 200)
        await sample(2)
        self.service.wall = lambda: 1800000220
        await self.service.tick()
        action = await ws.receive_json(timeout=3)
        self.assertTrue(action['desired_on'])
        await self.service.tick()
        info = await (await self.client.get(path + '/activity', headers=self.headers)).json()
        self.assertEqual(info['jobs'], [])
        self.assertEqual(info['revision'], 6)
        self.assertEqual(self.service.pending[device]['id'], action['id'])
        await ws.close()

    async def test_activity_push_transitions_and_unsubscribe(self):
        import asyncio
        from unittest.mock import AsyncMock
        item = await self.register()
        device = item['device_id']
        path = '/v1/devices/' + device + '/notices'
        store = self.service.activity
        store.provider = AsyncMock()
        task = asyncio.create_task(store.deliver())
        token = 'ab' * 32
        body = dict(token=token, installation='a'*36, kinds=['started','stopping','stopped','lost','lowVoltage'], name='Дом')
        try:
            self.assertEqual((await self.client.post(path, json=body)).status, 401)
            self.assertEqual((await self.client.post(path, headers=self.headers, json=body)).status, 200)
            for i, state in enumerate(['OFF','STARTUP','RUNNING','RUNNING','COOLING','OFF']):
                store.observe(device, 100+i, 1800000000+i, dict(state=state, ambient=1, voltage=11))
            store.check_links(145, 1800000045)
            store.check_links(150, 1800000050)
            await asyncio.wait_for(store.queue.join(), 2)
            self.assertEqual(store.provider.send.await_count, 5)
            self.assertEqual(store.read(device,1800000050)['seconds'], 1)
            body['kinds'] = []
            await self.client.post(path, headers=self.headers, json=body)
            store.event(device, 1800000100, 'started', 'test')
            await asyncio.wait_for(store.queue.join(), 2)
            self.assertEqual(store.provider.send.await_count, 5)
        finally:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
            store.provider = None

    async def test_v1_status_uses_independent_ages(self):
        config = await self.register()
        device = config['device_id']
        ws = await self.client.ws_connect('/v1/device-channel/' + device,
            headers={'Authorization': 'Bearer ' + config['device_key']})
        async def read():
            return await (await self.client.get('/v1/devices/' + device + '/status', headers=self.headers)).json()

        async def report(seq, **changes):
            msg = dict(type='status', state='RUNNING', version='V1', radio_valid=True,
                       radio_age_ms=0, radio_seq=seq, ambient=19, case=0, voltage=12,
                       pump=2, mode='MANUAL', powerLevel=2, errorName='NORMAL',
                       fw=dict(version='1.8.1', build=22, paired=True, ready=True,
                               confirmed=True, status_ack=True))
            await ws.send_json({**msg, **changes})
            self.assertEqual((await ws.receive_json(timeout=2))['type'], 'status_ack')
            return await read()

        unconfirmed = await report(1, state='OFF')
        self.assertEqual(unconfirmed['state'], 'OFF')
        self.assertEqual(unconfirmed['errorName'], 'NORMAL')
        self.assertFalse({'case','ambient','voltage','pump','mode','v1AgeMs'} & unconfirmed.keys())
        received = await report(2, v1AgeMs=dict(ambient=29000, heat=0, control=30, voltage=30000))
        self.assertEqual(received['ambient'], 19)
        self.assertEqual(received['powerLevel'], 2)
        self.assertEqual(received['case'], 0)
        self.assertFalse({'pump', 'voltage'} & received.keys())
        self.now += 1
        self.assertNotIn('ambient', await read())
        self.now += 1
        self.assertEqual((await read())['v1AgeMs'], dict(heat=2000, control=2030))
        invalid = await report(3, v1AgeMs=dict(ambient=-1, heat=True, control='3', voltage=0, extra=5))
        self.assertEqual(invalid['v1AgeMs'], dict(voltage=0))
        self.assertFalse({'ambient', 'case', 'powerLevel'} & invalid.keys())
        lost = await report(4, radio_valid=False, v1AgeMs=dict(heat=2))
        self.assertFalse({'case', 'v1AgeMs'} & lost.keys())
        restored = await report(5, case=126, v1AgeMs=dict(heat=5))
        self.assertEqual(restored['case'], 126)
        for seq, (page, state) in enumerate(((0x2a, 'STARTUP'), (0x2e, 'WARMING'), (0x2c, 'RUNNING')), 6):
            observed = await report(seq, state=state, v1Page=page, mode='AUTO', setpoint=35,
                                    ambient=1, v1AgeMs=dict(ambient=0, control=0))
            self.assertEqual((observed['v1Page'], observed['ambient'], observed['setpoint']), (page, 1, 35))
            self.assertNotIn('pump', observed)
        for seq, bad in enumerate((0x2a, 0x2e, 0xff, True, 44.0, '44', None), 9):
            self.assertNotIn('v1Page', await report(seq, v1Page=bad))
        self.assertNotIn('v1Page', await report(16, state='OFF', v1Page=0x2c))
        self.assertNotIn('v1Page', await report(17, version='V2', v1Page=0x2c))
        self.assertNotIn('v1Page', await report(18, radio_valid=False, v1Page=0x2c))
        self.assertNotIn('v1Page', await report(19, radio_age_ms=30000, v1Page=0x2c))
        self.assertEqual((await report(20, v1Page=0x2c))['v1Page'], 0x2c)
        self.now += 30
        self.assertNotIn('v1Page', await read())
        await ws.close()

    async def test_radio_live_and_missing_signal(self):
        config = await self.register()
        device = config['device_id']
        ws = await self.client.ws_connect('/v1/device-channel/' + device,
            headers={'Authorization': 'Bearer ' + config['device_key']})
        radio = dict(chip='ready', revision=20, paired=True, searching=False, rssi=-78,
                     wifiRssi=-55, drops=3, reason=201, repairs=1, restarts=2, recoveries=1)
        async def report(seq, valid, age=0, diag=radio):
            await ws.send_json({'type': 'status', 'state': 'OFF', 'radio_valid': valid,
                'radio_age_ms': age, 'radio_seq': seq, 'radio': diag,
                'fw': {'version': '1.7.0', 'build': 20, 'paired': True, 'ready': True,
                       'confirmed': True, 'status_ack': True}})
            self.assertEqual((await ws.receive_json(timeout=2))['type'], 'status_ack')
            return await (await self.client.get('/v1/devices/' + device + '/status', headers=self.headers)).json()
        self.assertEqual((await report(1, True))['radio'], radio)
        self.now += 31
        stale = await report(1, True)
        self.assertNotIn('rssi', stale['radio'])
        self.assertEqual(stale['radio']['wifiRssi'], -55)
        self.assertEqual((await report(2, True))['radio']['rssi'], -78)
        broken = await report(2, False, diag={**radio, 'chip': 'timeout', 'ssid': 'private'})
        self.assertNotIn('rssi', broken['radio'])
        self.assertNotIn('ssid', broken['radio'])
        self.assertEqual(broken['radio']['chip'], 'timeout')
        self.assertNotIn('radio', await report(3, True, diag=None))
        await ws.close()

    def test_radio_diagnostics_whitelist(self):
        raw = dict(chip='ready', paired=True, searching=False, rssi=-90, wifiRssi=True, revision=256, reason=-1)
        for change in ({'paired': False}, {'searching': True}, {'chip': 'config'}, {'rssi': -139}, {'rssi': 0}):
            safe = CloudService.radio_status({**raw, **change}, True)
            self.assertFalse({'wifiRssi', 'revision', 'reason', 'rssi'} & safe.keys())
        self.assertIsNone(CloudService.radio_status({**raw, 'paired': 1}, True))
        self.assertIsNone(CloudService.radio_status({**raw, 'chip': 'unexpected'}, True))

    async def test_controller_without_heater_expires_and_recovers(self):
        config = await self.register()
        device = config['device_id']
        ws = await self.client.ws_connect('/v1/device-channel/' + device,
            headers={'Authorization': 'Bearer ' + config['device_key']})
        url = '/v1/devices/' + device + '/status'
        async def read():
            return await (await self.client.get(url, headers=self.headers)).json()

        async def report(value):
            await ws.send_json({'type': 'status', 'state': 'OFF', 'radio_valid': False,
                'radio_age_ms': 0, 'radio_seq': 0, 'ambient': 99, 'sht31': value,
                'fw': {'version': '1.6.0', 'build': 13, 'paired': False, 'ready': True,
                       'confirmed': True, 'status_ack': True}})
            self.assertEqual((await ws.receive_json(timeout=2))['type'], 'status_ack')

        value = {'temperature': -2.75, 'humidity': 0, 'ageMs': 500}
        await report(value)
        status = await read()
        self.assertEqual(status['sht31'], value)
        self.assertFalse(status['radioValid'])
        self.assertNotIn('ambient', status)
        self.now += 12
        self.assertEqual((await read())['sht31']['ageMs'], 12500)
        self.now += 2.5
        self.assertNotIn('sht31', await read())
        await report(value)
        self.assertEqual((await read())['sht31'], value)
        await report(None)
        self.assertNotIn('sht31', await read())
        await report(value)
        await ws.close()
        self.assertNotIn('sht31', await read())

    def test_invalid_sensor_is_ignored_without_rejecting_heater_status(self):
        valid = {'temperature': 0, 'humidity': 100, 'ageMs': 0}
        self.assertEqual(CloudService.climate(valid), valid)
        for change in [{'temperature': None}, {'temperature': -41}, {'temperature': True},
                       {'humidity': float('nan')}, {'humidity': 101}, {'humidity': '50'},
                       {'ageMs': 15000}, {'ageMs': False}, {'ageMs': -1}]:
            self.assertIsNone(CloudService.climate({**valid, **change}))
        self.assertIsNone(CloudService.climate(valid, -0.1))
        self.assertIsNone(CloudService.climate({}))

    async def test_reset_requires_exact_owner_module_and_distinct_receipt(self):
        import hmac
        import hashlib
        from remote_control.enrollment import EnrollmentError
        device_id, key = '11111111-1111-1111-1111-111111111111', 'k' * 43
        module = 'ABCDEF012345'
        initial = {'device_id': device_id, 'device_key': key, 'module_id': module}
        registration = await self.client.post('/v1/devices', headers=self.headers, json=initial)
        self.assertEqual(registration.status, 200)
        other_device = await self.register()
        account = await self.client.post('/v1/accounts')
        other = {'Authorization': 'Bearer ' + (await account.json())['owner_token']}
        base = '/v1/devices/' + device_id
        start = base + '/reset/authorize'
        finish = base + '/reset/complete'
        payload = {'module_id': module, 'device_id': device_id, 'nonce': '0123456789abcdef' * 2}
        for headers, change, status in [({}, {}, 401), (other, {}, 404), (self.headers, {'module_id': 'ABCDEF012344'}, 404),
                                         (self.headers, {'nonce': 'broken'}, 400),
                                         (self.headers, {'device_id': other_device['device_id']}, 400)]:
            response = await self.client.post(start, headers=headers, json={**payload, **change})
            self.assertEqual(response.status, status)
        response = await self.client.post(start, headers=self.headers, json=payload)
        permit = (await response.json())['authorization']
        self.assertEqual(permit, '21a210d33340ab25fb5ec82b5dcf8aec886de7b40752da8bb4aeda4279deacd1')
        self.assertEqual(response.headers['Cache-Control'], 'no-store')
        store = self.service.enrollment
        self.assertTrue(store.authenticate_device(device_id, key))
        for route, body in [('power', {'command_id': 'test1234567890123456', 'desired_on': True}),
                            ('adjustment', {'command_id': 'test1234567890123456', 'action': 'up'})]:
            blocked = await self.client.post(base + '/' + route, headers=self.headers, json=body)
            self.assertEqual(blocked.status, 409)
        signature = hmac.digest(hashlib.sha256(key.encode()).digest(),
            f"heater-reset-v1|done|{module}|{device_id}|{payload['nonce']}".encode(), 'sha256').hex()
        for headers, proof, nonce in [(self.headers, permit, payload['nonce']), (other, signature, payload['nonce']),
                                      (self.headers, signature, 'f' * 32)]:
            result = await self.client.post(finish, headers=headers, json={**payload, 'nonce': nonce, 'receipt': proof})
            self.assertEqual((await result.json())['result'], 'invalid')
            self.assertTrue(store.authenticate_device(device_id, key))
        # A receipt recovered from the AP after an outage is still valid.
        self.assertFalse(store.reset_pending(device_id, self.service.wall() + 36))
        for _ in range(2):
            result = await self.client.post(finish, headers=self.headers, json={**payload, 'receipt': signature})
            self.assertEqual((await result.json())['result'], 'reset')
            self.assertFalse(store.authenticate_device(device_id, key))
        self.assertEqual((await self.client.get(base + '/status', headers=self.headers)).status, 404)
        self.assertTrue(store.authenticate_device(other_device['device_id'], other_device['device_key']))
        self.assertEqual((await self.client.post('/v1/devices', headers=self.headers, json=initial)).status, 409)
        with self.assertRaises(EnrollmentError):
            store.provision(device_id, 1)
        fresh = {**initial, 'device_id': '22222222-2222-2222-2222-222222222222', 'device_key': 'n' * 43}
        self.assertEqual((await self.client.post('/v1/devices', headers=self.headers, json=fresh)).status, 200)
        await self.client.post(finish, headers=self.headers, json={**payload, 'receipt': signature})
        self.assertTrue(store.authenticate_device(fresh['device_id'], fresh['device_key']))

    async def test_reset_closes_only_the_retired_session(self):
        import asyncio
        import hashlib
        import hmac
        from aiohttp import WSServerHandshakeError, WSMsgType
        module = '123456789ABC'
        response = await self.client.post('/v1/devices', headers=self.headers, json={'module_id': module})
        config = await response.json()
        device, key = config['device_id'], config['device_key']
        channel = '/v1/device-channel/' + device
        headers = {'Authorization': 'Bearer ' + key}
        ws = await self.client.ws_connect(channel, headers=headers)
        additional = await self.register()
        other = await self.client.ws_connect('/v1/device-channel/' + additional['device_id'],
            headers={'Authorization': 'Bearer ' + additional['device_key']})
        url = '/v1/devices/' + device + '/reset/'
        params = {'device_id': device, 'module_id': module, 'nonce': 'b' * 32}
        auth = await self.client.post(url + 'authorize', headers=self.headers, json=params)
        self.assertEqual((await auth.json())['result'], 'authorized')
        self.assertFalse(ws.closed)
        params['receipt'] = hmac.digest(hashlib.sha256(key.encode()).digest(),
            f"heater-reset-v1|done|{module}|{device}|{params['nonce']}".encode(), 'sha256').hex()
        response, closed = await asyncio.gather(
            self.client.post(url + 'complete', headers=self.headers, json=params), ws.receive(timeout=3))
        self.assertEqual((await response.json())['result'], 'reset')
        self.assertIn(closed.type, (WSMsgType.CLOSE, WSMsgType.CLOSED))
        with self.assertRaises(WSServerHandshakeError) as error:
            await self.client.ws_connect(channel, headers=headers)
        self.assertEqual(error.exception.status, 401)
        self.assertFalse(other.closed)
        await other.close()

    async def test_reset_never_overrides_an_unconfirmed_command(self):
        module = '000123ABCDEF'
        response = await self.client.post('/v1/devices', headers=self.headers, json={'module_id': module})
        registration = await response.json()
        device_id = registration['device_id']
        self.service.bridge.coordinator.ledger.reserve_dispatch('preserve-in-flight', device_id, True)
        result = await self.client.post('/v1/devices/' + device_id + '/reset/authorize', headers=self.headers,
            json={'module_id': module, 'device_id': device_id, 'nonce': 'b' * 32})
        self.assertEqual(await result.json(), {'result': 'busy'})
        self.assertTrue(self.service.enrollment.authenticate_device(device_id, registration['device_key']))
        self.assertFalse(self.service.enrollment.reset_pending(device_id, self.service.wall()))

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
