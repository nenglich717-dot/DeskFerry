import SwiftUI

@main
@MainActor
struct WatchMicApp: App {
    // The capture session belongs to the app. Lowering the wrist or navigating
    // away from this screen must not destroy it. Cold launches are always idle.
    @Environment(\.scenePhase) private var phase
    @StateObject private var link = WatchLink()
    @StateObject private var capture = MicCapture()

    var body: some Scene {
        WindowGroup {
            Group {
                if link.paired {
                    Controls(link: link, capture: capture)
                } else {
                    Pairing(link: link)
                }
            }
            .onChange(of: phase, initial: true) { _, phase in
                switch phase {
                case .active: MicTrace.note("前台活跃")
                case .inactive: MicTrace.note("界面暂时失活")
                case .background: MicTrace.note("进入后台")
                @unknown default: break
                }
                link.setForeground(phase == .active)
            }
            .onChange(of: link.paired) { _, paired in
                if !paired { capture.stop() }
            }
        }
    }
}

private let ferryMint = Color(red: 0.35, green: 0.93, blue: 0.78)

private struct Controls: View {
    @ObservedObject var link: WatchLink
    @ObservedObject var capture: MicCapture
    @State private var forget = false
    @State private var tools = false

    private var idle: Bool { capture.phase == .idle }
    private var ready: Bool { !link.testing && link.standbyReady }
    private var tint: Color { idle ? (ready ? ferryMint : .secondary) : .orange }
    private var title: String {
        switch capture.phase {
        case .idle: return link.standbyMessage
        case .starting: return "正在开麦"
        case .recording: return link.online ? "正在传给 Mac" : "手表正在收音"
        }
    }
    private var detail: String {
        if let issue = capture.issue { return issue }
        switch capture.phase {
        case .idle: return "麦克风已关"
        case .starting: return "请保持手表亮屏"
        case .recording: return link.online ? "麦克风已开" : link.status
        }
    }
    private func showTools() {
        guard idle else { return }
        tools = true
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                VStack(spacing: 5) {
                    Image(systemName: idle ? "mic.slash.fill" : "waveform")
                        .font(.system(size: 25, weight: .medium))
                        .frame(height: 30)
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text(title).font(.headline).lineLimit(2).minimumScaleFactor(0.78)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(capture.issue == nil ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 1, perform: showTools)
                .accessibilityElement(children: .combine)
                .accessibilityAction(named: "连接设置", showTools)

                if idle {
                    Button { capture.connect(link) } label: {
                        Label("开始", systemImage: "mic.fill")
                            .font(.headline).foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ferryMint)
                    .disabled(!ready)
                } else {
                    Button(role: .destructive) { capture.stop() } label: {
                        Label("结束", systemImage: "stop.fill")
                            .font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
            .padding(.vertical, 6)
        }
        .sheet(isPresented: $tools) {
            ScrollView {
                VStack(spacing: 8) {
                    if link.isBluetooth {
                        Text(link.testResult.isEmpty ? "蓝牙直连" : link.testResult)
                            .font(.footnote).multilineTextAlignment(.center)
                        Button("无声测试") { link.testBluetooth() }
                            .disabled(!idle || !ready)
                    }
                    Button("重新配对") { forget = true }
                        .disabled(!idle || link.testing)
                    if idle {
                        Divider()
                        RecentMicEvents()
                    }
                }
            }
            .navigationTitle("连接设置")
            .confirmationDialog("解除和这台 Mac 的配对？", isPresented: $forget, titleVisibility: .visible) {
                Button("解除配对", role: .destructive) {
                    guard idle else { return }
                    tools = false
                    link.forget()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

@MainActor
private struct RecentMicEvents: View {
    @ObservedObject private var trace = MicTrace.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("最近记录").font(.headline)
            Text("仅保留本次运行的最近 20 条状态，不保存声音。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(trace.newestFirst.enumerated()), id: \.offset) { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.element.time.formatted(date: .omitted, time: .standard))
                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    Text(row.element.message)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Pairing: View {
    @ObservedObject var link: WatchLink

    var body: some View {
        ScrollView {
            VStack(spacing: 7) {
                if let code = link.code {
                    Label("核对配对码", systemImage: "lock.fill")
                        .font(.headline)
                    Text(code)
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(ferryMint)
                        .accessibilityLabel(code.map(String.init).joined(separator: " "))
                    Text("两边相同才在 Mac 上确认")
                        .font(.footnote).multilineTextAlignment(.center)
                    Button("取消") { link.forget() }
                } else {
                    Label("连接 Mac", systemImage: "desktopcomputer")
                        .font(.headline).foregroundStyle(ferryMint)
                    Button("蓝牙直连") { link.pair(host: BLEWire.host) }
                        .disabled(link.pairingNow)
                    .tint(ferryMint)
                    Text(link.status)
                        .font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
