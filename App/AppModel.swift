import AVFoundation
import Foundation
import SwiftUI
import UIKit

enum EnginePhase: Equatable {
    case idle, loading, searching, switching, locked, lost, error

    var label: String {
        switch self {
        case .idle: return "待启动"
        case .loading: return "加载中"
        case .searching: return "监听中"
        case .switching: return "切换节目中"
        case .locked: return "已锁定"
        case .lost: return "信号丢失"
        case .error: return "错误"
        }
    }

    var dotColor: SwiftUI.Color {
        switch self {
        case .locked: return .green
        case .switching: return .yellow
        case .searching: return .orange
        case .lost: return .red
        case .error: return .red
        default: return .gray
        }
    }
}

extension EnginePhase {
    var isRunning: Bool { self == .searching || self == .switching || self == .locked || self == .lost }
}

/// 一条警用播报（淡入后在屏上保留若干秒）
struct PoliceLine: Identifiable {
    let id = UUID()
    let track: Int
    let speaker: String
    let zh: String
    let src: String
    let at: TimeInterval

    var age: TimeInterval { ProcessInfo.processInfo.systemUptime - at }
}

/// 会话/线程编排。刻意不标 @MainActor：音频线程与 step 队列都要直接访问，
/// 所有 @Published 写入统一在主线程完成。
final class AppModel: ObservableObject {
    @Published var settings: Settings {
        didSet {
            SettingsStore.save(settings)
            applySettings()
            if oldValue.stepInterval != settings.stepInterval, isRunning {
                startTimers()
            }
        }
    }

    @Published var phase: EnginePhase = .idle
    @Published var statusText = "正在准备…"
    @Published var station = ""
    @Published var trackTitle = ""
    @Published var cues: [Cue] = []
    @Published var activeIndex = -1

    @Published var levelDb: Double = -100
    @Published var matchMs: Double = 0
    @Published var votes = 0
    @Published var confidence: Double = 0
    @Published var stage = 0
    @Published var effChannels = 1
    @Published var physChannels = 1
    @Published var stepEmaMs: Double = 0
    @Published var throttle = 0
    @Published var workers = 1

    @Published var packsLoaded: [String] = []
    @Published var micDenied = false
    @Published var debugReport = ""
    @Published var isRunning = false
    @Published var sessionBuilds = 0
    @Published var tapRestarts = 0
    @Published var policeStatus = "未安装"
    @Published var policeHits = 0
    @Published var policeImportLog = ""
    @Published var engineNote = ""
    @Published var effectiveMode = 4
    @Published var inputName = "内置麦克风"
    var inputDescription: String { capture.sessionDescription }
    /// 调试界面显示用的真实输入源（串流中不再误报"iPhone 麦克风"）
    var sourceDisplay: String {
        streamingActive ? "PS5 stream (audio)" : (inputName + " · " + inputDescription)
    }

    // 多区域显示（E1）
    @Published var npcCue: Cue?
    @Published var prevCue: Cue?
    @Published var nextCue: Cue?
    @Published var policeLines: [PoliceLine] = []
    @Published var hudCore = ""
    @Published var hudRestRows: [HUDRow] = []
    @Published var hudLine1 = ""
    @Published var hudLine2 = ""
    @Published var hudRows: [HUDRow] = []
    @Published var discoveredHosts: [DiscoveredHost] = []
    @Published var discovering = false
    @Published var streamingActive = false
    /// 引擎是否就绪（装好后首次需等库加载完再开放串流）
    @Published var engineReady = false
    /// 字幕长时间无命中时自动弹出的诊断提示
    @Published var stallNotice = ""
    @Published var savedRegistKey = UserDefaults.standard.string(forKey: "gs.registKey") ?? ""
    @Published var savedMorning = UserDefaults.standard.string(forKey: "gs.morning") ?? ""
    @Published var savedHostAddress = UserDefaults.standard.string(forKey: "gs.hostAddr") ?? ""
    @Published var savedPsnId = UserDefaults.standard.string(forKey: "gs.psnId") ?? ""
    @Published var streamingLog = ""

    func rememberRegistKey(_ key: String, morning: String, psnId: String) {
        savedRegistKey = key
        savedMorning = morning
        savedPsnId = psnId
        UserDefaults.standard.set(key, forKey: "gs.registKey")
        UserDefaults.standard.set(morning, forKey: "gs.morning")
        UserDefaults.standard.set(psnId, forKey: "gs.psnId")
    }

    /// 串流断开时自动恢复麦克风
    private func handleStreamingEvent(_ message: String) {
        streamingLog = message
        if message.contains("已连接") {
            streamRetries = 0
            streamConnected = true
            streamStallChecks = 0
            return
        }
        guard message.contains("会话结束") || message.contains("失败") else { return }
        guard streamingActive else { return }

        // 意外断开：最多自动重连 2 次
        autoReconnectStream(message)
    }

