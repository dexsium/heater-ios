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
    var canInstallRunning: Bool? = nil
    var runningTransfer: Bool? = nil
    // The relay can be busy with either a command or device maintenance.
    // Only the owner's device status can confirm a pending command.
    var commandPending: Bool? = nil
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
        case "stopped": return "Запись прошивки прервана для остановки отопителя. Проверьте его состояние на главном экране."
        case "unsafe": return "Пульт прервал обновление. Не удалось подтвердить устойчивый режим и свежую радиосвязь. Проверьте установленную версию. Повторите попытку в режиме ожидания после завершения продувки."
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

    var confirmedInstallation: Bool {
        guard phase == "installed", failure == nil, let installed else { return false }
        return installed == (target ?? latest)
    }
    var transferPercent: Int { min(99, max(0, progress)) }
    var installing: Bool { phase == "sending" || phase == "rebooting" }
    var needsRecovery: Bool {
        newer != nil && !installing && reason == "busy" && commandPending == true
    }
    var waitingForReadiness: Bool {
        newer != nil && !installing && (reason == "busy" || reason == "unsafe")
    }
    var offer: Release? {
        guard canInstall || canInstallRunning == true, reason == nil, ["idle", "failed", "installed"].contains(phase),
              let installed, let latest, installed.build > 0, latest.build > installed.build else { return nil }
        return latest
    }
    var message: String {
        if phase == "sending", runningTransfer == true {
            return "Обогрев продолжается. До начала перезапуска можно прервать передачу кнопкой остановки отопителя."
        }
        if phase == "sending" { return "Передача прошивки на пульт" }
        if phase == "rebooting", runningTransfer == true { return "Пульт перезапускается и уточняет состояние отопителя по радио." }
        if phase == "rebooting" { return "Пульт перезапускается. Ждём подтверждения новой версии." }
        if needsRecovery {
            return "Сервер ждёт подтверждения предыдущей команды. Если отопитель уже выключен или работает в штатном режиме, восстановите управление. Приложение сверит состояние без повтора команды."
        }
        if phase == "failed" { return Self.problem(failure ?? "interrupted") }
        if offer != nil, canInstallRunning == true { return "Доступно обновление без выключения отопителя. На время перезапуска пульта управление прервётся." }
        switch reason {
        case "offline": return "Пульт не в сети. Проверьте питание и подключение к Wi-Fi."
        case "usb": return "Для первого обновления нужна прошивка с поддержкой обновлений через интернет. Установите её по USB."
        case "unsafe": return "Нужны свежие данные и устойчивое состояние без ошибок. До сборки 21 обновление возможно только после остановки отопителя."
        case "busy": return "Пульт занят выполнением команды или настройкой. Приложение повторит проверку автоматически."
        case "empty": return "На сервере пока нет опубликованной прошивки."
        case "current": return confirmedInstallation ? "Обновление завершено" : "Установлена актуальная версия"
        default:
            return offer == nil ? "Проверьте состояние пульта." : "Доступно обновление"
        }
    }
}

