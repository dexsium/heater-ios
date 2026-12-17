"""Loopback-only test server for simulated device telemetry.

Not production: plaintext HTTP, a single static test owner token, no actual
identity provider and NO heater command endpoint. Never expose to the network.
There is deliberately no command-line entry point or deployment configuration.
"""

import hmac
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from remote_control.bridge import AccessDenied


class LocalServer(ThreadingHTTPServer):
    def __init__(self, bridge, owner_id, owner_token):
        if not isinstance(owner_token, str) or len(owner_token) < 32 or not owner_token.isascii():
            raise ValueError('test token must contain at least 32 ASCII characters')
        self.bridge, self.owner_id, self.owner_token = bridge, owner_id, owner_token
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
            bridge = self.server.bridge
            if self.path == '/device/connect':
                session = bridge.connect_device(data['device_id'], data['key'])
                return self.reply(200, {'session': session})
            if self.path == '/device/report':
                ok = bridge.report(data['device_id'], data['session'], data['state'],
                                   data['radio_valid'], data['radio_age_ms'])
                return self.reply(200 if ok else 403, {'accepted': ok})
            if self.path == '/device/disconnect':
                bridge.disconnect_device(data['device_id'], data['session'])
                return self.reply(200, {'ok': True})
            if self.path == '/owner/status':
                token = self.headers.get('Authorization', '')
                expected = 'Bearer ' + self.server.owner_token
                if not token.isascii() or not hmac.compare_digest(token, expected):
                    raise AccessDenied('unauthorized')
                return self.reply(200, bridge.snapshot(self.server.owner_id, data['device_id']))
            return self.reply(404, {'error': 'not found'})
        except AccessDenied:
            return self.reply(403, {'error': 'forbidden'})
        except (ValueError, KeyError, TypeError, UnicodeDecodeError, json.JSONDecodeError):
            return self.reply(400, {'error': 'invalid request'})
