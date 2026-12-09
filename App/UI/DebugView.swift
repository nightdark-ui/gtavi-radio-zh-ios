import SwiftUI
import UIKit

struct DebugView: View {
    @State private var registKey = ""
    @State private var sessionLog = ""
    @State private var pin = ""
    @State private var psnOnlineId = ""
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    metricsGrid
                    Divider()
                    Text(model.debugReport.isEmpty ? "等待原生诊断输出…（约 3 秒后出现）" : model.debugReport)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(18)
            }
            .navigationTitle("调试")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("复制") {
                        UIPasteboard.general.string = model.debugReport
                    }
                    .disabled(model.debugReport.isEmpty)
                }
            }
        }
        .presentationDetents([.large])
    }

    private var metricsGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
            GridRow {
                metric("状态", model.phase.label)
                metric("阶段", stageName(model.stage))
            }
            GridRow {
                metric("电平", "\(Int(model.levelDb)) dB")
                metric("耗时", "\(Int(model.matchMs)) ms")
            }
            GridRow {
                metric("票数", "\(model.votes)")
                metric("置信", String(format: "%.2f", model.confidence))
            }
            GridRow {
                metric("声道", "\(model.effChannels)/\(model.physChannels)")
                metric("线程", "\(model.workers)")
            }
            GridRow {
                metric("步进 EMA", "\(Int(model.stepEmaMs)) ms")
                metric("降频档", "L\(model.throttle)")
            }
            GridRow {
                metric("会话重建", "\(model.sessionBuilds) 次")
                metric("tap 重启", "\(model.tapRestarts) 次")
            }
            GridRow {
                metric("警用库", model.policeStatus)
                metric("警用命中", "\(model.policeHits) 次")
            }
            HStack {
                Button(model.discovering ? "扫描中…" : "扫描局域网主机") { model.scanHosts() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.discovering)
                Spacer()
                Text("\(model.discoveredHosts.count) 台")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.discoveredHosts) { host in
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.name.isEmpty ? host.id : host.name)
                    Text("\(host.address) · \(host.isPS5 ? "PS5" : "PS4") · \(host.stateText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                TextField("regist_key（十六进制，可留空）", text: $registKey)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                HStack(spacing: 8) {
                    TextField("PSN Account-ID（base64）或在线 ID", text: $psnOnlineId)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("注册主机") {
                        guard let host = model.discoveredHosts.first else { return }
                        sessionLog = "注册中…（看主机屏幕上的配对码，填到上面）"
                        let rc = ChiakiStreamingClient.register(host: host.address,
                                                               psnOnlineId: psnOnlineId,
                                                               pin: pin,
                                                               ps5: host.isPS5) { ok, key, morning, nick in
                            if ok {
                                registKey = key
                                model.savedMorning = morning
                                sessionLog = "注册成功：\(nick) · key \(key.prefix(8))…"
                            } else {
                                sessionLog = "注册失败（检查 PSN ID / PIN / 是否同一局域网）"
                            }
                        }
                        if rc != 0 { sessionLog = "注册启动失败 rc=\(rc)" }
                    }
                    .buttonStyle(.bordered)
                }
                HStack {
                    Button("连接选中的主机") {
                        guard let host = model.discoveredHosts.first else { return }
                        sessionLog = "连接 \(host.address)…"
                        model.startStreaming(host: host, registKey: registKey) { message in
                            sessionLog = message
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.discoveredHosts.isEmpty)
                    Button("断开") { model.stopStreaming(); sessionLog = "已断开" }
                        .buttonStyle(.bordered)
                    TextField("配对码", text: $pin)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .keyboardType(.numberPad)
                    Button("发送") {
                        let rc = ChiakiStreamingClient.setPin(pin)
                        sessionLog = rc == 0 ? "配对码已提交" : "配对码提交失败 \(rc)"
                    }
                    .buttonStyle(.bordered)
                }
                Text(sessionLog.isEmpty ? "未连接" : sessionLog)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                let stats = ChiakiStreamingClient.audioStats()
                let dec = ChiakiStreamingClient.decodedStats()
                Text("解码帧 \(dec.decoded) · 样点 \(dec.samples)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("音频帧 \(stats.frames) · \(stats.channels)ch/\(stats.rate)Hz/\(stats.bits)bit · 末帧 \(stats.lastBytes) B")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            GridRow {
                metric("版本", model.appVersion)
                metric("警情包", model.hudPackReady ? "已加载" : "缺失")
            }
            GridRow {
                metric("警情字段", "\(model.hudRows.count) 项")
                metric("输入源", model.inputName + " · " + model.inputDescription)
            }
            GridRow {
                metric("输入源", model.inputName + " · " + model.inputDescription)
                metric("采音", "\(model.effChannels)/\(model.physChannels) ch")
            }
        }
        .font(.system(size: 13))
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.system(size: 14, weight: .medium, design: .monospaced))
        }
    }

    private func stageName(_ stage: Int) -> String {
        switch stage {
        case 0: return "Fast2.35s"
        case 1: return "Long4.5s"
        case 2: return "EQ4Band"
        case 3: return "MCRA"
        case 4: return "DenseCont"
        case 5: return "CtxScoped"
        case 6: return "CtxPred"
        case 7: return "PoliceWVT1"
        case 8: return "PoliceHPF650"
        case 9: return "PoliceSPF1"
        case 10: return "PoliceEnvNCC"
        default: return "Stage\(stage)"
        }
    }
}
