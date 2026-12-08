import SwiftUI

struct SubtitleMetrics {
    let size: CGSize
    let settings: Settings

    /// iPad Pro 11 横屏（1210pt 宽）自动约 55pt；分屏/Stage Manager 变窄时自动缩小
    var autoBase: CGFloat { min(max(size.width * 0.046, 22), 84) }

    var base: CGFloat {
        let value = settings.fontSize > 0 ? CGFloat(settings.fontSize) : autoBase
        return min(max(value, 14), 120)
    }

    var sourceSize: CGFloat { base * 0.62 }
    var spacing: CGFloat { base * 0.5 }
    var horizontalMargin: CGFloat { size.width * 0.06 }
}

struct SubtitleLayer: View {
    @ObservedObject var model: AppModel
    let size: CGSize
    let onTouch: () -> Void

    @State private var userScrolling = false
    @State private var returnTask: Task<Void, Never>?

    private var metrics: SubtitleMetrics {
        SubtitleMetrics(size: size, settings: model.settings)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: metrics.spacing) {
                    ForEach(model.cues) { cue in
                        CueRow(cue: cue,
                               highlight: cue.id == model.activeIndex,
                               distance: abs(cue.id - model.activeIndex),
                               metrics: metrics,
                               settings: model.settings)
                            .id(cue.id)
                    }
                }
                .padding(.horizontal, metrics.horizontalMargin)
                .padding(.vertical, size.height * 0.40)
                .offset(y: CGFloat(model.settings.verticalOffset))
            }
            .onChange(of: model.activeIndex) { _, newValue in
                guard newValue >= 0, !userScrolling else { return }
                withAnimation(.easeInOut(duration: 0.32)) {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { _ in
                        userScrolling = true
                        returnTask?.cancel()
                        onTouch()
                    }
                    .onEnded { _ in
                        scheduleReturn(proxy)
                    }
            )
        }
    }

    /// 松手 1 秒后自动回到当前句
    private func scheduleReturn(_ proxy: ScrollViewProxy) {
        returnTask?.cancel()
        let active = model.activeIndex
        returnTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            userScrolling = false
            guard active >= 0 else { return }
            withAnimation(.easeInOut(duration: 0.42)) {
                proxy.scrollTo(active, anchor: .center)
            }
        }
    }
}

struct CueRow: View {
    let cue: Cue
    let highlight: Bool
    let distance: Int
    let metrics: SubtitleMetrics
    let settings: Settings

    private var mainSize: CGFloat { highlight ? metrics.base : metrics.base * 0.78 }

    private var rowOpacity: Double {
        switch distance {
        case 0: return 1.0
        case 1: return 0.42
        case 2: return 0.20
        default: return 0.12
        }
    }

    private var showZh: Bool { settings.language != .src && !cue.zh.isEmpty }
    private var showSource: Bool { settings.language != .zh && !cue.src.isEmpty }

    var body: some View {
        VStack(spacing: metrics.base * 0.16) {
            if showZh {
                Text(zhText)
                    .font(.system(size: mainSize, weight: highlight ? .semibold : .regular))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
                    .shadow(color: .black.opacity(0.9), radius: mainSize * 0.05, x: 0, y: 2)
            }
            if showSource {
                Text(cue.src)
                    .font(.system(size: highlight ? metrics.sourceSize : metrics.sourceSize * 0.82,
                                  weight: .regular))
                    .foregroundStyle(.white.opacity(0.60))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
        }
        .opacity(rowOpacity)
        .scaleEffect(highlight ? 1.0 : 0.94)
        .animation(.easeOut(duration: 0.22), value: highlight)
        .frame(maxWidth: .infinity)
    }

    private var zhText: String {
        let speaker = cue.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        return speaker.isEmpty ? cue.zh : "\(speaker)：\(cue.zh)"
    }
}
