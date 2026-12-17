"""Loopback-only test server for simulated device telemetry.

Not production: plaintext HTTP, a single static test owner token, no actual
identity provider and a simulated command endpoint. Never expose to the network
or connect to physical equipment.
There is deliberately no command-line entry point or deployment configuration.
"""

import hmac
import json
from threading import RLock
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from remote_control.bridge import AccessDenied
from remote_control.command_ledger import CommandConflict


class LocalServer(ThreadingHTTPServer):
    def __init__(self, bridge, owner_id, owner_token):
        if not isinstance(owner_token, str) or len(owner_token) < 32 or not owner_token.isascii():
            raise ValueError('test token must contain at least 32 ASCII characters')
        self.bridge, self.owner_id, self.owner_token = bridge, owner_id, owner_token
        self.lock = RLock()
        self.pending = {}
        super().__init__(('127.0.0.1', 0), Handler)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass  # Credentials and session identifiers must not enter logs.

    def reply(self, status, value):
        body = json.dumps(value, separators=(',', ':')).encode('utf-8')
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        try:
            size = int(self.headers.get('Content-Length', '-1'))
            if size < 0 or size > 4096:
                return self.reply(400, {'error': 'invalid request'})
            data = json.loads(self.rfile.read(size))
            if not isinstance(data, dict):
                return self.reply(400, {'error': 'invalid request'})
            with self.server.lock:
                return self.route(data)
        except AccessDenied:
            return self.reply(403, {'error': 'forbidden'})
        except CommandConflict:
            return self.reply(409, {'error': 'command conflict'})
        except (ValueError, KeyError, TypeError, UnicodeDecodeError, json.JSONDecodeError):
            return self.reply(400, {'error': 'invalid request'})

    def route(self, data):
            bridge = self.server.bridge
            if self.path == '/device/connect':
                session = bridge.connect_device(data['device_id'], data['key'])
                self.server.pending.pop(data['device_id'], None)
                return self.reply(200, {'session': session})
            if self.path == '/device/report':
                ok = bridge.report(data['device_id'], data['session'], data['state'],
                                   data['radio_valid'], data['radio_age_ms'])
                return self.reply(200 if ok else 403, {'accepted': ok})
            if self.path == '/device/disconnect':
                bridge.disconnect_device(data['device_id'], data['session'])
                pending = self.server.pending.get(data['device_id'])
                if pending and pending['session'] == data['session']:
                    self.server.pending.pop(data['device_id'], None)
                return self.reply(200, {'ok': True})
            if self.path == '/device/poll':
                pending = self.server.pending.get(data['device_id'])
                if not pending or pending['session'] != data['session']:
                    return self.reply(200, {'command': None})
                del self.server.pending[data['device_id']]
                if bridge.clock() >= pending['expires'] or not bridge.dispatch_is_current(
                        data['device_id'], data['session'], pending['desired_on']):
                    return self.reply(200, {'command': None})
                return self.reply(200, {'command': {'id': pending['id'], 'desired_on': pending['desired_on']}})
            if self.path in ('/owner/status', '/owner/power'):
                token = self.headers.get('Authorization', '')
                expected = 'Bearer ' + self.server.owner_token
                if not token.isascii() or not hmac.compare_digest(token, expected):
                    raise AccessDenied('unauthorized')
                if self.path == '/owner/status':
                    return self.reply(200, bridge.snapshot(self.server.owner_id, data['device_id']))
                outcome, session = bridge.request_power(self.server.owner_id, data['device_id'],
                                                        data['command_id'], data['desired_on'])
                if outcome.value == 'send_once':
                    self.server.pending[data['device_id']] = {'id': data['command_id'], 'session': session,
                        'desired_on': data['desired_on'], 'expires': bridge.clock() + 3}
                return self.reply(200, {'result': outcome.value})
            return self.reply(404, {'error': 'not found'})
