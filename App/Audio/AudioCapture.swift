import AVFoundation
import Foundation

/// AVAudioEngine 采集：统一输出「单声道交错 Float32」给 C++ 内核。
/// 与 Android 的 8 级探测相比，这里只需要一条路径 —— iOS 的内置麦就一种形态，
/// 多麦波束由系统在内部完成，App 拿不到多通道（iPad 只有 1ch）。
final class AudioCapture {
    /// 音频线程回调：交错 Float32，frames = 每声道帧数
    var onFrames: ((UnsafePointer<Float>, Int) -> Void)?

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var outBuffer: AVAudioPCMBuffer?
    private var tapInstalled = false

    private(set) var tapRate: Double = 0
    private(set) var isRunning = false
    private(set) var lastStartTime: TimeInterval = 0
    private(set) var inputName: String = "内置麦克风"
    private(set) var isWiredInput = false
    private(set) var sessionDescription = ""

    var engineRunning: Bool { engine.isRunning }

    private static let wiredPorts: Set<AVAudioSession.Port> = [
        .usbAudio, .lineIn, .displayPort, .headsetMic, .carAudio
    ]

    /// 有线/数字输入优先（USB 声卡、采集卡 UAC、光纤转 USB）
    private func preferWiredInput() {
        let session = AVAudioSession.sharedInstance()
        guard let inputs = session.availableInputs, !inputs.isEmpty else { return }
        if let wired = inputs.first(where: { Self.wiredPorts.contains($0.portType) }) {
            try? session.setPreferredInput(wired)
            return
        }
        // 没有有线输入时锁定内置麦克风：否则接蓝牙耳机会把收音切到耳机麦（远离电视，识别率暴跌）
        if let builtIn = inputs.first(where: { $0.portType == .builtInMic }) {
            try? session.setPreferredInput(builtIn)
        }
    }

    private var routeRestartWork: DispatchWorkItem?
    private var routeObserver: NSObjectProtocol?

