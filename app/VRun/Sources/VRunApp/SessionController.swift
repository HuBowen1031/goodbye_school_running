import SwiftUI

// ══════════════════════════════════════════════════════════════════
//  SessionController.swift —— 会话状态机
//
//  状态：空闲 → 预置 → 运行 → 暂停 → 停止 → 已清理
//
//  ★ 为什么状态必须集中在一处（file-manifest §5.1）
//     若散落在各 View 的 @State 里，「清理逻辑被漏调」的概率极高 ——
//     而漏调一次的后果是：博文的 iPhone 定位**一直卡在校园的虚拟点上**。
//     集中之后，「什么时候必须清理」只有一个答案。
//
//  ★ 运行中锁滑块（works.md §5.7）
//     跑到一半改速度会让弧长积分断裂，轨迹出现不连续跳变。
// ══════════════════════════════════════════════════════════════════

@MainActor
final class SessionController: ObservableObject {

    enum Phase: String {
        case idle       = "空闲"
        case preparing  = "预置中"
        case prepared   = "已预置"
        case running    = "运行中"
        case paused     = "已暂停"
        case stopped    = "已停止"
        case cleaned    = "已清理"
        case failed     = "异常"

        var isActive: Bool { [.preparing, .prepared, .running, .paused].contains(self) }
    }

    // MARK: - 面板参数（滑块）

    /// ★ 速度的**唯一**真值来源。
    ///
    /// ⚠️⚠️ 绝不能写成 `@Published var speedKmh { didSet { speedKmh = … } }`
    ///    —— 那样会**无限递归直到爆栈**（2026-10-13 实测崩溃，
    ///    诊断报告里是 `Thread stack size exceeded due to excessive recursion`，
    ///    递归深度 87059 帧，全部落在 `speedKmh.setter` ↔ `speedKmh.didset` 之间，
    ///    栈底是 `SpeedPanel.slider` 的 Binding setter）。
    ///
    ///    原因：`@Published` 把 setter 包成了 `Published.withMutation`，
    ///    Swift「在同一属性的观察器里赋值不再触发自己」这条保护因此失效，
    ///    赋值会重新进回 didSet，无限循环。
    ///
    ///    正解：**在写入侧夹紧一次**，存进一个不做任何观察的私有存储。
    @Published private var speedStorage: Double = 10.0

    /// 目标速度 km/h。定义域永远是 R3/R4 判定线 [6, 17]。
    var speedKmh: Double {
        get { speedStorage }
        set { speedStorage = min(max(newValue.isFinite ? newValue : Rules.vMin,
                                     Rules.speedRange.lowerBound),
                                 Rules.speedRange.upperBound) }
    }

    @Published var targetDistanceM: Double = 3000
    @Published var sampleRate: Double = 1.0          // ★ 默认 1 Hz，不是越高越好（§3.5）
    @Published var noise: NoiseLevel = .realistic
    /// 滑块映射：默认配速线性（§5.2）
    @Published var paceLinear: Bool = true

    // MARK: - 预览

    /// 松手后由侧车回填的精确值；为 nil 表示还没问过侧车。
    @Published private var lastEstimate: EstimateResult?
    var exact: EstimateResult? {
        guard let r = lastEstimate, r.speedKmh == speedKmh, r.distanceM == targetDistanceM,
              r.noise == noise, r.sampleRate == sampleRate else { return nil }
        return r
    }
    /// 本地近似与侧车精确值的差（秒）。> 1 s 要高亮（§5.6）。
    @Published private(set) var driftSeconds: Double = 0

    // MARK: - 会话

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var platform: DevicePlatform = .ios
    @Published private(set) var isInstalling = false
    var canSwitchPlatform: Bool { !isRefreshingDevice && !isSpeedLocked && phase != .stopped && !requiresCleanup }
    private var requiresCleanup = false
    @Published private(set) var deviceConnected = false
    /// 设备名（`iPhone 18,1` 之类）。未连接时为 nil。
    @Published private(set) var deviceName: String?
    /// 上一次 ``device.status`` 的错误文本，刷新失败时显示给用户。
    @Published private(set) var deviceError: String?
    /// ★ 刷新请求是否已发出但还没回来。用来转圈 + 禁用按钮，
    ///    否则用户会连点、刷出一堆并发探测（隧道是**进程级单例**）。
    @Published private(set) var isRefreshingDevice = false
    /// 用户是否点过刷新。没点过时提示语不能说「未检测到」——
    /// 那听起来像设备真的不在，而事实是**我们还没问过**。
    @Published private(set) var hasQueriedDevice = false

    @Published private(set) var progressText = "尚未开始"

