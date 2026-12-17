"""Experimental cloud API. Not ready for deployment or physical heaters.

Run only behind a correctly configured TLS reverse proxy bound to loopback.
Missing: secure first provisioning, account recovery, device-side transport,
command outcome reconciliation, full telemetry and hardware validation.
"""

import asyncio
import hmac
import secrets
import time

from aiohttp import web, WSMsgType

from remote_control.bridge import AccessDenied, Bridge
from remote_control.command_ledger import CommandConflict
from remote_control.coordinator import Outcome
from remote_control.enrollment import EnrollmentError


class CloudService:
    def __init__(self, enrollment, ledger, owner_token, *, clock=time.monotonic, wall=time.time):
        if not isinstance(owner_token, str) or not owner_token.isascii() or len(owner_token) < 43:
            raise ValueError('owner token must be a high-entropy ASCII secret')
        self.enrollment = enrollment
        self.bridge = Bridge(enrollment, ledger, clock)
        self.owner_token = owner_token
        self.owner_id = 'owner'
        self.wall = wall
        self.lock = asyncio.Lock()
        self.sockets = {}
        self.pending = {}
        self.radio_sequences = {}
        self.radio_samples = {}

    def app(self):
        app = web.Application(client_max_size=4096)
        app.add_routes([
            web.post('/v1/devices', self.create_device),
            web.get('/v1/devices/{device_id}/status', self.status),
            web.post('/v1/devices/{device_id}/power', self.power),
            web.get('/v1/device-channel/{device_id}', self.device_channel),
        ])
        return app

    def require_owner(self, request):
        supplied = request.headers.get('Authorization', '')
        expected = 'Bearer ' + self.owner_token
        if not supplied.isascii() or not hmac.compare_digest(supplied, expected):
            raise web.HTTPUnauthorized()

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
        self.require_owner(request)
        device_id = secrets.token_urlsafe(24)
        key, claim = self.enrollment.provision(device_id, self.wall())
        self.enrollment.claim(device_id, claim, self.owner_id, self.wall())
        # Returned only over TLS to the authenticated owner. No URL or logs.
        return web.json_response({'device_id': device_id, 'device_key': key},
                                 headers={'Cache-Control': 'no-store'})

    async def status(self, request):
        self.require_owner(request)
        try:
            result = self.bridge.snapshot(self.owner_id, request.match_info['device_id'])
        except AccessDenied:
            raise web.HTTPNotFound()
        return web.json_response(result, headers={'Cache-Control': 'no-store'})

    async def power(self, request):
        self.require_owner(request)
        body = await self.json_object(request)
        command_id, desired_on = body.get('command_id'), body.get('desired_on')
        if not isinstance(command_id, str) or not command_id.isascii() or not 16 <= len(command_id) <= 128 or not isinstance(desired_on, bool):
            raise web.HTTPBadRequest()
        device_id = request.match_info['device_id']
        async with self.lock:
            try:
                outcome, session_id = self.bridge.request_power(self.owner_id, device_id, command_id, desired_on)
            except AccessDenied:
                raise web.HTTPNotFound()
            except CommandConflict:
                raise web.HTTPConflict()
            if outcome == Outcome.SEND_ONCE:
                connection = self.sockets.get(device_id)
                if not connection or connection[0] != session_id or connection[1].closed or not self.bridge.dispatch_is_current(device_id, session_id, desired_on):
                    return web.json_response({'result': 'unknown'}, status=202)
                try:
                    await asyncio.wait_for(connection[1].send_json({'type': 'power', 'id': command_id, 'desired_on': desired_on}), timeout=2)
                except (ConnectionError, RuntimeError, asyncio.TimeoutError):
                    return web.json_response({'result': 'unknown'}, status=202)
                self.pending[device_id] = {'id': command_id, 'session': session_id,
                                           'desired_on': desired_on, 'baseline': None}
                return web.json_response({'result': 'sent_unconfirmed'}, status=202)
            return web.json_response({'result': outcome.value})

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
                old = self.sockets.get(device_id)
                self.sockets[device_id] = (session, ws)
                self.radio_sequences[device_id] = (session, -1)
                self.radio_samples.pop(device_id, None)
            if old:
                await old[1].close()
            async for message in ws:
                if message.type != WSMsgType.TEXT:
                    break
                try:
                    data = message.json()
                    if not isinstance(data, dict):
                        raise ValueError('unsupported message')
                    async with self.lock:
                        if self.sockets.get(device_id, (None,))[0] != session:
                            break
                        if data.get('type') == 'status':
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
                            accepted = self.bridge.report(device_id, session, data['state'], data['radio_valid'], age)
                            if not accepted:
                                break
                            self.radio_sequences[device_id] = (session, sequence)
                            self.radio_samples[device_id] = {'sequence': sequence, 'state': data['state'],
                                                              'age': age, 'time': now}
                            pending = self.pending.get(device_id)
                            target = 'RUNNING' if pending and pending['desired_on'] else 'OFF'
                            if pending and pending['session'] == session and pending['baseline'] is not None and sequence > pending['baseline'] and data['radio_valid'] and age < 30000 and data['state'] == target:
                                self.bridge.coordinator.ledger.resolve(pending['id'])
                                del self.pending[device_id]
                        elif data.get('type') == 'command_sent':
                            pending = self.pending.get(device_id)
                            baseline = data['radio_seq']
                            if not pending or pending['session'] != session or pending['id'] != data['id'] or pending['baseline'] is not None or isinstance(baseline, bool) or not isinstance(baseline, int) or baseline < 0 or baseline < self.radio_sequences[device_id][1] or baseline > 2**53 - 1:
                                raise ValueError('invalid command acknowledgement')
                            pending['baseline'] = baseline
                        else:
                            raise ValueError('unsupported message')
                except (ValueError, KeyError, TypeError):
                    break
        finally:
            async with self.lock:
                if self.sockets.get(device_id, (None,))[0] == session:
                    self.sockets.pop(device_id, None)
                    self.radio_sequences.pop(device_id, None)
                    self.radio_samples.pop(device_id, None)
                pending = self.pending.get(device_id)
                if pending and pending['session'] == session:
                    del self.pending[device_id]  # Ledger stays unresolved on disconnect.
                self.bridge.disconnect_device(device_id, session)
            await ws.close()
        return ws
