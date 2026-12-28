import Foundation

// ══════════════════════════════════════════════════════════════════
//  Models.swift —— IPC 消息的 Codable 结构
//
//  ⚠️ 这些字段名必须与 `src/vrun/ipc.py` **逐字对应**。
//     改任何一边都要改另一边 —— 否则失败会表现为「字段全是 nil」，
//     而 JSON 解码错误通常只报一句 typeMismatch，极难定位。
//
//  权威定义见 works.md §4.2；实现见 docs/file-manifest.md §4.3.1。
// ══════════════════════════════════════════════════════════════════

// MARK: - 噪声档位（works.md §3.4）

/// 与 Python 侧 `GPSNoise.LEVELS` 的键一一对应。
/// **中文只出现在 SwiftUI 层**，不进入协议 —— 避免同一份中文字符串散落两侧。
enum NoiseLevel: String, Codable, CaseIterable, Identifiable {
    case off, realistic, harsh

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off:       return "关"
        case .realistic: return "真实"
        case .harsh:     return "严苛"
        }
    }

    /// 相对基准噪声的缩放系数（Python 侧同名常量）。
    var scale: Double {
        switch self {
        case .off:       return 0.0
        case .realistic: return 1.0
        case .harsh:     return 1.5
        }
    }
}

// MARK: - 命令（GUI → 侧车）

enum DevicePlatform: String, Codable {
    case ios, android
    var label: String { self == .ios ? "iPhone" : "Android" }
}

/// 一条发往侧车的命令。`command` 字段是分派键。
struct Command: Encodable {
    let command: String
    var speed: Double?
    var distance: Double?
    var noise: NoiseLevel?
    var sampleRate: Double?
    var seed: Int?
    var points: [[Double]]?
    var platform: DevicePlatform?

    enum Name {
        static let routeSet      = "route.set"
        static let runPrepare    = "run.prepare"
        static let runStart      = "run.start"
        static let runPause      = "run.pause"
        static let runResume     = "run.resume"
        static let runStop       = "run.stop"
        static let deviceCleanup = "device.cleanup"
        static let deviceStatus  = "device.status"
        static let deviceInstall = "device.install"
        static let estimate      = "estimate"
    }

    // Python 直接在消息顶层取参数，所有命令共用同一套字段和单位。
    enum CodingKeys: String, CodingKey {
        case command, speed, distance, noise, seed, points, platform
        case sampleRate = "sample_rate"
    }

    static func estimate(speed: Double, distance: Double,
                         noise: NoiseLevel, sampleRate: Double, seed: Int = 0) -> Command {
        Command(command: Name.estimate, speed: speed, distance: distance,
                noise: noise, sampleRate: sampleRate, seed: seed)
    }

    static func prepare(speed: Double, noise: NoiseLevel, sampleRate: Double) -> Command {
        Command(command: Name.runPrepare, speed: speed, noise: noise,
                sampleRate: sampleRate, seed: 0)
    }

    static func deviceStatus(_ platform: DevicePlatform = .ios) -> Command { Command(command: Name.deviceStatus, platform: platform) }
    static func deviceCleanup(_ platform: DevicePlatform = .ios) -> Command { Command(command: Name.deviceCleanup, platform: platform) }

    static func routeSet(_ points: [[Double]]) -> Command {
        Command(command: Name.routeSet, points: points)
    }
}

// MARK: - 事件（侧车 → GUI）

/// 侧车发回的 `estimate.result`。
///
/// 字段与 `ipc.py::_handle_estimate` 的 event() 一一对应。
struct EstimateResult: Decodable, Equatable {
    let speedKmh: Double
    let distanceM: Double
    let noiseLevel: String
    let sampleRate: Double

    let paceSPerKm: Double
    let paceStr: String
    let etaNaiveS: Double
    let etaS: Double
    let etaClosedFormS: Double
    let etaStr: String

    let sigmaV: Double
    let band1Sigma: [Double]?
    let band2Sigma: [Double]?
    let safety: String
    let vLo: Double
    let vHi: Double
    let clampEnabled: Bool
    let verdict: [String: String]

