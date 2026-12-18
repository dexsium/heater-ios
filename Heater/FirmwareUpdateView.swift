import SwiftUI

struct FirmwareInfo: Decodable, Equatable {
    struct Release: Codable, Equatable {
        let version: String
        let build: Int
        var label: String { "\(version) (сборка \(build))" }
    }

    let installed: Release?
    let latest: Release?
    let phase: String
    let reason: String?
    let canInstall: Bool
    let progress: Int
    var attempt: String? = nil
    var target: Release? = nil
    var failure: String? = nil
    var newer: Release? {
        guard let installed, let latest, installed.build > 0, latest.build > installed.build else { return nil }
        return latest
    }

    static func problem(_ reason: String) -> String {
        switch reason {
        case "disconnected": return "Пульт потерял связь с сервером во время передачи. Проверьте питание и Wi-Fi."
        case "transfer_timeout": return "Пульт не запросил следующий блок прошивки вовремя. Проверьте подключение к интернету."
        case "boot_timeout": return "После перезапуска пульт не подтвердил версию вовремя. Проверьте его подключение."
        case "rollback": return "После перезапуска пульт вернулся к предыдущей версии."
        case "server_restart": return "Во время установки сервер перезапустился. Проверьте установленную версию."
        case "unsafe": return "Изменилось состояние отопителя или пропала радиосвязь. Дождитесь подтверждения остановки."
        case "manifest": return "Пульт отклонил подпись или параметры этой прошивки."
        case "storage": return "Не удалось записать прошивку в память пульта."
        case "integrity": return "Образ прошивки не прошёл проверку целостности."
        case "invalid_packet": return "Пульт получил неверный блок прошивки. Повторите обновление."
        case "activation": return "Пульт не смог выбрать новый раздел для загрузки."
        case "rejected": return "Пульт отклонил прошивку до начала записи."
        case "finalize": return "Пульт не смог завершить проверку или включить новую прошивку."
        case "conflict": return "Сервер отклонил запуск. Изменилась версия или состояние пульта. Проверьте обновления ещё раз."
        case "not_found": return "Сервер не нашёл пульт или пока не поддерживает обновления."
        case "authentication": return "Нет доступа к пульту. Проверьте подключение к удалённому управлению."
        case "not_accepted": return "Сервер не подтвердил запуск обновления. Проверьте версию и повторите попытку."
        case "unconfirmed": return "Пульт не подтвердил новую версию. Проверьте состояние устройства."
        default: return "Пульт прервал запись прошивки. Точную причину эта версия пульта не передала."
        }
    }

    var installing: Bool { phase == "sending" || phase == "rebooting" }
    var offer: Release? {
        guard canInstall, reason == nil, ["idle", "failed", "installed"].contains(phase),
              let installed, let latest, installed.build > 0, latest.build > installed.build else { return nil }
        return latest
    }
    var message: String {
        if phase == "sending" { return "Передача прошивки на пульт" }
        if phase == "rebooting" { return "Пульт перезапускается. Ждём подтверждения новой версии." }
        if phase == "failed" { return Self.problem(failure ?? "interrupted") }
        switch reason {
        case "offline": return "Пульт не в сети. Проверьте питание и подключение к Wi-Fi."
        case "usb": return "Для первого обновления нужна прошивка с поддержкой обновлений через интернет. Установите её по USB."
        case "unsafe": return "Для обновления дождитесь остановки отопителя, окончания продувки и свежего ответа от пульта."
        case "busy": return "Дождитесь завершения предыдущей команды или настройки."
        case "empty": return "На сервере пока нет опубликованной прошивки."
        case "current": return phase == "installed" ? "Обновление установлено" : "Установлена актуальная версия"
        default:
            return offer == nil ? "Проверьте состояние пульта." : "Доступно обновление"
        }
    }
}

