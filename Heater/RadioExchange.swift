import Foundation

enum RadioExchange {
    struct Reply: Decodable {
        let phase: String
        let version: String
        let slot: Int?
        private enum CodingKeys: String, CodingKey { case phase, slot, version = "protocol" }
    }

    struct Failure: LocalizedError {
        let code: String
        init(_ code: String) { self.code = code }
        var errorDescription: String? { RadioExchange.explain(code) }
    }

    static func explain(_ code: String) -> String {
        switch code {
        case "dual_required": return "Нужна прошивка пульта 44 или новее, первая привязка V1 и подключение к серверу."
        case "second_saved": return "Второй отопитель уже привязан. Дождитесь связи пульта с сервером и вернитесь в «Мои устройства»."
        case "protected": return "Привязка защищена. Для второго отопителя используйте «Добавить второй отопитель V1»."
        case "first_off": return "Дождитесь свежего подтверждения, что первый отопитель V1 выключен. Отключите климат-контроль на время привязки."
        case "second_verify": return "Проверьте «Мои устройства» после подключения к серверу. Получить подтверждение именно второго отопителя не удалось."
        case "timeout": return "CC1101 не ответил по SPI. Проверьте питание и подключение радиомодуля."
        case "identity": return "Не удалось опознать CC1101. Проверьте соединения SPI и выбор платы."
        case "config": return "CC1101 ответил, но не принял настройки. Проверьте питание и контакты радиомодуля."
        case "no_signal": return "Сигнал привязки не получен. Положите пульт рядом с отопителем и включите режим привязки на панели отопителя."
        case "invalid_frame": return "Радиосигнал есть, но пакеты не распознаны. Проверьте антенну, расстояние и выбранный протокол."
        case "v1_detected": return "Распознаны пакеты V1. Если они от вашего отопителя, выберите V1 и начните привязку ещё раз."
        case "v2_normal": return "Есть обычные ответы V2. Переведите панель отопителя в режим привязки и повторите поиск."
        case "no_reply": return "Отопитель не подтвердил привязку. Проверьте режим привязки и повторите попытку рядом с отопителем."
        case "ambiguous": return "Получены разные сигналы. Оставьте в режиме привязки только нужный отопитель."
        case "storage": return "Не удалось записать новую привязку в память пульта. Проверьте пульт."
        case "running": return "Привязка недоступна во время работы или охлаждения. Дождитесь полной остановки отопителя."
        case "busy": return "На пульте уже идёт другая операция. Дождитесь её завершения."
        case "cancelled": return "Пульт отменил поиск."
        case "different_module": return "Ответил другой пульт. Проверьте сеть и адрес устройства."
        case "legacy": return "Для режима «Авто» обновите прошивку до 1.7.0 (20) или новее. Сейчас можно выбрать V2 или V1 вручную."
        case "unknown_attempt": return "Пульт не помнит эту попытку. Проверьте текущую привязку перед новым поиском."
        case "verify": return "Пульт сообщил о привязке, но свежего ответа отопителя нет. Проверьте существующую привязку."
        case "unreachable": return "Не удалось связаться с пультом. Для привязки подключите iPhone к той же сети Wi‑Fi, что и пульт."
        case "interrupted": return "Связь с пультом прервалась. Поиск мог продолжиться. Проверьте текущую привязку перед повтором."
        default: return "Не удалось прочитать результат поиска. Проверьте версию прошивки и текущую привязку."
        }
    }

    // A lost POST reply is ambiguous. Query the same ticket, never start a second enrollment.
    @MainActor static func perform(
        version: String, second: Bool = false, start: () async throws -> Data, poll: () async throws -> Data,
        reading: () async throws -> HeaterStatus, progress: (String) -> Void,
        pause: () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }
    ) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: .seconds(85))
        try Task.checkCancellation()
        var response = try? await start()
        var misses = 0
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let data = response {
                guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw Failure("invalid") }
                misses = 0
                if reply.phase == "paired" {
                    guard ["V1", "V2"].contains(reply.version),
                          version == reply.version || (version == "AUTO" && reply.version == "V2") else {
                        throw Failure("invalid")
                    }
                    if second {
                        // Local /api/status is always the primary. Only the paired
                        // reply for this attempt and slot can attest the second.
                        guard reply.slot == 2, reply.version == "V1" else { throw Failure("second_verify") }
                        return reply.version
                    }
                    guard reply.slot == nil || reply.slot == 1 else { throw Failure("invalid") }
                    progress("Проверяем свежий ответ \(reply.version)")
                    for i in 0..<4 {
                        if i > 0 { try await pause() }
                        try Task.checkCancellation()
                        if let sample = try? await reading(), sample.fresh, sample.version == reply.version,
                           let radio = sample.radio, radio.paired, !radio.searching, radio.chip == "ready" {
                            try Task.checkCancellation()
                            return reply.version
                        }
                    }
                    try Task.checkCancellation()
                    throw Failure("verify")
                }
                guard ["listening", "confirming"].contains(reply.phase) else { throw Failure(reply.phase) }
                guard ["V1", "V2"].contains(reply.version) else { throw Failure("invalid") }
                progress(reply.phase == "listening" ? "Слушаем эфир · \(reply.version)" : "Ждём подтверждения · \(reply.version)")
            } else {
                misses += 1
                if misses >= 4 { throw Failure("interrupted") }
                progress("Восстанавливаем связь с пультом")
            }
            try await pause()
            try Task.checkCancellation()
            response = try? await poll()
        }
        throw Failure("interrupted")
    }
}
