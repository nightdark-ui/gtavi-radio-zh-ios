import SwiftUI

private enum SheetKind: String, Identifiable {
    case settings, debug
    var id: String { rawValue }
}

struct RootView: View {
    @ObservedObject var model: AppModel

    @State private var hudVisible = true
    @State private var hudTick = 0
    @State private var activeSheet: SheetKind?
    @State private var statusOpacity: Double = 1

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if model.cues.isEmpty {
                    statusLayer(size: geo.size)
                } else {
                    SubtitleLayer(model: model, size: geo.size, onTouch: touch)
                }
                hud
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { touch() })
        }
        .ignoresSafeArea()
        .background(Color.black)
        .task(id: hudTick) {
            hudVisible = true
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.7)) { hudVisible = false }
        }
        .task(id: statusKey) {
            statusOpacity = 1
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 1.0)) { statusOpacity = 0 }
        }
        .sheet(item: $activeSheet) { kind in
            switch kind {
            case .settings:
                SettingsView(model: model) {
                    activeSheet = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        activeSheet = .debug
                    }
                }
            case .debug:
                DebugView(model: model)
            }
        }
        .onAppear { model.start() }
    }

    // MARK: - 居中状态（3.5 秒后渐隐到纯黑，OLED 防烧屏）

    private func statusLayer(size: CGSize) -> some View {
        VStack(spacing: 16) {
            Text(model.statusText.isEmpty ? model.phase.label : model.statusText)
                .font(.system(size: min(max(size.width * 0.030, 20), 44), weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .multilineTextAlignment(.center)
                .lineLimit(3)

            if model.phase == .loading {
                ProgressView().tint(.white)
            }

            if model.phase == .error {
                Text("若提示资源包缺失：把 Resources/packs/{radio,music,npc} 打进 App 后重新构建")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.4))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(48)
        .opacity(statusOpacity)
    }

    private var statusKey: String {
        "\(model.phase)-\(model.statusText)-\(model.micDenied)"
    }

    // MARK: - HUD（3.5 秒无操作自动隐藏）

    private var hud: some View {
        VStack {
            HStack(spacing: 12) {
                statusPill
                Spacer(minLength: 24)
                Button {
                    activeSheet = .settings
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 46, height: 46)
                        .background(Circle().fill(Color.white.opacity(0.10)))
                }
            }
            Spacer()
        }
        .padding(.horizontal, 28)
        .padding(.top, 18)
        .opacity(hudVisible ? 1 : 0)
        .allowsHitTesting(hudVisible)
    }

    private var statusPill: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(model.phase.dotColor)
                .frame(width: 9, height: 9)

            Text(model.station.isEmpty ? model.phase.label : model.station)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)

            levelMeter

            Text("\(Int(model.matchMs))ms")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }

    private var levelMeter: some View {
        let norm = max(0, min(1, (model.levelDb + 75) / 60))
        return ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.15)).frame(width: 46, height: 4)
            Capsule().fill(model.levelDb > -62 ? Color.green : Color.orange)
                .frame(width: 46 * norm, height: 4)
        }
    }

    private func touch() {
        hudTick += 1
    }
}
