import Foundation

/// 把一条警用播报的 effects 归约成"警情状态"，供 E1 顶部通栏显示
struct PoliceHUDState {
    var visual: String?
    var suspects: String?
    var clothing: [String] = []
    var vehicle: String?
    var location: String?
    var units: [String] = []
    var search: String?
    var alert: String?
    var updatedAt: TimeInterval = 0

    var isFresh: Bool { ProcessInfo.processInfo.systemUptime - updatedAt < 30 }

    mutating func apply(_ effects: PoliceEffects, now: TimeInterval) {
        for item in effects.items {
            guard let target = item["target"] as? String,
                  let values = item["values"] as? [String: Any] else { continue }
            switch target {
            case "visual":
                if let state = Self.str(values["state"]) { visual = Self.visualLabel(state) }
            case "suspects":
                suspects = Self.str(values["label"]) ?? Self.str(values["state"]).flatMap(Self.suspectLabel)
            case "clothing":
                if let parts = values["parts"] as? [String: [String: Any]] {
                    for (_, part) in parts {
                        if let text = Self.str(part["description"]) ?? Self.clothingText(part) {
                            Self.appendUnique(text, to: &clothing, cap: 2)
                        }
                    }
                }
            case "mobility":
                vehicle = Self.vehicleText(values)
            case "location":
                if let place = Self.str(values["place"]) {
                    let direction = Self.chinese(Self.str(values["direction"]))
                    location = direction.map { "\(place) · \($0)" } ?? place
                }
            case "deployment":
                if let unit = Self.str(values["unit"]) {
                    let stage = Self.str(values["stage"]).flatMap(Self.stageLabel) ?? ""
                    Self.appendUnique(stage.isEmpty ? unit : "\(unit) \(stage)", to: &units, cap: 2)
                }
            case "search":
                if let state = Self.str(values["state"]), state == "ordered" { search = "搜索中" }
            case "majorEvent":
                alert = Self.chinese(Self.str(values["label"]))
            case "threat":
                alert = Self.chinese(Self.str(values["label"])) ?? Self.chinese(Self.str(values["weaponClass"]))
            default:
                break
            }
        }
        updatedAt = now
    }

    var line1: String {
        var parts: [String] = []
        if let visual { parts.append(visual) }
        if let suspects { parts.append("嫌疑人 \(suspects)") }
        if let search { parts.append(search) }
        if let alert { parts.append(alert) }
        return parts.joined(separator: " · ")
    }

    var line2: String {
        var parts: [String] = []
        if let first = clothing.first { parts.append(first) }
        if let vehicle { parts.append(vehicle) }
        if let location { parts.append(location) }
        if !units.isEmpty { parts.append(units.joined(separator: " / ")) }
        return parts.joined(separator: " · ")
    }

    var isEmpty: Bool { line1.isEmpty && line2.isEmpty }

    // MARK: - 渲染辅助

    private static func str(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    private static func appendUnique(_ text: String, to list: inout [String], cap: Int) {
        guard !text.isEmpty, !list.contains(text) else { return }
        list.append(text)
        if list.count > cap { list.removeFirst(list.count - cap) }
    }

    /// 只保留含中文的文本；纯英文键名直接丢弃
    private static func chinese(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        let hasCJK = text.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
        return hasCJK ? text : nil
    }

    private static func clothingText(_ part: [String: Any]) -> String? {
        let type = chinese(part["type"] as? String)
        let color = chinese(part["colorLabel"] as? String)
        switch (color, type) {
        case let (c?, t?): return "\(c)\(t)"
        case let (nil, t?): return t
        case let (c?, nil): return c
        default: return nil
        }
    }

    private static func vehicleText(_ values: [String: Any]) -> String? {
        let color = chinese(values["colorLabel"] as? String)
        let klass = chinese(values["model"] as? String) ?? chinese(values["vehicleClass"] as? String)
        let direction = chinese(values["direction"] as? String)
        var text = [color, klass].compactMap { $0 }.joined()
        if text.isEmpty, let mode = values["mode"] as? String {
            text = mode == "motorcycle" ? "摩托车" : (mode == "boat" ? "船" : "车辆")
        }
        if let direction, !direction.isEmpty { text += " · \(direction)" }
        return text.isEmpty ? nil : text
    }

    private static func visualLabel(_ state: String) -> String? {
        switch state {
        case "reported": return "目视报备"
        case "suspected": return "疑似目视"
        case "lost", "visual_lost": return "失去目视"
        case "visual": return "目视接触"
        default: return nil
        }
    }

    private static func suspectLabel(_ state: String) -> String? {
        switch state {
        case "single": return "1"
        case "multiple": return "多名"
        default: return nil
        }
    }

    private static func stageLabel(_ stage: String) -> String? {
        switch stage {
        case "ordered": return "已下令"
        case "dispatched": return "已派遣"
        case "en_route": return "在途"
        case "requested": return "已请求"
        case "deploying": return "部署中"
        case "on_scene": return "已到场"
        default: return nil
        }
    }
}
