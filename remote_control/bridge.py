"""Local integration prototype; this is not a network service.

owner_id must come from an authenticated identity provider, not an untrusted
request field. No account login, secure provisioning, delivery or firmware
transport exists yet. Do not expose this module to a network.
"""

import math
import secrets
from threading import RLock

from remote_control.coordinator import Coordinator, Outcome
from remote_control.power_policy import Status


class AccessDenied(Exception):
    pass


class Bridge:
    def __init__(self, enrollment, ledger, monotonic_clock):
        self.enrollment = enrollment
        self.coordinator = Coordinator(ledger)
        self.clock = monotonic_clock
        self._lock = RLock()

    def connect_device(self, device_id, key):
        with self._lock:
            if not self.enrollment.authenticate_device(device_id, key):
                raise AccessDenied('invalid device credentials')
            session = secrets.token_urlsafe(32)
            self.coordinator.connected(device_id, session)
            return session

    def disconnect_device(self, device_id, session):
        with self._lock:
            self.coordinator.disconnected(device_id, session)

    def report(self, device_id, session, state, radio_valid, radio_age_ms, fields=None):
        if not isinstance(state, str) or not isinstance(radio_valid, bool):
            raise ValueError('invalid report')
        if isinstance(radio_age_ms, bool) or not isinstance(radio_age_ms, int) or not 0 <= radio_age_ms <= 2**32 - 1:
            raise ValueError('invalid radio age')
        now = self.clock()
        if not math.isfinite(now):
            raise ValueError('invalid server clock')
        with self._lock:
            fields = fields or {}
            return self.coordinator.observe(device_id, session,
                Status(state=state, radio_valid=radio_valid, radio_age_ms=radio_age_ms, received_at=now,
                       mode=fields.get('mode'), version=fields.get('version'),
                       setpoint=fields.get('setpoint'), pump=fields.get('pump'),
                       level=fields.get('powerLevel'), control_age=fields.get('_control_age')))

    def request_power(self, owner_id, device_id, command_id, desired_on):
        """Return a decision, not a delivery or confirmation of heater state."""
        with self._lock:
            if not self.enrollment.is_owner(device_id, owner_id):
                raise AccessDenied('device not owned by user')
            outcome, session = self.coordinator.request_power(device_id, command_id, desired_on, self.clock())
            return outcome, session

    def snapshot(self, owner_id, device_id):
        with self._lock:
            if not self.enrollment.is_owner(device_id, owner_id):
                raise AccessDenied('device not owned by user')
            return self.coordinator.snapshot(device_id, self.clock())

    def request_adjustment(self, owner_id, device_id, command_id, action, target_mode=None):
        with self._lock:
            if not self.enrollment.is_owner(device_id, owner_id):
                raise AccessDenied('device not owned by user')
            return self.coordinator.request_adjustment(device_id, command_id, action, self.clock(), target_mode)

    def dispatch_is_current(self, device_id, session, desired_on):
        with self._lock:
            return self.coordinator.dispatch_is_current(device_id, session, desired_on, self.clock())
