import Foundation

// Only absolute values are sent. There is no "toggle" command to replay.
struct SmartLifePlugCommand: Encodable, Equatable, Sendable {
    let code: String
    let value: SmartLifeValue
}

struct SmartLifePlugSchema: Equatable, Sendable {
    let status: [SmartLifeSpecification]
    let functions: [SmartLifeSpecification]

    // A readable status, even one named "switch_1", is not a write capability.
    // Reject conflicting definitions rather than picking a more permissive one.
    private func function(_ code: String) -> SmartLifeSpecification? {
        let matches = functions.filter { $0.code == code }
        return matches.count == 1 ? matches.first : nil
    }

    private func metadata(_ spec: SmartLifeSpecification) -> [String: SmartLifeValue]? {
        guard let json = spec.values else { return nil }
        return try? JSONDecoder().decode([String: SmartLifeValue].self, from: Data(json.utf8))
    }

    func options(for code: String) -> [String] {
        let supported: Set<String>
        switch code {
        case "relay_status": supported = ["power_on", "power_off", "last", "on", "off", "memory"]
        case "light_mode": supported = ["none", "relay", "pos", "position", "on", "off"]
        default: return []
        }
        guard let spec = function(code), spec.type?.lowercased() == "enum",
              case .array(let range) = metadata(spec)?["range"] else { return [] }
        var result = [String]()
        for item in range {
            guard case .string(let value) = item, supported.contains(value),
                  !result.contains(value) else { continue }
            result.append(value)
        }
        return result
    }

    func countdownRange(for code: String) -> (min: Int, max: Int, step: Int)? {
        guard code == "countdown" || code == "countdown_1",
              let spec = function(code), let type = spec.type?.lowercased(),
              ["integer", "value"].contains(type), let fields = metadata(spec) else { return nil }
        func integer(_ key: String) -> Int? {
            switch fields[key] {
            case .number(let value): return Int(exactly: value)
            case .string(let value): return Int(value)
            default: return nil
            }
        }
        if let field = fields["unit"] {
            guard case .string(let unit) = field,
                  ["", "s", "sec", "seconds", "秒", "с"].contains(unit.lowercased()) else { return nil }
        }
        guard fields["scale"] == nil || integer("scale") == 0,
              let min = integer("min"), let max = integer("max"), let step = integer("step"),
              min >= 0, max > min, max <= 86_400, step > 0, step <= max - min else { return nil }
        return (min, max, step)
    }

    func allows(_ command: SmartLifePlugCommand) -> Bool {
        switch (command.code, command.value) {
        case ("switch_1", .bool), ("switch", .bool), ("child_lock", .bool), ("overcharge_switch", .bool):
            guard let type = function(command.code)?.type?.lowercased() else { return false }
            return type == "boolean" || type == "bool"
        case ("relay_status", .string(let choice)), ("light_mode", .string(let choice)):
            return options(for: command.code).contains(choice)
        case ("countdown_1", .number(let raw)), ("countdown", .number(let raw)):
            guard let value = Int(exactly: raw), let limits = countdownRange(for: command.code),
                  (limits.min...limits.max).contains(value) else { return false }
            return (value - limits.min).isMultiple(of: limits.step)
        default: return false
        }
    }
}
