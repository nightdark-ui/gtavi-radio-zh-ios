import AVFoundation
import Foundation

/// 警用字幕语音播报（离线，系统音色）
final class PoliceSpeech {
    static let shared = PoliceSpeech()

    private let synth = AVSpeechSynthesizer()
    var enabled = false
    var voiceID: String = ""
    var rate: Float = 0.5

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
        let route = AVAudioSession.sharedInstance().currentRoute
        let headphoneTypes: Set<AVAudioSession.Port> = [
            .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE,
            .usbAudio, .lineOut, .carAudio, .airPlay
        ]
        return route.outputs.contains { headphoneTypes.contains($0.portType) }
    }

    /// 当前是否允许朗读：串流模式总是允许；麦克风模式必须接耳机
    static func allowed(isStreaming: Bool) -> Bool {
        if isStreaming { return true }
        return outputIsHeadphone()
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
    }

    func stop() {
        if synth.isSpeaking {
            synth.stopSpeaking(at: .immediate)
        }
    }
}