    /// ★ 会话进行中的实时读数（1 Hz 更新）。
    ///
    /// 2026-10-15 之前这里挂的是一个 `@Published var tick: (t,lat,lon,s)?`
    /// —— **从来没被赋过值**，是个死字段。而 Python 侧一直在按 1 Hz 发
    /// `tick` / `progress`，事件也一直在进 `apply(_:)`，只是被 `if` 滤掉了。
    /// 两边都不报错，所以这个洞可以潜伏到有人真去读实时数据才发现。
    /// 见 LiveMetrics.swift。
    @Published private(set) var live = LiveMetrics()

    /// 运行中锁滑块（§5.7）。只读，不阻止越界设定，只负责如实预警。
    @Published private(set) var pending: String?
    var isCleaning: Bool { pending == Command.Name.deviceCleanup }
    var isSpeedLocked: Bool { phase.isActive || pending != nil }
    var canPrepare: Bool {
        guard !(platform == .android && requiresCleanup && phase == .failed) else { return false }
        return deviceConnected && !isRefreshingDevice && !isSpeedLocked && route.isRoutable
    }
    var distanceValid: Bool { targetDistanceM.isFinite && targetDistanceM > 0 }
    var canStop: Bool { phase.isActive && !isCleaning && pending != Command.Name.runStop }

    let route: RouteModel
    let sidecar: SidecarClient

    /// 日志出口。MainView 把它接到自己的 LogStore 上 ——
    /// 侧车的消息**一律经过 SessionController** 再出去，
    /// 这样「侧车 → UI」只有一条路径，日志才不会漏。
    var logSink: ((LogEntry) -> Void)?

    init(sidecar: SidecarClient, route: RouteModel) {
        self.sidecar = sidecar
        self.route = route
        // 自己当自己的 delegate：少一层转发，状态也不会分裂成两份
        sidecar.delegate = self

    }

    func bootstrap(platform initial: DevicePlatform? = nil) {
        guard !sidecar.state.isRunning else { return }
        if let initial, canSwitchPlatform { platform = initial }
        sidecar.start()
        guard sidecar.state.isRunning else { return }
        refreshEstimate()
        // 侧车就绪之后只发一次。清理回执本身包含设备快照。
        queryDevice(.deviceCleanup(platform))
    }

    private func log(_ level: LogLevel, _ text: String) {
        logSink?(.now(level, text))
    }

    // MARK: - 预览计算（纯本地，60 fps）

    /// 拖动中用它 —— 不等进程往返（works.md §5.6）。
    struct Preview {
        let paceStr: String
        let naiveStr: String
        let etaStr: String
        let sigmaV: Double
        let span: (lo: Double, hi: Double)
        let color: SafetyColor
        let verdict: [String: String]
        let band2: ClosedRange<Double>?
        let band1: ClosedRange<Double>?
    }

    func preview() -> Preview {
        let dt = 1.0 / max(sampleRate, 0.01)
        let sigma = PreviewMath.sigmaApparent(dt: dt, level: noise)
        let eta = PreviewMath.closedFormEta(distanceM: targetDistanceM, kmh: speedKmh)
        return Preview(
            paceStr: PreviewMath.paceText(PreviewMath.pace(kmh: speedKmh)),
            naiveStr: PreviewMath.durationText(PreviewMath.naiveEta(distanceM: targetDistanceM, kmh: speedKmh)),
            etaStr: PreviewMath.durationText(eta),
            sigmaV: sigma,
            span: PreviewMath.velocitySpan(kmh: speedKmh, sigmaV: sigma),
            color: PreviewMath.color(kmh: speedKmh, sigmaV: sigma),
            verdict: PreviewMath.verdict(distanceM: targetDistanceM, kmh: speedKmh, etaS: eta, sigmaV: sigma),
            band2: PreviewMath.band(sigmaV: sigma, levels: 2),
            band1: PreviewMath.band(sigmaV: sigma, levels: 1)
        )
    }

    /// ★ 滑块 ↔ 配速的双向映射（§5.2）。
    /// 默认配速线性：每一格代表相同的「配速感受」，因为跑步者的心智单位是配速。
    func speedForPace(_ secondsPerKm: Double) -> Double {
        paceLinear ? 3600.0 / secondsPerKm : secondsPerKm
    }

    /// 滑块 0…1 的归一化位置（两种映射共用同一根滑条）。
    /// 映射规则本体在 `PreviewMath`，这里只注入当前开关值。
    func sliderFraction(for speed: Double) -> Double {
        PreviewMath.sliderFraction(for: speed, paceLinear: paceLinear)
    }

    func speedForFraction(_ f: Double) -> Double {
        PreviewMath.speedForFraction(f, paceLinear: paceLinear)
    }

