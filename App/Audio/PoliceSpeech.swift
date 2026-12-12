import AVFoundation
import Foundation

/// 警用字幕语音播报（离线，系统音色）
final class PoliceSpeech: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = PoliceSpeech()

    enum Channel: Int {
        case radio = 0
        case npc = 1
        case police = 2
    }

    private let synth = AVSpeechSynthesizer()
    private var currentChannel: Channel?
    private var pending: [(text: String, channel: Channel)] = []
    private var lastBody = ""
    private var lastBodyAt: TimeInterval = 0
    private let maxPending = 3
    var enabled = false          // 警用
    var enabledRadio = false     // 电台
    var enabledNpc = false       // 路人
    var voiceID: String = ""
    var rate: Float = 0.5
    private(set) var spokenCount = 0

    var onStart: (() -> Void)?
    var onFinish: (() -> Void)?

    private override init() {
        super.init()
        synth.delegate = self
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        onStart?()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinish?()
        currentChannel = nil
        if !pending.isEmpty {
            let next = pending.removeFirst()
            start(next.text, channel: next.channel)
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onFinish?()
        currentChannel = nil
    }

    /// Apple 的"特效音色"（novelty），读中文很怪，一律排除
    private static let noveltyNames: Set<String> = [
        "eddy", "flo", "grandma", "grandpa", "reed", "rocko", "sandy",
        "albert", "bad news", "bahh", "bells", "boing", "bubbles", "jester",
        "organ", "superstar", "trinoids", "whisper", "wobble", "zarvox",
        "jingle", "kathy", "princess", "ralph", "fred", "junior", "agnes"
    ]

    /// 标准普通话音色的优先顺序
    private static let preferredNames: [String] = ["yue", "yu-shu", "tingting", "ting-ting", "lili", "meijia"]

    private static func isMandarin(_ language: String) -> Bool {
        let l = language.lowercased()
        return l == "zh-cn" || l.hasPrefix("zh-hans") || l == "zh"
    }

    private static var cachedVoices: [AVSpeechSynthesisVoice] = buildVoices()

    /// 重新扫描系统音色（下载新音色后调用）
    static func refreshVoices() { cachedVoices = buildVoices() }

    private static func buildVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { voice in
                let lang = voice.language.lowercased()
                guard lang.hasPrefix("zh") else { return false }
                return !noveltyNames.contains(voice.name.lowercased())
            }
            .sorted { a, b in
                // 1) 普通话优先 2) 质量高优先 3) 常用音色优先
                let am = isMandarin(a.language), bm = isMandarin(b.language)
                if am != bm { return am }
                if a.quality.rawValue != b.quality.rawValue { return a.quality.rawValue > b.quality.rawValue }
                let ai = preferredNames.firstIndex(of: a.name.lowercased()) ?? Int.max
                let bi = preferredNames.firstIndex(of: b.name.lowercased()) ?? Int.max
                return ai < bi
            }
    }

    /// 设备上所有中文音色，按质量从高到低（缓存，避免每次渲染枚举）
    static func chineseVoices() -> [AVSpeechSynthesisVoice] { cachedVoices }

    static func languageLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        let l = voice.language.lowercased()
        if isMandarin(voice.language) { return "普通话" }
        if l.hasPrefix("zh-hk") { return "粤语" }
        if l.hasPrefix("zh-tw") || l.hasPrefix("zh-hant") { return "台湾" }
        return voice.language
    }

    static func qualityLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: return "高质量"
        case .enhanced: return "增强"
        default: return "默认"
        }
    }

    /// 是否接了耳机/蓝牙（麦克风模式下用它判断能否安全朗读）
    static func outputIsHeadphone() -> Bool {
        let session = AVAudioSession.sharedInstance()
        let headphoneTypes: Set<AVAudioSession.Port> = [
            .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE,
            .usbAudio, .lineOut, .carAudio, .airPlay
        ]
        let inputHeadphoneTypes: Set<AVAudioSession.Port> = [
            .bluetoothHFP, .bluetoothLE, .headsetMic, .usbAudio, .lineIn
        ]
        // 输出侧（串流/播放会话有效）
        if session.currentRoute.outputs.contains(where: { headphoneTypes.contains($0.portType) }) {
            return true
        }
        // 输入侧（麦克风会话下 outputs 可能为空，用输入口判断耳机）
        if session.currentRoute.inputs.contains(where: { inputHeadphoneTypes.contains($0.portType) }) {
            return true
        }
        if let available = session.availableInputs,
           available.contains(where: { inputHeadphoneTypes.contains($0.portType) }) {
            return true
        }
        return false
    }

    /// 调试用：当前输入/输出路由
    static func routeSummary() -> String {
        let session = AVAudioSession.sharedInstance()
        let out = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
        let inp = session.currentRoute.inputs.map { $0.portType.rawValue }.joined(separator: ",")
        return "输出[\(out.isEmpty ? "无" : out)] 输入[\(inp.isEmpty ? "无" : inp)]"
    }

    /// 当前是否允许朗读：串流模式总是允许；麦克风模式必须接耳机
    static func allowed(isStreaming: Bool, force: Bool = false) -> Bool {
        if isStreaming { return true }
        return force || outputIsHeadphone()
    }

    func speak(_ text: String, channel: Channel = .police) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        switch channel {
        case .police: guard enabled else { return }
        case .radio: guard enabledRadio else { return }
        case .npc: guard enabledNpc else { return }
        }

        // 识别抖动会重复同一句：短时间内相同文本只读一次
        let now = ProcessInfo.processInfo.systemUptime
        if body == lastBody, now - lastBodyAt < 20 {
            return
        }
        lastBody = body
        lastBodyAt = now

        guard let current = currentChannel, synth.isSpeaking else {
            start(body, channel: channel)
            return
        }

        if channel.rawValue > current.rawValue {
            // 高优先级打断低优先级
            synth.stopSpeaking(at: .immediate)
            pending.removeAll()
            start(body, channel: channel)
        } else if channel == current {
            // 同级：排队（最多 3 条；满了丢最旧的，保证不越读越落后）
            pending.append((body, channel))
            if pending.count > maxPending {
                pending.removeFirst(pending.count - maxPending)
            }
        }
        // 低优先级：直接跳过
    }

    private func start(_ body: String, channel: Channel) {
        let utterance = AVSpeechUtterance(string: body)
        if !voiceID.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: voiceID) {
            utterance.voice = voice
        } else {
            utterance.voice = Self.chineseVoices().first
        }
        utterance.rate = rate
        utterance.pitchMultiplier = 1.0
        currentChannel = channel
        synth.speak(utterance)
        spokenCount += 1
    }

    func stop() {
        pending.removeAll()
        if synth.isSpeaking {
            synth.stopSpeaking(at: .immediate)
        }
    }
}
