"""Anonymous per-installation accounts; owner secrets are never stored raw."""

import hashlib
import secrets
import sqlite3
from contextlib import closing


class AccountStore:
    def __init__(self, path, limit=100):
        self.path = str(path)
        self.limit = limit
        with closing(sqlite3.connect(self.path)) as db, db:
            db.execute('CREATE TABLE IF NOT EXISTS accounts (owner_id TEXT PRIMARY KEY, token_hash BLOB UNIQUE NOT NULL)')

    def create(self):
        token = secrets.token_urlsafe(32)
        owner_id = secrets.token_urlsafe(24)
        digest = hashlib.sha256(token.encode('ascii')).digest()
        with closing(sqlite3.connect(self.path, isolation_level=None)) as db, db:
            db.execute('BEGIN IMMEDIATE')
            if db.execute('SELECT COUNT(*) FROM accounts').fetchone()[0] >= self.limit:
                raise ValueError('account capacity reached')
            db.execute('INSERT INTO accounts VALUES (?, ?)', (owner_id, digest))
            db.commit()
        return token

    def identify(self, token):
        if not isinstance(token, str) or not token.isascii() or not 43 <= len(token) <= 128:
            return None
        digest = hashlib.sha256(token.encode('ascii')).digest()
        with closing(sqlite3.connect(self.path)) as db:
            row = db.execute('SELECT owner_id FROM accounts WHERE token_hash = ?', (digest,)).fetchone()
            return row[0] if row else None