    /// 插拔耳机/蓝牙切换时安全重启采集：先停再起，且防抖
    private func installRouteObserver() {
        guard routeObserver == nil else { return }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.handleRouteChange()
        }
    }

    private func handleRouteChange() {
        guard isRunning else { return }
        routeRestartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.stop()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.25) {
                DispatchQueue.main.async {
                    do {
                        _ = try self.activateSession(allowPlayback: true)
                        try self.startTapping()
                        NSLog("[gs] capture restarted after route change")
                    } catch {
                        NSLog("[gs] route-change restart failed: %@", error.localizedDescription)
                    }
                }
            }
        }
        routeRestartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func refreshInputInfo() {
        let session = AVAudioSession.sharedInstance()
        let port = session.currentRoute.inputs.first
        inputName = port?.portName ?? "内置麦克风"
        isWiredInput = port.map { Self.wiredPorts.contains($0.portType) } ?? false
        sessionDescription = String(format: "%.0fHz %.0fms %@",
                                    session.sampleRate,
                                    session.ioBufferDuration * 1000,
                                    session.mode.rawValue)
    }

    // MARK: - 会话

    /// 配置并激活 AVAudioSession，返回硬件采样率（通常 48000）
    @discardableResult
    func activateSession(allowPlayback: Bool = false) throws -> Double {
        let session = AVAudioSession.sharedInstance()
        // 先彻底关掉旧会话，避免"刚停又启"被系统拒绝（OSStatus 561017449 一类）
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
        Thread.sleep(forTimeInterval: 0.12)

        var lastError: Error = NSError(domain: "gs.audio", code: -1,
                                       userInfo: [NSLocalizedDescriptionKey: "音频会话无法激活"])
        // 优先 .measurement（不加料），失败再退回 .default
        for mode in [AVAudioSession.Mode.measurement, .default] {
            do {
                if allowPlayback {
                    // 需要播放 TTS：必须用 playAndRecord，否则朗读会被系统静音
                    try session.setCategory(.playAndRecord, mode: mode,
                                            options: [.defaultToSpeaker, .allowBluetoothA2DP])
                } else {
                    try session.setCategory(.record, mode: mode, options: [])
                }
                try? session.setPreferredSampleRate(48_000)
                try? session.setPreferredIOBufferDuration(0.01)
                try? session.setPreferredInputNumberOfChannels(1)
                try session.setActive(true, options: [])
                preferWiredInput()
                refreshInputInfo()
                return session.sampleRate > 0 ? session.sampleRate : 48_000
            } catch {
                lastError = error
                try? session.setActive(false, options: [.notifyOthersOnDeactivation])
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        throw lastError
    }

    func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    // MARK: - 采集

    /// 安装 tap 并启动引擎，返回 tap 实际采样率
    @discardableResult
    func startTapping() throws -> Double {
        installRouteObserver()
        if tapInstalled { removeTap() }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "AudioCapture", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "输入格式无效（可能麦克风被系统占用）"])
        }

        tapRate = format.sampleRate
        prepareConverter(source: format)

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.handle(buffer)
        }
        tapInstalled = true

        engine.prepare()
        try engine.start()
        isRunning = true
        lastStartTime = ProcessInfo.processInfo.systemUptime
        refreshInputInfo()
        return tapRate
    }

    /// 只重启引擎与 tap，**不解激活 AVAudioSession**。
    /// 解/复 session 会再次触发 configurationChange / routeChange，把自己打成重启死循环。
    private var pausedForSpeech = false

    /// 朗读前暂停采集，避免 TTS 与采集同时占用音频单元导致崩溃
    func pauseForSpeech() {
        guard !pausedForSpeech else { return }
        pausedForSpeech = true
        onFrames = nil
        stop()
        NSLog("[gs] capture paused for speech")
    }

    func resumeAfterSpeech() {
        guard pausedForSpeech else { return }
        pausedForSpeech = false
        do {
            _ = try activateSession(allowPlayback: true)
            _ = try restartTap()
            NSLog("[gs] capture resumed after speech")
        } catch {
            NSLog("[gs] capture resume failed: %@", error.localizedDescription)
        }
    }

    @discardableResult
    func restartTap() throws -> Double {
        if engine.isRunning { engine.stop() }
        engine.reset()
        if tapInstalled { removeTap() }
        isRunning = false
        return try startTapping()
    }

    func stop() {
        isRunning = false
        if tapInstalled { removeTap() }
        if engine.isRunning { engine.stop() }
        engine.reset()
        deactivateSession()
    }

    private func removeTap() {
        engine.inputNode.removeTap(onBus: 0)
        tapInstalled = false
    }

    // MARK: - 格式转换

    private func prepareConverter(source: AVAudioFormat) {
        converter = nil
        outBuffer = nil
        // 常见情况：单声道 Float32，直接零拷贝喂内核
        guard !(source.channelCount == 1 && source.commonFormat == .pcmFormatFloat32) else { return }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: source.sampleRate,
                                         channels: 1,
                                         interleaved: true),
              let conv = AVAudioConverter(from: source, to: target) else {
            NSLog("[gs] cannot build AVAudioConverter from %@", source.description)
            return
        }
        converter = conv
        outBuffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 16_384)
    }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard isRunning, let callback = onFrames else { return }

        if buffer.format.channelCount == 1,
           buffer.format.commonFormat == .pcmFormatFloat32,
           let channels = buffer.floatChannelData,
           buffer.frameLength > 0 {
            callback(UnsafePointer(channels[0]), Int(buffer.frameLength))
            return
        }

        guard let conv = converter, let out = outBuffer else { return }
        out.frameLength = 0
        var supplied = false
        var error: NSError?
        conv.convert(to: out, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        if error == nil, let channels = out.floatChannelData, out.frameLength > 0 {
            callback(UnsafePointer(channels[0]), Int(out.frameLength))
        }
    }
}
