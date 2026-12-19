import asyncio
import hashlib
import json
import pathlib
import struct
import tempfile
import unittest

from aiohttp import ClientSession

from remote_control.ota import TARGET, Updates, release
from remote_control.tests import test_cloud_service as cases


def catalog(folder):
    image = b'\xe9' + bytes(range(256)) * 34
    item = dict(build=5, version='1.5.0', target=TARGET, size=len(image),
                sha256=hashlib.sha256(image).hexdigest(), signature='ac' * 71)
    (folder / '5.bin').write_bytes(image)
    (folder / 'latest.json').write_text(json.dumps(item))
    return item, image


def report(build=4, paired=False, confirmed=True):
    return dict(type='status', state='OFF', radio_age_ms=0, radio_valid=paired, radio_seq=1,
                fw=dict(version='1.5.0', build=build, paired=paired, ready=True, confirmed=confirmed))


class OtaTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = pathlib.Path(tmp.name)
        self.item, self.data = catalog(self.path)
        self.now = 1
        self.ota = Updates(self.path, lambda: self.now)

    def test_corrupt_catalog_refused(self):
        (self.path / '5.bin').write_bytes(self.data[:-1] + b'\x01')
        with self.assertRaises(ValueError):
            release(self.path)

    def test_safety_freshness_and_legacy(self):
        def state(msg, age=0, elapsed=0, blocked=False):
            self.ota.report('d', 's', msg, age)
            self.now += elapsed
            return self.ota.describe('d', True, blocked)
        self.assertEqual(state({})['reason'], 'usb')
        self.assertEqual(state(report(5))['reason'], 'current')
        self.assertEqual(state(report(6))['reason'], 'current')
        self.assertTrue(state(report())['canInstall'])
        self.assertFalse(state(report(), blocked=True)['canInstall'])
        self.assertEqual(state(report(), elapsed=10)['reason'], 'offline')
        self.assertTrue(state(report(paired=True))['canInstall'])
        self.assertFalse(state(report(paired=True), 29999, 1)['canInstall'])
        for change in [dict(state='RUNNING'), dict(state='COOLING'), dict(radio_valid=False)]:
            self.assertEqual(state({**report(paired=True), **change})['reason'], 'unsafe')

    def test_live_requires_fresh_normal_running_state_and_explicit_capability(self):
        u = self.ota
        msg = dict(report(paired=True), state='RUNNING', errorName='NORMAL')
        msg['fw']['live'] = True
        def state(data, age=0):
            u.report('d', 's', data, age)
            return u.describe('d', True, False)
        for override in (dict(state='COOLING'), dict(state='STARTUP'), dict(errorName='OVERHEAT'),
                         dict(radio_valid=False), dict(fw=dict(msg['fw'], live=1))):
            self.assertFalse(state(dict(msg, **override))['canInstallRunning'])
        self.assertFalse(state(msg, 10000)['canInstallRunning'])
        self.assertFalse(state(msg)['canInstall'])
        self.assertTrue(state(msg, 9100)['canInstallRunning'])
        self.now += 1
        self.assertFalse(u.describe('d', True, False)['canInstallRunning'])
        self.assertTrue(state(dict(msg, state='OFF'))['canInstall'])
        u.disconnect('d')
        self.assertFalse(u.describe('d', False, False)['canInstallRunning'])

    def test_live_boot_requires_new_radio_even_when_firmware_confirmed(self):
        u = self.ota
        msg = dict(report(paired=True), state='RUNNING', errorName='NORMAL')
        msg['fw'].update(live=True, resume=True)
        u.report('d', 's', msg, 0)
        offer = u.begin('d', 's', 1800000000, live=True)
        self.assertTrue(offer['live'])
        self.assertLess(len(json.dumps(offer)), 512)
        job = u.jobs['d']
        job.sent = len(job.image)
        u.rebooting('d', job)
        reboot = report(build=5, paired=True)
        reboot['fw'].update(version=self.item['version'])
        u.report('d', 'new', dict(reboot, radio_valid=False), 0)
        self.assertTrue(u.busy('d'))
        u.report('d', 'new', reboot, 12000)
        self.assertTrue(u.busy('d'))
        # A change made with the original fob while rebooting is respected.
        u.report('d', 'new', reboot, 0)
        self.assertEqual(u.results['d'], 'installed')

    def test_wrong_session_duplicate_timeout_and_disconnect(self):
        u = self.ota
        u.begin('d', 's', 1800000000)
        msg = dict(type='ota_next', build=5, offset=0)
        with self.assertRaises(ValueError):
            u.handle('d', 'other', msg)
        u.handle('d', 's', msg)
        for bad in [msg, {**msg, 'build': 6}, {**msg, 'offset': True}, {'type': 'ota_reboot', 'build': 5}]:
            with self.assertRaises(ValueError):
                u.handle('d', 's', bad)
        self.now += 26
        self.assertFalse(u.busy('d'))
        self.assertEqual(u.results['d'], 'failed')
        u.begin('d', 's', 1800000000)
        u.disconnect('d')
        self.assertFalse(u.busy('d'))

    def test_durable_result_and_interruption(self):
        db = self.path / 'history.sqlite'
        def restart():
            return Updates(self.path, lambda: self.now, db)
        u = restart()
        u.begin('d', 's', 1800000000, 'a'*32)
        u = restart()
        u.report('d', 'new', report(), 0)
        state = u.describe('d', True, False)
        self.assertEqual(state['attempt'], 'a'*32)
        self.assertEqual(state['failure'], 'server_restart')
        self.assertEqual(state['target']['build'], 5)
        u.report('d', 'new', report(5, confirmed=False), 0)
        self.assertEqual(u.describe('d', True, False)['phase'], 'rebooting')
        u.report('d', 'new', report(5), 0)
        u = restart()
        state = u.describe('d', False, False)
        self.assertEqual(state['phase'], 'installed')
        self.assertIsNone(state['failure'])
        u.forget('d')
        self.assertIsNone(restart().describe('d', False, False)['attempt'])

    def test_resume_only_outstanding_block_with_correct_transfer(self):
        u = self.ota
        ready = report()
        ready['fw']['resume'] = True
        u.report('d', 'first', ready, 0)
        offer = u.begin('d', 'first', 1800000000)
        self.assertLess(len(json.dumps(offer)), 512)
        request = dict(type='ota_next', build=5, transfer=offer['transfer'], offset=0)
        first = u.handle('d', 'first', request)
        deadline = u.jobs['d'].deadline
        u.disconnect('d')
        self.now += 35
        self.assertTrue(u.busy('d'))
        for field in [dict(transfer=None), dict(transfer='wrong'), dict(offset=True),
                      dict(offset=-1), dict(offset=8192), dict(build=4)]:
            with self.assertRaises(ValueError):
                u.handle('d', 'next', {**request, **field})
        self.assertEqual(u.handle('d', 'next', request), first)
        self.assertEqual(u.jobs['d'].deadline, deadline)
        self.assertEqual(u.describe('d', True, False)['progress'], 0)
        u.handle('d', 'next', {**request, 'offset': 4096})
        with self.assertRaises(ValueError):
            u.handle('d', 'next', request)
        final = {**request, 'offset': 8192}
        data = u.handle('d', 'next', final)
        u.disconnect('d')
        self.assertEqual(u.handle('d', 'last', final), data)
        self.assertLess(u.describe('d', True, False)['progress'], 100)
        u.disconnect('d')
        u.report('d', 'new', report(5, confirmed=False), 0)
        self.assertEqual(u.describe('d', True, False)['phase'], 'rebooting')
        u.report('d', 'new', report(5), 0)
        self.assertEqual(u.describe('d', True, False)['phase'], 'installed')

    def test_resume_timeout_and_old_transfer_rejected(self):
        u = self.ota
        ready = report()
        ready['fw']['resume'] = True
        u.report('d', 's', ready, 0)
        offer = u.begin('d', 's', 1800000000)
        request = dict(type='ota_next', build=5, transfer=offer['transfer'], offset=0)
        u.handle('d', 's', request)
        for _ in range(9):
            self.now += 10
            u.handle('d', 's', request)
        self.now += 11
        self.assertEqual(u.describe('d', False, False)['failure'], 'transfer_timeout')
        u.begin('d', 's', 1800000000)
        with self.assertRaises(ValueError):
            u.handle('d', 's', request)

    def test_failure_causes(self):
        u = self.ota
        for reason in ['storage', 'integrity', 'manifest', 'activation', 'unsafe', 'invalid_packet']:
            u.begin('d', 's', 1800000000)
            u.handle('d', 's', dict(type='ota_failed', build=5, failure=reason))
            self.assertEqual(u.describe('d', True, False)['failure'], reason)
        u.begin('d', 's', 1800000000)
        u.disconnect('d')
        self.assertEqual(u.describe('d', False, False)['failure'], 'disconnected')
        u.begin('d', 's', 1800000000)
        self.now += 30
        self.assertEqual(u.describe('d', True, False)['failure'], 'transfer_timeout')

    def test_rollback_never_reports_success(self):
        self.ota.begin('d', 's', 1800000000)
        for i in range(0, len(self.data), 4096):
            self.ota.handle('d', 's', dict(type='ota_next', build=5, offset=i))
        self.ota.handle('d', 's', dict(type='ota_reboot', build=5))
        self.ota.disconnect('d')
        self.ota.report('d', 'new', report(4), 0)
        self.assertEqual(self.ota.results['d'], 'failed')


