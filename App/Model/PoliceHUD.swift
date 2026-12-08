import Foundation

struct HUDRow: Identifiable {
    let id = UUID()
    let key: String
    let value: String
}

/// 警情状态：把多条警用播报「合并」成一个持续更新的画像
/// 规则：
///  - 衣物按部位更新（top/bottom/hat/shoes…），removedItem 会移除对应项
///  - 载具换车即替换（新 mobility 覆盖旧载具）
///  - 位置按角色分开：事发地/最后出现 vs 警力部署点
///  - 支援单位按单位号合并阶段（ordered → en_route → on_scene）
///  - 目视/搜索/重大事件取最新
///  - 全部字段 30 秒无更新整体过期
struct PoliceHUDState {
    struct Clothing: Equatable {
        let part: String
        let text: String
    }

    struct Unit: Equatable {
        let unit: String
        var stage: String
    }

    private(set) var names: [String] = []
    private(set) var appearance: [String] = []
    private(set) var clothing: [Clothing] = []
    private(set) var vehicle: String?
    private(set) var location: String?
    private(set) var destination: String?
    private(set) var units: [Unit] = []
    private(set) var visual: String?
    private(set) var suspectsLabel: String?
    private(set) var searching = false
    private(set) var alert: String?
    private(set) var updatedAt: TimeInterval = 0

    var isFresh: Bool { ProcessInfo.processInfo.systemUptime - updatedAt < 30 }
    var isEmpty: Bool {
        names.isEmpty && appearance.isEmpty && clothing.isEmpty && vehicle == nil
            && location == nil && destination == nil && units.isEmpty
            && visual == nil && suspectsLabel == nil && !searching && alert == nil
    }

    // MARK: - 归约

    mutating func apply(_ effects: PoliceEffects, now: TimeInterval) {
        for item in effects.items {
            guard let target = item["target"] as? String,
                  let values = item["values"] as? [String: Any] else { continue }
            switch target {
            case "visual":
                if let label = Self.str(values["state"]).flatMap(Self.visualLabel) { visual = label }
            case "suspects":
                suspectsLabel = Self.str(values["label"]) ?? Self.str(values["state"]).flatMap(Self.suspectLabel)
            case "clothing":
                mergeClothing(values)
            case "appearance":
                mergeAppearance(values)
            case "mobility":
                if let text = Self.vehicleText(values) { vehicle = text }
            case "location":
                mergeLocation(values)
            case "deployment":
                mergeDeployment(values)
            case "search":
                if Self.str(values["state"]) == "ordered" { searching = true }
            case "majorEvent":
                if let label = Self.chinese(Self.str(values["label"])) { alert = label }
            case "threat":
                if let label = Self.chinese(Self.str(values["label"])) ?? Self.chinese(Self.str(values["weaponClass"])) {
                    alert = label
                }
            default:
                break
            }
        }
        updatedAt = now
    }

    mutating func clear() {
        self = PoliceHUDState()
    }

    private mutating func mergeClothing(_ values: [String: Any]) {
        if let parts = values["parts"] as? [String: [String: Any]] {
            for (part, detail) in parts {
                guard let text = Self.clothingText(detail) else { continue }
                clothing.removeAll { $0.part == part }
                clothing.append(Clothing(part: part, text: text))
            }
            if clothing.count > 4 { clothing.removeFirst(clothing.count - 4) }
        }
        if let removed = Self.chinese(Self.str(values["removedItem"])) {
            clothing.removeAll { $0.text.contains(removed) || removed.contains($0.text) }
        }
    }

    private mutating func mergeAppearance(_ values: [String: Any]) {
        if let attributes = values["attributes"] as? [String: [String: Any]] {
            for (key, detail) in attributes {
                guard let text = Self.chinese(Self.str(detail["description"])) else { continue }
                appearance.removeAll { $0.hasPrefix(Self.attributeLabel(key)) }
                appearance.append("\(Self.attributeLabel(key)) \(text)")
            }
            if appearance.count > 3 { appearance.removeFirst(appearance.count - 3) }
        }
        if let name = Self.chinese(Self.str(values["name"])), !names.contains(name) {
            names.append(name)
            if names.count > 2 { names.removeFirst(names.count - 2) }
        }
    }

