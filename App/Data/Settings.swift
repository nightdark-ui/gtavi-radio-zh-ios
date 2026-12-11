import Foundation

enum LanguageMode: String, Codable, CaseIterable, Identifiable {
    case zh, both, src
    var id: String { rawValue }
    var label: String {
        switch self {
        case .zh: return "中文"
        case .both: return "中英双语"
        case .src: return "原文"
        }
    }
}

/// 屏幕布局：iPad 当副屏独立看字幕，所以默认是"巨幕大字"
enum LayoutPreset: String, Codable, CaseIterable, Identifiable {
    case giant        // E1：主字幕 132pt + 上下句 + 本地人 + 警用淡入
    case giantNoPrev  // E1s：去掉上下句，字最大
    case split        // F：上下分区
    case rails        // E3：右侧警用栏
    var id: String { rawValue }
    var label: String {
        switch self {
        case .giant: return "巨幕（E1）"
        case .giantNoPrev: return "极简（E1s）"
        case .split: return "上下分区（F）"
        case .rails: return "右侧栏（E3）"
        }
    }
    var usesPrevNext: Bool {
        switch self {
        case .giant, .split, .rails: return true
        case .giantNoPrev: return false
        }
    }
}

/// 一档灵敏度对应的引擎参数
struct SensitivityProfile {
    var engine: Int32      // 0=标准 1=均衡 2=极限
    var minVotes: Double   // 命中所需票数
    var margin: Double     // 第一名对第二名的领先倍数
    var intervalMs: Double // 步进间隔
}

struct Settings: Codable, Equatable {
    var language: LanguageMode = .both

    /// 0 = 自动（按屏幕宽度换算，iPad 11 寸横屏约 55pt）；>0 = 手动 pt
    var fontSize: Double = 0
    /// 字幕整体上下微调（pt）
    var verticalOffset: Double = 0

    /// 屏幕布局
    var layout: LayoutPreset = .giant
    /// 全局字号倍率 0.8–1.4（相对布局基准字号）
    var fontScale: Double = 1.0
    /// 警用播报保留秒数（最后一条过期后淡出）
    var policeRetentionSec: Double = 15
    /// 警用语音播报
    var policeSpeech = false
    var speechRadio = false
    var speechNpc = false
    var speechVoiceID = ""
    var speechRate: Double = 0.5
    /// 麦克风模式下用户确认已戴耳机（强制允许朗读）
    var speechForceMic = false

    /// 引擎档位：1=单会话（稳定），4=一库一会话（实验）
    var engineMode: Int = 1

    var micGain: Double = 3.5
    var silenceDb: Double = -78

    /// 灵敏度预设：0 极限+ / 1 高敏 / 2 均衡 / 3 省电 / 4 极省电
    var sensitivity: Int = 1
    /// 打开后用下面的手动值覆盖预设
    var useCustomTuning: Bool = false
    var customMinVotes: Double = 8
    var customMargin: Double = 1.45
    var customIntervalMs: Double = 350

    var syncOffsetMs: Double = 0

    var enableRadio = true
    var enableMusic = true
    var enableNpc = true
    var enablePolice = false

    var showDebugInSettings = true

    // MARK: - 预设

    static let presetNames = ["极限+", "高敏", "均衡", "省电", "极省电"]

    static let presets: [SensitivityProfile] = [
        // engine, minVotes, margin, intervalMs
        SensitivityProfile(engine: 2, minVotes: 6,  margin: 1.30, intervalMs: 300),
        SensitivityProfile(engine: 2, minVotes: 8,  margin: 1.45, intervalMs: 350),
        SensitivityProfile(engine: 1, minVotes: 9,  margin: 1.55, intervalMs: 450),
        SensitivityProfile(engine: 0, minVotes: 10, margin: 1.70, intervalMs: 550),
        SensitivityProfile(engine: 0, minVotes: 12, margin: 1.90, intervalMs: 700),
    ]

    var profile: SensitivityProfile {
        let index = min(max(sensitivity, 0), Self.presets.count - 1)
        guard useCustomTuning else { return Self.presets[index] }
        return SensitivityProfile(
            engine: Self.presets[index].engine,
            minVotes: min(max(customMinVotes, 3), 15),
            margin: min(max(customMargin, 1.10), 2.20),
            intervalMs: min(max(customIntervalMs, 250), 900)
        )
    }

    var engineSensitivity: Int32 { profile.engine }
    var stepInterval: Double { profile.intervalMs / 1000.0 }
    var effectiveMinVotes: Int32 { Int32(profile.minVotes.rounded()) }
    var effectiveMargin: Double { (profile.margin * 100).rounded() / 100 }

    var presetName: String {
        Self.presetNames[min(max(sensitivity, 0), Self.presetNames.count - 1)]
    }

    // MARK: - 兼容旧版本存储（新字段缺省时不能整份丢弃）

