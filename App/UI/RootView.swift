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
            // 全屏兜底只在 GiantSubtitleView 未命中的死区生效：
            // 内容区点击切换显隐、顶栏点击仅唤回，均由 GiantSubtitleView 自身处理（见其 body 注释）
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { model.revealChromeIfNeeded() })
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
