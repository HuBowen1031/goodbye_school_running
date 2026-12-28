import SwiftUI

struct DeviceStatusCard: View {
    @ObservedObject var session: SessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("设备平台", selection: Binding(get: { session.platform }, set: session.selectPlatform)) {
                Text("iPhone").tag(DevicePlatform.ios)
                Text("Android").tag(DevicePlatform.android)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .disabled(!session.canSwitchPlatform)
            connection
            if session.platform == .android && !session.deviceConnected {
                HStack(spacing: 10) {
                    Text("开启 USB 调试并授权，选择助手模拟位置，再启动 USB 服务。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(session.isInstalling ? "安装中…" : "安装助手", action: session.installHelper)
                        .disabled(!session.canSwitchPlatform)
                        .help("通过 USB 安装或更新 VRun 助手，并在手机上打开")
                }
            }
        }
    }

    private var connection: some View {
        HStack(spacing: 11) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: session.platform == .android ? "smartphone" : (session.deviceConnected ? "iphone" : "iphone.slash"))
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 36)
                Circle().fill(indicator)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(session.deviceConnected ? (session.deviceName ?? session.platform.label) : session.platform.label)
                    .font(.headline)
                    .lineLimit(1)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button {
                session.refreshDeviceStatus()
            } label: {
                HStack(spacing: 5) {
                    if session.isRefreshingDevice { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                    Text(session.isRefreshingDevice ? "检测中" : "刷新")
                }
                .fixedSize()
            }
            .foregroundStyle(session.hasQueriedDevice && !session.deviceConnected && !session.isRefreshingDevice ? Color.riskRed : Color.primary)
            .disabled(session.isRefreshingDevice || session.isSpeedLocked)
            .help("重新检测 USB 连接")
            .accessibilityLabel("刷新设备状态")
        }
        .help(session.deviceError ?? detail)
    }

    private var detail: String {
        if session.isInstalling { return "请留意手机安装提示" }
        if session.isRefreshingDevice { return "正在连接设备…" }
        if session.platform == .android, let error = session.deviceError { return error }
        if session.deviceConnected { return "已连接 · USB" }
        if !session.hasQueriedDevice { return "尚未检测设备" }
        return "未连接 · 可离线绘图"
    }

    private var indicator: Color {
        if session.isRefreshingDevice { return .warnYellow }
        if session.deviceConnected { return .safeGreen }
        return session.hasQueriedDevice ? .riskRed : .secondary
    }
}