    enum CodingKeys: String, CodingKey {
        case language, fontSize, verticalOffset, layout, fontScale, policeRetentionSec, engineMode, policeSpeech, speechRadio, speechNpc, speechVoiceID, speechRate, speechForceMic, micGain, silenceDb
        case sensitivity, useCustomTuning, customMinVotes, customMargin, customIntervalMs
        case syncOffsetMs, enableRadio, enableMusic, enableNpc, enablePolice
        case showDebugInSettings
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Settings()
        language = try container.decodeIfPresent(LanguageMode.self, forKey: .language) ?? defaults.language
        fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? defaults.fontSize
        verticalOffset = try container.decodeIfPresent(Double.self, forKey: .verticalOffset) ?? defaults.verticalOffset
        layout = try container.decodeIfPresent(LayoutPreset.self, forKey: .layout) ?? defaults.layout
        fontScale = try container.decodeIfPresent(Double.self, forKey: .fontScale) ?? defaults.fontScale
        policeRetentionSec = try container.decodeIfPresent(Double.self, forKey: .policeRetentionSec) ?? defaults.policeRetentionSec
        engineMode = try container.decodeIfPresent(Int.self, forKey: .engineMode) ?? defaults.engineMode
        policeSpeech = try container.decodeIfPresent(Bool.self, forKey: .policeSpeech) ?? defaults.policeSpeech
        speechVoiceID = try container.decodeIfPresent(String.self, forKey: .speechVoiceID) ?? defaults.speechVoiceID
        speechRate = try container.decodeIfPresent(Double.self, forKey: .speechRate) ?? defaults.speechRate
        speechForceMic = try container.decodeIfPresent(Bool.self, forKey: .speechForceMic) ?? defaults.speechForceMic
        speechRadio = try container.decodeIfPresent(Bool.self, forKey: .speechRadio) ?? defaults.speechRadio
        speechNpc = try container.decodeIfPresent(Bool.self, forKey: .speechNpc) ?? defaults.speechNpc
        micGain = try container.decodeIfPresent(Double.self, forKey: .micGain) ?? defaults.micGain
        silenceDb = try container.decodeIfPresent(Double.self, forKey: .silenceDb) ?? defaults.silenceDb
        sensitivity = try container.decodeIfPresent(Int.self, forKey: .sensitivity) ?? defaults.sensitivity
        useCustomTuning = try container.decodeIfPresent(Bool.self, forKey: .useCustomTuning) ?? defaults.useCustomTuning
        customMinVotes = try container.decodeIfPresent(Double.self, forKey: .customMinVotes) ?? defaults.customMinVotes
        customMargin = try container.decodeIfPresent(Double.self, forKey: .customMargin) ?? defaults.customMargin
        customIntervalMs = try container.decodeIfPresent(Double.self, forKey: .customIntervalMs) ?? defaults.customIntervalMs
        syncOffsetMs = try container.decodeIfPresent(Double.self, forKey: .syncOffsetMs) ?? defaults.syncOffsetMs
        enableRadio = try container.decodeIfPresent(Bool.self, forKey: .enableRadio) ?? defaults.enableRadio
        enableMusic = try container.decodeIfPresent(Bool.self, forKey: .enableMusic) ?? defaults.enableMusic
        enableNpc = try container.decodeIfPresent(Bool.self, forKey: .enableNpc) ?? defaults.enableNpc
        enablePolice = try container.decodeIfPresent(Bool.self, forKey: .enablePolice) ?? defaults.enablePolice
        showDebugInSettings = try container.decodeIfPresent(Bool.self, forKey: .showDebugInSettings) ?? defaults.showDebugInSettings
    }
}

enum SettingsStore {
    private static let keyV2 = "gtavi.settings.v2"
    private static let keyV1 = "gtavi.settings.v1"

    static func load() -> Settings {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: keyV2),
           let current = try? JSONDecoder().decode(Settings.self, from: data) {
            return current
        }
        // 从 v1 一次性迁移（只在没有 v2 时执行，避免每次启动都改用户设置）
        if let data = defaults.data(forKey: keyV1),
           var migrated = try? JSONDecoder().decode(Settings.self, from: data) {
            if migrated.sensitivity == 2 { migrated.sensitivity = 3 }
            if migrated.micGain == 2.5 { migrated.micGain = 3.5 }
            if migrated.silenceDb == -70 { migrated.silenceDb = -78 }
            save(migrated)
            return migrated
        }
        return Settings()
    }

    static func save(_ settings: Settings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: keyV2)
    }
}

extension Settings {
    /// 给设置页显示的一句话摘要
    var tuningSummary: String {
        "\(presetName) · \(effectiveMinVotes) 票 · 余量 \(String(format: "%.2f", effectiveMargin)) · \(Int(profile.intervalMs))ms"
    }
}
