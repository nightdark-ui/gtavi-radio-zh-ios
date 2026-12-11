import AVFoundation
import Foundation

/// 警用字幕语音播报（离线，系统音色）
final class PoliceSpeech {
    static let shared = PoliceSpeech()

    private let synth = AVSpeechSynthesizer()
    var enabled = false
    var voiceID: String = ""
    var rate: Float = 0.5
    private(set) var spokenCount = 0

    private init() {}

    /// 设备上所有中文音色，按质量从高到低
    static func chineseVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix("zh") }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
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

    func speak(_ text: String) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, !body.isEmpty else { return }
        if synth.isSpeaking {
            synth.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: body)
        if !voiceID.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: voiceID) {
            utterance.voice = voice
        } else {
            utterance.voice = Self.chineseVoices().first
        }
        utterance.rate = rate
        utterance.pitchMultiplier = 1.0
        synth.speak(utterance)
        spokenCount += 1
    }

    func stop() {
        if synth.isSpeaking {
            synth.stopSpeaking(at: .immediate)
        }
    }
}
