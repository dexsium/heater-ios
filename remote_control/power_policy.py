"""Pure decision rules for a future remote bridge; not a network service.

DieselPilot's power command is a toggle. These rules only decide whether to
request that toggle. A device must independently enforce freshness and dedupe.
"""

from dataclasses import dataclass
from enum import Enum
import math


class Decision(Enum):
    SEND_TOGGLE = "send_toggle"
    ALREADY_SET = "already_set"
    REJECT = "reject"


@dataclass(frozen=True)
class Status:
    state: str
    radio_valid: bool
    radio_age_ms: int
    received_at: float
    mode: str | None = None
    version: str | None = None
    setpoint: float | None = None
    pump: float | None = None


def decide_power(*, desired_on: bool, status: Status | None, now: float,
                 device_connected: bool, command_in_flight: bool,
                 max_age_seconds: float = 30.0) -> Decision:
    """Fail closed when status freshness, connectivity, or state is uncertain.

    ``now`` and ``received_at`` must use the same monotonic clock. The radio
    age was measured by the device at receipt and ages further in transit.
    """
    if not device_connected or command_in_flight or status is None:
        return Decision.REJECT
    if not status.radio_valid or status.radio_age_ms < 0:
        return Decision.REJECT
    if not all(math.isfinite(value) for value in (now, status.received_at, status.radio_age_ms, max_age_seconds)):
        return Decision.REJECT
    if max_age_seconds <= 0:
        return Decision.REJECT
    elapsed = now - status.received_at
    if elapsed < 0 or elapsed + status.radio_age_ms / 1000 >= max_age_seconds:
        return Decision.REJECT
    if status.state not in ("OFF", "RUNNING"):
        return Decision.REJECT
    currently_on = status.state == "RUNNING"
    return Decision.ALREADY_SET if currently_on == desired_on else Decision.SEND_TOGGLE
