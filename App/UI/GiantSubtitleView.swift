import SwiftUI
import UIKit

/// E1「巨幕」布局：平板独立看字幕，主字幕铺满、其余信息贴边
///   顶部：电台 / 状态条
///   路人：54pt
///   上下句：38pt 渐隐
///   主字幕：132pt（超出自动缩）
///   警用：底部淡入列表，最多 3 条，保留 10s
struct GiantSubtitleView: View {
    @ObservedObject var model: AppModel
    @State private var showRadioPrefix = true
    /// 顶栏（intelBar 含分隔线）的实际高度，用于点击位置分流
    @State private var topBarHeight: CGFloat = 0
    /// 打开设置面板
    var onOpenSettings: (() -> Void)?
    let size: CGSize

    private var scale: CGFloat { min(max(CGFloat(model.settings.fontScale), 0.8), 1.4) }

    // 字号按屏幕宽度比例换算：iPad 11"（1210pt）保持 132 / 54 / 38 / 22，
    // iPhone 横屏（844pt）自动缩到约 91 / 38 / 26 / 15，竖屏再按比例缩。
    private var width: CGFloat { size.width }
    /// 有警用播报时：警用放大、其它缩小，避免互相遮挡
    private var policeActive: Bool { !model.policeLines.isEmpty }

    private var mainSize: CGFloat {
        let base = min(max(width * 0.108, 44), 132) * scale
        return policeActive ? base * 0.84 : base
    }
    private var npcSize: CGFloat {
        let base = min(max(width * 0.045, 20), 54) * scale
        return policeActive ? base * 0.88 : base
    }
    private var subSize: CGFloat {
        let base = min(max(width * 0.031, 14), 38) * scale
        return policeActive ? base * 0.88 : base
    }
    private var policeSize: CGFloat {
        policeActive
            ? min(max(width * 0.028, 17), 34) * scale
            : min(max(width * 0.021, 14), 26) * scale
    }
    private var barSize: CGFloat { min(max(width * 0.016, 13), 20) * scale }
    private var horizontalMargin: CGFloat { max(18, size.width * 0.023) }
    private let amber = Color(red: 0.886, green: 0.612, blue: 0.157)

    /// 手机与平板分开排版：手机上警情卡放下方右侧、更小
    private var isPhoneIdiom: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private var cardWidth: CGFloat { isPhoneIdiom ? 168 : 232 }
    private var cardKeySize: CGFloat { isPhoneIdiom ? 9.5 : 11 }
    private var cardValueSize: CGFloat { isPhoneIdiom ? 12 : 15 }
    private var cardMaxRows: Int { model.hudRows.count }
    /// 手机屏幕小，按重要性重排，避免把"位置/载具/支援"挤掉
    private var cardRowsSorted: [HUDRow] {
        guard isPhoneIdiom else { return model.hudRows }
        let priority = ["嫌疑人", "位置", "载具", "支援", "事件", "衣物", "状态", "外貌", "部署点", "搜索", "人数"]
        return model.hudRows.sorted { a, b in
            let ia = priority.firstIndex(of: a.key) ?? 99
            let ib = priority.firstIndex(of: b.key) ?? 99
            return ia < ib
        }
    }

    private var cardVisible: Bool { !model.hudRows.isEmpty && size.width >= 600 }
    private let npcPink = Color(red: 1.0, green: 0.72, blue: 0.84)
    private let radioYellow = Color(red: 1.0, green: 0.91, blue: 0.60)
    private let radioBlue = Color(red: 0.62, green: 0.84, blue: 1.0)
    /// 左上角音源指示：粉=串流，黄=麦克风
    private let streamPink = Color(red: 1.0, green: 0.42, blue: 0.66)
    private let micYellow = Color(red: 1.0, green: 0.82, blue: 0.30)

