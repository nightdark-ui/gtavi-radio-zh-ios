import Foundation

/// P4：PS5 音频-only 串流的接入点。
///
/// 设计：识别引擎只认「交错 Float32 音频块」这一种输入，
/// 所以麦克风与串流是两条并列的音频源，切换时不改动引擎侧代码。
enum StreamingPhase: String {
    case unavailable = "未接入"
    case idle = "待连接"
    case discovering = "搜索主机"
    case authenticating = "登录 PSN"
    case connecting = "建立会话"
    case streaming = "串流中"
    case failed = "失败"
}

/// 局域网发现的 PS5/PS4
struct DiscoveredHost: Identifiable, Equatable {
    let id: String
    let name: String
    let address: String
    let isPS5: Bool
    let state: Int32
    let appName: String

    var stateText: String {
        switch state {
        case 1: return "已就绪"
        case 2: return "待机"
        default: return "未知"
        }
    }
}

protocol StreamingAudioSource: AnyObject {
    /// 串流音频回调：交错 Float32（立体声 → 内部下混为单声道交给引擎）
    var onFrames: ((UnsafePointer<Float>, Int) -> Void)? { get set }
    var phase: StreamingPhase { get }
    func start()
    func stop()
}

// MARK: - 主机发现

private var gsEventSink: ((String) -> Void)?
private var gsRegSink: ((Bool, String, String, String) -> Void)?

private func gsRegistTrampoline(_ ok: Int32, _ key: UnsafePointer<CChar>?, _ morning: UnsafePointer<CChar>?, _ nick: UnsafePointer<CChar>?, _ user: UnsafeMutableRawPointer?) {
    let k = key.map { String(cString: $0) } ?? ""
    let m = morning.map { String(cString: $0) } ?? ""
    let n = nick.map { String(cString: $0) } ?? ""
    let sink = gsRegSink
    DispatchQueue.main.async { sink?(ok == 1, k, m, n) }
}

private func gsEventTrampoline(_ type: Int32, _ text: UnsafePointer<CChar>?, _ user: UnsafeMutableRawPointer?) {
    let message = text.map { String(cString: $0) } ?? "事件 \(type)"
    let sink = gsEventSink
    DispatchQueue.main.async { sink?(message) }
}

private let hostLock = NSLock()
private var hostSink: [DiscoveredHost] = []

private func gsHostTrampoline(_ host: UnsafePointer<gs_discovered_host>?, _ user: UnsafeMutableRawPointer?) {
    guard let host = host?.pointee else { return }
    func text(_ ptr: UnsafePointer<CChar>?) -> String {
        guard let ptr else { return "" }
        return String(cString: ptr)
    }
    let item = DiscoveredHost(id: text(host.host_id),
                              name: text(host.host_name),
                              address: text(host.host_addr),
                              isPS5: host.is_ps5 != 0,
                              state: host.state,
                              appName: text(host.app_name))
    hostLock.lock()
    if !hostSink.contains(where: { $0.id == item.id }) {
        hostSink.append(item)
    }
    hostLock.unlock()
}

/// 占位实现：真正接入流之前，UI 显示链接状态与可发现主机。
final class ChiakiStreamingClient: StreamingAudioSource {
    var onFrames: ((UnsafePointer<Float>, Int) -> Void)?
    private(set) var phase: StreamingPhase = .unavailable

    /// chiaki 库是否已经链进 App（真机为 true）
    static var isLinked: Bool { gs_chiaki_linked() == 1 }

    /// 局域网搜索主机（阻塞调用，需在后台队列执行）
    static func discover(timeoutMs: Int32 = 3_000) -> [DiscoveredHost] {
        guard isLinked else { return [] }
        hostLock.lock()
        hostSink.removeAll()
        hostLock.unlock()
        _ = gs_chiaki_discover(timeoutMs, gsHostTrampoline, nil)
        hostLock.lock()
        let result = hostSink
        hostLock.unlock()
        return result
    }

    // MARK: - 会话


    /// 建立会话（registKey 为十六进制字符串，可从 PC 版 chiaki 配置读取）
    @discardableResult
    static func connect(host: String, registKey: String, morning: String, psnAccountId: String, ps5: Bool,
                        engine: OpaquePointer?,
                        onEvent: @escaping (String) -> Void) -> Int32 {
        guard isLinked else { return -1 }
        gs_chiaki_set_engine(engine.map { UnsafeMutableRawPointer($0) })
        gsEventSink = onEvent
        return host.withCString { h in
            registKey.withCString { k in
                morning.withCString { m in
                    psnAccountId.withCString { a in
                        gs_chiaki_connect(h, k, m, a, ps5 ? 1 : 0, gsEventTrampoline, nil)
                    }
                }
            }
        }
    }

    /// 本地注册主机：PSN 在线 ID + 主机屏幕 PIN → 返回 regist_key
    static func register(host: String, psnOnlineId: String, pin: String, ps5: Bool,
                         completion: @escaping (Bool, String, String, String) -> Void) -> Int32 {
        guard isLinked else { return -1 }
        gsRegSink = completion
        return host.withCString { h in
            psnOnlineId.withCString { id in
                pin.withCString { p in
                    gs_chiaki_register(h, id, p, ps5 ? 1 : 0, gsRegistTrampoline, nil)
                }
            }
        }
    }

    static func setPin(_ pin: String) -> Int32 {
        guard isLinked else { return -1 }
        return pin.withCString { gs_chiaki_set_pin($0) }
    }

    static func disconnect() {
        // 后台执行：chiaki 需要 join 线程，放在主线程会卡 UI 甚至超时被杀
        DispatchQueue.global(qos: .userInitiated).async {
            gs_chiaki_disconnect()
        }
    }

    /// 音频通道统计（确认 Takion 音频是否到达）
    static func audioStats() -> (frames: Int32, channels: Int32, rate: Int32, bits: Int32, lastBytes: Int32) {
        var f: Int32 = 0, c: Int32 = 0, r: Int32 = 0, b: Int32 = 0, l: Int32 = 0
        gs_chiaki_audio_stats(&f, &c, &r, &b, &l)
        return (f, c, r, b, l)
    }

    static func decodedStats() -> (decoded: Int32, samples: Int32) {
        var d: Int32 = 0, s: Int32 = 0
        gs_chiaki_decoded_stats(&d, &s)
        return (d, s)
    }

    func start() { phase = .unavailable }
    func stop() { phase = .unavailable }
}
