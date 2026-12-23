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
    // Older relays return only the broad reason and require a separate status read.
    var commandPending: Bool? = nil
    var detail: String? = nil
    var stagedOTA: Bool? = nil
    var canDownload: Bool? = nil
    var downloaded: Bool? = nil
    var downloadOnly: Bool? = nil
    var awaitingActivation: Bool? = nil
    // Capability of the installed controller, never of the offered image.
    var moduleOTA: Bool? = nil
    var imageVerified: Bool? = nil
    // Missing on older relays. A missing value must not overwrite an owner's choice.
    var autoUpdate: Bool? = nil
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
        case "radio_stale": return "Пульт перестал получать свежие ответы отопителя по радио. Обновление прервано."
        case "mode_changed": return "Режим отопителя изменился во время обновления. Дождитесь устойчивого режима."
        case "heater_error": return "Отопитель сообщил об ошибке. Проверьте её на экране пульта."
        case "module_busy": return "Пульт был занят другой операцией. Дождитесь её завершения."
        case "manifest": return "Пульт отклонил подпись или параметры этой прошивки."
        case "storage": return "Не удалось записать прошивку в память пульта."
        case "integrity": return "Образ прошивки не прошёл проверку целостности."
        case "invalid_packet": return "Пульт получил неверный блок прошивки. Повторите обновление."
        case "activation": return "Пульт не смог выбрать новый раздел для загрузки."
        case "rejected": return "Пульт отклонил прошивку до начала записи."
        case "finalize": return "Пульт не смог завершить проверку или включить новую прошивку."
        case "conflict": return "Сервер не начал установку. Проверьте состояние пульта и подтвердите обновление заново."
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
    // Completing a file transfer does not confirm that the new firmware booted.
    var verifiedTransfer: Bool {
        phase == "sending" && progress >= 100 &&
            (moduleOTA == true ? imageVerified == true : awaitingActivation == true)
    }
    var transferPercent: Int { verifiedTransfer ? 100 : min(99, max(0, progress)) }
    var installing: Bool { phase == "sending" || phase == "rebooting" }
    var waitingForHeaterActivation: Bool {
        verifiedTransfer && moduleOTA != true && downloadOnly != true
    }
    var submissionMessage: String {
        if proposal?.downloadOnly == true { return "Запрашиваем загрузку" }
        if moduleOTA != true, stagedOTA != true, canInstallRunning == true {
            return "Ждём подтверждения режима отопителя…"
        }
        return "Отправляем команду"
    }
    var allowsStop: Bool {
        // The dashboard independently requires a fresh RUNNING reading before sending a stop.
        phase == "sending" && (moduleOTA == true || (runningTransfer == true && (stagedOTA == true || progress < 99)))
    }
    var savedOnController: Bool {
        stagedOTA == true && downloaded == true && newer != nil && !installing && reason != "offline"
    }
    // Bind confirmation to the exact action and state the owner saw.
    struct Proposal: Equatable {
        let current, release: Release
        let live, downloadOnly, fromStorage, moduleOTA: Bool
    }
    var proposal: Proposal? {
        guard let installed, let newer, commandPending != true,
              ["idle", "failed", "installed", "downloaded"].contains(phase) else { return nil }
        if canDownload == true {
            guard stagedOTA == true, !canInstall, canInstallRunning != true,
                  downloaded != true, reason != "offline", detail != "report_stale" else { return nil }
            return Proposal(current: installed, release: newer, live: false, downloadOnly: true,
                            fromStorage: false, moduleOTA: moduleOTA == true)
        }
        guard offer != nil else { return nil }
        return Proposal(current: installed, release: newer, live: canInstallRunning == true,
                        downloadOnly: false, fromStorage: savedOnController, moduleOTA: moduleOTA == true)
    }
    var needsRecovery: Bool {
        newer != nil && !installing && reason == "busy" && commandPending == true &&
            (detail == nil || detail == "command")
    }
    var waitingForReadiness: Bool {
        !installing && (reason == "offline" || reason == "busy" || reason == "unsafe" || detail == "report_stale")
    }
    var previousFailure: String? {
        phase == "failed" ? Self.problem(failure ?? "interrupted") : nil
    }
    // Older radio diagnostics cannot veto an explicit server grant for a module-only update.
    private var readinessDetail: String? {
        if moduleOTA == true, let detail, ["radio_stale", "awaiting_main", "transitional", "heater_error"].contains(detail) {
            return nil
        }
        return detail
    }
    var offer: Release? {
        guard canInstall || canInstallRunning == true, reason == nil, commandPending != true, canDownload != true,
              readinessDetail == nil || (readinessDetail == "awaiting_main" && canInstallRunning == true),
              ["idle", "failed", "installed", "downloaded"].contains(phase),
              let installed, let latest, installed.build > 0, latest.build > installed.build else { return nil }
        return latest
    }
    var message: String {
        if waitingForHeaterActivation {
            return "Файл проверен. Ждём свежего ответа отопителя до 30 секунд. Если ответа не будет, файл останется на пульте для ручной установки."
        }
        if verifiedTransfer {
            return downloadOnly == true ? "Файл передан и проверен. Перезагрузки не будет."
                : "Файл передан. Готовим перезапуск пульта."
        }
        if phase == "sending", downloadOnly == true {
            return "Скачиваем прошивку на пульт. Перезагрузки не будет."
        }
        if moduleOTA == true, phase == "sending" {
            return "Передаём прошивку на пульт. Если отопитель работает и отвечает, до перезапуска его можно остановить."
        }
        if phase == "sending", runningTransfer == true {
            return "Обогрев продолжается. До начала перезапуска можно прервать передачу кнопкой остановки отопителя."
        }
        if phase == "sending" { return "Передача прошивки на пульт" }
        if phase == "rebooting", moduleOTA == true { return "Пульт перезапускается. Управление с телефона временно недоступно." }
        if phase == "rebooting", runningTransfer == true { return "Пульт перезапускается и уточняет состояние отопителя по радио." }
        if phase == "rebooting" { return "Пульт перезапускается. Ждём подтверждения новой версии." }
        if needsRecovery {
            return "Сервер ждёт подтверждения предыдущей команды. Если отопитель уже выключен или работает в штатном режиме, восстановите управление. Приложение сверит состояние без повтора команды."
        }
        if moduleOTA == true, offer != nil {
            return "Можно обновить пульт без ответа отопителя. На время перезапуска управление с телефона прервётся."
        }
        if savedOnController && offer != nil {
            return "Прошивка скачана и проверена. Для перезапуска пульта нажмите «Установить обновление»."
        }
        if proposal?.downloadOnly == true {
            return "Можно скачать файл на пульт сейчас. Для установки потребуется отдельно подтвердить перезапуск, когда пульт проверит состояние отопителя."
        }
        switch readinessDetail {
        case "command": return "Пульт выполняет команду. Ждём подтверждения."
        case "recording": return "Идёт запись или отправка ответов V1. Установка станет доступна после завершения."
        case "reset": return "Идёт сброс настроек пульта. Дождитесь завершения."
        case "report_stale": return "Сервер ждёт свежих данных пульта. Проверка продолжится автоматически."
        case "radio_stale": return "Пульт в сети. Ждём свежего ответа отопителя по радио."
        case "transitional": return "Дождитесь завершения запуска или продувки отопителя."
        case "heater_error": return "Отопитель сообщил об ошибке. Проверьте её на экране пульта."
        case "module_busy": return "Пульт пока занят. Готовность проверяется автоматически."
        case "awaiting_main":
            if stagedOTA == true {
                return "Пульт проверит режим отопителя перед перезапуском. Для загрузки файла ответ отопителя не требуется."
            }
            return offer == nil ? "Ждём подтверждения режима отопителя по радио."
                : "Обновление доступно без выключения отопителя. Перед передачей прошивки сервер подождёт до 16 секунд, пока пульт подтвердит режим по радио."
        default: break
        }
        if offer != nil, canInstallRunning == true { return "Доступно обновление без выключения отопителя. На время перезапуска пульта управление прервётся." }
        switch reason {
        case "offline": return "Сервер пока не получает данные пульта. Проверка продолжится автоматически."
        case "usb": return "Для первого обновления нужна прошивка с поддержкой обновлений через интернет. Установите её по USB."
        case "unsafe" where moduleOTA == true: return "Пульт пока не готов к обновлению. Проверка продолжится автоматически."
        case "unsafe": return "Нужны свежие данные и устойчивое состояние без ошибок. До сборки 21 обновление возможно только после остановки отопителя."
        case "busy": return "Пульт занят выполнением команды или настройкой. Приложение повторит проверку автоматически."
        case "empty": return "На сервере пока нет опубликованной прошивки."
        case "current": return confirmedInstallation ? "Обновление завершено" : "Установлена актуальная версия"
        default:
            return offer == nil ? "Проверьте состояние пульта." : "Доступно обновление"
        }
    }
}

