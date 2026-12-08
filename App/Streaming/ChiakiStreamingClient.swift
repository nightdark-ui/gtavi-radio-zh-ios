import Foundation

/// P4：PS5 音频-only 串流的接入点。
///
/// 设计：识别引擎只认「交错 Float32 音频块」这一种输入，
/// 所以麦克风与串流是两条并列的音频源，切换时不改动引擎侧代码。
///
/// 当前状态：协议层（chiaki-ng lib）尚未链入，这里保留接口与状态机，
/// 便于后续逐步替换内置实现而不影响 App 其它部分。
enum StreamingPhase: String {
    case unavailable = "未接入"
    case idle = "待连接"
    case discovering = "搜索主机"
    case authenticating = "登录 PSN"
    case connecting = "建立会话"
    case streaming = "串流中"
    case failed = "失败"
}

protocol StreamingAudioSource: AnyObject {
    /// 串流音频回调：交错 Float32（立体声 → 内部下混为单声道交给引擎）
    var onFrames: ((UnsafePointer<Float>, Int) -> Void)? { get set }
    var phase: StreamingPhase { get }
    func start()
    func stop()
}

/// 占位实现：真正接入 chiaki-ng 之前，UI 显示「未接入」。
final class ChiakiStreamingClient: StreamingAudioSource {
    var onFrames: ((UnsafePointer<Float>, Int) -> Void)?
    private(set) var phase: StreamingPhase = .unavailable

    /// 依赖链是否已经编进 App（P4 阶段推进时会变成 true）
    static var isLinked: Bool { gs_chiaki_linked() == 1 }

    func start() { phase = .unavailable }
    func stop() { phase = .unavailable }
}