    enum CodingKeys: String, CodingKey {
        case speedKmh = "speed_kmh"
        case distanceM = "distance_m"
        case noiseLevel = "noise_level"
        case sampleRate = "sample_rate"
        case paceSPerKm = "pace_s_per_km"
        case paceStr = "pace_str"
        case etaNaiveS = "eta_naive_s"
        case etaS = "eta_s"
        case etaClosedFormS = "eta_closed_form_s"
        case etaStr = "eta_str"
        case sigmaV = "sigma_v"
        case band1Sigma = "band_1sigma"
        case band2Sigma = "band_2sigma"
        case safety
        case vLo = "v_lo"
        case vHi = "v_hi"
        case clampEnabled = "clamp_enabled"
        case verdict
    }

    var noise: NoiseLevel { NoiseLevel(rawValue: noiseLevel) ?? .realistic }
    var color: SafetyColor { SafetyColor(rawValue: safety) ?? .red }
}

/// 安全带三级判定（works.md §5.3）。
enum SafetyColor: String {
    case green, yellow, red

    var label: String {
        switch self {
        case .green:  return "安全"
        case .yellow: return "临界"
        case .red:    return "风险"
        }
    }
}

/// 侧车发回的通用事件。
///
/// ⚠️ 字段名与 `src/vrun/device.py::DeviceStatus.as_event()` **逐字对应**。
///    漏解一个字段不会报错，只会「那个值永远是 nil」——
///    这正是绿圈一直不出现的原因（见 `user_found_problem.md` 第 1 条）。
struct SidecarEvent: Decodable {
    let event: String
    let code: String?
    let message: String?
    let hint: String?
    let command: String?
    let routePoints: Int?
    let cleared: Bool?
    let connected: Bool?
    let ddiMounted: Bool?
    let tunnelUp: Bool?
    let streaming: Bool?
    let deviceName: String?
    let iosVersion: String?
    let phase: String?
    let injected: Int?
    let dropped: Int?
    let error: String?
    /// ★ 上一次成功注入的位置 —— 地图上那个绿圈就画在这里。
    ///
    /// 为 `nil` 有两种含义，**都不能编一个假位置顶上**：
    ///   · 从没注入过（设备刚连上）
    ///   · 刚 `clear()` 过，设备已回到真实 GPS，而真实位置读不到
    ///     （pymobiledevice3 没有读取设备定位的 API）
    /// 两种情况下 GUI 都应退回「由用户点第一个点当起点」。
    let lat: Double?
    let lon: Double?

    // MARK: - 实时指标（`tick` / `progress`）
    //
    //  ⚠️ 2026-10-15 才补上的一组字段。**在补上之前它们一直在被丢掉**：
    //     Python 侧按 1 Hz 发，`Decodable` 也成功（缺的字段不算错），
    //     于是「协议没对上」这件事可以潜伏很久而不报任何错。
    //     载荷形状由 `tests/golden/session_events.json` 锁死，
    //     两侧同时红 —— 见 LiveMetrics.swift 与 test_session_golden.py。

    /// 已用时（秒）
    let t: Double?
    /// 沿路线已走弧长（米）
    let s: Double?
    /// 路线全长（米）。只有 `progress` 带，`tick` 不带。
    let targetM: Double?
    /// 剖面目标速度（km/h）
    let vTarget: Double?
    /// 本段实际速度（km/h，含噪声位移的影响）
    let vActual: Double?
    /// 表观速度 1σ（km/h）。**只有实时 `progress` 带** ——
    /// 会话摘要（prepare/start/stop 的应答）不带，用它区分两者。
    let sigmaV: Double?
    /// 采样率（Hz）
    let sampleRate: Double?

    enum CodingKeys: String, CodingKey {
        case event, code, message, hint
        case connected, cleared, command
        case routePoints = "route_points"
        case ddiMounted = "ddi_mounted"
        case tunnelUp = "tunnel_up"
        case streaming
        case deviceName = "device_name"
        case iosVersion = "ios_version"
        case phase
        case injected, dropped, error
        case lat, lon
        case t, s
        case targetM = "target_m"
        case vTarget = "v_target"
        case vActual = "v_actual"
        case sigmaV = "sigma_v"
        case sampleRate = "sample_rate"
    }

