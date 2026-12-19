"""One signed release, streamed only to the requesting owner's connected ESP32."""

import hashlib
import json
import re
import struct
import secrets
import sqlite3
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path

TARGET = 'heater-esp32-4m-v1'
VERSION = re.compile(r'(?:0|[1-9][0-9]{0,4})(?:\.(?:0|[1-9][0-9]{0,4})){2}')
CHUNK = 4096
RESUME_TIMEOUT = 100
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
    transfer_id: str | None = None

    def reply(self, msg, now):
        if self.phase != 'sending' or now >= self.deadline:
            raise ValueError('inactive transfer')
        start = msg.get('offset')
        # A retry may fetch only the block that is still outstanding. It
        # cannot acknowledge bytes or keep a stalled job alive indefinitely.
        retry = self.transfer_id and self.sent > self.acknowledged and start == self.acknowledged
        if type(start) is not int or start >= len(self.image) or (start != self.sent and not retry):
            raise ValueError('unexpected offset')
        data = self.image[start:start + CHUNK]
        if not retry:
            self.acknowledged = start
            self.sent = start + len(data)
            self.deadline = now + (RESUME_TIMEOUT if self.transfer_id else 25)
        return struct.pack('>II', self.manifest['build'], start) + data


class Updates:
    def __init__(self, folder, clock, history=None):
        self.clock = clock
        self.catalog = release(folder)
        self.reports = {}
        self.pairing = {}
        self.resumable = set()
        self.live = set()
        self.jobs = {}
        self.results = {}
        self.records = {}
        self.history = history
        if self.history:
            with closing(sqlite3.connect(self.history)) as db, db:
                db.execute("CREATE TABLE IF NOT EXISTS ota (device TEXT PRIMARY KEY, record TEXT NOT NULL)")
                for device, raw in db.execute("SELECT device, record FROM ota"):
                    record = json.loads(raw)
                    self.records[device] = record
                    self.results[device] = record['phase']
            # Never resume an unverified transfer after a process restart.
            # A fresh device report can subsequently prove that it booted.
            for device, phase in list(self.results.items()):
                if phase in ('sending', 'rebooting'):
                    self.finish(device, 'failed', 'server_restart')

    def save(self, device, phase, failure=None):
        record = self.records.get(device)
        if record is None:
            return
        record.update(phase=phase, failure=failure)
        if self.history:
            with closing(sqlite3.connect(self.history)) as db, db:
                db.execute("INSERT OR REPLACE INTO ota VALUES (?,?)", (device, json.dumps(record)))

    def forget(self, device):
        self.live.discard(device)
        self.resumable.discard(device)
        self.jobs.pop(device, None)
        self.reports.pop(device, None)
        self.pairing.pop(device, None)
        self.results.pop(device, None)
        self.records.pop(device, None)
        if self.history:
            with closing(sqlite3.connect(self.history)) as db, db:
                db.execute("DELETE FROM ota WHERE device=?", (device,))

    def finish(self, device, phase, failure=None):
        self.jobs.pop(device, None)
        self.results[device] = phase
        self.save(device, phase, failure)

    def busy(self, device):
        job = self.jobs.get(device)
        if job and self.clock() >= job.deadline:
            self.finish(device, 'failed', 'boot_timeout' if job.phase == 'rebooting' else 'transfer_timeout')
        return device in self.jobs

    def disconnect(self, device):
        self.live.discard(device)
        self.resumable.discard(device)
        self.reports.pop(device, None)
        self.pairing.pop(device, None)
        job = self.jobs.get(device)
        if job and job.phase == 'sending' and not job.transfer_id:
            self.finish(device, 'failed', 'disconnected')

    def report(self, device, session, msg, age):
        now = self.clock()
        fw = msg.get('fw')
        self.live.discard(device)
        self.resumable.discard(device)
        if fw is None:
            self.reports[device] = (now, None, False, False, now)
            return
        installed = identity(fw)
        for flag in ('paired', 'ready', 'confirmed'):
            if type(fw.get(flag)) is not bool:
                raise ValueError('invalid firmware flags')
        self.pairing[device] = fw["paired"]
        if fw.get('resume') is True:
            self.resumable.add(device)
        running = (fw.get('live') is True and fw['paired'] and msg['state'] == 'RUNNING'
                   and msg.get('errorName') == 'NORMAL' and msg['radio_valid'] and age < 10000)
        if running:
            self.live.add(device)
        allowed = fw['ready'] and (running or not fw['paired'] or (
            msg['radio_valid'] and msg['state'] == 'OFF' and age < 30000))
        limit = 10000 if running else 30000
        until = now + (10 if not fw['paired'] else min(10, (limit-age)/1000))
        self.reports[device] = (now, installed, allowed, fw['confirmed'], until)
        job = self.jobs.get(device)
        fresh_after_boot = (not self.records.get(device, {}).get('live') or
                            (fw['paired'] and msg['radio_valid'] and age < 10000))
        # The last notification can be lost when the board reboots. Only
        # accept the actual target running in a new authenticated session.
        if (job and job.phase == 'sending' and job.sent == len(job.image)
                and session != job.session and installed == identity(job.manifest)):
            self.rebooting(device, job)
        if job and job.phase == 'rebooting' and session != job.session and fw['confirmed']:
            if installed == identity(job.manifest):
                if fresh_after_boot:
                    self.finish(device, 'installed')
            else:
                self.finish(device, 'failed', 'rollback')
        elif not job and fw['confirmed'] and self.results.get(device) == 'failed':
            record = self.records.get(device)
            if record and installed == record['target'] and fresh_after_boot:
                self.finish(device, 'installed')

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
        record = self.records.get(device, {})
        return dict(installed=current, latest=candidate, phase=phase, reason=problem,
                    attempt=record.get('attempt'), target=record.get('target'), failure=record.get('failure'),
                    canInstall=not problem and not job and confirmed and device not in self.live,
                    canInstallRunning=not problem and not job and confirmed and device in self.live,
                    runningTransfer=bool(job and record.get('live')),
                    progress=(job.acknowledged * 100 // len(job.image)) if job else 0)

    def accepts_stop(self, device):
        job = self.jobs.get(device)
        return bool(job and job.phase == 'sending' and job.sent < len(job.image)
                    and self.records[device].get('live') and device in self.live)

    def begin(self, device, session, wall, attempt=None, live=False):
        item, image = self.catalog
        self.records[device] = dict(attempt=attempt or secrets.token_hex(16), target=identity(item), live=live)
        self.save(device, 'sending')
        transfer_id = secrets.token_hex(16) if device in self.resumable else None
        timeout = RESUME_TIMEOUT if transfer_id else 25
        self.jobs[device] = Transfer(session, item, image, self.clock() + timeout, transfer_id=transfer_id)
        self.results.pop(device, None)
        offer = dict(type='ota', expires_at=int(wall) + 15, **item)
        if live:
            offer['live'] = True
        if transfer_id:
            offer['transfer'] = transfer_id
        return offer

    def rebooting(self, device, job):
        job.phase = 'rebooting'
        job.acknowledged = job.sent
        job.deadline = self.clock() + 155
        self.save(device, 'rebooting')

    def handle(self, device, session, msg):
        job = self.jobs.get(device)
        if (not job or not self.busy(device) or job.phase != 'sending'
                or (not job.transfer_id and session != job.session)
                or job.transfer_id != msg.get('transfer')
                or not positive(msg.get('build')) or msg['build'] != job.manifest['build']):
            raise ValueError('unknown transfer')
        if msg['type'] == 'ota_failed':
            reason = msg.get('failure')
            if reason not in ('manifest', 'storage', 'unsafe', 'integrity', 'invalid_packet',
                              'activation', 'transfer_timeout', 'disconnected', 'stopped'):
                if job.sent == 0:
                    reason = 'rejected'
                elif job.sent == len(job.image):
                    reason = 'finalize'
                else:
                    reason = 'interrupted'
            self.finish(device, 'failed', reason)
        elif msg['type'] == 'ota_reboot' and job.sent == len(job.image) and job.phase == 'sending':
            job.session = session
            self.rebooting(device, job)
        elif msg['type'] == 'ota_next':
            packet = job.reply(msg, self.clock())
            job.session = session
            return packet
        else:
            raise ValueError('invalid transfer state')
