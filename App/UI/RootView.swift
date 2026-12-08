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

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                GiantSubtitleView(model: model, size: geo.size)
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

    // MARK: - HUD（3.5 秒无操作自动隐藏）

    private var hud: some View {
        VStack {
            HStack(spacing: 12) {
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

    private func touch() {
        hudTick += 1
    }
}
