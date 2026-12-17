"""Local command decision coordinator for one process; no network endpoint.

Connection state is deliberately held only in memory. Restart or disconnect
removes the trusted session and observations. Commands reserved by the durable
ledger stay unresolved until a future integration verifies the outcome.
"""

from dataclasses import dataclass
from enum import Enum
from threading import RLock

from remote_control.command_ledger import CommandConflict, DeviceBusy
from remote_control.power_policy import Decision, Status, decide_power


class Outcome(Enum):
    SEND_ONCE = 'send_once'
    ALREADY_SET = 'already_set'
    REJECT = 'reject'
    REPLAY = 'replay'


@dataclass
class Session:
    session_id: str
    status: Status | None = None


class Coordinator:
    def __init__(self, ledger):
        self.ledger = ledger
        self._lock = RLock()
        self._sessions = {}

    def connected(self, device_id, session_id):
        if not device_id or not session_id:
            raise ValueError('device and session are required')
        with self._lock:
            self._sessions[device_id] = Session(session_id)

    def disconnected(self, device_id, session_id):
        with self._lock:
            session = self._sessions.get(device_id)
            if session and session.session_id == session_id:
                del self._sessions[device_id]

    def snapshot(self, device_id, now):
        """Return only a fresh confirmed radio state, never cached stale data."""
        with self._lock:
            session = self._sessions.get(device_id)
            if not session:
                return {'online': False, 'state': None}
            status = session.status
            decision = decide_power(desired_on=True, status=status, now=now,
                                    device_connected=True, command_in_flight=False)
            if decision == Decision.REJECT:
                return {'online': True, 'state': None}
            return {'online': True, 'state': status.state}

    def dispatch_is_current(self, device_id, session_id, desired_on, now):
        """Recheck session and radio freshness immediately before test delivery."""
        with self._lock:
            session = self._sessions.get(device_id)
            if not session or session.session_id != session_id:
                return False
            return decide_power(desired_on=desired_on, status=session.status, now=now,
                                device_connected=True, command_in_flight=False) == Decision.SEND_TOGGLE

    def observe(self, device_id, session_id, status):
        with self._lock:
            session = self._sessions.get(device_id)
            if not session or session.session_id != session_id:
                return False
            if session.status and status.received_at < session.status.received_at:
                return False
            session.status = status
            return True

    def request_power(self, device_id, command_id, desired_on, now):
        """Reserve at most one send. Caller must independently authorize user.

        A SEND_ONCE result authorizes only an attempt on the *current* session;
        the future transport must reject a disconnected or replaced session.
        Delivery, device deduplication and confirmed outcome are not implemented.
        """
        if not isinstance(desired_on, bool) or not isinstance(device_id, str) or not device_id or not isinstance(command_id, str) or not command_id:
            raise ValueError('invalid power request')
        with self._lock:
            prior = self.ledger.lookup(command_id)
            if prior:
                if prior[:2] != (device_id, int(desired_on)):
                    raise CommandConflict('command ID reused with different request')
                return Outcome.REPLAY, None
            if self.ledger.unresolved(device_id):
                return Outcome.REJECT, None
            session = self._sessions.get(device_id)
            decision = decide_power(desired_on=desired_on,
                                    status=session.status if session else None,
                                    now=now, device_connected=session is not None,
                                    command_in_flight=False)
            if decision == Decision.REJECT:
                return Outcome.REJECT, None
            if decision == Decision.ALREADY_SET:
                return Outcome.ALREADY_SET, None
            try:
                new = self.ledger.reserve_dispatch(command_id, device_id, desired_on)
            except DeviceBusy:
                return Outcome.REJECT, None
            if not new:
                return Outcome.REPLAY, None
            return Outcome.SEND_ONCE, session.session_id
