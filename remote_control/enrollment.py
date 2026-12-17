"""Enrollment primitives for a future authenticated service; no HTTP API.

Provisioning and transport are deliberately outside this module. The caller
must authenticate the owner and deliver generated credentials securely.
"""

import hashlib
import hmac
import secrets
import sqlite3
from contextlib import closing


class EnrollmentError(Exception):
    pass


def _digest(value):
    return hashlib.sha256(value.encode('ascii')).digest()


class EnrollmentStore:
    def __init__(self, path):
        self.path = str(path)
        with closing(sqlite3.connect(self.path)) as db, db:
            db.executescript('''
                CREATE TABLE IF NOT EXISTS enrolled_devices (
                    device_id TEXT PRIMARY KEY,
                    device_key_hash BLOB NOT NULL,
                    owner_id TEXT,
                    claim_hash BLOB,
                    claim_expires REAL
                );
            ''')
            columns = {row[1] for row in db.execute('PRAGMA table_info(enrolled_devices)')}
            if 'module_id' not in columns:
                db.execute('ALTER TABLE enrolled_devices ADD COLUMN module_id TEXT')
            db.execute('CREATE UNIQUE INDEX IF NOT EXISTS unique_owner_module ON enrolled_devices(owner_id, module_id) WHERE owner_id IS NOT NULL AND module_id IS NOT NULL')

    def provision(self, device_id, now, lifetime_seconds=300, module_id=None):
        """Create new device credentials and one-time code, returned once.

        The code is high entropy, not suitable for manual entry. A future UI
        may encode it as a QR code. Existing devices are never overwritten.
        """
        if not isinstance(device_id, str) or not device_id or lifetime_seconds <= 0 or lifetime_seconds > 600:
            raise ValueError('invalid device ID or expiration')
        key, claim = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
        try:
            with closing(sqlite3.connect(self.path)) as db, db:
                db.execute('INSERT INTO enrolled_devices (device_id, device_key_hash, owner_id, claim_hash, claim_expires, module_id) VALUES (?, ?, NULL, ?, ?, ?)',
                           (device_id, _digest(key), _digest(claim), now + lifetime_seconds, module_id))
        except sqlite3.IntegrityError as exc:
            raise EnrollmentError('device already provisioned') from exc
        return key, claim

    def provision_for_owner(self, device_id, key, module_id, owner_id):
        """Idempotently register credentials created and retained by the owner."""
        try:
            key_hash = _digest(key)
            with closing(sqlite3.connect(self.path, isolation_level=None)) as db, db:
                db.execute('BEGIN IMMEDIATE')
                row = db.execute('SELECT device_id, device_key_hash FROM enrolled_devices WHERE owner_id = ? AND module_id = ?',
                                 (owner_id, module_id)).fetchone()
                if row:
                    if row[0] != device_id or not hmac.compare_digest(row[1], key_hash):
                        raise EnrollmentError('module already registered')
                else:
                    db.execute('INSERT INTO enrolled_devices (device_id, device_key_hash, owner_id, module_id) VALUES (?, ?, ?, ?)',
                               (device_id, key_hash, owner_id, module_id))
                db.commit()
        except (sqlite3.IntegrityError, UnicodeEncodeError) as exc:
            raise EnrollmentError('invalid or conflicting credentials') from exc

    def claim(self, device_id, claim_code, owner_id, now):
        if not all(isinstance(s, str) and s for s in (device_id, claim_code, owner_id)):
            raise EnrollmentError('invalid claim')
        try:
            code_hash = _digest(claim_code)
        except UnicodeEncodeError as exc:
            raise EnrollmentError('invalid claim') from exc
        with closing(sqlite3.connect(self.path, isolation_level=None)) as db, db:
            db.execute('BEGIN IMMEDIATE')
            row = db.execute('SELECT owner_id, claim_hash, claim_expires FROM enrolled_devices WHERE device_id = ?',
                             (device_id,)).fetchone()
            if not row or row[0] is not None or row[1] is None or now >= row[2] or not hmac.compare_digest(code_hash, row[1]):
                raise EnrollmentError('invalid or expired claim')
            db.execute('UPDATE enrolled_devices SET owner_id = ?, claim_hash = NULL, claim_expires = NULL WHERE device_id = ?',
                       (owner_id, device_id))
            db.commit()

    def authenticate_device(self, device_id, key):
        if not isinstance(key, str):
            return False
        try:
            key_hash = _digest(key)
        except UnicodeEncodeError:
            return False
        with closing(sqlite3.connect(self.path)) as db:
            row = db.execute('SELECT device_key_hash FROM enrolled_devices WHERE device_id = ?', (device_id,)).fetchone()
            return row is not None and hmac.compare_digest(key_hash, row[0])

    def is_owner(self, device_id, owner_id):
        with closing(sqlite3.connect(self.path)) as db:
            row = db.execute('SELECT owner_id FROM enrolled_devices WHERE device_id = ?', (device_id,)).fetchone()
            return bool(row and row[0] is not None and row[0] == owner_id)

    def find_module(self, owner_id, module_id):
        with closing(sqlite3.connect(self.path)) as db:
            row = db.execute('SELECT device_id FROM enrolled_devices WHERE owner_id = ? AND module_id = ?',
                             (owner_id, module_id)).fetchone()
            return row[0] if row else None

    def owner_devices(self, owner_id):
        with closing(sqlite3.connect(self.path)) as db:
            return db.execute('SELECT device_id, module_id FROM enrolled_devices WHERE owner_id = ? ORDER BY device_id',
                              (owner_id,)).fetchall()

    def owner_device_count(self, owner_id):
        with closing(sqlite3.connect(self.path)) as db:
            return db.execute('SELECT COUNT(*) FROM enrolled_devices WHERE owner_id = ?', (owner_id,)).fetchone()[0]

    def discard_unclaimed(self, device_id):
        with closing(sqlite3.connect(self.path)) as db, db:
            db.execute('DELETE FROM enrolled_devices WHERE device_id = ? AND owner_id IS NULL', (device_id,))
