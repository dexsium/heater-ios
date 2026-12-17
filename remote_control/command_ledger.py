"""Durable at-most-once dispatch reservation, not an actual transport.

This module cannot by itself authorize requests, validate telemetry, guarantee
device connectivity or confirm that an appliance acted on a command. Callers
must enforce those conditions and serialize observations with reservations.
"""

import sqlite3
from contextlib import closing


class CommandConflict(Exception):
    pass


class DeviceBusy(Exception):
    pass


class CommandLedger:
    def __init__(self, path):
        self.path = str(path)
        with closing(sqlite3.connect(self.path)) as db, db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS commands (
                    command_id TEXT PRIMARY KEY,
                    device_id TEXT NOT NULL,
                    desired_on INTEGER NOT NULL CHECK(desired_on IN (0, 1)),
                    status TEXT NOT NULL CHECK(status IN ('reserved', 'resolved'))
                );
                CREATE UNIQUE INDEX IF NOT EXISTS one_unresolved_per_device
                    ON commands(device_id) WHERE status = 'reserved';
            """)
            columns = {row[1] for row in db.execute('PRAGMA table_info(commands)')}
            if 'action' not in columns:
                db.execute("ALTER TABLE commands ADD COLUMN action TEXT NOT NULL DEFAULT 'power'")

    def lookup(self, command_id):
        with closing(sqlite3.connect(self.path)) as db:
            return db.execute('SELECT device_id, desired_on, status, action FROM commands WHERE command_id = ?',
                              (command_id,)).fetchone()

    def unresolved(self, device_id):
        with closing(sqlite3.connect(self.path)) as db:
            return db.execute("SELECT 1 FROM commands WHERE device_id = ? AND status = 'reserved'",
                              (device_id,)).fetchone() is not None

    def unresolved_id(self, device_id):
        with closing(sqlite3.connect(self.path)) as db:
            row = db.execute("SELECT command_id FROM commands WHERE device_id = ? AND status = 'reserved'",
                             (device_id,)).fetchone()
            return row[0] if row else None

    def reserve_dispatch(self, command_id, device_id, desired_on, action='power'):
        """Return True once only; False for the same request replayed.

        A True result is durably recorded *before* any send. If the process
        crashes or transport fails, the outcome remains unknown and the
        command must never be resent automatically.
        """
        if not isinstance(command_id, str) or not command_id or not isinstance(device_id, str) or not device_id:
            raise ValueError('command and device IDs are required')
        if not isinstance(desired_on, bool):
            raise ValueError('desired_on must be a boolean')
        if action not in ('power', 'up', 'down', 'mode'):
            raise ValueError('unsupported action')
        with closing(sqlite3.connect(self.path, timeout=5, isolation_level=None)) as db, db:
            db.execute('BEGIN IMMEDIATE')
            row = db.execute('SELECT device_id, desired_on, action FROM commands WHERE command_id = ?',
                             (command_id,)).fetchone()
            if row:
                if row != (device_id, int(desired_on), action):
                    raise CommandConflict('command ID reused with different request')
                db.commit()
                return False
            if db.execute("SELECT 1 FROM commands WHERE device_id = ? AND status = 'reserved'",
                          (device_id,)).fetchone():
                raise DeviceBusy('an earlier command has an unresolved outcome')
            db.execute("INSERT INTO commands (command_id, device_id, desired_on, status, action) VALUES (?, ?, ?, 'reserved', ?)",
                       (command_id, device_id, int(desired_on), action))
            db.commit()
            return True

    def resolve(self, command_id):
        """Release a reservation only after an independently verified outcome.

        This method does not verify telemetry. A production integration must
        validate a new device report and authenticated identity first.
        """
        with closing(sqlite3.connect(self.path)) as db, db:
            result = db.execute("UPDATE commands SET status = 'resolved' WHERE command_id = ? AND status = 'reserved'",
                                (command_id,))
            return result.rowcount == 1