class RouteTests(unittest.IsolatedAsyncioTestCase):
    asyncSetUp = cases.CloudServiceTests.asyncSetUp
    asyncTearDown = cases.CloudServiceTests.asyncTearDown
    register = cases.CloudServiceTests.register

    async def test_valid_telemetry_returns_ack_without_confirming_radio(self):
        from aiohttp import WSMsgType
        device = await self.register()
        channel = '/v1/device-channel/' + device['device_id']
        key = {'Authorization': 'Bearer ' + device['device_key']}
        ws = await self.client.ws_connect(channel, headers=key, autoping=False)
        msg = report(11)
        msg['fw']['status_ack'] = True
        for _ in range(3):
            await ws.send_json(msg)
            receipt = await ws.receive(timeout=2)
            self.assertEqual(receipt.type, WSMsgType.TEXT)
            self.assertEqual(receipt.json(), {'type': 'status_ack'})
        online, sample, age = self.service.bridge.coordinator.telemetry(device['device_id'], self.now)
        self.assertTrue(online)
        self.assertIsNone(sample)
        self.assertIsNone(age)
        await ws.send_json({**msg, 'radio_seq': -1})
        self.assertEqual((await ws.receive(timeout=2)).type, WSMsgType.CLOSE)
        await ws.close()

    async def test_live_install_requires_consent_and_can_be_interrupted_by_stop(self):
        self.service.ota.catalog = catalog(pathlib.Path(self.tmp.name))
        account = await self.register()
        device = account['device_id']
        base = '/v1/devices/' + device
        path = base + '/firmware'
        key = {'Authorization': 'Bearer ' + account['device_key']}
        ws = await self.client.ws_connect('/v1/device-channel/' + device, headers=key)
        msg = dict(report(paired=True), state='RUNNING', errorName='NORMAL')
        msg['fw'].update(live=True, resume=True, status_ack=True)
        await ws.send_json(msg)
        self.assertEqual((await ws.receive_json(timeout=2))['type'], 'status_ack')
        body = dict(build=5, attempt='b'*32)
        for extras, code in (({}, 409), (dict(live=1), 400), (dict(live=True), 200)):
            res = await self.client.post(path, headers=self.headers, json=dict(body, **extras))
            self.assertEqual(res.status, code)
        self.assertTrue((await res.json())['runningTransfer'])
        offer = await ws.receive_json(timeout=2)
        self.assertTrue(offer['live'])
        stop = dict(command_id='a'*32, desired_on=False)
        self.assertEqual((await self.client.post(base+'/power', headers=self.headers,
                                                 json=dict(stop, desired_on=True))).status, 409)
        self.assertEqual((await self.client.post(base+'/power', headers=self.headers, json=stop)).status, 202)
        self.assertIs((await ws.receive_json(timeout=2))['desired_on'], False)
        await ws.send_json(dict(type='ota_failed', build=5, transfer=offer['transfer'], failure='stopped'))
        await ws.send_json(dict(msg, radio_seq=2))
        await ws.receive_json(timeout=2)
        state = await (await self.client.get(path, headers=self.headers)).json()
        self.assertEqual(state['failure'], 'stopped')
        await ws.close()

    async def test_authenticated_reconnect_restores_transfer(self):
        self.service.ota.catalog = catalog(pathlib.Path(self.tmp.name))
        account = await self.register()
        key = {'Authorization': 'Bearer ' + account['device_key']}
        device = account['device_id']
        channel = '/v1/device-channel/' + device
        path = '/v1/devices/' + device + '/firmware'
        ws = await self.client.ws_connect(channel, headers=key)
        ready = report()
        ready['fw']['resume'] = True
        await ws.send_json(ready)
        for _ in range(50):
            state = await (await self.client.get(path, headers=self.headers)).json()
            if state['canInstall']:
                break
            await asyncio.sleep(.01)
        start = await self.client.post(path, headers=self.headers, json={'build': 5})
        self.assertEqual(start.status, 200)
        self.assertNotIn('transfer', await start.json())
        offer = await ws.receive_json(timeout=2)
        request = dict(type='ota_next', build=5, offset=0, transfer=offer['transfer'])
        await ws.send_json(request)
        packet = await ws.receive_bytes(timeout=2)
        await ws.close()
        state = await (await self.client.get(path, headers=self.headers)).json()
        self.assertEqual(state['phase'], 'sending')
        self.assertFalse(state['canInstall'])
        self.assertEqual((await self.client.post(path, headers=self.headers, json={'build':5})).status,409)
        ws = await self.client.ws_connect(channel, headers=key)
        await ws.send_json(request)
        self.assertEqual(await ws.receive_bytes(timeout=2), packet)
        for offset in (4096, 8192):
            await ws.send_json({**request, 'offset':offset})
            block = await ws.receive_bytes(timeout=2)
            self.assertEqual(struct.unpack('>II',block[:8]), (5,offset))
        await ws.send_json({**request, 'type':'ota_reboot'})
        await ws.close()
        ws = await self.client.ws_connect(channel, headers=key)
        await ws.send_json(report(5))
        await ws.close()
        self.assertEqual((await (await self.client.get(path, headers=self.headers)).json())['phase'], 'installed')

    async def test_phone_can_quit_and_reopen_while_the_module_downloads(self):
        manifest, _ = catalog(pathlib.Path(self.tmp.name))
        # A full-size test image with a short last packet, like the 4 MB board release.
        image = b'\xe9' + bytes(range(256)) * 4239 + bytes(95)
        manifest.update(size=len(image), sha256=hashlib.sha256(image).hexdigest())
        self.service.ota.catalog = manifest, image
        registration = await self.register()
        device = registration['device_id']
        url = self.client.make_url('/v1/devices/' + device + '/firmware')
        channel = '/v1/device-channel/' + device
        key = {'Authorization': 'Bearer ' + registration['device_key']}
        attempt = '1234abcd' * 4

        async def reopen():
            async with ClientSession(headers=self.headers) as phone:
                async with phone.get(url) as response:
                    self.assertEqual(response.status, 200)
                    self.assertEqual(response.headers['Cache-Control'], 'no-store')
                    return await response.json()

        ws = await self.client.ws_connect(channel, headers=key)
        await ws.send_json(report())
        for _ in range(50):
            if (await reopen())['canInstall']:
                break
            await asyncio.sleep(.01)
        async with ClientSession(headers=self.headers) as phone:
            async with phone.post(url, json=dict(build=5, attempt=attempt)) as response:
                self.assertEqual(response.status, 200)
                self.assertEqual((await response.json())['attempt'], attempt)

        # Only the module's WebSocket remains. A returning phone sends GETs only.
        self.assertEqual((await ws.receive_json(timeout=2))['type'], 'ota')
        received = bytearray()
        checkpoints = iter([46, 73, 82, 99])
        next_check = next(checkpoints)
        while len(received) < len(image):
            offset = len(received)
            await ws.send_json(dict(type='ota_next', build=5, offset=offset))
            packet = await ws.receive_bytes(timeout=2)
            self.assertEqual(struct.unpack('>II', packet[:8]), (5, offset))
            received.extend(packet[8:])
            if offset * 100 // len(image) == next_check:
                state = await reopen()
                self.assertEqual((state['attempt'], state['phase'], state['progress']),
                                 (attempt, 'sending', next_check))
                self.assertFalse(state['canInstall'])
                next_check = next(checkpoints, None)
        self.assertIsNone(next_check)
        self.assertEqual(received, image)
        await ws.send_json(dict(type='ota_reboot', build=5))
        await ws.close()
        state = await reopen()
        self.assertEqual((state['phase'], state['progress']), ('rebooting', 100))
        ws = await self.client.ws_connect(channel, headers=key)
        await ws.send_json(report(5, confirmed=False))
        self.assertEqual((await reopen())['phase'], 'rebooting')
        await ws.send_json(report(5))
        await ws.close()
        state = await reopen()
        self.assertEqual((state['attempt'], state['phase']), (attempt, 'installed'))
        self.assertIsNone(state['failure'])

    async def test_authenticated_transfer_control_lock_and_boot_confirmation(self):
        manifest, image = catalog(pathlib.Path(self.tmp.name))
        self.service.ota.catalog = manifest, image
        registration = await self.register()
        base = '/v1/devices/' + registration['device_id']
        url = base + '/firmware'
        key = {'Authorization': 'Bearer ' + registration['device_key']}
        channel = '/v1/device-channel/' + registration['device_id']
        ws = await self.client.ws_connect(channel, headers=key)
        other = await (await self.client.post('/v1/accounts')).json()
        for headers, status in [({}, 401), ({'Authorization': 'Bearer ' + other['owner_token']}, 404)]:
            self.assertEqual((await self.client.get(url, headers=headers)).status, status)
            self.assertEqual((await self.client.post(url, headers=headers, json={'build': 5})).status, status)

        async def wait(field, value):
            for _ in range(50):
                state = await (await self.client.get(url, headers=self.headers)).json()
                if state[field] == value:
                    return state
                await asyncio.sleep(.01)
            self.fail(str(state))

        await ws.send_json(report())
        await wait('canInstall', True)
        for build, status in [(True, 400), (4, 409), (5, 200), (5, 409)]:
            response = await self.client.post(url, headers=self.headers, json={'build': build})
            self.assertEqual(response.status, status)
        state = await wait('phase', 'sending')
        duplicate = await self.client.post(url, headers=self.headers, json={'build': 5, 'attempt': state['attempt']})
        self.assertEqual(duplicate.status, 200)
        self.assertEqual((await duplicate.json())['attempt'], state['attempt'])
        start = await ws.receive_json(timeout=2)
        self.assertEqual(start, dict(manifest, type='ota', expires_at=1800000015))
        self.assertLess(len(json.dumps(start)), 512)
        power = dict(command_id='aaaaabbbbbcccccddddde', desired_on=True)
        self.assertEqual((await self.client.post(base + '/power', json=power, headers=self.headers)).status, 409)
        data = b''
        while len(data) < len(image):
            await ws.send_json(dict(type='ota_next', build=5, offset=len(data)))
            packet = await ws.receive_bytes(timeout=2)
            self.assertEqual(struct.unpack('>II', packet[:8]), (5, len(data)))
            data += packet[8:]
        self.assertEqual(data, image)
        await ws.send_json(dict(type='ota_reboot', build=5))
        await wait('phase', 'rebooting')
        await ws.close()
        ws = await self.client.ws_connect(channel, headers=key)
        await ws.send_json(report(5, confirmed=False))
        state = await wait('installed', {'version': '1.5.0', 'build': 5})
        self.assertEqual(state['phase'], 'rebooting')
        await ws.send_json(report(5))
        state = await wait('phase', 'installed')
        self.assertFalse(state['canInstall'])
        await ws.close()