    /// 串流断线/卡帧：自动重连，重试多次仍失败才回退麦克风
    private func autoReconnectStream(_ reason: String) {
        guard streamingActive, let host = lastStreamHost else { return }
        streamRetries += 1
        if streamRetries <= 5 {
            streamingLog = "\(reason) → 自动重连（第 \(streamRetries) 次）"
            ChiakiStreamingClient.disconnect()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self, self.streamingActive else { return }
                self.reconnectStreaming(host: host)
                self.lastStreamFrames = ChiakiStreamingClient.audioStats().frames
                self.lastKnownStreamFrames = self.lastStreamFrames
                self.streamStallChecks = 0
                self.streamConnectAt = ProcessInfo.processInfo.systemUptime
            }
        } else {
            streamingLog = "\(reason) → 重连失败，回退麦克风"
            stopStreaming()
        }
    }

    private func reconnectStreaming(host: DiscoveredHost) {
        _ = ChiakiStreamingClient.connect(host: host.address,
                                          registKey: savedRegistKey,
                                          morning: savedMorning,
                                          psnAccountId: "",
                                          ps5: host.isPS5,
                                          engine: core.sessionHandle,
                                          onEvent: { [weak self] message in
                                              self?.handleStreamingEvent(message)
                                          })
    }
    @Published var appVersion: String = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
    @Published var hudPackReady = false
    @Published var mainProgress: Double = 0
    @Published var radioTrack = -1
    @Published var mainPos: Double = 0

    // 警用扩展包
    @Published var policeInstalled = false
    @Published var policeTracks = 0
    @Published var policeCues = 0
    @Published var importBusy = false
    @Published var importFraction: Double = 0
    @Published var importMessage = ""
    @Published var importError: String?

    let core = EngineCore()
    private let capture = AudioCapture()
    private let keeper = BackgroundAudioKeeper()

    private var started = false
    private var stepTimer: DispatchSourceTimer?
    private var uiTimer: Timer?
    private let stepQueue = DispatchQueue(label: "gs.step", qos: .userInitiated)
    private var ticks = 0
    private var restartToken = 0
    private var restarting = false
    private var lastRestartAt: TimeInterval = -1000
    private var observers: [NSObjectProtocol] = []

    private var lastPos: Double = 0
    private var lastStamp: Double = 0
    private var monoLib = -1
    private var monoTrack = -1
    private var monoPos: Double = 0
    private var currentLib = -1
    private var currentTrack = -1
    private var cueToken = 0

    // 前景 NPC 轨
    private var npcLib = -1
    private var npcTrackN = -1
    private var npcCues: [Cue] = []
    private var npcPos: Double = 0
    private var npcStamp: TimeInterval = 0
    private var npcVisibleSince: TimeInterval = 0
    private var npcGraceUntil: TimeInterval = 0
    private var lastMatchAt: TimeInterval = 0
    private var lastRecoveryAt: TimeInterval = 0
    private var enginePosStamp: TimeInterval = 0
    private var lastSpokenNpcText = ""
    private var lastSpokenRadioText = ""
    private var npcToken = 0

    // 警用缓冲
    private var policeCueCache: [Int: Cue] = [:]
    private var streamWatchdog: Timer?
    private var lastStreamHost: DiscoveredHost?
    private var streamRetries = 0
    private var lastStreamFrames: Int32 = 0
    private var streamConnected = false
    private var lastKnownStreamFrames: Int32 = 0
    private var streamStallChecks = 0
    private var streamConnectAt: TimeInterval = 0
    private var policeLoading: Set<Int> = []

    // 警情 HUD
    private var hudState = PoliceHUDState()
    private lazy var hudStore: HUDStore? = {
        guard let dir = Bundle.main.url(forResource: "hud", withExtension: nil) else { return nil }
        let store = HUDStore(path: dir.appendingPathComponent("police-hud-pack.sqlite").path)
        NSLog("[gs] HUD pack %@", store == nil ? "missing" : "loaded")
        return store
    }()

    init() {
        settings = SettingsStore.load()
    }

    deinit {
        stopTimers()
        capture.onFrames = nil
        capture.stop()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: - 生命周期

    func start() {
        guard !started else { return }
        started = true
        UIApplication.shared.isIdleTimerDisabled = true
        if let dir = Bundle.main.url(forResource: "hud", withExtension: nil) {
            hudPackReady = FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("police-hud-pack.sqlite").path)
        }
        refreshPoliceStatus()
        registerNotifications()
        observeAppLifecycle()
        phase = .loading
        statusText = "请求麦克风权限…"

        AVAudioApplication.requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                if granted {
                    self.bootstrap()
                } else {
                    self.micDenied = true
                    self.phase = .error
                    self.statusText = "需要麦克风权限才能识别字幕"
                }
            }
        }
    }

    func stop() {
        stopTimers()
        capture.onFrames = nil
        capture.stop()
        core.reset()
        isRunning = false
        phase = .idle
        statusText = "已停止"
    }

    private func bootstrap() {
        phase = .loading
        statusText = "启动音频会话…"
        do {
            let rate = try capture.activateSession(allowPlayback: settings.policeSpeech)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                let specs = PackCatalog.discover(settings: self.settings)
                let ids = self.core.openPacks(specs)
                DispatchQueue.main.async {
                    guard !ids.isEmpty else {
                        self.phase = .error
                        self.statusText = "未找到字幕资源包（Resources/packs）"
                        return
                    }
                    self.packsLoaded = ids
                    self.beginSession(rate: rate)
                }
            }
        } catch {
            phase = .error
            self.statusText = "音频恢复失败（\((error as NSError).code)）"
        }
    }

    private func beginSession(rate: Double) {
        statusText = "加载识别索引…"
        let sessionOK = core.makeSession(rate: rate, channels: 1)
        engineNote = core.lastSessionNote
        effectiveMode = core.mode == .dual ? 2 : 1
        guard sessionOK else {
            phase = .error
            statusText = "识别会话创建失败"
            return
        }
        sessionBuilds += 1
        applySettings()
        refreshPoliceEngineStatus()

        capture.onFrames = { [weak self] ptr, frames in
            self?.core.push(ptr, frames: frames)
        }

        do {
            let tapRate = try capture.startTapping()
            if abs(tapRate - rate) > 1 {
                NSLog("[gs] tap rate %.0f != session %.0f, rebuild", tapRate, rate)
                _ = core.makeSession(rate: tapRate, channels: 1)
            }
            applySettings()
            isRunning = true
            phase = .searching
            statusText = "监听中"
            startTimers()
            engineReady = true
            if streamingActive { ChiakiStreamingClient.setEngine(core.sessionHandle) }
        } catch {
            phase = .error
            self.statusText = "音频恢复失败（\((error as NSError).code)）"
        }
    }

    func reloadPacks() {
        guard started else { return }
        stopTimers()
        capture.onFrames = nil
        capture.stop()
        phase = .loading
        statusText = "重新加载资源包…"

        // 等音频线程上最后一次回调退出，再释放 mmap 索引/会话，避免 free 后仍被 push
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.core.closeAll()
            let specs = PackCatalog.discover(settings: self.settings)
            let ids = self.core.openPacks(specs)
            DispatchQueue.main.async {
                guard !ids.isEmpty else {
                    self.phase = .error
                    self.statusText = "未找到字幕资源包"
                    return
                }
                self.packsLoaded = ids
                do {
                    let rate = try self.capture.activateSession()
                    self.beginSession(rate: rate)
                } catch {
                    self.phase = .error
                    self.statusText = "音频恢复失败（\((error as NSError).code)）"
                }
            }
        }
    }

    func applySettings() {
        var cfg = EngineConfig()
        cfg.silenceDb = settings.silenceDb
        cfg.minVotes = settings.effectiveMinVotes
        cfg.margin = settings.effectiveMargin
        // 数字/有线输入已经有满幅电平，再乘增益只会削顶
        cfg.micGain = capture.isWiredInput ? min(settings.micGain, 1.0) : settings.micGain
        cfg.sensitivity = settings.engineSensitivity
        cfg.micPolicy = 0
        core.configure(cfg)
        core.setPoliceEnabled(settings.enablePolice)
        PoliceSpeech.shared.enabled = settings.policeSpeech
        PoliceSpeech.shared.enabledRadio = settings.speechRadio
        PoliceSpeech.shared.enabledNpc = settings.speechNpc
        PoliceSpeech.shared.voiceID = settings.speechVoiceID
        PoliceSpeech.shared.rate = Float(settings.speechRate)
        PoliceSpeech.shared.gain = Float(settings.speechVolume)
        inputName = capture.inputName
    }

    // MARK: - 计时

    private func startTimers() {
        stopTimers()
        let interval = settings.stepInterval

        let timer = DispatchSource.makeTimerSource(queue: stepQueue)
        timer.schedule(deadline: .now() + 0.4, repeating: interval, leeway: .milliseconds(30))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.ticks += 1
            let dualSecondary = self.core.mode == .dual ? self.core.stepSecondary() : nil
            let result = self.core.step()
            let wantReport = (self.ticks % 8 == 0)
            let report = wantReport ? self.core.debugReport() : ""
            DispatchQueue.main.async {
                if let result { self.apply(result) }
                if let dualSecondary { self.applySecondary(dualSecondary) }
                if wantReport, !report.isEmpty { self.debugReport = report + self.diagLine() }
            }
        }
        timer.resume()
        stepTimer = timer

        uiTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func stopTimers() {
        stepTimer?.cancel()
        stepTimer = nil
        uiTimer?.invalidate()
        uiTimer = nil
    }

    // MARK: - 结果处理（主线程）

    private func apply(_ r: StepResult) {
        levelDb = r.levelDb
        matchMs = r.matchMs
        votes = r.votes
        confidence = r.confidence
        stage = r.stage
        effChannels = r.effChannels
        physChannels = r.physChannels
        stepEmaMs = r.stepEmaMs
        throttle = r.throttle
        workers = r.workers
        if r.stage >= 7 { policeHits += 1 }

        let newPhase: EnginePhase
        switch r.state {
        case 1: newPhase = .switching
        case 2: newPhase = .locked
        case 3: newPhase = .lost
        default: newPhase = .searching
        }
        if phase != .error { phase = newPhase }

        if newPhase == .locked, r.trackN > 0 {
            lastMatchAt = ProcessInfo.processInfo.systemUptime
            if !stallNotice.isEmpty { stallNotice = "" }
            let foreground = (r.activeDomain == 1)

            // 前景：NPC 走独立行；警用走滚动缓冲
            if foreground {
                if r.libIndex == core.policeLibIndex {
                    appendPoliceLine(r)
                } else {
                    ensureNPCTrack(lib: r.libIndex, track: r.trackN, pos: r.pos)
                    // 引擎每次上报前景位置时刷新锚点，位置才会自然前进
                    npcPos = r.pos
                    npcStamp = ProcessInfo.processInfo.systemUptime
                }
            } else if core.mode == .single {
                npcCue = nil
                npcLib = -1
                npcTrackN = -1
                npcCues = []
            }

            // 主区：前景活跃时显示背景电台，否则显示当前域
            let mainLib = foreground ? r.bgLibIndex : r.libIndex
            let mainTrack = foreground ? r.bgTrackN : r.trackN
            let mainPos = foreground ? r.bgPos : r.pos

            enginePosStamp = ProcessInfo.processInfo.systemUptime
            if mainTrack > 0 {
                if mainLib != currentLib || mainTrack != currentTrack {
                    currentLib = mainLib
                    currentTrack = mainTrack
                    loadCues(lib: mainLib, track: mainTrack, pos: mainPos)
                }
                if abs(mainPos - lastPos) > 1e-4 {
                    lastPos = mainPos
                    lastStamp = ProcessInfo.processInfo.systemUptime
                }
            }
        } else if newPhase == .searching || newPhase == .lost {
            if currentLib >= 0 {
                currentLib = -1
                currentTrack = -1
                cues = []
                activeIndex = -1
                station = ""
                trackTitle = ""
                prevCue = nil
                nextCue = nil
            }
            // 失锁时必须清掉前景域内容（NPC / 警用），与 currentLib 无关
            npcCue = nil
            npcLib = -1
            npcTrackN = -1
            npcCues = []
            npcGraceUntil = 0
            lastSpokenNpcText = ""
            policeLines = []
        }
    }

    /// B 会话（本地人/警用）结果
    private func applySecondary(_ r: StepResult) {
        guard r.state == 2, r.trackN > 0 else {
            npcCue = nil
            npcLib = -1
            npcTrackN = -1
            npcCues = []
            return
        }
        if r.libIndex == core.policeLibIndex {
            appendPoliceLine(r)
        } else {
            ensureNPCTrack(lib: r.libIndex, track: r.trackN, pos: r.pos)
            npcPos = r.pos
            npcStamp = ProcessInfo.processInfo.systemUptime
        }
    }

    private func loadCues(lib: Int, track: Int, pos: Double) {
        cueToken += 1
        let token = cueToken
        guard let store = core.store(at: lib) else {
            cues = []
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let info = store.track(n: track)
            let list = store.cues(n: track)
            DispatchQueue.main.async {
                guard let self, token == self.cueToken else { return }
                self.station = Self.stationText(info)
                self.trackTitle = info?.title ?? ""
                self.cues = list
                self.activeIndex = -1
                self.prevCue = nil
                self.nextCue = nil
                self.lastPos = pos
                self.lastStamp = ProcessInfo.processInfo.systemUptime
                self.monoLib = -1
                self.monoTrack = -1
                self.monoPos = 0
                self.radioTrack = track
            }
        }
    }

    private func ensureNPCTrack(lib: Int, track: Int, pos: Double) {
        if lib == npcLib && track == npcTrackN { return }
        npcLib = lib
        if npcTrackN != track { lastSpokenNpcText = "" }   // 新对话：允许第一句朗读
        npcTrackN = track
        npcCues = []
        npcCue = nil
        npcToken += 1
        let token = npcToken
        guard let store = core.store(at: lib) else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let list = store.cues(n: track)
            DispatchQueue.main.async {
                guard let self, token == self.npcToken else { return }
                self.npcCues = list
                self.npcPos = pos
                self.npcStamp = ProcessInfo.processInfo.systemUptime
                self.npcCue = Self.nearestCue(list, pos: pos)
                self.speakNpcIfNeeded()
            }
        }
    }

    private func appendPoliceLine(_ r: StepResult) {
        let track = r.trackN
        if let last = policeLines.first, last.track == track { return }
        if let cached = policeCueCache[track] {
            insertPoliceLine(track: track, cue: cached)
            return
        }
        guard !policeLoading.contains(track), let store = core.store(at: r.libIndex) else { return }
        policeLoading.insert(track)
        let pos = r.pos
        let fallback = Cue(id: track, start: pos, end: pos + 3, src: "", zh: "", speaker: "")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let list = store.cues(n: track)
            let cue = Self.cueAt(list, pos: pos) ?? list.first ?? fallback
            DispatchQueue.main.async {
                guard let self else { return }
                self.policeLoading.remove(track)
                if self.policeCueCache.count > 400 { self.policeCueCache.removeAll() }
                self.policeCueCache[track] = cue
                self.insertPoliceLine(track: track, cue: cue)
            }
        }
    }

    private func insertPoliceLine(track: Int, cue: Cue) {
        if let last = policeLines.first, last.track == track { return }
        let line = PoliceLine(track: track,
                              speaker: Self.localizedSpeaker(cue.speaker),
                              zh: cue.zh,
                              src: cue.src,
                              at: ProcessInfo.processInfo.systemUptime)
        policeLines.insert(line, at: 0)

        // 语音播报（仅警用；麦克风模式需接耳机）
        if settings.policeSpeech {
            PoliceSpeech.shared.speak(line.zh.isEmpty ? line.src : line.zh, channel: .police)
        }
        if policeLines.count > 4 { policeLines.removeLast(policeLines.count - 4) }

        // 查警情效果包 → 更新顶部通栏
        if let effects = hudStore?.effects(for: cue.src) {
            hudState.apply(effects, now: ProcessInfo.processInfo.systemUptime)
            hudCore = hudState.coreLine
            hudRestRows = hudState.restRows
            hudLine1 = hudState.line1
            hudLine2 = hudState.line2
            hudRows = hudState.cardRows
        }
    }

    private func prunePoliceLines() {
        guard !policeLines.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let keep = max(3, settings.policeRetentionSec)
        let filtered = policeLines.filter { now - $0.at <= keep + 2.0 }
        if filtered.count != policeLines.count { policeLines = filtered }
    }

    /// 本地人朗读：按"文本是否已读过"判断，而不是比较 cue 身份
    private func speakNpcIfNeeded() {
        guard settings.speechNpc, let cue = npcCue else { return }
        let body = cue.zh.isEmpty ? cue.src : cue.zh
        guard !body.isEmpty, body != lastSpokenNpcText else { return }
        lastSpokenNpcText = body
        PoliceSpeech.shared.speak(body, channel: .npc)
    }

    /// 诊断行：附加到调试信息里（用于定位 30–60 分钟后字幕停止的根因）
    func diagLine() -> String {
        let now = ProcessInfo.processInfo.systemUptime
        let age = enginePosStamp > 0 ? now - enginePosStamp : -1
        let matchAge = lastMatchAt > 0 ? now - lastMatchAt : -1
        return "\n-- app --\nphase=\(phase) level=\(String(format: "%.1f", levelDb)) "
            + "cur=\(currentLib)/\(currentTrack) pos=\(String(format: "%.2f", lastPos)) "
            + "posAge=\(String(format: "%.1f", age)) matchAge=\(String(format: "%.1f", matchAge)) "
            + "ticks=\(ticks) cues=\(cues.count) active=\(activeIndex) "
            + "rms=\(String(format: "%.1f", ChiakiStreamingClient.streamRmsDb())) timers=\(stepTimer != nil ? 1 : 0) "
            + "push=\(ChiakiStreamingClient.pushStats().ok)/\(ChiakiStreamingClient.pushStats().skip) ptr=\(String(ChiakiStreamingClient.pushStats().ptr, radix: 16)) "
            + "stream=\(streamingActive) conn=\(streamConnected) retry=\(streamRetries) log=[\(streamingLog.prefix(60))] npc=\(npcCue != nil) pol=\(policeLines.count)"
    }

    private var lastStallNoticeAt: TimeInterval = 0

    /// 字幕长时间不更新时，生成一条可复制的诊断原因提示
    private func checkStallDiagnosis(_ now: TimeInterval) {
        guard phase == .locked || phase == .switching || phase == .searching || phase == .lost else { return }
        let silent = lastMatchAt > 0 ? now - lastMatchAt : 0
        guard levelDb > -45, silent > 5.0, now - lastStallNoticeAt > 30 else { return }
        lastStallNoticeAt = now
        let posAge = enginePosStamp > 0 ? now - enginePosStamp : -1
    }

    private func tick() {
        guard phase == .locked || phase == .switching else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if enginePosStamp == 0 { enginePosStamp = now }

        // 引擎不再上报新位置（音频已结束/失锁）→ 冻结并清空，避免字幕继续往下走
        let stalledFor = now - enginePosStamp
        if stalledFor > 2.5, !cues.isEmpty {
            cues = []
            activeIndex = -1
            prevCue = nil
            nextCue = nil
            station = ""
            trackTitle = ""
            currentLib = -1
            currentTrack = -1
            phase = .lost
            statusText = ""
            return
        }

        if !cues.isEmpty {
            var pos = lastPos + (now - lastStamp) + settings.syncOffsetMs / 1000.0
            if stalledFor > 1.2 {
                // 1.2~2.5 秒之间不再推进，先把字幕钉住
                pos = min(pos, lastPos + 0.15)
            }
            if currentLib == monoLib && currentTrack == monoTrack {
                if pos < monoPos && monoPos - pos < 1.5 {
                    pos = monoPos
                } else if pos > monoPos {
                    monoPos = pos
                }
            } else {
                monoLib = currentLib
                monoTrack = currentTrack
                monoPos = pos
            }
            mainPos = pos
            let index = Self.activeCueIndex(cues, pos: pos)
            // 当前句结束后，上下句要一起消失（和主字幕同步）
            let ended = index < 0 || index >= cues.count || pos >= cues[index].end + 0.5
            if ended {
                if prevCue != nil { prevCue = nil }
                if nextCue != nil { nextCue = nil }
            } else if index != activeIndex {
                activeIndex = index
                prevCue = index > 0 ? cues[index - 1] : nil
                nextCue = (index + 1 < cues.count) ? cues[index + 1] : nil
            }
            if index >= 0, index < cues.count {
                let cue = cues[index]
                let radioBody = cue.zh.isEmpty ? cue.src : cue.zh
                if settings.speechRadio, radioBody != lastSpokenRadioText, !radioBody.isEmpty {
                    lastSpokenRadioText = radioBody
                    PoliceSpeech.shared.speak(radioBody, channel: .radio)
                }
                let span = max(0.01, cue.end - cue.start)
                mainProgress = min(max((pos - cue.start) / span, 0), 1)
            }
        }

        if npcCue != nil {
            if npcVisibleSince == 0 { npcVisibleSince = now }
            if now - npcVisibleSince > 8.0 {   // 最多连显 8 秒
                npcCue = nil
                npcVisibleSince = 0
            }
        } else {
            npcVisibleSince = 0
        }
        if core.mode == .single, npcTrackN > 0, !npcCues.isEmpty {
            let pos = npcPos + (now - npcStamp)
            if let cue = Self.cueAt(npcCues, pos: pos) {
                if cue != npcCue { npcCue = cue }
                speakNpcIfNeeded()
                npcGraceUntil = now + 1.0   // 句间给 0.4 秒宽限，避免闪一下
            } else if now > npcGraceUntil, npcCue != nil {
                npcCue = nil
            }
        }

        prunePoliceLines()

        if !hudState.isFresh, !(hudLine1.isEmpty && hudLine2.isEmpty) {
            hudState.clear()
            hudCore = ""
            hudRestRows = []
            hudLine1 = ""
            hudLine2 = ""
            hudRows = []
        }
    }

    // MARK: - 音频中断/路由变化

    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.streamingActive else { return }
            self.keeper.start()   // 后台保持音频会话，串流不断
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.keeper.stop()
            // 回到前台重新确认串流是否还活着
            if self.streamingActive {
                let stats = ChiakiStreamingClient.audioStats()
                if stats.frames == self.lastKnownStreamFrames {
                    self.streamingLog = "后台期间串流已中断，重新连接"
                    if let host = self.lastStreamHost {
                        self.reconnectStreaming(host: host)
                    }
                }
            }
        }
    }

    private func registerNotifications() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: nil, queue: .main) { [weak self] note in
            self?.handleInterruption(note)
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                            object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            switch reason {
            case .newDeviceAvailable, .oldDeviceUnavailable, .routeConfigurationChange,
                 .noSuitableRouteForCategory:
                self.scheduleRestart(after: 1.0)
            default:
                // .categoryChange / .override / .wakeFromSleep 等常由我们自己激活 session 触发，
                // 这里必须忽略，否则会和 restart 互相触发形成死循环
                break
            }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange,
                                            object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            // 引擎自己停了（真出问题）才恢复；运行中由我们自己 start 引起的变更不要理
            if !self.capture.engineRunning {
                self.scheduleRestart(after: 1.2)
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            self?.scheduleRestart(after: 1.5)
        })
    }

    private func handleInterruption(_ note: Notification) {
        guard !streamingActive else { return }
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }

        if type == .began {
            stopTimers()
            phase = .lost
            statusText = "音频被系统中断"
        } else {
            let optRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optRaw)
            if options.contains(.shouldResume) {
                scheduleRestart(after: 0.4)
            }
        }
    }

    private func scheduleRestart(after delay: Double) {
        guard started, !restarting, !streamingActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // 冷却 3 秒：任何通知风暴都只允许一次恢复
        guard now - lastRestartAt > 3.0 else { return }
        lastRestartAt = now
        restartToken += 1
        let token = restartToken
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, token == self.restartToken else { return }
            self.restartAudio()
        }
    }

    private func restartAudio() {
        guard started, !restarting, !streamingActive else { return }
        restarting = true
        defer { restarting = false }

        stopTimers()
        do {
            // 只重建引擎 tap，不动 AVAudioSession（避免 configurationChange 自激）
            let rate = try capture.restartTap()
            tapRestarts += 1
            if core.sampleRate == 0 || abs(core.sampleRate - rate) > 1 {
                core.mode = settings.engineMode == 2 ? .dual : .single
                _ = core.makeSession(rate: rate, channels: 1)
                engineNote = core.lastSessionNote
                effectiveMode = core.mode == .dual ? 2 : 1
                sessionBuilds += 1
            }
            // 输入路由可能变了（插拔 USB 声卡），重新下发增益/阈值
            applySettings()
            isRunning = true
            phase = .searching
            statusText = "监听中"
            startTimers()
        } catch {
            phase = .error
            self.statusText = "音频恢复失败（\((error as NSError).code)）"
        }
    }

    // MARK: - 警用扩展包

    /// 从「文件 App → 我的 iPad → 字幕」导入警用包（固定文件名，免选择器）
    func importPoliceFromDocuments() {
        policeImportLog = "检查中…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                if try PolicePackImporter.installFromDroppedFolder() {
                    DispatchQueue.main.async {
                        self.policeImportLog = "已安装（解压好的 police 文件夹）"
                        self.refreshPoliceStatus()
                    }
                    return
                }
                guard let zip = PolicePackImporter.droppedZip else {
                    DispatchQueue.main.async {
                        self.policeImportLog = "没找到文件。请把 police-pack.zip 放到「文件 App → 我的 iPad → 字幕」根目录"
                    }
                    return
                }
                DispatchQueue.main.async { self.policeImportLog = "开始解压 \(zip.lastPathComponent)…" }
                let importer = PolicePackImporter()
                try importer.importPack(from: zip) { status in
                    DispatchQueue.main.async {
                        self.policeImportLog = String(format: "解压中 %.0f%%", status.fraction * 100)
                    }
                }
                DispatchQueue.main.async {
                    self.policeImportLog = "导入完成"
                    self.refreshPoliceStatus()
                }
            } catch {
                DispatchQueue.main.async {
                    self.policeImportLog = "导入失败：\(error.localizedDescription)"
                }
            }
        }
    }

    func refreshPoliceStatus() {
        policeInstalled = PolicePackImporter.isInstalled()
        if policeInstalled, let info = PolicePackImporter.manifestInfo() {
            policeTracks = info.tracks
            policeCues = info.cues
        } else {
            policeTracks = 0
            policeCues = 0
        }
        refreshPoliceEngineStatus()
    }

    private func refreshPoliceEngineStatus() {
        policeStatus = core.policeStatusText
    }

    func importPolice(from url: URL) {
        guard !importBusy else { return }
        importBusy = true
        importFraction = 0
        importMessage = "准备导入…"
        importError = nil

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                try PolicePackImporter().importPack(from: url) { status in
                    DispatchQueue.main.async {
                        self.importFraction = status.fraction
                        self.importMessage = status.message
                    }
                }
                DispatchQueue.main.async {
                    self.importBusy = false
                    self.refreshPoliceStatus()
                    var updated = self.settings
                    updated.enablePolice = true
                    self.settings = updated
                    self.importMessage = "导入完成，正在加载…"
                    if self.started { self.reloadPacks() }
                }
            } catch {
                DispatchQueue.main.async {
                    self.importBusy = false
                    self.importMessage = ""
                    self.importError = error.localizedDescription
                }
            }
        }
    }

    func removePolicePack() {
        do {
            try PolicePackImporter.remove()
        } catch {
            importError = error.localizedDescription
            return
        }
        refreshPoliceStatus()
        var updated = settings
        updated.enablePolice = false
        settings = updated
        if started { reloadPacks() }
    }

    // MARK: - 工具

    private static func stationText(_ info: TrackInfo?) -> String {
        guard let info else { return "" }
        if !info.stationZh.isEmpty && !info.stationEn.isEmpty {
            return "\(info.stationZh) · \(info.stationEn)"
        }
        if !info.stationZh.isEmpty { return info.stationZh }
        if !info.stationEn.isEmpty { return info.stationEn }
        return info.title
    }

    /// 开始串流（手动地址：Tailscale 子网路由 / 手动填 IP 时使用）
    func startStreaming(address: String, ps5: Bool, registKey: String,
                        onEvent: @escaping (String) -> Void) {
        guard engineReady else { streamingLog = "引擎载入中，请稍候…"; return }
        stopCaptureForStreaming()
        applyStreamProfile()
        savedHostAddress = address
        UserDefaults.standard.set(address, forKey: "gs.hostAddr")
        lastStreamHost = DiscoveredHost(id: address, name: address, address: address,
                                        isPS5: ps5, state: 1, appName: "")
        lastKnownStreamFrames = ChiakiStreamingClient.audioStats().frames
        streamConnectAt = ProcessInfo.processInfo.systemUptime
        streamingLog = "连接 \(address)…"
        _ = ChiakiStreamingClient.connect(host: address,
                                          registKey: registKey,
                                          morning: savedMorning,
                                          psnAccountId: "",
                                          ps5: ps5,
                                          engine: core.sessionHandle,
                                          onEvent: { [weak self] message in
                                              self?.handleStreamingEvent(message)
                                              onEvent(message)
                                          })
    }

    /// 开始串流：停麦克风，音频改由 PS5 串流提供
    func startStreaming(host: DiscoveredHost, registKey: String, onEvent: @escaping (String) -> Void) {
        savedHostAddress = host.address
        UserDefaults.standard.set(host.address, forKey: "gs.hostAddr")
        startStreaming(address: host.address, ps5: host.isPS5,
                       registKey: registKey, onEvent: onEvent)
    }
    /// 停止串流：断开会话并恢复麦克风
    func stopStreaming() {
        keeper.stop()
        streamRetries = 0
        streamConnected = false
        streamStallChecks = 0
        ChiakiStreamingClient.disconnect()
        resumeCaptureAfterStreaming()
    }

    /// 串流看门狗：5 秒收不到音频帧就断开并恢复麦克风
    private func startStreamWatchdog() {
        streamWatchdog?.invalidate()
        streamWatchdog = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self, self.streamingActive else { return }
            // 兜底：串流中定时器被停（如音频中断）→ 自动恢复，不需重连
            if self.stepTimer == nil, self.isRunning {
                self.startTimers()
                if self.phase == .lost || self.phase == .error { self.phase = .searching }
                self.streamingLog = "检测到识别定时器停止，已自动重启"
            }
            let stats = ChiakiStreamingClient.audioStats()

            // 没收到"已连接"事件，但音频帧在涨 → 视为串流正常
            if !self.streamConnected, stats.frames > self.lastKnownStreamFrames {
                self.streamConnected = true
                self.streamingLog = "串流已就绪（检测到音频帧）"
                self.lastKnownStreamFrames = stats.frames
                self.lastStreamFrames = stats.frames
                self.streamStallChecks = 0
                return
            }
            // 30 秒一帧都没收到 → 假连接，自动断开回退麦克风
            if !self.streamConnected {
                if self.streamConnectAt > 0,
                   ProcessInfo.processInfo.systemUptime - self.streamConnectAt > 30 {
                    self.autoReconnectStream("connect timeout 30s")
                }
                return
            }
            if stats.frames == self.lastStreamFrames {
                // 静音时主机仍会持续发帧；连续两次（约 10 秒）完全没有新帧才判为卡死
                self.streamStallChecks += 1
                if self.streamStallChecks >= 2 {
                    self.autoReconnectStream("串流 10 秒无音频帧")
                }
            } else {
                self.streamStallChecks = 0
                self.lastStreamFrames = stats.frames
            }
        }
    }

    /// 切换引擎档位（1=省电，4=全开），需要重建会话
    func setEngineMode(_ mode: Int) {
        let clamped = (mode == 2) ? 2 : 1
        guard settings.engineMode != clamped else { return }
        settings.engineMode = clamped
        SettingsStore.save(settings)
        guard started, !streamingActive else { return }
        rebuildEngine()
    }

    /// 安全重建：先停定时器，避免 step 与 destroy 并发
    /// 语音播报开关变化：麦克风模式下需要按新类别重启采集（playAndRecord 才能出声）
    /// 音色列表刷新计数（设置页监听它重建列表）
    @Published var speechVoiceEpoch = 0

    /// 主界面顶部信息是否可见（5 秒无操作自动隐藏，点屏幕切换显示/隐藏）
    @Published var chromeVisible = true
    private var chromeTimer: Timer?
    private var chromeScheduled = false

    /// onAppear 用：只在首次调度，视图重建不重置计时
    func revealChromeIfNeeded() {
        guard !chromeScheduled else { return }
        revealChrome()
    }

    func revealChrome() {
        chromeTimer?.invalidate()
        chromeScheduled = true
        chromeVisible = true
        chromeTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { [weak self] _ in
            self?.chromeVisible = false
        }
    }

    /// 点屏幕切换顶栏：可见则立即隐藏并停掉计时器，隐藏则重新显示
    func toggleChrome() {
        if chromeVisible {
            chromeTimer?.invalidate()
            chromeVisible = false
        } else {
            revealChrome()
        }
    }

    func refreshSpeechVoices() { speechVoiceEpoch += 1 }

    func applySpeechSetting() {
        applySettings()
        guard started, !streamingActive, phase.isRunning else { return }
        rebuildEngine()
    }

    private func rebuildEngine() {
        stopTimers()
        capture.onFrames = nil
        capture.stop()
        core.reset()
        core.closeAll()
        effectiveMode = settings.engineMode
        engineNote = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.bootstrap()
        }
    }

    /// 串流专用参数（对齐 Veyra 的数字音频配置）：不放大、静音阈值 -65、9 票 / 1.55
    private func applyStreamProfile() {
        var cfg = EngineConfig()
        cfg.silenceDb = -65
        cfg.minVotes = 9
        cfg.margin = 1.55
        cfg.micGain = 1.0          // 串流是满幅信号，不能再放大
        cfg.sensitivity = settings.engineSensitivity
        cfg.micPolicy = 0
        core.configure(cfg)
        NSLog("[gs] stream profile applied (gain=1.0 silence=-65 votes=9 margin=1.55)")
    }

    private func stopCaptureForStreaming() {
        capture.onFrames = nil
        capture.stop()
        // 串流期间不要录音会话，避免系统麦克风黄点；朗读仍可用 playback
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        streamingActive = true
        lastStreamFrames = 0
        startStreamWatchdog()
    }

    private func resumeCaptureAfterStreaming() {
        applySettings()   // 恢复麦克风参数（含用户自定义增益）
        streamWatchdog?.invalidate()
        streamWatchdog = nil
        streamingActive = false
        guard started else { return }
        // 给系统一点时间释放串流占用的音频栈，再恢复麦克风
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            self.bootstrap()
            // 仍失败则再试一次（部分设备需要两次激活）
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, self.phase == .error, self.statusText.contains("音频") else { return }
                self.bootstrap()
            }
        }
    }

    /// 扫描局域网上的 PS5/PS4（P4 串流第一步）
    func scanHosts() {
        guard !discovering else { return }
        discovering = true
        // 兜底：8 秒后无论发现线程是否返回都解除"扫描中"
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.discovering else { return }
            self.discovering = false
            self.streamingLog = "扫描超时：iOS 需要对「本地网络」授权，且广播可能被系统限制；请直接填主机 IP 连接"
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let hosts = ChiakiStreamingClient.discover(timeoutMs: 3_000)
            DispatchQueue.main.async {
                self.discoveredHosts = hosts
                self.discovering = false
                if hosts.isEmpty {
                    self.streamingLog = "未发现主机：可手动填 IP（如 192.168.50.231）后点连接"
                }
            }
        }
    }

    /// 当前主区是否是音乐库（决定是否显示歌词进度条）
    var isMusicTrack: Bool {
        guard currentLib >= 0, currentLib < core.loadedPackIds.count else { return false }
        return core.loadedPackIds[currentLib] == "music"
    }

    /// 当前主区字幕（UI 用）
    var activeCue: Cue? {
        guard activeIndex >= 0, activeIndex < cues.count else { return nil }
        let cue = cues[activeIndex]
        return mainPos < cue.end + 0.5 ? cue : nil
    }

    /// 屏幕上实际要显示的那一句：锁定状态下即使还没到第一句，也显示最近一句，避免常驻“监听中”
    var displayCue: Cue? {
        if let cue = activeCue { return cue }
        if let npc = npcCue { return npc }
        return nil
    }

    /// 主区是否已经在显示 NPC（此时不再单独渲染 NPC 那一行，避免重复）
    var mainIsNpc: Bool {
        activeCue == nil && npcCue != nil
    }

    var displaySource: String? {
        guard let src = displayCue?.src, !src.isEmpty else { return nil }
        return src
    }

    /// 宽松取句：只判断"已开始"，不要求还在句内（NPC 短句经常刚好越过句末）
    /// 把库里英文说话人前缀本地化；认不出的英文前缀直接隐藏
    static func localizedSpeaker(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let lower = text.lowercased()
        if lower.contains("heli") || lower.contains("air unit") || lower.contains("chopper") || lower.contains("aviation") {
            return "空中"
        }
        if lower.contains("central") || lower.contains("dispatch") || lower.contains("control") || lower.contains("operator") {
            return "调度"
        }
        if lower.contains("supervisor") || lower.contains("chief") { return "主管" }
        if lower.contains("unit") || lower.contains("officer") || lower.contains("patrol") || lower.contains("deputy") || lower.contains("trooper") {
            return "警员"
        }
        if text.unicodeScalars.contains(where: { $0.value >= 0x4E00 && $0.value <= 0x9FFF }) { return text }
        return ""
    }

    static func nearestCue(_ cues: [Cue], pos: Double) -> Cue? {
        let idx = activeCueIndex(cues, pos: pos)
        guard idx >= 0 else { return cues.first }
        return cues[idx]
    }

    static func cueAt(_ cues: [Cue], pos: Double) -> Cue? {        let idx = activeCueIndex(cues, pos: pos)
        guard idx >= 0 else { return nil }
        let cue = cues[idx]
        return pos < cue.end ? cue : nil
    }

    static func activeCueIndex(_ cues: [Cue], pos: Double) -> Int {        guard !cues.isEmpty else { return -1 }
        var low = 0
        var high = cues.count - 1
        var candidate = -1
        while low <= high {
            let mid = (low + high) / 2
            if cues[mid].start <= pos {
                candidate = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return candidate
    }
}
