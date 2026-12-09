import Foundation

struct StepResult {
    var state: Int = 0
    var libIndex: Int = 0
    var trackN: Int = 0
    var pos: Double = 0
    var confidence: Double = 0
    var votes: Int = 0
    var levelDb: Double = -100
    var matchMs: Double = 0
    var revision: Int = 0
    var activeDomain: Int = 0
    var stage: Int = 0
    var effChannels: Int = 1
    var physChannels: Int = 1
    var stepEmaMs: Double = 0
    var throttle: Int = 0
    var workers: Int = 1
    var coherence: Double = 0
    var voiceSnrDb: Double = 0
    var ctxActive: Bool = false
    var ctxSlot: Int = 0
    // 背景域（前景 NPC/警用抢占时，背景电台仍在跟踪）
    var bgState: Int = 0
    var bgLibIndex: Int = 0
    var bgTrackN: Int = 0
    var bgPos: Double = 0

    init() {}

    init(_ s: GS_StepSnapshot) {
        state = Int(s.state)
        libIndex = Int(s.lib_index)
        trackN = Int(s.track_n)
        pos = s.pos_sec
        confidence = s.confidence
        votes = Int(s.votes)
        levelDb = s.level_db
        matchMs = s.match_ms
        revision = Int(s.revision)
        activeDomain = Int(s.active_domain)
        stage = Int(s.match_stage)
        effChannels = Int(s.effective_channels)
        physChannels = Int(s.physical_channels)
        stepEmaMs = s.step_ema_ms
        throttle = Int(s.throttle_level)
        workers = Int(s.worker_threads)
        coherence = s.coherence
        voiceSnrDb = s.voice_snr_db
        ctxActive = s.ctx_active >= 0.5
        ctxSlot = Int(s.ctx_slot)
        bgState = Int(s.bg_state)
        bgLibIndex = Int(s.bg_lib_index)
        bgTrackN = Int(s.bg_track_n)
        bgPos = s.bg_pos_sec
    }
}

struct EngineConfig {
    var silenceDb: Double = -70
    var minVotes: Int32 = 9
    var margin: Double = 1.55
    var micGain: Double = 2.5
    var sensitivity: Int32 = 2
    var micPolicy: Int32 = 0
}

/// 纯 C++ 内核的 Swift 封装。
/// lib_index 空间 = 常规库（radio/music/npc）顺序 + 末尾的 police，
/// 与 Android 端 pack 列表顺序一致，字幕查询才能对上号。
final class EngineCore {
    private let engineLock = NSRecursiveLock()
    private var session: OpaquePointer?
    private var sessionB: OpaquePointer?
    /// 单库会话（4 会话模式）
    private var perPack: [String: OpaquePointer] = [:]

    enum EngineMode: Int {
        case single = 1   // 一个会话装所有库（省电）
        case quad = 4     // 一库一会话（PC 同款）
    }
    var mode: EngineMode = .quad
    /// 最近一次会话构建的说明（回退/降级时给 UI 提示）
    private(set) var lastSessionNote = ""
    private(set) var lastBuildErrors: [String] = []
    var multiEngine: Bool { mode != .single }

    /// 供串流音频直接推入（P4）
    var sessionHandle: OpaquePointer? { session }
    private var indices: [OpaquePointer] = []
    private var stores: [SQLiteStore?] = []
    private var roles: [Int32] = []
    private var conversations: [URL?] = []
    private var packIds: [String] = []
    private var config = EngineConfig()

    private var policeSpec: PackSpec?
    private var policeDurations: [Double] = []
    private var policeEnabled = false
    private(set) var policeLibIndex: Int = -1
    private(set) var policeAttachError: String?

    private(set) var sampleRate: Double = 0
    private(set) var channels: Int32 = 1

    var hasPolice: Bool { policeSpec != nil }

    /// 给 UI 看的一句话状态
    var policeStatusText: String {
        guard policeSpec != nil else { return "未安装（未导入 police_pack.zip）" }
        if let error = policeAttachError, !error.isEmpty {
            return "已导入但挂载失败：\(error)"
        }
        let tracks = max(0, policeDurations.count - 1)
        return "已挂载 · \(tracks) 轨"
    }

    // MARK: - 资源包

