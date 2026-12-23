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


def push_models():
    # The Linux runner has no UserNotifications or UIApplication. Use only value
    # types as stand-ins for OS inputs, never a fake implementation of delivery.
    swift = read('PushDelivery')

    def between(start, end):
        first = swift.index(start)
        return swift[first:swift.index(end, first)]

    return '\n'.join([
        'enum UNAuthorizationStatus { case notDetermined, denied, authorized, provisional, ephemeral }',
        'enum UNNotificationSetting { case enabled, disabled, notSupported }',
        'struct CloudPowerResponse { let result: String }',
        'enum CloudClient { enum Failure: Error { case response, invalidToken } }',
        between('struct PushPermission {', '    static func read()') + '}',
        between('enum PushSubscription:', '@MainActor final class PushDelivery'),
        '@MainActor final class PushDelivery {',
        between('    func kinds(', '\n    }') + '\n    }',
        between('    static func sendSubscription(', '\n    }') + '\n    }',
        '}',
    ])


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
            read('PowerHoldButton', 'final class PowerTouchView:'),
            read('DeviceConnection'),
            read('FuelModel'),
            read('RadioExchange'),
            read('DeviceTelemetry'),
            read('ControllerClimate'),
            # Linux Foundation lacks the iOS convenience URL. Storage tests
            # pass their own temporary root and never read the default path.
            read('MeasurementStore').replace(
                'URL.applicationSupportDirectory', 'FileManager.default.temporaryDirectory'),
            read('SmartLifeSensorStore', 'struct SensorHistory:'),
            read('SensorChartWindow'),
            read('FirmwareUpdateView'),
            read('FirmwareTracker', '    private var polling:'),
            # Include the actual platform-independent persistence logic. The
            # URLSession client is exercised separately on the iOS simulator.
            '    func saveAutoUpdate(' + read('FirmwareTracker').split(
                '    func saveAutoUpdate(', 1)[1].split('\n    }', 1)[0] + '\n    }\n}',
            read('RemoteMeterView', '\n}\n', close=True),
            read('HeaterNotifications', '@MainActor final class HeaterNotifications'),
            push_models(),
            read('SettingsConnection'),
            read('ScheduleModel', 'extension ScheduleModel {'),
            read('ActivityView', 'struct ActivityView:'),
            read('NotificationInbox', '    func sync(', close=True),
        ]
        (src / 'Models.swift').write_text('\n'.join(models), encoding='utf-8')
        for filename in ('SettingsConnectionTests.swift', 'ScheduleTests.swift', 'FirmwareTests.swift', 'FuelTests.swift', 'InboxTests.swift',
                         'PushDeliveryTests.swift', 'MeasurementHistoryTests.swift', 'PowerHoldTimingTests.swift',
                         'SensorCurveTests.swift'):
            suite = (root / 'HeaterTests' / filename).read_text(encoding='utf-8')
            if filename == 'PushDeliveryTests.swift':
                suite = suite.replace('import UserNotifications', 'import Foundation')
            # Linux XCTest discovers actor-isolated functions via its async wrapper.
            suite = re.sub(r'(@MainActor func test\w+\(\)) throws', r'\1 async throws', suite)
            (tests / filename).write_text(suite, encoding='utf-8')
        subprocess.run(['swift', 'test', '--package-path', directory], check=True)


if __name__ == '__main__':
    main()
