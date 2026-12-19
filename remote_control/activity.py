"""Confirmed observations, one-shot jobs and owner-scoped notification delivery."""
import asyncio
import json
import logging
import re
import secrets
import sqlite3
import time

from aiohttp import web

ACTIVE = {'STARTUP', 'WARMING', 'WARM WAIT', 'PRE-RUN', 'RUNNING'}
ENDING = {'SHUTDOWN', 'SHUTTING', 'COOLING'}
KINDS = {'started', 'stopping', 'stopped', 'lost', 'restored', 'error', 'lowVoltage', 'schedule'}
LOG = logging.getLogger(__name__)


class Activity:
    def __init__(self, path, provider=None):
        self.db = sqlite3.connect(path)
        self.db.executescript("""
          CREATE TABLE IF NOT EXISTS totals(device TEXT PRIMARY KEY, seconds REAL DEFAULT 0, revision INT DEFAULT 0);
          CREATE TABLE IF NOT EXISTS points(device TEXT, at INT, ambient REAL, voltage REAL, PRIMARY KEY(device,at));
          CREATE TABLE IF NOT EXISTS events(id INTEGER PRIMARY KEY,device TEXT, at INT, text TEXT);
          CREATE INDEX IF NOT EXISTS recent ON events(device,id);
          CREATE TABLE IF NOT EXISTS jobs(device TEXT PRIMARY KEY,owner TEXT,kind TEXT,at INT,id TEXT UNIQUE);
          CREATE TABLE IF NOT EXISTS notices(device TEXT,installation TEXT,token TEXT,kinds TEXT,name TEXT,
                                             PRIMARY KEY(device,installation), UNIQUE(device,token));
        """)
        self.provider = provider
        self.queue = asyncio.Queue(512)
        self.last = {}
        self.samples = {}
        self.low = set()
        self.lost = set()

    def forget(self, device):
        with self.db:
            for table in ('totals', 'points', 'events', 'jobs', 'notices'):
                self.db.execute('DELETE FROM ' + table + ' WHERE device=?', (device,))
        for mapping in (self.last, self.samples):
            mapping.pop(device, None)
        self.lost.discard(device)
        self.low.discard(device)

    def event(self, device, at, kind, text):
        with self.db:
            self.db.execute('INSERT INTO events(device,at,text) VALUES(?,?,?)', (device, int(at), text))
            self.db.execute("""DELETE FROM events WHERE device=? AND id <=
                              (SELECT id FROM events WHERE device=? ORDER BY id DESC LIMIT 1 OFFSET 500)""", (device, device))
        if self.provider and kind:
            try:
                self.queue.put_nowait((device, kind, text, time.monotonic()))
            except asyncio.QueueFull:
                LOG.warning('Push queue full')

    def observe(self, device, now, at, fields):
        if device in self.lost:
            self.lost.remove(device)
            self.event(device, at, 'restored', 'Связь восстановлена')
        state, error = fields['state'], fields.get('errorName')
        prior, problem, then = self.last.get(device, (None, None, now))
        self.last[device] = (state, error, now)
        if prior != state and prior is not None:
            if state in ACTIVE and prior not in ACTIVE:
                self.event(device, at, 'started', 'Запуск подтверждён')
            elif state in ENDING and prior not in ENDING:
                self.event(device, at, 'stopping', 'Идёт остановка и охлаждение')
            elif state == 'OFF':
                self.event(device, at, 'stopped', 'Продувка завершена. Отопитель выключен' if prior in ENDING else 'Отопитель выключен')
            elif state == 'RUNNING':
                self.event(device, at, None, 'Отопитель работает')
        if error and error != problem and error not in ('NORMAL', 'STANDBY', 'UNKNOWN'):
            self.event(device, at, 'error', 'Ошибка отопителя · ' + error)
        voltage, room = fields.get('voltage'), fields.get('ambient')
        if voltage is not None and 0 < voltage < 11.5 and device not in self.low:
            self.low.add(device)
            self.event(device, at, 'lowVoltage', 'Питание ниже 11,5 В · %.1f В' % voltage)
        if voltage is not None and voltage >= 12:
            self.low.discard(device)
        # Gaps never contribute to hours. Buffer small deltas to limit disk writes.
        last, delta = self.samples.get(device, (0, 0))
        if state == prior == 'RUNNING' and 0 < now - then <= 10:
            delta += now - then
        if at - last >= 60 or state != prior:
            with self.db:
                self.db.execute('INSERT OR IGNORE INTO totals(device) VALUES(?)', (device,))
                self.db.execute('UPDATE totals SET seconds=seconds+? WHERE device=?', (delta, device))
                self.db.execute('INSERT OR REPLACE INTO points VALUES(?,?,?,?)', (device, int(at), room, voltage))
                self.db.execute('DELETE FROM points WHERE device=? AND at<?', (device, at - 86400))
            self.samples[device] = (at, 0)
        else:
            self.samples[device] = (last, delta)

    def check_links(self, now, at):
        for device, (_, _, seen) in self.last.items():
            if now - seen >= 30 and device not in self.lost:
                self.lost.add(device)
                self.event(device, at, 'lost', 'Нет свежего ответа отопителя более 30 секунд')

    def read(self, device, now):
        data = self.db.execute('SELECT seconds,revision FROM totals WHERE device=?', (device,)).fetchone() or (0, 0)
        jobs = self.db.execute('SELECT kind,at FROM jobs WHERE device=?', (device,))
        points = self.db.execute('SELECT at,ambient,voltage FROM points WHERE device=? AND at>=? ORDER BY at', (device, now - 86400))
        events = self.db.execute('SELECT id,at,text FROM events WHERE device=? ORDER BY id DESC LIMIT 100', (device,))
        return dict(seconds=int(data[0] + self.samples.get(device, (0, 0))[1]), revision=data[1],
                    jobs=[dict(kind=k, at=t) for k, t in jobs],
                    points=[dict(at=t, ambient=a, voltage=v) for t, a, v in points],
                    events=[dict(id=i, at=t, text=txt) for i, t, txt in events])

    def schedule(self, device, owner, body, now, eligible):
        kind, at = body.get('kind'), body.get('at')
        if (kind not in ('start', 'stop') or type(at) is not int or body.get('confirmed') is not True
                or type(body.get('revision')) is not int or (at and not 30 <= at - now <= 604800)):
            raise web.HTTPBadRequest()
        with self.db:
            self.db.execute('INSERT OR IGNORE INTO totals(device) VALUES(?)', (device,))
            if self.db.execute('UPDATE totals SET revision=revision+1 WHERE device=? AND revision=?',
                               (device, body['revision'])).rowcount != 1:
                raise web.HTTPConflict()
            if at:
                if not eligible or self.db.execute('SELECT 1 FROM jobs WHERE device=?', (device,)).fetchone():
                    raise web.HTTPConflict()
                self.db.execute('INSERT INTO jobs VALUES(?,?,?,?,?)', (device, owner, kind, at, secrets.token_hex(16)))
            elif not self.db.execute('DELETE FROM jobs WHERE device=? AND kind=?', (device, kind)).rowcount:
                raise web.HTTPConflict()
        self.event(device, now, None, ('Запланирован запуск' if kind == 'start' else 'Таймер остановки установлен')
                   if at else 'Задание отменено')

    def consume(self, device, uid):
        # Commit before sending anything. A restart can skip but cannot replay a job.
        with self.db:
            if not self.db.execute('DELETE FROM jobs WHERE device=? AND id=?', (device, uid)).rowcount:
                return False
            self.db.execute('UPDATE totals SET revision=revision+1 WHERE device=?', (device,))
        return True

    def subscribe(self, device, body):
        token, kinds, installation = (body.get(k) for k in ('token', 'kinds', 'installation'))
        name = body.get('name')
        if (not isinstance(installation, str) or not re.fullmatch('[a-fA-F0-9-]{36}', installation)
                or not isinstance(kinds, list) or not all(isinstance(k, str) and k in KINDS for k in kinds)
                or not isinstance(name, str) or len(name) > 256 or not isinstance(token, str)
                or (kinds and not re.fullmatch('(?:[a-f0-9]{2}){16,256}', token))):
            raise web.HTTPBadRequest()
        with self.db:
            if not kinds:
                self.db.execute('DELETE FROM notices WHERE device=? AND installation=?', (device, installation))
                return 'disabled'
            self.db.execute('INSERT OR REPLACE INTO notices VALUES(?,?,?,?,?)',
                            (device, installation, token, json.dumps(sorted(set(kinds))), name[:48]))
        return 'registered' if self.provider else 'unavailable'

    async def deliver(self):
        while True:
            device, kind, text, created = await self.queue.get()
            try:
                rows = self.db.execute('SELECT token,kinds,name FROM notices WHERE device=?', (device,)).fetchall()
                for token, kinds, name in rows:
                    if kind not in json.loads(kinds) or time.monotonic() - created > 90:
                        continue
                    if await self.provider.send(token, name, text) == 'invalid':
                        with self.db:
                            self.db.execute('DELETE FROM notices WHERE device=? AND token=?', (device, token))
            except Exception:
                LOG.warning('Notification delivery failed')
            finally:
                self.queue.task_done()
