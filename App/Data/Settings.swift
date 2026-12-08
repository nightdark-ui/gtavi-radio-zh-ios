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

struct Settings: Codable, Equatable {
    var language: LanguageMode = .both

    /// 0 = 自动（按屏幕宽度换算，iPad 11 寸横屏约 55pt）；>0 = 手动 pt
    var fontSize: Double = 0
    /// 字幕整体上下微调（pt）
    var verticalOffset: Double = 0

    var micGain: Double = 2.5
    var silenceDb: Double = -70
    /// 0 = 极限高敏，1 = 增强均衡，2 = 标准省电
    var sensitivity: Int = 0
    var syncOffsetMs: Double = 0

    var enableRadio = true
    var enableMusic = true
    var enableNpc = true
    var enablePolice = false

    var showDebugInSettings = true
}

enum SettingsStore {
    private static let key = "gtavi.settings.v1"

    static func load() -> Settings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(Settings.self, from: data) else {
            return Settings()
        }
        return decoded
    }

    static func save(_ settings: Settings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

extension Settings {
    /// SwiftUI 里的 0/1/2 → 内核的 SensitivityMode(0=标准,1=均衡,2=极限)
    var engineSensitivity: Int32 {
        switch sensitivity {
        case 0: return 2
        case 1: return 1
        default: return 0
        }
    }

    /// 步进间隔：极限/均衡 400ms，省电 520ms（iPad M4 单核足够，比 Android 更快出字）
    var stepInterval: Double {
        sensitivity >= 2 ? 0.52 : 0.40
    }
}
