import SwiftUI
import MapKit

struct MainView: View {
    @StateObject private var session: SessionController
    @StateObject private var logStore = LogStore()
    // 窗口与会话共同使用同一个模型，地图直接观察顶点变化。
    @StateObject private var route: RouteModel

    @State private var sidebarWidth: CGFloat = 356
    @State private var sidebarVisible = true
    @State private var showLog = false
    @State private var isPenActive = false
    @State private var dragStartWidth: CGFloat?
    @State private var mapSize = CGSize.zero
    @State private var fitRequest = 0
    @State private var mapCoordinates: MapCoordinates = .gcj02
    @AppStorage("devicePlatform") private var lastPlatform = DevicePlatform.ios
    @State private var cleanupRequested = false

    init(sidecar: SidecarClient) {
        let r = RouteModel()
        _route = StateObject(wrappedValue: r)
        _session = StateObject(wrappedValue: SessionController(sidecar: sidecar, route: r))
    }

    var body: some View {
        HStack(spacing: 0) {
            if sidebarVisible {
                sidebar
                Divider().overlay { resizeHandle }
            }
            mapArea
        }
        .frame(minWidth: 900, minHeight: 600)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(sidebarVisible ? "收起侧栏" : "展开侧栏", systemImage: "sidebar.leading") {
                    sidebarVisible.toggle()
                }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .help(sidebarVisible ? "收起侧栏" : "展开侧栏")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("用路线长度预览", systemImage: "ruler") {
                        session.targetDistanceM = route.totalLengthM
                    }
                    .disabled(!route.isRoutable)
                    Button("缩放到目标距离", systemImage: "arrow.left.and.right") {
                        let ok = route.scaled(to: session.targetDistanceM)
                        if ok { fitRequest += 1 }
                        logStore.append(.now(ok ? .success : .warn, ok ? "已缩放到 \(routeLength)" : "无法缩放，请检查坐标范围"))
                    }
                    .disabled(!route.isRoutable || !session.distanceValid)
                    Button("按目标距离裁剪", systemImage: "scissors") {
                        if route.trim(to: session.targetDistanceM) {
                            fitRequest += 1
                            logStore.append(.now(.success, "已裁剪到 \(routeLength)"))
                        }
                    }
                    .disabled(!session.distanceValid || route.totalLengthM <= session.targetDistanceM)
                    Divider()
                    Button("清空路线", systemImage: "trash", role: .destructive) { route.clear() }
                        .disabled(route.points.isEmpty)
                    Divider()
                    Picker("底图坐标", selection: $mapCoordinates) {
                        Text("高德底图（GCJ-02）").tag(MapCoordinates.gcj02)
                        Text("原始坐标（WGS-84）").tag(MapCoordinates.wgs84)
                    }
                    .pickerStyle(.inline)
                    .disabled(!route.points.isEmpty)
                    .help("绘制前选择底图坐标。已有路线时请先清空，避免混用坐标。")
                } label: {
                    Label("路线工具", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
                .labelStyle(.titleAndIcon)
                .disabled(session.isSpeedLocked)
                .help("预览路线长度、缩放、裁剪或清空路线")
            }
        }
        .onAppear {
            session.logSink = { [weak store = logStore] entry in store?.append(entry) }
            session.bootstrap(platform: lastPlatform)
        }
        .onChange(of: session.platform) { lastPlatform = session.platform; cleanupRequested = false }
        .onChange(of: route.points) { cleanupRequested = false }
        .task(id: [session.speedKmh, session.targetDistanceM, session.sampleRate, session.noise.scale]) {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            if session.exact == nil { session.refreshEstimate() }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            DeviceStatusCard(session: session)
                .padding(.horizontal, 19).padding(.vertical, 15)
            Divider()
            ScrollView {
                SpeedPanel(session: session)
                    .padding(.horizontal, 21).padding(.vertical, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            Button {
                showLog.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "terminal")
                    Text("运行日志").fontWeight(.medium).fixedSize()
                    Spacer()
                    if !showLog, let entry = logStore.visible.last {
                        Text(entry.text).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    Image(systemName: showLog ? "chevron.down" : "chevron.up")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 18).frame(height: 43)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("l", modifiers: .command)
            if showLog {
                LogPanel(store: logStore)
                    .padding(.horizontal, 18).padding(.bottom, 12)
                    .frame(height: 178)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(width: sidebarWidth)
    }

    private var resizeHandle: some View {
        Rectangle().fill(.clear)
            .frame(width: 9).contentShape(.rect)
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { g in
                        if dragStartWidth == nil { dragStartWidth = sidebarWidth }
                        let proposed = (dragStartWidth ?? sidebarWidth) + g.translation.width
                        sidebarWidth = min(max(proposed, 320), 440)
                    }
                    .onEnded { _ in dragStartWidth = nil }
            )
    }

    private var mapArea: some View {
        RouteCanvas(
            isPenActive: isPenActive && !session.isSpeedLocked,
            route: route,
            currentPosition: session.live.coordinate,
            fitRequest: fitRequest,
            coordinates: mapCoordinates,
            onPick: { p in
                guard !session.isSpeedLocked else { return }
                route.add(p)
                logStore.append(.now(.info, "新增第 \(route.points.count) 个点，路线长 \(routeLength)"))
            }
        )
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { mapSize = $0 }
        .task(id: mapSize) {
            // SwiftUI 已收到新尺寸时 MapKit 可能还在按旧视口计算。等连续拖动结束再取景。
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            if !isPenActive && route.isRoutable { fitRequest += 1 }
        }
        .overlay(alignment: .topLeading) {
            routeToolbar.padding(16)
        }
        .overlay(alignment: .bottom) {
            sessionPanel.frame(maxWidth: 660)
                .padding(.horizontal, 16).padding(.bottom, 28)
        }
    }

    private var routeLength: String { PreviewMath.distanceText(route.totalLengthM) }

    private var routeToolbar: some View {
        HStack(spacing: 5) {
            Button {
                if isPenActive { finishDrawing() } else { isPenActive = true }
            } label: {
                Label(isPenActive ? "完成绘制" : "绘制路线",
                      systemImage: isPenActive ? "checkmark" : "pencil.tip")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 12).frame(height: 33)
                    .foregroundStyle(isPenActive ? Color.white : Color.accentColor)
                    .background(isPenActive ? Color.accentColor : Color.accentColor.opacity(0.12),
                                in: .rect(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .help(isPenActive ? "收笔，保留路线" : "开启钢笔，在地图上单击加点")
            .disabled(session.isSpeedLocked)
            .keyboardShortcut(isPenActive ? KeyboardShortcut(.escape, modifiers: []) : nil)
            Button("撤销", systemImage: "arrow.uturn.backward") { route.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .labelStyle(.iconOnly).frame(width: 32, height: 32)
                .disabled(route.points.isEmpty || session.isSpeedLocked).help("撤销上一个点")
            Button("显示全程", systemImage: "scope") { fitRequest += 1 }
                .labelStyle(.iconOnly).frame(width: 32, height: 32)
                .disabled(route.points.isEmpty).help("在地图中显示整条路线")
            if !route.points.isEmpty {
                Divider().frame(height: 19).padding(.horizontal, 4)
                Text("\(route.points.count) 点").foregroundStyle(.secondary)
                Text(routeLength).fontWeight(.semibold).monospacedDigit().padding(.trailing, 9)
            }
        }
        .buttonStyle(.borderless)
        .lineLimit(1)
        .padding(6)
        .mapPanel()
    }

    private func finishDrawing() {
        isPenActive = false
        route.finish()
    }

    private var sessionPanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            if session.live.isLive && (session.phase == .running || session.phase == .paused) {
                liveMetrics
                ProgressView(value: session.live.fraction)
                    .progressViewStyle(.linear)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    status.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    controls.fixedSize()
                }
                VStack(alignment: .leading, spacing: 12) {
                    status
                    HStack(spacing: 15) {
                        Spacer(minLength: 0)
                        controls
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mapPanel(radius: 20)
    }

    private var status: some View {
        HStack(spacing: 11) {
            if session.pending != nil {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: statusIcon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(statusColor)
                    .frame(width: 26)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(statusTitle).font(.headline)
                Text(sessionHint).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(2).help(sessionHint)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        Button("紧急清理") {
            cleanupRequested = true
            session.cleanup()
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Color.riskRed)
        .disabled(session.isCleaning || session.isInstalling)
        .help("停止推进并清除手机上的模拟定位")
        if session.phase.isActive {
            Button("停止", systemImage: "stop.fill", action: session.stop)
                .disabled(!session.canStop)
                .help("停止推进，保留最后的模拟位置")
        }
        Group {
            switch session.phase {
            case .prepared:
                Button("开始", systemImage: "play.fill", action: session.start)
            case .running:
                Button("暂停", systemImage: "pause.fill", action: session.pause)
            case .paused:
                Button("继续", systemImage: "play.fill", action: session.resume)
            default:
                Button(session.phase == .preparing ? "预置中" : "预置起点", systemImage: "mappin") {
                    finishDrawing()
                    cleanupRequested = false
                    session.prepare()
                }
                .disabled(!session.canPrepare)
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(session.pending != nil)
    }

    private var liveMetrics: some View {
        let live = session.live
        return HStack(spacing: 10) {
            Metric(title: "已完成", value: live.walkedText, size: 19)
            Metric(title: "用时", value: live.elapsedText, size: 19)
            Metric(title: "实际速度", value: live.speedText, size: 19)
                .help("目标速度 \(live.targetSpeedText) · 波动 \(live.sigmaText)")
            Metric(title: "配速 /km", value: PreviewMath.paceText(live.paceMinPerKm * 60), size: 19)
        }
    }

    private var showCleared: Bool {
        cleanupRequested && session.phase == .cleaned && !isPenActive && !session.isCleaning
    }

    private var statusTitle: String {
        if showCleared { return "已清除模拟定位" }
        if session.isCleaning { return "正在清理定位" }
        if session.phase.isActive || session.phase == .failed || session.phase == .stopped {
            return session.phase.rawValue
        }
        if isPenActive { return route.points.isEmpty ? "选择起点" : "正在绘制" }
        if !route.isRoutable { return route.points.isEmpty ? "尚未绘制路线" : "继续添加路线点" }
        return session.deviceConnected ? "路线已就绪" : "离线预览"
    }

    private var sessionHint: String {
        if showCleared { return "请在手机地图上核对当前位置" }
        if session.isSpeedLocked || session.phase == .failed || session.phase == .stopped {
            if session.live.isLive && session.pending == nil && [.running, .paused].contains(session.phase) {
                return "目标 \(session.live.targetSpeedText) · 波动 \(session.live.sigmaText)"
            }
            return session.progressText
        }
        if isPenActive {
            return route.points.isEmpty ? "在地图上单击，标记路线起点" : "单击加点，⌘Z 撤销，Esc 收笔"
        }
        if !route.isRoutable {
            return route.points.isEmpty ? "点击左上角「绘制路线」开始" : "路线需要至少两个点且超过 10 米"
        }
        if !session.deviceConnected { return session.platform == .android ? "启动手机上的 VRun 助手后，点击侧栏刷新" : "连接并解锁 iPhone 后，点击侧栏刷新" }
        return "预置将按图上 \(routeLength) 运行"
    }

    private var statusColor: Color {
        if session.phase == .failed { return .riskRed }
        if session.phase == .stopped || session.phase == .paused { return .warnYellow }
        if session.phase == .running || session.phase == .prepared { return .safeGreen }
        return .accentColor
    }

    private var statusIcon: String {
        if showCleared { return "checkmark.circle" }
        return switch session.phase {
        case .running: "figure.run"
        case .paused: "pause.circle"
        case .stopped: "stop.circle"
        case .failed: "exclamationmark.triangle"
        case .preparing, .prepared: "mappin.circle"
        default: isPenActive ? "pencil.tip" : "point.topleft.down.to.point.bottomright.curvepath"
        }
    }
}
