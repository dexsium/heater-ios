"""Experimental loopback server runner; not approved for production deployment."""

import argparse
import os
import pathlib
import time

from aiohttp import web

from remote_control.cloud_service import CloudService
from remote_control.apns import load
from remote_control.command_ledger import CommandLedger
from remote_control.enrollment import EnrollmentStore
from remote_control.accounts import AccountStore


def main():
    parser = argparse.ArgumentParser(description='Experimental loopback-only heater service')
    parser.add_argument('--state-dir', type=pathlib.Path, required=True)
    parser.add_argument('--port', type=int, default=18761)
    args = parser.parse_args()
    if not 1024 <= args.port <= 65535:
        parser.error('port must be between 1024 and 65535')
    args.state_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    if os.name == 'posix' and (args.state_dir.stat().st_mode & 0o077):
        parser.error('state directory must not be accessible to group or other users')
    service = CloudService(EnrollmentStore(args.state_dir / 'enrollment.sqlite'),
                           CommandLedger(args.state_dir / 'commands.sqlite'),
                           AccountStore(args.state_dir / 'accounts.sqlite'),
                           clock=time.monotonic, wall=time.time, firmware_dir=args.state_dir / 'firmware',
                           provider=load(args.state_dir))
    web.run_app(service.app(), host='127.0.0.1', port=args.port, access_log=None, print=None)


if __name__ == '__main__':
    main()