    // MARK: - 侧车交互

    func refreshEstimate() {
        guard distanceValid, sidecar.state.isRunning else { return }
        sidecar.send(.estimate(speed: speedKmh, distance: targetDistanceM,
                               noise: noise, sampleRate: sampleRate))
    }

    func apply(_ result: EstimateResult) {
        guard result.speedKmh == speedKmh, result.distanceM == targetDistanceM,
              result.noise == noise, result.sampleRate == sampleRate else { return }
        lastEstimate = result
        // ★ 差值 > 1 s 是**自检信号**，不是错误（§5.6）
        driftSeconds = abs(result.etaS - PreviewMath.closedFormEta(distanceM: targetDistanceM, kmh: speedKmh))
    }

    func apply(_ ev: SidecarEvent) {
        if ev.event == "error" {
            if isRefreshingDevice && [Command.Name.deviceStatus, Command.Name.deviceInstall, Command.Name.deviceCleanup].contains(ev.command ?? "") {
                finishDeviceQuery(note: ev.message ?? "未能连接设备")
                return
            }
            if ev.code == "injection_degraded" || ev.command == Command.Name.estimate { return }
            if isCleaning && ev.command != Command.Name.deviceCleanup { return }
            fail(ev.message ?? "会话异常，请清理位置")
            return
        }

        if ev.event == "device", let connected = ev.connected {
            hasQueriedDevice = true
            finishDeviceQuery()
            deviceConnected = connected
            deviceName = ev.deviceName
            deviceError = ev.error ?? ev.message
            if let note = ev.message { log(.info, note) }
            route.deviceConnected = connected
            route.deviceLocation = connected ? ev.location : nil
            log(connected ? .success : .info, connected ? "设备已连接" : "未连接，可离线预览")
            if let error = ev.error { log(.warn, error) }

            if platform == .android && !connected && phase.isActive && !isCleaning {
                fail("Android 已断开，请在助手中确认清理，再刷新设备")
                return
            }
            // 会话内部还会发只有 phase 的通知。仅以带设备快照的清理回执为准。
            if let cleared = ev.cleared, isCleaning || connected {
                if cleared {
                    requiresCleanup = false
                    pending = nil
                    live.reset()
                    transition(.cleaned, "已清除模拟定位")
                } else {
                    fail(platform == .android ? "请在手机助手中停止并清理，再刷新重试" : "清理未确认，请重试或运行 panic-clear.sh")
                }
            }
            return
        }
        guard !isCleaning else { return }
        if ev.event == "progress", ev.routePoints != nil, pending == Command.Name.routeSet {
            // 只在路线校验通过后才预置，防止无效路线触发上一次的坐标。
            requiresCleanup = true
            send(.prepare(speed: speedKmh, noise: noise, sampleRate: sampleRate),
                 note: "正在预置起点…")
            return
        }
        if ev.event == "progress", let state = ev.phase {
            switch (pending, state) {
            case (Command.Name.runPrepare, "prepared"): transition(.prepared, "已静置，可以开始")
            case (Command.Name.runStart, "running"),
                 (Command.Name.runResume, "running"): transition(.running, "沿路线推进")
            case (Command.Name.runPause, "paused"): transition(.paused, "位置已暂停")
            case (Command.Name.runStop, "stopped"): stopped()
            default: return
            }
            pending = nil
            return
        }
        if ev.event == "device" {
            if ev.phase == "stopped", phase != .stopped, pending != Command.Name.runStop {
                pending = nil
                stopped()
            } else if ev.phase == "prepared", pending == Command.Name.runPrepare {
                progressText = "起点静置中，约 15 秒"
            }
            return
        }
        // 结束时侧车还会推一次进度，不能因此重新点亮「运行中」。
        if pending != Command.Name.runStop && phase != .stopped && phase != .failed && phase != .cleaned {
            live.ingest(ev)
        }
    }

    private func transition(_ newPhase: Phase, _ text: String) {
        phase = newPhase
        progressText = text
        log(newPhase == .failed ? .error : .info, text)
    }

    private func stopped() {
        live.freeze()
        transition(.stopped, "保留最后位置，请清理")
    }

    private func fail(_ message: String) {
        pending = nil
        live.freeze()
        transition(.failed, message)
    }

    // MARK: - 设备状态刷新