    @discardableResult
    func openPacks(_ specs: [PackSpec]) -> [String] {
        closeAll()
        for spec in specs where spec.role != 2 {
            openRegular(spec)
        }
        if let police = specs.first(where: { $0.role == 2 }) {
            openPolice(police)
        }
        return packIds
    }

    private func openRegular(_ spec: PackSpec) {
        var err = [CChar](repeating: 0, count: 512)
        let path = spec.dir.appendingPathComponent("fp_index.bin").path
        guard let idx = path.withCString({ gs_index_open($0, &err, err.count) }) else {
            NSLog("[gs] open index failed (%@): %@", spec.id, String(cString: err))
            return
        }
        let (store, cacheURL) = openStore(pack: spec)
        if let durations = store?.loadAllTrackDurations(cacheURL: cacheURL) {
            _ = durations.withUnsafeBufferPointer { buf in
                gs_index_set_durations(idx, buf.baseAddress, buf.count)
            }
        } else {
            NSLog("[gs] no durations for %@", spec.id)
        }
        indices.append(idx)
        stores.append(store)
        roles.append(spec.role)
        conversations.append(spec.conversations)
        packIds.append(spec.id)
        NSLog("[gs] pack loaded: %@ tracks=%u", spec.id, gs_index_track_count(idx))
    }

    private func openPolice(_ spec: PackSpec) {
        let (store, cacheURL) = openStore(pack: spec)
        policeDurations = store?.loadAllTrackDurations(cacheURL: cacheURL) ?? []
        stores.append(store)
        policeSpec = spec
        policeLibIndex = stores.count - 1
        packIds.append(spec.id)
        NSLog("[gs] police pack ready: lib=%d durations=%d", policeLibIndex, policeDurations.count)
    }

