"""Experimental cloud API. Not ready for deployment or physical heaters.

Run only behind a correctly configured TLS reverse proxy bound to loopback.
Missing: secure first provisioning, account recovery, device-side transport,
command outcome reconciliation, full telemetry and hardware validation.
"""

import asyncio
import logging
import json
from remote_control.activity import Activity, ACTIVE, ENDING
import math
import re
import secrets
import sqlite3
import time
from collections import deque
from pathlib import Path

from aiohttp import web, WSMsgType

from remote_control.ota import Updates
from remote_control.bridge import AccessDenied, Bridge
from remote_control.command_ledger import CommandConflict
from remote_control.coordinator import Outcome
from remote_control.enrollment import EnrollmentError


class CloudService:
    def __init__(self, enrollment, ledger, accounts, *, clock=time.monotonic, wall=time.time, device_limit=100, firmware_dir=None, provider=None):
        self.enrollment = enrollment
        self.bridge = Bridge(enrollment, ledger, clock)
        self.accounts = accounts
        self.device_limit = device_limit
        self.registrations = deque()
        self.wall = wall
        self.lock = asyncio.Lock()
        self.sockets = {}
        self.pending = {}
        history = Path(firmware_dir).parent / 'ota.sqlite' if firmware_dir else None
        self.ota = Updates(firmware_dir, clock, history)
        self.radio_sequences = {}
        self.radio_samples = {}
        self.telemetry_fields = {}
        self.activity = Activity(Path(enrollment.path).parent / 'activity.sqlite', provider)

    def app(self):
        app = web.Application(client_max_size=4096)
        app.cleanup_ctx.append(self.lifecycle)
        app.add_routes([
            web.get('/v1/devices/{device_id}/activity', self.activity_api),
            web.post('/v1/devices/{device_id}/notices', self.activity_api),
            web.post('/v1/devices/{device_id}/schedule', self.activity_api),
            web.post('/v1/accounts', self.create_account),
            web.post('/v1/devices', self.create_device),
            web.get('/v1/devices', self.list_devices),
            web.get('/v1/modules/{module_id}', self.find_module),
            web.get('/v1/devices/{device_id}/status', self.status),
            web.post('/v1/devices/{device_id}/local', self.local_access),
            web.get('/v1/devices/{device_id}/firmware', self.firmware),
            web.post('/v1/devices/{device_id}/firmware', self.firmware),
            web.post('/v1/devices/{device_id}/power', self.power),
            web.post('/v1/devices/{device_id}/adjustment', self.adjustment),
            web.post('/v1/devices/{device_id}/reconcile', self.reconcile),
            web.post('/v1/devices/{device_id}/reset/{step:authorize|complete}', self.factory_reset),
            web.get('/v1/device-channel/{device_id}', self.device_channel),
        ])
        return app

    def require_owner(self, request):
        supplied = request.headers.get('Authorization', '')
        if not supplied.startswith('Bearer '):
            raise web.HTTPUnauthorized()
        owner_id = self.accounts.identify(supplied.removeprefix('Bearer '))
        if owner_id is None:
            raise web.HTTPUnauthorized()
        return owner_id

    async def create_account(self, request):
        # A global limit avoids trusting spoofable forwarded IP headers.
        now = time.monotonic()
        while self.registrations and now - self.registrations[0] >= 60:
            self.registrations.popleft()
        if len(self.registrations) >= 10:
            raise web.HTTPTooManyRequests()
        self.registrations.append(now)
        try:
            token = self.accounts.create()
        except ValueError:
            raise web.HTTPServiceUnavailable()
        return web.json_response({'owner_token': token}, headers={'Cache-Control': 'no-store'})

    @staticmethod
    async def json_object(request):
        try:
            body = await request.json()
        except (ValueError, UnicodeDecodeError):
            raise web.HTTPBadRequest()
        if not isinstance(body, dict):
            raise web.HTTPBadRequest()
        return body

    async def create_device(self, request):
        owner_id = self.require_owner(request)
        module_id = None
        body = {}
        if request.can_read_body:
            body = await self.json_object(request)
            module_id = body.get('module_id')
            if not isinstance(module_id, str) or len(module_id) != 12 or any(c not in '0123456789ABCDEF' for c in module_id):
                raise web.HTTPBadRequest()
        if 'device_id' in body or 'device_key' in body:
            device_id, key = body.get('device_id'), body.get('device_key')
            if (not module_id or not isinstance(device_id, str) or not re.fullmatch(r'[A-Za-z0-9_-]{16,128}', device_id)
                    or not isinstance(key, str) or not re.fullmatch(r'[A-Za-z0-9_-]{43,128}', key)):
                raise web.HTTPBadRequest()
            if not self.enrollment.find_module(owner_id, module_id) and self.enrollment.owner_device_count(owner_id) >= self.device_limit:
                raise web.HTTPTooManyRequests()
            try:
                self.enrollment.provision_for_owner(device_id, key, module_id, owner_id)
            except EnrollmentError:
                raise web.HTTPConflict()
            return web.json_response({'device_id': device_id, 'device_key': key}, headers={'Cache-Control': 'no-store'})
        if self.enrollment.owner_device_count(owner_id) >= self.device_limit:
            raise web.HTTPTooManyRequests()
        if module_id:
            if self.enrollment.find_module(owner_id, module_id):
                raise web.HTTPConflict()
        device_id = secrets.token_urlsafe(24)
        key, claim = self.enrollment.provision(device_id, self.wall(), module_id=module_id)
        try:
            self.enrollment.claim(device_id, claim, owner_id, self.wall())
        except sqlite3.IntegrityError:
            self.enrollment.discard_unclaimed(device_id)
            raise web.HTTPConflict()
        # Returned only over TLS to the authenticated owner. No URL or logs.
        return web.json_response({'device_id': device_id, 'device_key': key},
                                 headers={'Cache-Control': 'no-store'})

    async def find_module(self, request):
        owner_id = self.require_owner(request)
        module_id = request.match_info['module_id']
        if len(module_id) != 12 or any(c not in '0123456789ABCDEF' for c in module_id):
            raise web.HTTPBadRequest()
        device_id = self.enrollment.find_module(owner_id, module_id)
        if device_id is None:
            raise web.HTTPNotFound()
        return web.json_response({'device_id': device_id}, headers={'Cache-Control': 'no-store'})

    async def list_devices(self, request):
        owner_id = self.require_owner(request)
        devices = [{'device_id': device_id, 'module_id': module_id}
                   for device_id, module_id in self.enrollment.owner_devices(owner_id)]
        return web.json_response({'devices': devices}, headers={'Cache-Control': 'no-store'})

    async def local_access(self, request):
        owner = self.require_owner(request)
        device = request.match_info['device_id']
        key = self.enrollment.lan_access(device, owner)
        if not key:
            raise web.HTTPNotFound()
        return web.json_response({'key': key}, headers={'Cache-Control': 'no-store'})

    async def status(self, request):
        owner_id = self.require_owner(request)
        device_id = request.match_info['device_id']
        async with self.lock:
            if not self.enrollment.is_owner(device_id, owner_id):
                raise web.HTTPNotFound()
            now = self.bridge.clock()
            online, sample, age = self.bridge.coordinator.telemetry(device_id, now)
            result = {'online': online, 'state': sample.state if sample else None,
                      'radioValid': sample is not None, 'radioAgeMs': age,
                      'commandPending': self.bridge.coordinator.ledger.unresolved(device_id)}
            if sample:
                result.update(self.telemetry_fields.get(device_id, {}))
            report = self.radio_samples.get(device_id)
            if sample and report and report.get('modern'):
                result['radioSeq'] = report['sequence']
                if sample.v1_value(now) is not None:
                    result['v1Control'] = True
            if sample and result.get('version') == 'V1':
                self.v1_readings(result, report, now)
            if online and report:
                sensor = self.climate(report.get('sht31'), now - report['time'])
                if sensor is not None:
                    result['sht31'] = sensor
                if 0 <= now - report['time'] < 30:
                    radio = self.radio_status(report.get('radio'), sample is not None)
                    if radio is not None:
                        result['radio'] = radio
            return web.json_response(result, headers={'Cache-Control': 'no-store'})

    @staticmethod
    def radio_status(value, fresh):
        """Forward diagnostics separately from the last valid heater frame."""
        if not isinstance(value, dict) or value.get('chip') not in ('ready', 'timeout', 'identity', 'config', 'unknown'):
            return None
        if any(type(value.get(key)) is not bool for key in ('paired', 'searching')):
            return None
        result = {key: value[key] for key in ('chip', 'paired', 'searching')}
        for key in ('revision', 'reason', 'drops', 'recoveries', 'repairs', 'restarts', 'wifiRssi', 'rssi'):
            item = value.get(key)
            low, high = (0, 255 if key in ('revision', 'reason') else 2**32 - 1)
            if key == 'rssi':
                if not fresh or value['chip'] != 'ready' or not value['paired'] or value['searching']:
                    continue
                low, high = -138, -1
            elif key == 'wifiRssi':
                low, high = -127, -1
            if type(item) is int and low <= item <= high:
                result[key] = item
        return result

    @staticmethod
    def climate(value, elapsed=0):
        """Only forward complete controller readings, independent of RF status."""
        if not isinstance(value, dict) or not math.isfinite(elapsed) or not 0 <= elapsed < 15:
            return None
        t, rh, age = (value.get(k) for k in ('temperature', 'humidity', 'ageMs'))
        if (type(t) not in (int, float) or not -40 <= t <= 125 or
                type(rh) not in (int, float) or not 0 <= rh <= 100 or
                type(age) is not int or not 0 <= age < 15_000):
            return None
        age += int(elapsed * 1000)
        if age >= 15_000:
            return None
        return {'temperature': t, 'humidity': rh, 'ageMs': age}

    @staticmethod
    def v1_readings(result, report, now):
        # A V1 reply may contain only the heater state. Never renew a stored
        # measurement from a newer state or from polling this HTTP endpoint.
        result.pop('pump', None)
        # Bind the component page to the very same fresh state. Do not copy
        # a previous page across a phase change or infer one from a setpoint.
        page = report.get('v1Page') if report else None
        if (type(page) is int and page in (0x2A, 0x2E, 0x2C)
                and result.get('radioValid') is True
                and 0 <= now - report['time'] < 30
                and result.get('state') == {0x2A: 'STARTUP', 0x2E: 'WARMING', 0x2C: 'RUNNING'}[page]):
            result['v1Page'] = page
        raw = report.get('v1AgeMs') if report else None
        ages = {}
        if isinstance(raw, dict):
            elapsed = now - report['time']
            if 0 <= elapsed < 30:
                delta = int(elapsed * 1000)
                for key in ('ambient', 'heat', 'voltage', 'control'):
                    age = raw.get(key)
                    if type(age) is int and 0 <= age < 30000 - delta:
                        ages[key] = age + delta
            result['v1AgeMs'] = ages
        for key, field in (('ambient', 'ambient'), ('heat', 'case'), ('voltage', 'voltage')):
            if key not in ages:
                result.pop(field, None)
        if 'control' not in ages:
            result.pop('mode', None)
        if result.get('mode') != 'AUTO':
            result.pop('setpoint', None)
        if result.get('mode') == 'MANUAL':
            level = report.get('powerLevel')
            if type(level) is int and 1 <= level <= 6:
                result['powerLevel'] = level

    @staticmethod
    def fields(data):
        result = {}
        for key in ('voltage', 'ambient', 'case', 'setpoint', 'pump'):
            value = data.get(key)
            if value is not None:
                if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or abs(value) > 10000:
                    raise ValueError('invalid telemetry')
                result[key] = value
        for key, allowed in (('mode', ('AUTO', 'MANUAL')), ('version', ('V1', 'V2'))):
            value = data.get(key)
            if value is not None:
                if value not in allowed:
                    raise ValueError('invalid telemetry')
                result[key] = value
        value = data.get('errorName')
        if value is not None:
            if not isinstance(value, str) or not value.isascii() or len(value) > 32:
                raise ValueError('invalid telemetry')
            result['errorName'] = value
        return result

    async def firmware(self, request):
        owner = self.require_owner(request)
        device = request.match_info['device_id']
        install = request.method == 'POST'
        body = await self.json_object(request) if install else {}
        async with self.lock:
            if not self.enrollment.is_owner(device, owner):
                raise web.HTTPNotFound()
            connection = self.sockets.get(device)
            online = bool(connection and not connection[1].closed)
            blocked = (device in self.pending or self.bridge.coordinator.ledger.unresolved(device)
                       or self.enrollment.reset_pending(device, self.wall()))
            info = self.ota.describe(device, online, blocked)
            if install:
                attempt = body.get('attempt')
                if attempt is not None and (not isinstance(attempt, str) or not re.fullmatch('[a-f0-9]{32}', attempt)):
                    raise web.HTTPBadRequest()
                live = body.get('live', False)
                if type(live) is not bool or (live and not attempt):
                    raise web.HTTPBadRequest()
                if set(body) - {'build', 'attempt', 'live'} or type(body.get('build')) is not int:
                    raise web.HTTPBadRequest()
                if attempt and info['attempt'] == attempt:
                    if body['build'] != info['target']['build']:
                        raise web.HTTPConflict()
                    return web.json_response(info, headers={'Cache-Control': 'no-store'})
                permitted = info['canInstallRunning'] if live else info['canInstall']
                if not permitted or body['build'] != info['latest']['build']:
                    raise web.HTTPConflict()
                message = self.ota.begin(device, connection[0], self.wall(), attempt, live=live)
                try:
                    await asyncio.wait_for(connection[1].send_json(message), 2)
                except (OSError, asyncio.TimeoutError, RuntimeError):
                    self.ota.finish(device, 'failed', 'disconnected')
                    raise web.HTTPServiceUnavailable()
                info = self.ota.describe(device, online, blocked)
            return web.json_response(info, headers={'Cache-Control': 'no-store'})

    async def factory_reset(self, request):
        owner = self.require_owner(request)
        device_id = request.match_info['device_id']
        body = await self.json_object(request)
        module, nonce = body.get('module_id'), body.get('nonce')
        if (body.get('device_id') != device_id or not re.fullmatch(r'[A-Za-z0-9_-]{16,128}', device_id)
                or not isinstance(module, str) or not re.fullmatch(r'[A-F0-9]{12}', module)
                or not isinstance(nonce, str) or not re.fullmatch(r'[a-f0-9]{32}', nonce)):
            raise web.HTTPBadRequest()
        headers = {'Cache-Control': 'no-store'}
        async with self.lock:
            if request.match_info['step'] == 'authorize':
                if set(body) != {'device_id', 'module_id', 'nonce'}:
                    raise web.HTTPBadRequest()
                if self.enrollment.find_module(owner, module) != device_id:
                    raise web.HTTPNotFound()
                if self.ota.busy(device_id) or device_id in self.pending or self.bridge.coordinator.ledger.unresolved(device_id):
                    return web.json_response({'result': 'busy'}, headers=headers)
                proof = self.enrollment.authorize_reset(owner, module, device_id, nonce, self.wall())
                return web.json_response({'result': 'authorized', 'authorization': proof}, headers=headers)
            receipt = body.get('receipt')
            if (set(body) != {'device_id', 'module_id', 'nonce', 'receipt'}
                    or not isinstance(receipt, str) or not re.fullmatch('[a-f0-9]{64}', receipt)):
                raise web.HTTPBadRequest()
            if not self.enrollment.finish_reset(owner, module, device_id, nonce, receipt):
                return web.json_response({'result': 'invalid'}, headers=headers)
            self.ota.forget(device_id)
            self.activity.forget(device_id)
            connection = self.sockets.get(device_id)
        if connection:
            # The registration is already revoked. Do not let a disappearing
            # peer consume the entire HTTP timeout during its restart.
            try:
                await asyncio.wait_for(connection[1].close(), timeout=1)
            except (ConnectionError, RuntimeError, asyncio.TimeoutError):
                pass
        return web.json_response({'result': 'reset'}, headers=headers)

    async def power(self, request):
        owner_id = self.require_owner(request)
        body = await self.json_object(request)
        command_id, desired_on = body.get('command_id'), body.get('desired_on')
        if not isinstance(command_id, str) or not command_id.isascii() or not 16 <= len(command_id) <= 128 or not isinstance(desired_on, bool):
            raise web.HTTPBadRequest()
        device_id = request.match_info['device_id']
        async with self.lock:
            return await self.dispatch_power(owner_id, device_id, command_id, desired_on)

    async def dispatch_power(self, owner_id, device_id, command_id, desired_on):
        busy = self.ota.busy(device_id) and (desired_on or not self.ota.accepts_stop(device_id))
        if (busy or self.enrollment.reset_pending(device_id, self.wall())) and self.enrollment.is_owner(device_id, owner_id):
            raise web.HTTPConflict()
        try:
            outcome, session_id = self.bridge.request_power(owner_id, device_id, command_id, desired_on)
        except AccessDenied:
            raise web.HTTPNotFound()
        except CommandConflict:
            raise web.HTTPConflict()
        if outcome == Outcome.SEND_ONCE:
            connection = self.sockets.get(device_id)
            if not connection or connection[0] != session_id or connection[1].closed or not self.bridge.dispatch_is_current(device_id, session_id, desired_on):
                return web.json_response({'result': 'unknown'}, status=202)
            now = self.wall()
            if not math.isfinite(now) or now < 1700000000:
                return web.json_response({'result': 'unknown'}, status=202)
            try:
                await asyncio.wait_for(connection[1].send_json({'type': 'power', 'id': command_id, 'desired_on': desired_on,
                                                                 'expires_at': int(now) + 5}), timeout=2)
            except (ConnectionError, RuntimeError, asyncio.TimeoutError):
                return web.json_response({'result': 'unknown'}, status=202)
            self.pending[device_id] = {'id': command_id, 'session': session_id,
                                       'action': 'power', 'desired_on': desired_on, 'baseline': None,
                                       'created': self.bridge.clock()}
            return web.json_response({'result': 'sent_unconfirmed'}, status=202)
        return web.json_response({'result': outcome.value})

    async def adjustment(self, request):
        owner_id = self.require_owner(request)
        body = await self.json_object(request)
        command_id, action, target_mode = body.get('command_id'), body.get('action'), body.get('target_mode')
        if not isinstance(command_id, str) or not command_id.isascii() or not 16 <= len(command_id) <= 128 or action not in ('up', 'down', 'mode') or (action == 'mode' and target_mode not in ('AUTO', 'MANUAL')):
            raise web.HTTPBadRequest()
        device_id = request.match_info['device_id']
        async with self.lock:
            if (self.ota.busy(device_id) or self.enrollment.reset_pending(device_id, self.wall())) and self.enrollment.is_owner(device_id, owner_id):
                raise web.HTTPConflict()
            try:
                if not self.enrollment.is_owner(device_id, owner_id):
                    raise web.HTTPNotFound()
                _, reading, _ = self.bridge.coordinator.telemetry(device_id, self.bridge.clock())
                v1 = reading is not None and reading.version == 'V1'
                if reading and (v1 or 'expected_version' in body):
                    number = reading.v1_value(self.bridge.clock()) if v1 else (
                        reading.setpoint if reading.mode == 'AUTO' else reading.pump)
                    if (body.get('expected_version') != reading.version or body.get('expected_mode') != reading.mode
                            or type(body.get('expected_value')) not in (int, float) or body['expected_value'] != number):
                        raise web.HTTPConflict()
                outcome, session_id, value = self.bridge.request_adjustment(owner_id, device_id, command_id, action, target_mode)
            except AccessDenied:
                raise web.HTTPNotFound()
            except CommandConflict:
                raise web.HTTPConflict()
            if outcome == Outcome.SEND_ONCE:
                connection = self.sockets.get(device_id)
                now = self.wall()
                if not connection or connection[0] != session_id or connection[1].closed or not math.isfinite(now) or now < 1700000000:
                    return web.json_response({'result': 'unknown'}, status=202)
                message = {'type': 'adjustment', 'id': command_id, 'action': action, 'expires_at': int(now) + 5}
                if v1:
                    message.update(expected_v1=value['value'], expected_auto=value['mode'] == 'AUTO')
                    value['v1'] = True
                if action == 'mode':
                    message['target_mode'] = target_mode
                try:
                    await asyncio.wait_for(connection[1].send_json(message), timeout=2)
                except (ConnectionError, RuntimeError, asyncio.TimeoutError):
                    return web.json_response({'result': 'unknown'}, status=202)
                self.pending[device_id] = {'id': command_id, 'session': session_id, 'action': action,
                                           'value': value, 'target_mode': target_mode, 'baseline': None,
                                           'created': self.bridge.clock()}
                return web.json_response({'result': 'sent_unconfirmed'}, status=202)
            return web.json_response({'result': outcome.value})

    async def reconcile(self, request):
        owner_id = self.require_owner(request)
        body = await self.json_object(request)
        expected = body.get('expected_state')
        if expected not in ('OFF', 'RUNNING'):
            raise web.HTTPBadRequest()
        device_id = request.match_info['device_id']
        async with self.lock:
            if (self.ota.busy(device_id) or self.enrollment.reset_pending(device_id, self.wall())) and self.enrollment.is_owner(device_id, owner_id):
                raise web.HTTPConflict()
            if not self.enrollment.is_owner(device_id, owner_id):
                raise web.HTTPNotFound()
            online, sample, _ = self.bridge.coordinator.telemetry(device_id, self.bridge.clock())
            if not online or not sample or sample.state != expected:
                raise web.HTTPConflict()
            active = self.pending.get(device_id)
            if active and self.bridge.clock() - active['created'] < 180:
                raise web.HTTPConflict()
            command_id = self.bridge.coordinator.ledger.unresolved_id(device_id)
            connection = self.sockets.get(device_id)
            now = self.wall()
            if not command_id or not connection or connection[1].closed or not math.isfinite(now) or now < 1700000000:
                raise web.HTTPConflict()
            session_id = connection[0]
            try:
                await asyncio.wait_for(connection[1].send_json({'type': 'reconcile', 'id': command_id,
                    'expected_on': expected == 'RUNNING', 'expires_at': int(now) + 5}), timeout=2)
            except (ConnectionError, RuntimeError, asyncio.TimeoutError):
                return web.json_response({'result': 'unknown'}, status=202)
            self.pending[device_id] = {'id': command_id, 'session': session_id, 'action': 'reconcile',
                                       'expected': expected, 'baseline': None, 'created': self.bridge.clock()}
            return web.json_response({'result': 'sent_unconfirmed'}, status=202)

    async def device_channel(self, request):
        device_id = request.match_info['device_id']
        authorization = request.headers.get('Authorization', '')
        if not authorization.startswith('Bearer '):
            raise web.HTTPUnauthorized()
        key = authorization.removeprefix('Bearer ')
        ws = web.WebSocketResponse(heartbeat=15, max_msg_size=4096, compress=False)
        if not ws.can_prepare(request).ok:
            raise web.HTTPBadRequest()
        try:
            session = self.bridge.connect_device(device_id, key)
        except AccessDenied:
            raise web.HTTPUnauthorized()
        try:
            await ws.prepare(request)
            async with self.lock:
                if not self.enrollment.authenticate_device(device_id, key):
                    return ws
                self.ota.disconnect(device_id)
                old = self.sockets.get(device_id)
                self.sockets[device_id] = (session, ws)
                self.radio_sequences[device_id] = (session, -1)
                self.radio_samples.pop(device_id, None)
                self.telemetry_fields.pop(device_id, None)
            if old:
                await old[1].close()
            async for message in ws:
                if message.type != WSMsgType.TEXT:
                    break
                try:
                    data = message.json()
                    if not isinstance(data, dict):
                        raise ValueError('unsupported message')
                    if data.get('type') in ('ota_next', 'ota_failed', 'ota_reboot'):
                        async with self.lock:
                            if self.sockets.get(device_id, (None,))[0] != session:
                                break
                            packet = self.ota.handle(device_id, session, data)
                        if packet:
                            await asyncio.wait_for(ws.send_bytes(packet), 5)
                        continue
                    async with self.lock:
                        if self.sockets.get(device_id, (None,))[0] != session:
                            break
                        if data.get('type') == 'status':
                            fields = self.fields(data)
                            sequence = data['radio_seq']
                            last = self.radio_sequences[device_id][1]
                            if isinstance(sequence, bool) or not isinstance(sequence, int) or not 0 <= sequence <= 2**53 - 1 or sequence < last:
                                raise ValueError('invalid radio sequence')
                            age = data['radio_age_ms']
                            if isinstance(age, bool) or not isinstance(age, int) or not 0 <= age <= 2**32 - 1:
                                raise ValueError('invalid radio age')
                            sample = self.radio_samples.get(device_id)
                            now = self.bridge.clock()
                            if sample and sequence == sample['sequence']:
                                if data['state'] != sample['state'] or now < sample['time']:
                                    raise ValueError('same radio frame cannot change state')
                                age = min(2**32 - 1, max(age, sample['age'] + int((now - sample['time']) * 1000)))
                            fw = data.get('fw')
                            modern = (isinstance(fw, dict) and type(fw.get('build')) is int and fw['build'] >= 28
                                      and fw.get('confirmed') is True and fw.get('paired') is True)
                            control = {}
                            if (modern and fields.get('version') == 'V1' and data['state'] == 'RUNNING'
                                    and fields.get('errorName') == 'NORMAL' and isinstance(data.get('v1AgeMs'), dict)):
                                a = data['v1AgeMs'].get('control')
                                if type(a) is int and 0 <= a < 30000:
                                    control = {'_control_age': max(a, age), 'powerLevel': data.get('powerLevel')}
                            accepted = self.bridge.report(device_id, session, data['state'], data['radio_valid'], age, {**fields, **control})
                            if not accepted:
                                break
                            self.radio_sequences[device_id] = (session, sequence)
                            self.radio_samples[device_id] = {'sequence': sequence, 'state': data['state'], 'modern': modern,
                                                              'age': age, 'time': now,
                                                              'radio': self.radio_status(data.get('radio'), data['radio_valid'] and age < 30000),
                                                              'v1AgeMs': data.get('v1AgeMs'),
                                                              'v1Page': data.get('v1Page'),
                                                              'powerLevel': data.get('powerLevel'),
                                                              'sht31': self.climate(data.get('sht31'))}
                            self.ota.report(device_id, session, data, age)
                            self.telemetry_fields[device_id] = fields
                            if data['radio_valid'] and age < 30000 and data['state'] in ACTIVE | ENDING | {'OFF'}:
                                observation = dict(fields, state=data['state'], radioValid=True)
                                if fields.get('version') == 'V1':
                                    self.v1_readings(observation, self.radio_samples[device_id], now)
                                try:
                                    self.activity.observe(device_id, now, self.wall(), observation)
                                except sqlite3.Error:
                                    logging.warning('Activity storage unavailable')
                            pending = self.pending.get(device_id)
                            confirmed = False
                            if pending and pending['action'] == 'power':
                                confirmed = data['state'] == ('RUNNING' if pending['desired_on'] else 'OFF')
                            elif pending and pending.get('value', {}).get('v1'):
                                _, reading, _ = self.bridge.coordinator.telemetry(device_id, now)
                                number = reading.v1_value(now) if reading else None
                                if number is not None:
                                    if pending['action'] == 'mode':
                                        confirmed = reading.mode == pending['target_mode']
                                    elif reading.mode == pending['value']['mode']:
                                        confirmed = number == pending['value']['value'] + (1 if pending['action'] == 'up' else -1)
                            elif pending and pending['action'] == 'mode':
                                confirmed = fields.get('mode') == pending['target_mode']
                            elif pending and pending['action'] in ('up', 'down') and fields.get('mode') == pending['value']['mode']:
                                measurement = fields.get('setpoint' if fields.get('mode') == 'AUTO' else 'pump')
                                if measurement is not None:
                                    confirmed = measurement > pending['value']['value'] if pending['action'] == 'up' else measurement < pending['value']['value']
                            # Retire missed adjustments only after delivery expires and fresh
                            # stable radio feedback. Never report success or resend.
                            retired = (pending and pending['action'] in ('up', 'down', 'mode')
                                       and now - pending['created'] >= 15 and data['state'] in ('RUNNING', 'OFF'))
                            if pending and pending['session'] == session and pending['baseline'] is not None and sequence > pending['baseline'] and data['radio_valid'] and age < 30000 and (confirmed or retired):
                                self.bridge.coordinator.ledger.resolve(pending['id'])
                                del self.pending[device_id]
                        elif data.get('type') == 'command_sent':
                            pending = self.pending.get(device_id)
                            baseline = data['radio_seq']
                            if not pending or pending['session'] != session or pending['id'] != data['id'] or pending['baseline'] is not None or isinstance(baseline, bool) or not isinstance(baseline, int) or baseline < 0 or baseline < self.radio_sequences[device_id][1] or baseline > 2**53 - 1:
                                raise ValueError('invalid command acknowledgement')
                            pending['baseline'] = baseline
                        elif data.get('type') == 'command_rejected':
                            pending = self.pending.get(device_id)
                            if not pending or pending['session'] != session or pending['id'] != data['id'] or pending['baseline'] is not None:
                                raise ValueError('invalid command rejection')
                            if pending['action'] != 'reconcile':
                                self.bridge.coordinator.ledger.resolve(pending['id'])
                            del self.pending[device_id]
                        elif data.get('type') == 'command_reconciled':
                            pending = self.pending.get(device_id)
                            online, sample, _ = self.bridge.coordinator.telemetry(device_id, self.bridge.clock())
                            if not pending or pending['action'] != 'reconcile' or pending['session'] != session or pending['id'] != data['id'] or not online or not sample or sample.state != pending['expected']:
                                raise ValueError('invalid reconciliation')
                            self.bridge.coordinator.ledger.resolve(pending['id'])
                            del self.pending[device_id]
                        else:
                            raise ValueError('unsupported message')
                    # Acknowledge accepted telemetry outside the coordinator
                    # lock. An ACK never confirms a heater command or RF state.
                    if data.get('type') == 'status' and (data.get('fw') or {}).get('status_ack') is True:
                        await asyncio.wait_for(ws.send_json({'type': 'status_ack'}), 5)
                except (ValueError, KeyError, TypeError, ConnectionError, asyncio.TimeoutError):
                    break
        finally:
            async with self.lock:
                if self.sockets.get(device_id, (None,))[0] == session:
                    self.ota.disconnect(device_id)
                    self.sockets.pop(device_id, None)
                    self.radio_sequences.pop(device_id, None)
                    self.radio_samples.pop(device_id, None)
                    self.telemetry_fields.pop(device_id, None)
                pending = self.pending.get(device_id)
                if pending and pending['session'] == session:
                    del self.pending[device_id]  # Ledger stays unresolved on disconnect.
                self.bridge.disconnect_device(device_id, session)
            await ws.close()
        return ws

    async def lifecycle(self, app):
        tasks = [asyncio.create_task(self.timer())]
        if self.activity.provider:
            tasks.append(asyncio.create_task(self.activity.deliver()))
        try:
            yield
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
            if self.activity.provider:
                await self.activity.provider.client.aclose()
            self.activity.db.close()

    def eligible(self, device, start):
        now = self.bridge.clock()
        _, sample, age = self.bridge.coordinator.telemetry(device, now)
        report = self.radio_samples.get(device, {})
        info = self.telemetry_fields.get(device, {})
        if (not sample or age >= 10000 or not report.get('modern') or self.ota.busy(device)
                or self.enrollment.reset_pending(device, self.wall()) or device in self.pending
                or self.bridge.coordinator.ledger.unresolved(device)):
            return False
        return (sample.state == 'OFF' and info.get('errorName') == 'NORMAL') if start else sample.state == 'RUNNING'

    async def activity_api(self, request):
        owner = self.require_owner(request)
        device = request.match_info['device_id']
        body = await self.json_object(request) if request.method == 'POST' else {}
        async with self.lock:
            if not self.enrollment.is_owner(device, owner):
                raise web.HTTPNotFound()
            now = self.wall()
            if request.path.endswith('/notices'):
                return web.json_response({'result': self.activity.subscribe(device, body)})
            if request.path.endswith('/schedule'):
                self.activity.schedule(device, owner, body, now, self.eligible(device, body.get('kind') == 'start'))
            return web.json_response(self.activity.read(device, now), headers={'Cache-Control': 'no-store'})

    async def tick(self):
        async with self.lock:
            self.activity.check_links(self.bridge.clock(), self.wall())
            jobs = self.activity.db.execute('SELECT device,owner,kind,at,id FROM jobs').fetchall()
            for device, owner, kind, at, uid in jobs:
                now = self.wall()
                start = kind == 'start'
                _, sample, _ = self.bridge.coordinator.telemetry(device, self.bridge.clock())
                changed = sample and ((start and sample.state != 'OFF') or (not start and sample.state != 'RUNNING'))
                if now < at and not changed:
                    continue
                if not self.activity.consume(device, uid) or not self.enrollment.is_owner(device, owner):
                    continue
                text = 'Запуск' if start else 'Таймер остановки'
                outcome = 'пропущен из-за смены режима' if changed else 'пропущен, нет свежих данных или истекло время'
                if not changed and 0 <= now - at <= 5 and self.eligible(device, start):
                    try:
                        response = await self.dispatch_power(owner, device, uid, start)
                        sent = json.loads(response.body)['result'] == 'sent_unconfirmed'
                        outcome = 'команда отправлена, ждём ответ' if sent else 'команда не подтверждена'
                    except web.HTTPException:
                        outcome = 'команда отклонена'
                self.activity.event(device, now, 'schedule', text + ' · ' + outcome)

    async def timer(self):
        while True:
            await asyncio.sleep(1)
            try:
                await self.tick()
            except Exception:
                logging.exception('Activity check failed')