    /// ★ 主动问一次侧车「iPhone 在不在」—— 用户新增的按钮。
    ///
    /// 为什么要这个按钮（`user_found_problem.md` 第 2 条）
    ///     设备是**热插拔**的：用户没插手机时打开 GUI，
    ///     侧车起来那一刻探测不到，之后插上线界面也不会自己变。
    ///     没有这个入口，用户只能重启 GUI —— 而重启的代价比点一下大得多。
    ///
    /// ⚠️ 防连点是必须的，不只是为了 UI 观感：
    ///     RSD 隧道是**进程级单例**，并发探测会互相打架。
    ///     侧车那边共用同一个 bridge，重复 connect 会被去重，
    ///     但按钮连点仍然会刷出一串无意义的请求与日志。
    func selectPlatform(_ next: DevicePlatform) {
        guard canSwitchPlatform, next != platform else { return }
        platform = next
        deviceConnected = false
        deviceName = nil
        deviceError = nil
        route.deviceConnected = false
        route.deviceLocation = nil
        live.reset()
        phase = .idle
        refreshDeviceStatus()
    }

    func installHelper() {
        guard platform == .android, !deviceConnected, canSwitchPlatform, sidecar.state.isRunning else { return }
        queryDevice(Command(command: Command.Name.deviceInstall, platform: .android))
    }

    func refreshDeviceStatus() {
        guard !isRefreshingDevice, !isSpeedLocked else { return }
        if !sidecar.state.isRunning {
            bootstrap()
            return
        }
        queryDevice(.deviceStatus(platform))
    }

    private func queryDevice(_ command: Command) {
        guard sidecar.send(command) else { return }
        isRefreshingDevice = true
        isInstalling = command.command == Command.Name.deviceInstall
        let timeout = isInstalling ? 90 : 30
        // 侧车建连最多 20 秒。为 Python 启动、定位清除与回执传输再留 10 秒。
        refreshTimeoutTask?.cancel()
        refreshTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            self?.finishDeviceQuery(note: "设备连接超时，请解锁手机并重新插线后刷新")
        }
    }

    private var refreshTimeoutTask: Task<Void, Never>?

    private func finishDeviceQuery(note: String? = nil) {
        refreshTimeoutTask?.cancel()
        refreshTimeoutTask = nil
        isRefreshingDevice = false
        isInstalling = false
        if let note {
            hasQueriedDevice = true
            deviceConnected = false
            route.deviceConnected = false
            route.deviceLocation = nil
            deviceError = note
        }
    }

    // MARK: - 会话控制

    private func send(_ command: Command, note: String) {
        pending = command.command
        progressText = note
        if !sidecar.send(command) {
            fail("侧车不可用，请刷新设备并确认定位已清理")
        }
    }

    func prepare() {
        guard !isSpeedLocked else { return }
        live.reset()
        guard canPrepare else { progressText = "请连接设备并绘制路线"; return }
        // 保留用户所画路线，以实际弧长更新面板。缩放、裁剪由用户显式选择。
        // 缩放的浮点尾差不能让恰好 3 km 的 R1 判定翻转。
        if abs(targetDistanceM - route.totalLengthM) > 0.001 || !distanceValid {
            targetDistanceM = route.totalLengthM
        }
        phase = .preparing
        send(.routeSet(route.points.map(\.pair)), note: "正在校验路线…")
    }

    func start() {
        guard phase == .prepared, pending == nil else { return }
        send(Command(command: Command.Name.runStart), note: "正在开始…")
    }

    func pause() {
        guard phase == .running, pending == nil else { return }
        send(Command(command: Command.Name.runPause), note: "正在暂停…")
    }

    func resume() {
        guard phase == .paused, pending == nil else { return }
        send(Command(command: Command.Name.runResume), note: "正在继续…")
    }

    func stop() {
        guard canStop else {
            if !phase.isActive { live.freeze() }
            return
        }
        if pending == Command.Name.routeSet {
            pending = nil
            transition(.idle, "已取消预置")
            return
        }
        send(Command(command: Command.Name.runStop), note: "正在停止…")
    }

    func cleanup() {
        guard !isCleaning else { return }
        if !sidecar.state.isRunning { sidecar.start() }
        send(.deviceCleanup(platform), note: "等待清理确认…")
    }
}

extension SessionController: SidecarClientDelegate {
    func sidecar(_ c: SidecarClient, didReceive event: SidecarEvent) { apply(event) }
    func sidecar(_ c: SidecarClient, didReceive result: EstimateResult) { apply(result) }
    func sidecar(_ c: SidecarClient, didLog entry: LogEntry) { logSink?(entry) }

    func sidecar(_ c: SidecarClient, didChangeState state: SidecarClient.State) {
        switch state {
        case .running: log(.success, "侧车已连接，可离线预览")
        case .starting: log(.info, "正在启动侧车…")
        case .stopped: log(.info, "侧车已关闭")
        case .failed(let message):
            finishDeviceQuery(note: message)
            fail("侧车断开，请刷新并确认定位已清理")
            log(.error, message)
        }
    }
}