    /// 设备报出的位置。**两个都必须有**才算有效 ——
    /// 只给一个（经度缺省 0）会落到几内亚湾外海，比没有更糟。
    var location: GeoPoint? {
        guard let lat, let lon else { return nil }
        return GeoPoint(lat: lat, lon: lon)
    }
}

// MARK: - 坐标

/// 地图上的一个点。经纬度 + 名字，够 RouteCanvas 与 Sidecar 两条线共用。
struct GeoPoint: Codable, Identifiable, Equatable {
    var id = UUID()
    var lat: Double
    var lon: Double
    var title: String?

    init(lat: Double, lon: Double, title: String? = nil) {
        self.lat = lat
        self.lon = lon
        self.title = title
    }

    var pair: [Double] { [lat, lon] }   // route.set 与路线文件都使用纬度在前
}

/// 仅用于地图输入和图层显示。路线模型、里程计算与设备通信统一使用 WGS-84。
/// 公式、适用范围与 src/vrun/geo.py 一致。矩形范围无法区分邻国，非高德底图可选原始坐标。
enum MapCoordinates: String {
    case gcj02, wgs84

    private func needsConversion(_ point: GeoPoint) -> Bool {
        self == .gcj02 && (72.004...137.8347).contains(point.lon)
            && (0.8293...55.8271).contains(point.lat)
    }

    /// 将地图落点反算到 GPS 坐标。每次迭代都从原始落点消去当地偏移。
    func toGPS(_ point: GeoPoint) -> GeoPoint {
        guard needsConversion(point) else { return point }
        var gps = point
        for _ in 0..<6 {
            let projected = toMap(gps)
            gps.lat += point.lat - projected.lat
            gps.lon += point.lon - projected.lon
        }
        return gps
    }

    func toMap(_ gps: GeoPoint) -> GeoPoint {
        guard needsConversion(gps) else { return gps }
        let x = gps.lon - 105
        let y = gps.lat - 35
        let pi = Double.pi
        let ripple = 20 * (sin(6 * x * pi) + sin(2 * x * pi))
        var north = -100 + 2 * x + 3 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        north += (ripple + 20 * sin(y * pi) + 40 * sin(y * pi / 3)) * 2 / 3
        north += (160 * sin(y * pi / 12) + 320 * sin(y * pi / 30)) * 2 / 3
        var east = 300 + x + 2 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        east += (ripple + 20 * sin(x * pi) + 40 * sin(x * pi / 3)) * 2 / 3
        east += (150 * sin(x * pi / 12) + 300 * sin(x * pi / 30)) * 2 / 3

        let a = 6_378_245.0
        let e2 = 0.00669342162296594323
        let lat = gps.lat * pi / 180
        let m = 1 - e2 * sin(lat) * sin(lat)
        let radius = a / sqrt(m)
        var result = gps
        result.lat += north * 180 / (radius * (1 - e2) / m * pi)
        result.lon += east * 180 / (radius * cos(lat) * pi)
        return result
    }
}

// MARK: - 日志（草图左下面板）

/// 一条日志。`day` 单独存一份，让「按天筛选」不必去解析时间字符串。
enum LogLevel: String, Codable, CaseIterable {
    case info, success, warn, error, debug

    var label: String {
        switch self {
        case .info:    return "信息"
        case .success: return "成功"
        case .warn:    return "警告"
        case .error:   return "错误"
        case .debug:   return "调试"
        }
    }

    var symbol: String {
        switch self {
        case .info:    return "●"
        case .success: return "✓"
        case .warn:    return "▲"
        case .error:   return "✕"
        case .debug:   return "·"
        }
    }
}

struct LogEntry: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    let level: LogLevel
    let text: String

    /// 本地时区的「天」，形如 2026-10-13。草图要求的按天筛选依赖它。
    var day: String {
        LogEntry.dayFormatter.string(from: date)
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func now(_ level: LogLevel, _ text: String) -> LogEntry {
        LogEntry(date: Date(), level: level, text: text)
    }
}