    var body: some View {
        VStack(spacing: 0) {
            intelBar
                // 量出顶栏实际高度，供点击分流判定（hudLine2 出现时高度会变化）
                .background(
                    GeometryReader { geo in
                        Color.clear.onAppear { topBarHeight = geo.size.height }
                            .onChange(of: geo.size.height) { _, h in topBarHeight = h }
                    }
                )
            Spacer(minLength: 6)

            subtitleBlock
                .offset(y: clampedOffset)
                .animation(.easeOut(duration: 0.16), value: model.settings.verticalOffset)

            Spacer(minLength: 14)
            if !policeMainMode {
                policeList
            }

            if model.settings.hudBarEnabled, !model.hudRows.isEmpty {
                hudMarquee
                    .padding(.top, 6)
            }
        }
        .onChange(of: model.radioTrack) { _, _ in
            showRadioPrefix = true
            Task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                await MainActor.run { showRadioPrefix = false }
            }
        }
        .padding(.horizontal, horizontalMargin)
        .padding(.bottom, 14)
        .overlay(alignment: .bottomLeading) {
            if policeMainMode, let radio = radioText {
                VStack(alignment: .leading, spacing: 2) {
                    Text("电台").font(.system(size: subSize * 0.55, weight: .semibold))
                        .foregroundColor(radioBlue.opacity(0.85))
                    Text(radio)
                        .font(.system(size: subSize * 0.78, weight: .regular))
                        .foregroundColor(.white.opacity(0.78))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .padding(.leading, 4)
                .padding(.bottom, 6)
                .frame(maxWidth: size.width * 0.46, alignment: .leading)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: model.hudRows.count)
        .contentShape(Rectangle())
        // 按点击位置分流：
        // - 顶栏（intelBar 高度以内，横向全屏）→ 只唤回顶栏，不切换显隐；
        //   整条顶栏都算，避免「状态行不响应、两侧空隙却切换」的割裂行为
        // - 其余区域 → 切换顶栏显隐（可见时立即隐藏并停掉计时，隐藏时唤回并重新计时）
        .onTapGesture { location in
            if location.y <= topBarHeight {
                // 顶栏点击只唤回，不切换显隐
                model.revealChrome()
            } else {
                model.toggleChrome()
            }
        }
        .onAppear { model.revealChromeIfNeeded() }
    }

    /// 右侧详细警情卡（仅 iPad 宽屏）
    private var hudCard: some View {
        VStack(alignment: .leading, spacing: isPhoneIdiom ? 4.5 : 7) {
            HStack(spacing: 6) {
                Circle().fill(amber).frame(width: 6, height: 6)
                Text("警情")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(amber)
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: isPhoneIdiom ? 4.5 : 7) {
                    ForEach(cardRowsSorted) { row in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.key)
                                .font(.system(size: cardKeySize))
                                .foregroundStyle(.white.opacity(0.35))
                            Text(row.value)
                                .font(.system(size: cardValueSize))
                                .foregroundStyle(.white.opacity(0.92))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .frame(maxHeight: size.height * (isPhoneIdiom ? 0.42 : 0.52))
        }
        .padding(isPhoneIdiom ? 9 : 13)
        .frame(width: cardWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.black.opacity(0.55))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.12), lineWidth: 1))
        )
    }

    /// 「上下位置」滑杆：限制在画面中部，避免撞到顶部通栏或底部警用列表
    private var clampedOffset: CGFloat {
        let raw = CGFloat(model.settings.verticalOffset)
        let limit = size.height * 0.18
        return min(max(raw, -limit), limit)
    }

    private var subtitleBlock: some View {
        VStack(spacing: 0) {
            if !policeMainMode, let radio = secondaryRadioText {
                Text(radioAttributed(radio, size: subSize, withPrefix: showRadioPrefix))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity)
            }

            if !policeMainMode, !primaryIsNpc, model.settings.layout.usesPrevNext, let prev = model.prevCue, !prev.zh.isEmpty {
                Text(prev.zh)
                    .font(.system(size: subSize, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.22))
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .frame(maxWidth: .infinity)
                    .padding(.top, npcSize * 0.5)
            }

            if policeMainMode { policeCenter } else { mainLine }

            if model.isMusicTrack {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.10)).frame(height: 3)
                        Capsule().fill(.white.opacity(0.45))
                            .frame(width: max(0, geo.size.width * model.mainProgress), height: 3)
                    }
                }
                .frame(height: 3)
                .padding(.top, 8)
            }

            if !policeMainMode, !primaryIsNpc, model.settings.language != .zh, let src = model.displaySource {
                Text(src)
                    .font(.system(size: fitSize(src, base: subSize * 0.95, maxLines: 2), weight: .regular))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
            }

            if !policeMainMode, !primaryIsNpc, model.settings.layout.usesPrevNext, let next = model.nextCue, !next.zh.isEmpty {
                Text(next.zh)
                    .font(.system(size: subSize, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.22))
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
            }
        }
    }


    /// 按文字长度自适应：短句一行保持大字号，长句最多两行并等比缩小
    private func fitSize(_ text: String, base: CGFloat, maxLines: Int) -> CGFloat {
        let usable = max(120, size.width - horizontalMargin * 2)
        let count = CGFloat(max(1, text.count))
        let perLine = usable / base
        let lines = ceil(count / max(1, perLine))
        guard lines > CGFloat(maxLines) else { return base }
        let needed = usable / (count / CGFloat(maxLines))
        return max(base * 0.52, min(base, needed))
    }

    private func lineCount(_ text: String, base: CGFloat) -> Int {
        let usable = max(120, size.width - horizontalMargin * 2)
        let perLine = usable / base
        return text.count > Int(perLine) ? 2 : 1
    }


    // MARK: - 主次判定（路人优先放大，电台降级为小字）

    private var npcText: String? {
        guard let npc = model.npcCue, !npc.zh.isEmpty else { return nil }
        return npc.zh
    }

    private var radioText: String? {
        guard let cue = model.activeCue, !cue.zh.isEmpty else { return nil }
        return cue.zh
    }

    /// 路人出现时以路人为主字幕
    private var primaryIsNpc: Bool { npcText != nil }

    /// 警用 + 电台同时出现：警用升到中央大字，电台退到左下角
    private var policeMainMode: Bool {
        // 只要警用正在播报（3 秒内）就升到中央大字；
        // 此时若电台也在播，电台退到左下角
        guard let newest = model.policeLines.first else { return false }
        return newest.age < 3.0
    }

    /// 中央显示的警用行（最多两行，最新在前）
    private var policeCenterLines: [PoliceLine] { Array(model.policeLines.prefix(2)) }

    /// 同时存在时，电台退为辅助行
    private var secondaryRadioText: String? {
        guard primaryIsNpc, let radio = radioText else { return nil }
        return radio
    }

    // MARK: - 顶部状态

    /// 顶栏右端为齿轮预留的宽度：44pt 命中区 + 6pt 右边距 + 1pt 文字间隙。
    /// 视觉圆钮（28pt）居中于命中区，实际视觉间距约 9pt，与左侧音源圆点和文字的间隔接近。
    private let gearSlot: CGFloat = 51

    /// 顶栏右端的设置按钮：命中区 44×44（HIG 最小可点尺寸），
    /// 视觉圆钮更小并随字号缩放。
    /// 以 overlay 叠在状态行末端，不参与布局，故不改变状态行高度与分隔线位置。
    private var settingsButton: some View {
        let glyph = min(max(barSize * 1.15, 14), 18)
        return Button {
            // 点击时立即重置淡出计时，避免点下去的同时顶栏正在淡出
            model.revealChrome()
            onOpenSettings?()
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: glyph, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.white.opacity(0.10)))
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)
        .contentShape(Circle())
        .opacity(model.chromeVisible ? 1 : 0)
        .animation(.easeInOut(duration: 0.35), value: model.chromeVisible)
    }

    private var intelBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.streamingActive ? streamPink : micYellow)
                        .frame(width: 9, height: 9)
                    Text(model.streamingActive ? "串流" : "麦克风")
                        .font(.system(size: barSize * 0.8, weight: .semibold))
                        .foregroundStyle(model.streamingActive ? streamPink : micYellow)
                        .lineLimit(1)
                }
                .opacity(model.chromeVisible ? 1 : 0)
                .animation(.easeInOut(duration: 0.35), value: model.chromeVisible)

                if !model.settings.hudBarEnabled {
                    if !model.hudLine1.isEmpty {
                        Text(model.hudLine1)
                            .font(.system(size: barSize * 1.05, weight: .semibold))
                            .foregroundStyle(amber)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                } else if !model.hudCore.isEmpty {
                    Text(model.hudCore)
                        .font(.system(size: barSize * 1.05, weight: .semibold))
                        .foregroundStyle(amber)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                } else {
                    if !model.station.isEmpty {
                        Text(model.station)
                            .font(.system(size: barSize, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.86))
                            .lineLimit(1)
                    }
                    if !model.trackTitle.isEmpty, model.trackTitle != model.station {
                        Text(model.trackTitle)
                            .font(.system(size: barSize * 0.8))
                            .foregroundStyle(.white.opacity(0.42))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 12)

                if model.votes > 0 {
                    Text("\(model.votes) 票")
                        .opacity(model.chromeVisible ? 1 : 0)
                        .font(.system(size: barSize * 0.72, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.32))
                }
                Text("\(Int(model.matchMs))ms")
                    .opacity(model.chromeVisible ? 1 : 0)
                    .font(.system(size: barSize * 0.72, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.32))
            }
            // 文字行右侧为齿轮留位，统计文字不会伸到按钮底下
            .padding(.trailing, gearSlot)
            // 齿轮叠在状态行右端：叠放不参与布局，故不改变状态行高度与分隔线位置
            .overlay(alignment: .trailing) {
                settingsButton
                    .padding(.trailing, 6)
            }


            if !model.settings.hudBarEnabled, !model.hudLine2.isEmpty {
                Text(model.hudLine2)
                    .font(.system(size: barSize * 0.86, weight: .regular))
                    .foregroundStyle(.white.opacity(0.66))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.leading, barSize * 0.95)
                    // 同样为齿轮留位，避免长文字伸到按钮下方
                    .padding(.trailing, gearSlot)
            }
        }
        .padding(.top, 16)
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 1)
                .opacity(model.chromeVisible ? 1 : 0)
                .animation(.easeInOut(duration: 0.35), value: model.chromeVisible)
        }
    }

    // MARK: - 主字幕

    /// 警用文本：前缀按正文 68%（与电台一致）
    private func policeAttributed(_ line: PoliceLine, size: CGFloat) -> Text {
        var pre = AttributedString(line.speaker.isEmpty ? "警察无线电：" : "警察无线电·\(line.speaker)：")
        pre.foregroundColor = radioYellow
        pre.font = .system(size: size * 0.68, weight: .semibold)
        var body = AttributedString(line.zh.isEmpty ? line.src : line.zh)
        body.foregroundColor = .white
        body.font = .system(size: size, weight: .bold)
        return Text(pre + body)
    }

    /// 带颜色的前缀（路人=浅粉，警察无线电=浅黄）
    private var mainAttributed: AttributedString {
        if let npc = model.npcCue, !npc.zh.isEmpty, !npc.zh.isEmpty {
            var pre = AttributedString("本地人：")
            pre.foregroundColor = npcPink
            pre.font = .system(size: fitSize(npc.zh, base: mainSize, maxLines: 2) * 0.55, weight: .bold)
            var body = AttributedString(npc.zh)
            body.foregroundColor = .white
            return pre + body
        }
        // 电台为主字幕时也带前缀
        if let radio = radioText {
            var pre = AttributedString("电台：")
            pre.foregroundColor = radioBlue
            pre.font = .system(size: fitSize(radio, base: mainSize, maxLines: 2) * 0.55, weight: .bold)
            var body = AttributedString(radio)
            body.foregroundColor = .white
            return pre + body
        }
        var body = AttributedString(mainText)
        body.foregroundColor = .white
        return body
    }

    private func radioAttributed(_ text: String, size: CGFloat, withPrefix: Bool = true) -> AttributedString {
        var pre = AttributedString(withPrefix ? "电台：" : "")
        pre.foregroundColor = radioBlue
        pre.font = .system(size: size * 0.68, weight: .semibold)
        var body = AttributedString(text)
        body.foregroundColor = .white.opacity(0.72)
        body.font = .system(size: size, weight: .regular)
        return pre + body
    }

    private var mainLine: some View {
        let text = mainText
        let fitted = fitSize(text, base: mainSize, maxLines: 2)
        let lines = fitSize(text, base: mainSize, maxLines: 2) < mainSize ? 2 : lineCount(text, base: mainSize)
        return Text(mainAttributed)
            .font(.system(size: fitted, weight: .bold))
            .foregroundStyle(model.displayCue == nil ? .white.opacity(0.42) : .white)
            .multilineTextAlignment(.center)
            .lineLimit(lines)
            .minimumScaleFactor(0.5)
            .shadow(color: .black.opacity(0.85), radius: 10, x: 0, y: 4)
            .frame(maxWidth: .infinity, minHeight: fitted * 1.1)
            .padding(.top, 8)
    }

    /// 中央大字警用无线电（最多两行）
    private var policeCenter: some View {
        VStack(alignment: .center, spacing: mainSize * 0.06) {
            ForEach(policeCenterLines) { line in
                let body = line.zh.isEmpty ? line.src : line.zh
                let size = fitSize(body, base: mainSize * 0.62, maxLines: 2)
                policeAttributed(line, size: size)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity)
        .shadow(color: .black.opacity(0.85), radius: 10, x: 0, y: 4)
    }

    private var mainText: String {
        if let npc = npcText { return npc }
        if let cue = model.displayCue {
            if !cue.zh.isEmpty { return cue.zh }
            if !cue.src.isEmpty { return cue.src }
        }
        // 已锁定但当前处在句间空档：留白，不要把「监听中」常驻在屏幕上
        // 状态已经显示在左上角状态条，中间区域不再重复显示「监听中」
        return ""
    }

    // MARK: - 警用列表

    /// 底部警情滚动条（自动向左滚动）
    private var hudMarquee: some View {
        MarqueeText(text: hudMarqueeText,
                    font: .system(size: isPhoneIdiom ? 15 : barSize * 0.92, weight: .medium),
                    color: amber,
                    speed: 42)
            .frame(height: isPhoneIdiom ? 22 : barSize * 1.4)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
    }

    /// 把警情行拼成一条
    private var hudMarqueeText: String {
        let rows = model.hudRestRows.map { row in
            row.value.isEmpty ? row.key : "\(row.key) \(row.value)"
        }
        return rows.joined(separator: "    ●    ")
    }

    private var policeList: some View {
        VStack(alignment: .leading, spacing: policeSize * 0.42) {
            ForEach(Array(model.policeLines.enumerated()), id: \.element.id) { index, line in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(amber.opacity(0.9))
                        .frame(width: 4, height: 24)

                    Text(line.speaker.isEmpty ? "警察无线电：" : "警察无线电·\(line.speaker)：")
                        .font(.system(size: policeSize * 0.85, weight: .semibold))
                        .foregroundStyle(radioYellow)
                        .lineLimit(1)

                    Text(line.zh.isEmpty ? line.src : line.zh)
                        .font(.system(size: fitSize(line.zh.isEmpty ? line.src : line.zh, base: policeSize, maxLines: 2), weight: .regular))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)

                    Spacer(minLength: 0)
                }
                .opacity(opacity(for: line, index: index))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.35), value: model.policeLines.count)
    }

    /// 新的最亮，旧的依次变暗；接近过期时整体淡出
    private func opacity(for line: PoliceLine, index: Int) -> Double {
        let base = [1.0, 0.80, 0.64, 0.50][min(index, 3)]
        let remaining = max(3, model.settings.policeRetentionSec) - line.age
        if remaining <= 0 { return 0 }
        return base * min(1.0, remaining / 1.5)
    }

    /// 路人台词统一带前缀：说话人未知时用「路人：」
    private func displayText(_ cue: Cue) -> String {
        let speaker = AppModel.localizedSpeaker(cue.speaker)
        let prefix = speaker.isEmpty ? "本地人" : speaker
        return "\(prefix)：\(cue.zh)"
    }

}