    private mutating func mergeLocation(_ values: [String: Any]) {
        guard let place = Self.chinese(Self.str(values["place"])) else { return }
        let direction = Self.chinese(Self.str(values["direction"]))
        let text = direction.map { "\(place) · \($0)" } ?? place
        let role = Self.str(values["role"]) ?? "reported"
        if role == "police_destination" || role == "roadblock_site" {
            destination = text
        } else {
            location = text
        }
    }

    private mutating func mergeDeployment(_ values: [String: Any]) {
        guard let unit = Self.str(values["unit"]) else { return }
        let stage = Self.str(values["stage"]).flatMap(Self.stageLabel) ?? ""
        if let index = units.firstIndex(where: { $0.unit == unit }) {
            if !stage.isEmpty { units[index].stage = stage }
            let moved = units.remove(at: index)
            units.insert(moved, at: 0)
        } else {
            units.insert(Unit(unit: unit, stage: stage), at: 0)
        }
        if units.count > 3 { units.removeLast(units.count - 3) }
    }

    // MARK: - 展示

    /// 顶部通栏第一行：状态级信息
    var line1: String {
        var parts: [String] = []
        if let visual { parts.append(visual) }
        if let suspectsLabel { parts.append("嫌疑人 \(suspectsLabel)") }
        if !names.isEmpty { parts.append(names.joined(separator: " / ")) }
        if searching { parts.append("搜索中") }
        if let alert { parts.append(alert) }
        return parts.joined(separator: " · ")
    }

    /// 顶部通栏第二行：细节
    var line2: String {
        var parts: [String] = []
        if let first = clothing.first?.text { parts.append(first) }
        if let vehicle { parts.append(vehicle) }
        if let location { parts.append(location) }
        if !units.isEmpty {
            parts.append(units.prefix(2).map { $0.stage.isEmpty ? $0.unit : "\($0.unit) \($0.stage)" }.joined(separator: " / "))
        }
        return parts.joined(separator: " · ")
    }

    /// 右侧详细卡的行（有序）
    var cardRows: [HUDRow] {
        var rows: [HUDRow] = []
        if !names.isEmpty { rows.append(HUDRow(key: "嫌疑人", value: names.joined(separator: " / "))) }
        if let suspectsLabel, names.isEmpty { rows.append(HUDRow(key: "人数", value: suspectsLabel)) }
        if !appearance.isEmpty { rows.append(HUDRow(key: "外貌", value: appearance.joined(separator: " · "))) }
        if !clothing.isEmpty { rows.append(HUDRow(key: "衣物", value: clothing.map(\.text).joined(separator: " / "))) }
        if let vehicle { rows.append(HUDRow(key: "载具", value: vehicle)) }
        if let location { rows.append(HUDRow(key: "位置", value: location)) }
        if let destination { rows.append(HUDRow(key: "部署点", value: destination)) }
        if !units.isEmpty {
            rows.append(HUDRow(key: "支援", value: units.map { $0.stage.isEmpty ? $0.unit : "\($0.unit) \($0.stage)" }.joined(separator: " / ")))
        }
        if let visual { rows.append(HUDRow(key: "状态", value: visual)) }
        if searching { rows.append(HUDRow(key: "搜索", value: "进行中")) }
        if let alert { rows.append(HUDRow(key: "事件", value: alert)) }
        return rows
    }

    // MARK: - 工具

    private static func str(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    private static func chinese(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF } ? text : nil
    }

    private static func clothingText(_ detail: [String: Any]) -> String? {
        let type = chinese(detail["type"] as? String)
        let color = chinese(detail["colorLabel"] as? String)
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
        if text.isEmpty {
            switch str(values["mode"]) {
            case "motorcycle": text = "摩托车"
            case "boat": text = "船只"
            case "aircraft": text = "飞机"
            case "parachute": text = "跳伞"
            case "car", "vehicle": text = "车辆"
            default: return nil
            }
        }
        if let direction { text += " · \(direction)" }
        return text
    }

    private static func attributeLabel(_ key: String) -> String {
        switch key {
        case "height": return "身高"
        case "build": return "体型"
        case "hair": return "发型"
        case "eyewear": return "眼镜"
        case "face_covering": return "面罩"
        case "affiliation": return "所属"
        default: return ""
        }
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
        case "en_route": return "在路上"
        case "requested": return "已请求"
        case "deploying": return "部署中"
        case "on_scene": return "已到场"
        default: return nil
        }
    }
}
