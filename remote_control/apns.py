"""APNs provider. The key stays outside the repository and web root."""
import json
import time
from pathlib import Path


class Provider:
    def __init__(self, config, key):
        import httpx
        import jwt
        self.client = httpx.AsyncClient(http2=True, timeout=6, trust_env=False)
        self.jwt, self.key, self.config = jwt, key, config
        self.issued = self.token = None
        self.authorization()

    def authorization(self):
        now = int(time.time())
        if self.issued is None or now - self.issued >= 3000 or now < self.issued:
            self.token = self.jwt.encode({'iss': self.config['team'], 'iat': now}, self.key, algorithm='ES256',
                                         headers={'kid': self.config['kid']})
            self.issued = now
        return 'bearer ' + self.token

    async def send(self, token, name, text):
        headers = {'apns-topic': 'ru.heater.ios', 'apns-push-type': 'alert', 'apns-priority': '10',
                   'apns-expiration': str(int(time.time()) + 120), 'authorization': self.authorization()}
        response = await self.client.post('https://api.push.apple.com/3/device/' + token, headers=headers,
            json={'aps': {'alert': {'title': name or 'Отопитель', 'body': text}, 'sound': 'default'}})
        if response.status_code == 410 or (response.status_code == 400 and response.json().get('reason') == 'BadDeviceToken'):
            return 'invalid'
        if response.status_code != 200:
            raise RuntimeError('APNs declined notification')
        return 'sent'


def load(path):
    config = Path(path) / 'apns.json'
    if config.exists():
        import site
        site.addsitedir(str(Path(__file__).resolve().parents[1] / 'push_dependencies'))
        return Provider(json.loads(config.read_text()), (Path(path) / 'apns.p8').read_bytes())