    /// bundle 内的 sqlite 直接只读打开；遇到 WAL / 只读限制就复制一份到 Application Support 再开。
    private func openStore(pack: PackSpec) -> (SQLiteStore?, URL?) {
        let fm = FileManager.default
        let dir = pack.dir
        let source = dir.appendingPathComponent("subtitles.sqlite")
        let writable = fm.isWritableFile(atPath: dir.path)

        if let store = SQLiteStore(path: source.path), store.isUsable() {
            return (store, writable ? dir.appendingPathComponent("durations.cache.bin") : nil)
        }

        guard let support = try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                       appropriateFor: nil, create: true) else {
            return (SQLiteStore(path: source.path), nil)
        }
        let targetDir = support.appendingPathComponent("packs/\(pack.id)", isDirectory: true)
        let target = targetDir.appendingPathComponent("subtitles.sqlite")
        do {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: target.path) {
                try fm.copyItem(at: source, to: target)
            }
        } catch {
            NSLog("[gs] copy sqlite failed (%@): %@", pack.id, error.localizedDescription)
            return (SQLiteStore(path: source.path), nil)
        }
        return (SQLiteStore(path: target.path),
                targetDir.appendingPathComponent("durations.cache.bin"))
    }

    func store(at libIndex: Int) -> SQLiteStore? {
        guard libIndex >= 0, libIndex < stores.count else { return nil }
        return stores[libIndex]
    }

    var loadedPackIds: [String] { packIds }

    // MARK: - 会话

    @discardableResult
    func makeSession(rate: Double, channels: Int32) -> Bool {
        engineLock.lock()
        defer { engineLock.unlock() }
        destroySession()
        lastSessionNote = ""
        guard !indices.isEmpty else { return false }

        sampleRate = rate
        self.channels = channels

        if mode == .single {
            var all: [(OpaquePointer, Int32)] = []
            for (i, idx) in indices.enumerated() { all.append((idx, roles[i])) }
            guard let s = buildSession(indexes: all, rate: rate, channels: channels,
                                       withNpc: true, withPolice: true) else { return false }
            session = s
            apply(config)
            NSLog("[gs] session mode=single libs=%d", all.count)
            return true
        }

        // 4 会话：一个库一个会话（某一路失败只跳过该路，绝不拖垮整体）
        var built: [String: OpaquePointer] = [:]
        for (i, idx) in indices.enumerated() {
            let id = i < packIds.count ? packIds[i] : "lib\(i)"
            let isNpc = roles[i] == 1
            let isPolice = roles[i] == 2
            guard let s = buildSession(indexes: [(idx, roles[i])], rate: rate, channels: channels,
                                       withNpc: isNpc, withPolice: isPolice) else {
                NSLog("[gs] session build failed for %@, skipped", id)
                lastSessionNote = lastSessionNote.isEmpty ? "部分引擎未启动：\(id)" : lastSessionNote + "、" + id
                continue
            }
            built[id] = s
        }

        // 警用包没有 mmap 索引：挂到本地人会话（零索引会话会崩溃，不建）
        if policeSpec != nil {
            if let npcSession = built["npc"] {
                NSLog("[gs] attaching police to npc session")
                attachPoliceIfNeeded(to: npcSession)
            } else if let anySession = built["radio"] ?? built["music"] {
                NSLog("[gs] no npc session, attaching police to background session")
                attachPoliceIfNeeded(to: anySession)
            }
        }

        guard !built.isEmpty else {
            mode = .single
            lastSessionNote = "四会话初始化失败，已自动回退为单会话"
            NSLog("[gs] quad mode produced no session, falling back to single")
            var all: [(OpaquePointer, Int32)] = []
            for (i, idx) in indices.enumerated() { all.append((idx, roles[i])) }
            guard let s = buildSession(indexes: all, rate: rate, channels: channels,
                                       withNpc: true, withPolice: true) else { return false }
            session = s
            apply(config)
            return true
        }

        perPack = built
        session = built["radio"] ?? built["music"] ?? built.values.first
        apply(config)
        NSLog("[gs] session mode=quad libs=%@", built.keys.sorted().joined(separator: ","))
        return true
    }

    private func buildSession(indexes: [(OpaquePointer, Int32)], rate: Double, channels: Int32,
                              withNpc: Bool, withPolice: Bool) -> OpaquePointer? {
        // 警用会话可以没有索引（只挂 police）
        if indexes.isEmpty && !withPolice { return nil }
        guard let s = gs_session_new() else {
            lastBuildErrors.append("gs_session_new 返回 NULL（内存不足）")
            return nil
        }
        for (idx, role) in indexes {
            gs_session_add_index(s, idx, role)
        }
        var err = [CChar](repeating: 0, count: 512)
        guard gs_session_prepare(s, Int32(rate.rounded()), channels, &err, err.count) != 0 else {
            let message = String(cString: err)
            NSLog("[gs] session prepare failed: %@", message)
            lastBuildErrors.append("prepare(rate=\(Int(rate)) ch=\(channels)): \(message.isEmpty ? "无错误信息" : message)")
            gs_session_destroy(s)
            return nil
        }
        if withNpc {
            for (i, url) in conversations.enumerated() where i < roles.count && roles[i] == 1 {
                guard let url else { continue }
                var convErr = [CChar](repeating: 0, count: 512)
                let ok = url.path.withCString {
                    gs_session_attach_npc_conversations(s, $0, &convErr, convErr.count)
                }
                NSLog("[gs] attach GSCNV1 %@ -> %d %@", url.lastPathComponent, ok, String(cString: convErr))
            }
        }
        if withPolice {
            attachPoliceIfNeeded(to: s)
        }
        return s
    }

    private func attachPoliceIfNeeded(to s: OpaquePointer) {
        policeAttachError = nil
        guard let police = policeSpec, policeLibIndex >= 0 else { return }
        let fpPath = police.dir.appendingPathComponent("fp_index.bin").path
        let packDir = police.dir.path
        var perr = [CChar](repeating: 0, count: 512)
        let ok: Int32 = fpPath.withCString { fp in
            packDir.withCString { pd in
                policeDurations.withUnsafeBufferPointer { buf in
                    gs_session_attach_police(s, fp, pd, buf.baseAddress, buf.count,
                                             Int32(policeLibIndex), &perr, perr.count)
                }
            }
        }
        let message = String(cString: perr)
        if ok == 0 {
            policeAttachError = message.isEmpty ? "attach_police 返回失败（无错误信息）" : message
        }
        NSLog("[gs] attach police -> %d %@", ok, message)
        gs_session_set_police_enabled(s, policeEnabled ? 1 : 0)
    }

    func setPoliceEnabled(_ enabled: Bool) {
        policeEnabled = enabled
        engineLock.lock()
        defer { engineLock.unlock() }
        for s in ([session, sessionB].compactMap({ $0 }) + Array(perPack.values)) {
            gs_session_set_police_enabled(s, enabled ? 1 : 0)
        }
    }

    func configure(_ cfg: EngineConfig) {
        config = cfg
        guard let s = session else { return }
        gs_session_configure(s, cfg.silenceDb, cfg.minVotes, cfg.margin, cfg.micGain)
        gs_session_configure_advanced(s, cfg.sensitivity, cfg.micPolicy)
    }

    private func apply(_ cfg: EngineConfig) {
        for s in ([session, sessionB].compactMap({ $0 }) + Array(perPack.values)) {
            gs_session_configure(s, cfg.silenceDb, cfg.minVotes, cfg.margin, cfg.micGain)
            gs_session_configure_advanced(s, cfg.sensitivity, cfg.micPolicy)
        }
    }

    func reset() {
        for s in ([session, sessionB].compactMap({ $0 }) + Array(perPack.values)) {
            gs_session_reset(s)
        }
    }

    private func destroySession() {
        engineLock.lock()
        defer { engineLock.unlock() }
        if let s = session { gs_session_destroy(s) }
        if let b = sessionB { gs_session_destroy(b) }
        for (_, s) in perPack { gs_session_destroy(s) }
        session = nil
        sessionB = nil
        perPack.removeAll()
    }

    // MARK: - 实时音频（音频线程调用）

    func push(_ pcm: UnsafePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        engineLock.lock()
        defer { engineLock.unlock() }
        if let s = session { gs_session_push_interleaved_float(s, pcm, frames) }
        if let b = sessionB { gs_session_push_interleaved_float(b, pcm, frames) }
        for (_, s) in perPack { gs_session_push_interleaved_float(s, pcm, frames) }
    }

    // MARK: - 工作线程

    func step() -> StepResult? {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard let s = session else { return nil }
        var snap = GS_StepSnapshot()
        gs_session_step(s, ProcessInfo.processInfo.systemUptime, &snap)
        return StepResult(snap)
    }

    /// B 会话（本地人/警用）的单步结果
    func stepSecondary() -> StepResult? {
        guard let b = sessionB else { return nil }
        var snap = GS_StepSnapshot()
        gs_session_step(b, ProcessInfo.processInfo.systemUptime, &snap)
        return StepResult(snap)
    }

    private func stepOne(_ s: OpaquePointer) -> StepResult {
        var snap = GS_StepSnapshot()
        gs_session_step(s, ProcessInfo.processInfo.systemUptime, &snap)
        return StepResult(snap)
    }

    /// 4 会话模式：分别步进电台/音乐、本地人、警用
    func stepQuad() -> (primary: StepResult?, npc: StepResult?, police: StepResult?) {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard !perPack.isEmpty else { return (step(), nil, nil) }
        let radio = perPack["radio"].map { stepOne($0) }
        let music = perPack["music"].map { stepOne($0) }
        let npc = perPack["npc"].map { stepOne($0) }
        let police = perPack["police"].map { stepOne($0) }

        func active(_ r: StepResult?) -> StepResult? {
            guard let r, r.state == 2, r.trackN > 0 else { return nil }
            return r
        }
        // 主字幕优先级：音乐 > 电台
        let primary = active(music) ?? active(radio)
        return (primary, active(npc), active(police))
    }

    func debugReport() -> String {
        guard let s = session else { return "" }
        var buf = [CChar](repeating: 0, count: 8192)
        let n = gs_session_drain_debug_report(s, &buf, buf.count)
        guard n > 0 else { return "" }
        return String(cString: buf)
    }

    // MARK: - 清理

    func closeAll() {
        destroySession()
        for idx in indices {
            gs_index_close(idx)
        }
        indices.removeAll()
        stores.removeAll()
        roles.removeAll()
        conversations.removeAll()
        packIds.removeAll()
        policeSpec = nil
        policeDurations.removeAll()
        policeLibIndex = -1
    }

    deinit {
        closeAll()
    }
}
