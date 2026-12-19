"""Local command decision coordinator for one process; no network endpoint.

Connection state is deliberately held only in memory. Restart or disconnect
removes the trusted session and observations. Commands reserved by the durable
ledger stay unresolved until a future integration verifies the outcome.
"""

from dataclasses import dataclass
from enum import Enum
import math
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

    def telemetry(self, device_id, now):
        """Return the fresh radio sample and age without exposing mutable session."""
        with self._lock:
            session = self._sessions.get(device_id)
            if not session:
                return False, None, None
            sample = session.status
            if not sample or not sample.radio_valid or not all(math.isfinite(x) for x in (now, sample.received_at, sample.radio_age_ms)):
                return True, None, None
            elapsed = now - sample.received_at
            if elapsed < 0 or sample.radio_age_ms < 0:
                return True, None, None
            age = sample.radio_age_ms + int(elapsed * 1000)
            if age >= 30000:
                return True, None, None
            return True, sample, age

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
                if prior[:2] != (device_id, int(desired_on)) or prior[3] != 'power':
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

    def request_adjustment(self, device_id, command_id, action, now, target_mode=None):
        if not isinstance(device_id, str) or not device_id or not isinstance(command_id, str) or not command_id or action not in ('up', 'down', 'mode'):
            raise ValueError('invalid adjustment request')
        if action == 'mode' and target_mode not in ('AUTO', 'MANUAL'):
            raise ValueError('invalid target mode')
        desired = target_mode == 'AUTO' if action == 'mode' else False
        with self._lock:
            prior = self.ledger.lookup(command_id)
            if prior:
                if prior[0] != device_id or prior[3] != action or prior[1] != int(desired):
                    raise CommandConflict('command ID reused with different request')
                return Outcome.REPLAY, None, None
            if self.ledger.unresolved(device_id):
                return Outcome.REJECT, None, None
            session = self._sessions.get(device_id)
            status = session.status if session else None
            freshness = decide_power(desired_on=True, status=status, now=now,
                                     device_connected=session is not None, command_in_flight=False)
            if freshness == Decision.REJECT or status.version not in ('V1', 'V2') or status.mode not in ('AUTO', 'MANUAL'):
                return Outcome.REJECT, None, None
            if status.version == 'V1':
                current = status.v1_value(now)
                low, high = (8, 35) if status.mode == 'AUTO' else (1, 6)
                if current is None or (action == 'up' and current >= high) or (action == 'down' and current <= low):
                    return Outcome.REJECT, None, None
            if action == 'mode' and status.mode == target_mode:
                return Outcome.ALREADY_SET, None, None
            baseline = status.mode if action == 'mode' else (status.setpoint if status.mode == 'AUTO' else status.pump)
            if status.version == 'V1':
                baseline = current
            if baseline is None:
                return Outcome.REJECT, None, None
            try:
                new = self.ledger.reserve_dispatch(command_id, device_id, desired, action=action)
            except DeviceBusy:
                return Outcome.REJECT, None, None
            return (Outcome.SEND_ONCE, session.session_id, {'mode': status.mode, 'value': baseline}) if new else (Outcome.REPLAY, None, None)
