import SwiftUI

private enum SheetKind: String, Identifiable {
    case settings, debug
    var id: String { rawValue }
}

struct RootView: View {
    @ObservedObject var model: AppModel

    @State private var activeSheet: SheetKind?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                GiantSubtitleView(model: model, onOpenSettings: {
                    activeSheet = .settings
                }, size: geo.size)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            // 全屏点击兜底：顶栏自身的 tap 不覆盖整屏，这里保证点任意处都能唤回 chrome
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { model.revealChrome() })
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(item: $activeSheet, onDismiss: {
            // 面板打开期间 chrome 会淡出，关闭后唤回
            model.revealChrome()
        }) { kind in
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
}
