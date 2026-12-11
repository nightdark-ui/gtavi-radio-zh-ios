import SwiftUI

struct SettingsView: View {
    @State private var pinText = ""
    @State private var streamingExpanded = false
    @ObservedObject var model: AppModel
    var onOpenDebug: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var showPicker = false

    var body: some View {
        NavigationStack {
            Form {
                displaySection
                sensitivitySection
                audioSection
                packSection
                policeSection
                debugSection
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .sheet(isPresented: $showPicker) {
            DocumentPicker { url in
                showPicker = false
                model.importPolice(from: url)
            }
        }
    }

    // MARK: - 字幕显示

    private var displaySection: some View {
        Section("字幕") {
            Picker("语言", selection: $model.settings.language) {
                ForEach(LanguageMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("字号")
                    Spacer()
                    Text(model.settings.fontSize > 0
                         ? "\(Int(model.settings.fontSize)) pt"
                         : "自动（按屏幕宽度 4.6%）")
                        .foregroundStyle(.secondary)
                }
                Slider(value: $model.settings.fontSize, in: 0...96, step: 2)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("上下位置")
                    Spacer()
                    Text("\(Int(model.settings.verticalOffset)) pt")
                        .foregroundStyle(.secondary)
                }
                Slider(value: $model.settings.verticalOffset, in: -240...240, step: 10)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("引擎档位")
                Picker("引擎档位", selection: Binding(
                    get: { model.settings.engineMode },
                    set: { model.setEngineMode($0) }
                )) {
                    Text("稳定（1 会话）").tag(1)
                    Text("双路（2 会话，实验）").tag(2)
                }
                .pickerStyle(.segmented)
                Text(model.settings.engineMode == 2
                     ? "实验：电台/音乐一个引擎，本地人/警用一个引擎；电台与警用可同时显示"
                     : "推荐：单会话装全部库，最稳定；同时播报时只能显示一路")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if !model.engineNote.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.engineNote)
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Text("当前实际档位：\(model.effectiveMode == 1 ? "省电（1 会话）" : "全开（4 会话）")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }


            VStack(alignment: .leading, spacing: 10) {
                Text("语音朗读").font(.subheadline).bold()

                Toggle("警用无线电", isOn: Binding(
                    get: { model.settings.policeSpeech },
                    set: { model.settings.policeSpeech = $0; model.applySpeechSetting() }
                ))
                Toggle("电台", isOn: Binding(
                    get: { model.settings.speechRadio },
                    set: { model.settings.speechRadio = $0; model.applySpeechSetting() }
                ))
                Toggle("本地人", isOn: Binding(
                    get: { model.settings.speechNpc },
                    set: { model.settings.speechNpc = $0; model.applySpeechSetting() }
                ))

                Text(model.streamingActive
                     ? "串流模式：直接可用。新播报会打断上一条（警用 > 本地人 > 电台）。"
                     : "麦克风模式：外放也可用（朗读声会短暂盖住电视声音，戴耳机效果更好）。")
                    .font(.caption2)
                    .foregroundStyle(model.streamingActive ? Color.secondary : Color.orange)

                if model.settings.policeSpeech || model.settings.speechRadio || model.settings.speechNpc {
                    Picker("朗读音色", selection: Binding(
                        get: { model.settings.speechVoiceID },
                        set: { model.settings.speechVoiceID = $0; model.applySettings() }
                    )) {
                        Text("自动（最高质量）").tag("")
                        ForEach(model.speechVoiceEpoch >= 0 ? PoliceSpeech.chineseVoices() : [], id: \.identifier) { voice in
                            Text("\(voice.name)（\(PoliceSpeech.languageLabel(voice))·\(PoliceSpeech.qualityLabel(voice))）").tag(voice.identifier)
                        }
                    }
                    Button("刷新音色列表") {
                        PoliceSpeech.refreshVoices()
                        model.refreshSpeechVoices()
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("语速")
                            Spacer()
                            Text(String(format: "%.2f", model.settings.speechRate))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { model.settings.speechRate },
                            set: { model.settings.speechRate = $0; model.applySettings() }
                        ), in: 0.4...0.7, step: 0.02)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("字号倍率")
                    Spacer()
                    Text(String(format: "%.0f%%", model.settings.fontScale * 100))
                        .foregroundStyle(.secondary)
                }
                Slider(value: $model.settings.fontScale, in: 0.8...1.4, step: 0.05)
                Text("基准：主字幕 132pt · 本地人 54pt · 上下句 38pt")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("警用保留")
                    Spacer()
                    Text("\(Int(model.settings.policeRetentionSec)) 秒")
                        .foregroundStyle(.secondary)
                }
                Slider(value: $model.settings.policeRetentionSec, in: 5...30, step: 1)
                Text("新播报淡入后保留多久；期间有新播报会重新计时")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("预览").font(.caption).foregroundStyle(.secondary)
                Text("这颗星球上没人能拦得住我们。")
                    .font(.system(size: previewSize, weight: .semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .frame(height: 96)
                    .clipped()
            }
        }
    }

    private var previewSize: CGFloat {
        let value = model.settings.fontSize > 0 ? model.settings.fontSize : 44
        return CGFloat(min(max(value, 16), 80))
    }

    // MARK: - 灵敏度

    private var sensitivitySection: some View {
        Section("识别灵敏度") {
            Picker("档位", selection: $model.settings.sensitivity) {
                ForEach(0..<Settings.presetNames.count, id: \.self) { index in
                    Text(Settings.presetNames[index]).tag(index)
                }
            }
            .pickerStyle(.segmented)

            Text(model.settings.tuningSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("手动微调（进阶）", isOn: $model.settings.useCustomTuning)

            if model.settings.useCustomTuning {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("命中票数下限")
                        Spacer()
                        Text("\(Int(model.settings.customMinVotes)) 票")
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $model.settings.customMinVotes, in: 3...15, step: 1)
                    Text("越低越容易出字，也越容易误报（默认 8）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("判定余量")
                        Spacer()
                        Text(String(format: "%.2f", model.settings.customMargin))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $model.settings.customMargin, in: 1.10...2.20, step: 0.05)
                    Text("第一名要比第二名领先多少倍才算命中，越低越灵敏（默认 1.45）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("步进间隔")
                        Spacer()
                        Text("\(Int(model.settings.customIntervalMs)) ms")
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $model.settings.customIntervalMs, in: 250...900, step: 50)
                    Text("越小反应越快、越耗电（默认 350ms）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Button("恢复当前档位默认值") {
                    let preset = Settings.presets[min(max(model.settings.sensitivity, 0), Settings.presets.count - 1)]
                    model.settings.customMinVotes = preset.minVotes
                    model.settings.customMargin = preset.margin
                    model.settings.customIntervalMs = preset.intervalMs
                }
            }
        }
    }

    // MARK: - 识别与音频

    private var audioSection: some View {
        Section("音频") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("麦克风增益")
                    Spacer()
                    Text(String(format: "%.1fx", model.settings.micGain))
                        .foregroundStyle(.secondary)
                }
                Slider(value: $model.settings.micGain, in: 0.5...8, step: 0.1)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("静音阈值")
                    Spacer()
                    Text("\(Int(model.settings.silenceDb)) dB")
                        .foregroundStyle(.secondary)
                }
                Slider(value: $model.settings.silenceDb, in: -85...(-35), step: 1)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("同步偏移")
                    Spacer()
                    Text("\(Int(model.settings.syncOffsetMs)) ms")
                        .foregroundStyle(.secondary)
                }
                Slider(value: $model.settings.syncOffsetMs, in: -2000...2000, step: 50)
            }

            Text("iPad 只暴露单麦克风（系统内部做波束，不开放多通道），识别走单麦档；把 iPad 靠近电视/音箱、避开桌面共振会明显更准。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 资源库

    private var packSection: some View {
        Section("资源库") {
            Toggle("电台节目", isOn: packBinding(\.enableRadio))
            Toggle("电台音乐", isOn: packBinding(\.enableMusic))
            Toggle("本地人 NPC", isOn: packBinding(\.enableNpc))
            if !model.packsLoaded.isEmpty {
                Text("已加载：" + model.packsLoaded.joined(separator: "、"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if model.micDenied {
                Text("麦克风权限被拒绝：设置 → 隐私与安全性 → 麦克风 → 打开本 App")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func packBinding(_ keyPath: WritableKeyPath<Settings, Bool>) -> Binding<Bool> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { newValue in
                var updated = model.settings
                updated[keyPath: keyPath] = newValue
                model.settings = updated
                model.reloadPacks()
            }
        )
    }

    // MARK: - 警用扩展包

    private var policeSection: some View {
        Section("警用电台（可选扩展包）") {
            if model.importBusy {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: model.importFraction)
                    Text(model.importMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if model.policeInstalled {
                HStack {
                    Text("已安装")
                    Spacer()
                    Text("\(model.policeTracks) 轨 · \(model.policeCues) 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("启用警用电台", isOn: policeBinding)
                Text("引擎状态：\(model.policeStatus)")
                    .font(.caption)
                    .foregroundStyle(model.policeStatus.hasPrefix("已挂载") ? .green : .orange)
                Button(role: .destructive) {
                    model.removePolicePack()
                } label: {
                    Text("删除扩展包")
                }
            } else {
                Button {
                    showPicker = true
                } label: {
                    Label("导入 police_pack.zip（约 1.9 GB）", systemImage: "square.and.arrow.down")
                }
                Text("2 GB 会解到 App 容器内（已排除 iCloud 备份），请预留 2.4 GB 以上空间；"
                     + "导入时按白名单流式解压，不占内存，可切到后台。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error = model.importError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var policeBinding: Binding<Bool> {
        Binding(
            get: { model.settings.enablePolice },
            set: { newValue in
                var updated = model.settings
                updated.enablePolice = newValue
                model.settings = updated
                model.reloadPacks()
            }
        )
    }

    // MARK: - 诊断

    private var debugSection: some View {
        Section("诊断") {
            Button {
                dismiss()
                onOpenDebug()
            } label: {
                HStack {
                    Label("调试面板", systemImage: "waveform.path.ecg")
                    Spacer()
                    Text("\(Int(model.matchMs))ms")
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("串流（PS5）")
                Spacer()
                Text(ChiakiStreamingClient.isLinked ? "库已链接" : "未链接")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            DisclosureGroup(isExpanded: $streamingExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Button("注册") {
                        let host = model.savedHostAddress.isEmpty
                            ? (model.discoveredHosts.first?.address ?? "")
                            : model.savedHostAddress
                        let ps5 = model.discoveredHosts.first?.isPS5 ?? true
                        guard !host.isEmpty else {
                            model.streamingLog = "请先填写主机 IP"
                            return
                        }
                        model.streamingLog = "注册中，请看 PS5 屏幕上的配对码…"
                        let rc = ChiakiStreamingClient.register(host: host,
                                                               psnOnlineId: model.savedPsnId,
                                                               pin: pinText,
                                                               ps5: ps5) { ok, key, morning, nick in
                            if ok { model.rememberRegistKey(key, morning: morning, psnId: model.savedPsnId) }
                            model.streamingLog = ok ? "注册成功：\(nick)" : "注册失败（PIN 过期 / 主机拒绝 / 账号不匹配）"
                        }
                        switch rc {
                        case 0: break   // 等待异步回调
                        case -7: model.streamingLog = "Account-ID 格式不对：PS5 需要 base64（8 字节，通常 12 字符，末尾 1 个 =）"
                        case -1: model.streamingLog = "请先填写 Account-ID 和配对码"
                        case -2: model.streamingLog = "chiaki 库未链接"
                        default: model.streamingLog = "注册启动失败 rc=\(rc)"
                        }
                    }
                    .buttonStyle(.bordered)
                    Button(model.streamingActive ? "断开" : "连接") {
                        if model.streamingActive {
                            model.stopStreaming()
                        } else if !model.savedHostAddress.isEmpty {
                            model.startStreaming(address: model.savedHostAddress, ps5: true,
                                                 registKey: model.savedRegistKey) { _ in }
                        } else if let host = model.discoveredHosts.first {
                            model.startStreaming(host: host, registKey: model.savedRegistKey) { _ in }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.savedHostAddress.isEmpty && model.discoveredHosts.isEmpty && !model.streamingActive)
                }
                TextField("PSN Account-ID（base64）或在线 ID", text: Binding(
                    get: { model.savedPsnId },
                    set: { model.savedPsnId = $0; UserDefaults.standard.set($0, forKey: "gs.psnId") }))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("配对码 PIN（注册用）", text: $pinText)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numberPad)
                TextField("主机 IP（手动，Tailscale/跨网段用）", text: Binding(
                    get: { model.savedHostAddress },
                    set: { model.savedHostAddress = $0; UserDefaults.standard.set($0, forKey: "gs.hostAddr") }))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !model.streamingLog.isEmpty {
                    Text(model.streamingLog).font(.caption).foregroundStyle(.secondary)
                }
                if !model.discoveredHosts.isEmpty {
                    Text(model.discoveredHosts.map { "\($0.name) · \($0.address)" }.joined(separator: "\n"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } label: {
                HStack {
                    Text("PS5 串流")
                    Spacer()
                    Text(model.streamingActive ? "串流中" : (ChiakiStreamingClient.isLinked ? "可连接" : "未链接"))
                        .font(.caption)
                        .foregroundStyle(model.streamingActive ? .green : .secondary)
                }
            }
            HStack {
                Text("版本")
                Spacer()
                Text(model.appVersion + (model.hudPackReady ? " · 警情包已加载" : " · 警情包缺失"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Button("从「文件 App → 字幕」导入警用包") {
                    model.importPoliceFromDocuments()
                }
                .buttonStyle(.bordered)
                Text("把 police-pack.zip 放到「文件 App → 我的 iPad → 字幕」根目录，或放解压后的 police 文件夹")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if !model.policeImportLog.isEmpty {
                    Text(model.policeImportLog)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("警用库")
                Spacer()
                Text(model.policeStatus)
                    .font(.caption)
                    .foregroundStyle(model.policeStatus.hasPrefix("已挂载") ? .green : .secondary)
            }
        }
    }
}
