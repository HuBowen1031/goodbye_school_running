import SwiftUI

struct DeviceStatusCard: View {
    @ObservedObject var session: SessionController

    var body: some View {
        HStack(spacing: 11) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: session.deviceConnected ? "iphone" : "iphone.slash")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 36)
                Circle().fill(indicator)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(session.deviceConnected ? (session.deviceName ?? "iPhone") : "iPhone")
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
        if session.isRefreshingDevice { return "正在连接设备…" }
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
