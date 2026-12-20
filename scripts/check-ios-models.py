"""Exercise the iOS journal and notification models even on runners without an iOS runtime."""
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def read(name, before=None, close=False):
    text = (root / 'Heater' / (name + '.swift')).read_text(encoding='utf-8')
    if before:
        text = text[:text.index(before)]
    # Only Foundation models run here. The simulator workflow tests SwiftUI and Combine.
    text = re.sub(r'^import .*$', '', text, flags=re.MULTILINE)
    return text.replace(': ObservableObject', '').replace('@Published ', '') + ('\n}\n' if close else '\n')


def main():
    with tempfile.TemporaryDirectory() as directory:
        package = Path(directory)
        src, tests = package / 'Sources' / 'Heater', package / 'Tests' / 'HeaterTests'
        src.mkdir(parents=True)
        tests.mkdir(parents=True)
        (package / 'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "Heater", targets: [
    .target(name: "Heater"),
    .testTarget(name: "HeaterTests", dependencies: ["Heater"])
])
''', encoding='utf-8')
        models = [
            'import Foundation',
            read('DeviceConnection'),
            read('FuelModel'),
            read('RadioExchange'),
            read('DeviceTelemetry'),
            read('ControllerClimate'),
            # Linux Foundation lacks the iOS convenience URL. Storage tests
            # pass their own temporary root and never read the default path.
            read('MeasurementStore').replace(
                'URL.applicationSupportDirectory', 'FileManager.default.temporaryDirectory'),
            read('FirmwareUpdateView'),
            read('FirmwareTracker', '    private var polling:', close=True),
            read('RemoteMeterView', '\n}\n', close=True),
            read('HeaterNotifications', '@MainActor final class HeaterNotifications'),
            read('SettingsConnection'),
            read('ScheduleModel', 'extension ScheduleModel {'),
            read('ActivityView', 'struct ActivityView:'),
            read('NotificationInbox', '    func sync(', close=True),
        ]
        (src / 'Models.swift').write_text('\n'.join(models), encoding='utf-8')
        for filename in ('SettingsConnectionTests.swift', 'ScheduleTests.swift', 'FirmwareTests.swift', 'FuelTests.swift', 'InboxTests.swift', 'MeasurementHistoryTests.swift'):
            suite = (root / 'HeaterTests' / filename).read_text(encoding='utf-8')
            # Linux XCTest discovers actor-isolated functions via its async wrapper.
            suite = re.sub(r'(@MainActor func test\w+\(\)) throws', r'\1 async throws', suite)
            (tests / filename).write_text(suite, encoding='utf-8')
        subprocess.run(['swift', 'test', '--package-path', directory], check=True)


if __name__ == '__main__':
    main()
