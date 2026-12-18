"""One signed release, streamed only to the requesting owner's connected ESP32."""

import hashlib
import json
import re
import struct
from dataclasses import dataclass
from pathlib import Path

TARGET = 'heater-esp32-4m-v1'
VERSION = re.compile(r'(?:0|[1-9][0-9]{0,4})(?:\.(?:0|[1-9][0-9]{0,4})){2}')
CHUNK = 4096
MAX_SIZE = 0x140000


def positive(n):
    return type(n) is int and 0 < n <= 2147483647


def canonical(data):
    return ('heater-ota-v1|{target}|{version}|{build}|{size}|{sha256}'.format(**data)).encode('ascii')


def identity(data):
    if (not isinstance(data, dict) or not positive(data.get('build'))
            or not isinstance(data.get('version'), str) or not VERSION.fullmatch(data['version'])):
        raise ValueError('bad firmware version')
    return {key: data[key] for key in ('version', 'build')}


def release(folder):
    if folder is None:
        return None
    manifest = Path(folder) / 'latest.json'
    if not manifest.exists():
        return None
    if manifest.stat().st_size > 1024:
        raise ValueError('oversize manifest')
    item = json.loads(manifest.read_bytes())
    identity(item)
    if (set(item) != {'target', 'version', 'build', 'size', 'sha256', 'signature'}
            or item['target'] != TARGET or not positive(item['size']) or item['size'] > MAX_SIZE
            or not isinstance(item['signature'], str) or not re.fullmatch('[a-f0-9]{136,144}', item['signature'])
            or len(item['signature']) % 2):
        raise ValueError('bad manifest')
    with (Path(folder) / f"{item['build']}.bin").open('rb') as stream:
        image = stream.read(MAX_SIZE + 1)
    if (len(image) != item['size'] or not image.startswith(b'\xe9')
            or hashlib.sha256(image).hexdigest() != item['sha256']):
        raise ValueError('bad image')
    # The device verifies the publisher's signature independently before erasing a slot.
    return item, image


@dataclass
class Transfer:
    session: str
    manifest: dict
    image: bytes
    deadline: float
    sent: int = 0
    acknowledged: int = 0
    phase: str = 'sending'

    def reply(self, msg, now):
        if self.phase != 'sending' or now >= self.deadline or self.sent >= len(self.image):
            raise ValueError('inactive transfer')
        if type(msg.get('offset')) is not int or msg['offset'] != self.sent:
            raise ValueError('unexpected offset')
        self.acknowledged = self.sent
        data = self.image[self.sent:self.sent + CHUNK]
        packet = struct.pack('>II', self.manifest['build'], self.sent) + data
        self.sent += len(data)
        self.deadline = now + 25
        return packet


class Updates:
    def __init__(self, folder, clock):
        self.clock = clock
        self.catalog = release(folder)
        self.reports = {}
        self.pairing = {}
        self.jobs = {}
        self.results = {}

    def finish(self, device, phase):
        self.jobs.pop(device, None)
        self.results[device] = phase

    def busy(self, device):
        job = self.jobs.get(device)
        if job and self.clock() >= job.deadline:
            self.finish(device, 'failed')
        return device in self.jobs

    def disconnect(self, device):
        self.reports.pop(device, None)
        self.pairing.pop(device, None)
        job = self.jobs.get(device)
        if job and job.phase == 'sending':
            self.finish(device, 'failed')

    def report(self, device, session, msg, age):
        now = self.clock()
        fw = msg.get('fw')
        if fw is None:
            self.reports[device] = (now, None, False, False, now)
            return
        installed = identity(fw)
        for flag in ('paired', 'ready', 'confirmed'):
            if type(fw.get(flag)) is not bool:
                raise ValueError('invalid firmware flags')
        self.pairing[device] = fw["paired"]
        allowed = fw['ready'] and (not fw['paired'] or (
            msg['radio_valid'] and msg['state'] == 'OFF' and age < 30000))
        until = now + (10 if not fw['paired'] else min(10, (30000-age)/1000))
        self.reports[device] = (now, installed, allowed, fw['confirmed'], until)
        job = self.jobs.get(device)
        if job and job.phase == 'rebooting' and session != job.session and fw['confirmed']:
            self.finish(device, 'installed' if installed == identity(job.manifest) else 'failed')

    def describe(self, device, online, blocked):
        self.busy(device)
        job = self.jobs.get(device)
        now = self.clock()
        last, current, allowed, confirmed, until = self.reports.get(device, (-100, None, False, False, 0))
        candidate = identity(self.catalog[0]) if self.catalog else None
        phase = self.results.get(device, 'idle')
        problem = None
        if job:
            phase = job.phase
        elif not online or now - last >= 10:
            problem = 'offline'
        elif current is None:
            problem = 'usb'
        elif not confirmed:
            phase = 'rebooting'
        elif not candidate:
            problem = 'empty'
        elif candidate['build'] <= current['build']:
            problem = 'current'
        elif blocked:
            problem = 'busy'
        elif not allowed or now >= until:
            problem = 'unsafe'
        return dict(installed=current, latest=candidate, phase=phase, reason=problem,
                    canInstall=not problem and not job and confirmed,
                    progress=(job.acknowledged * 100 // len(job.image)) if job else 0)

    def begin(self, device, session, wall):
        item, image = self.catalog
        self.jobs[device] = Transfer(session, item, image, self.clock() + 25)
        self.results.pop(device, None)
        return dict(type='ota', expires_at=int(wall) + 15, **item)

    def handle(self, device, session, msg):
        job = self.jobs.get(device)
        if (not job or not self.busy(device) or session != job.session
                or not positive(msg.get('build')) or msg['build'] != job.manifest['build']):
            raise ValueError('unknown transfer')
        if msg['type'] == 'ota_failed':
            self.finish(device, 'failed')
        elif msg['type'] == 'ota_reboot' and job.sent == len(job.image) and job.phase == 'sending':
            job.phase = 'rebooting'
            job.acknowledged = job.sent
            job.deadline = self.clock() + 155
        elif msg['type'] == 'ota_next':
            return job.reply(msg, self.clock())
        else:
            raise ValueError('invalid transfer state')
