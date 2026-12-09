import AVFoundation
import Foundation

/// 串流期间的后台保活：播放一段静音音频，
/// 让 App 在后台保持"活跃音频会话"，从而不被系统挂起、网络连接不断。
final class BackgroundAudioKeeper {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var running = false
    private var connected = false

    func start() {
        guard !running else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800) else { return }
        buffer.frameLength = 4_800   // 100ms 静音

        if !connected {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            connected = true
        }
        do {
            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: [.loops])
            player.play()
            running = true
            NSLog("[gs] background keeper started")
        } catch {
            NSLog("[gs] background keeper failed: %@", error.localizedDescription)
        }
    }

    func stop() {
        guard running else { return }
        player.stop()
        engine.stop()
        running = false
        NSLog("[gs] background keeper stopped")
    }
}
