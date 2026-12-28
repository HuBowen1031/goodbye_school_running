import XCTest
import SwiftUI
import MapKit
import ScreenCaptureKit
@testable import VRunApp

/// 真正启动 Python 侧车，只有 iPhone 由测试替身接管。
@MainActor
final class SessionFlowTests: XCTestCase {
    private func waitFor(_ label: String, _ condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(6)
        while !condition() {
            if ContinuousClock.now >= limit {
                XCTFail("等待超时：\(label)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func testClient(audit: URL? = nil) -> SidecarClient {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var arguments = ["tests/sidecar_stub.py"]
        if let audit { arguments.append(audit.path) }
        return SidecarClient(repoRoot: root, arguments: arguments)
    }

    func testRealSidecarRoundTripAndSecondRun() async throws {
        let client = testClient()
        defer { client.stop() }
        let route = RouteModel()
        let session = SessionController(sidecar: client, route: route)
        session.speedKmh = 14
        session.sampleRate = 5
        session.noise = .off
        session.targetDistanceM = 5000
        session.bootstrap()
        try await waitFor("设备状态和预览") { session.deviceConnected && session.exact != nil }
        XCTAssertEqual(session.exact?.distanceM, 5000)
        XCTAssertEqual(session.exact?.sigmaV, 0)
        session.targetDistanceM = 1000
        XCTAssertNil(session.exact, "不能沿用之前距离的精确值")

        route.add(GeoPoint(lat: 30, lon: 104))
        route.add(GeoPoint(lat: 30.0001, lon: 104))
        for run in 1...2 {
            XCTAssertTrue(session.canPrepare)
            session.prepare()
            XCTAssertTrue(session.isSpeedLocked)
            session.start()
            XCTAssertEqual(session.phase, .preparing)
            try await waitFor("已静置") { session.phase == .prepared }
            XCTAssertTrue(session.deviceConnected, "单独的会话通知不能清空连接状态")
            XCTAssertEqual(session.live.coordinate?.lat, 30)
            XCTAssertEqual(session.live.coordinate?.lon, 104)
            XCTAssertEqual(session.targetDistanceM, route.totalLengthM)
            session.start()
            try await waitFor("实时进度") { session.phase == .running && session.live.elapsedS > 0.15 }
            XCTAssertEqual(session.live.sampleRate, 5)
            XCTAssertEqual(session.live.sigmaV, 0)
            XCTAssertGreaterThan(session.live.vTargetKmh, 10)
            if run == 1 {
                session.pause()
                try await waitFor("暂停") { session.phase == .paused }
                XCTAssertTrue(session.isSpeedLocked)
                let elapsed = session.live.elapsedS
                try await Task.sleep(for: .milliseconds(700))
                XCTAssertEqual(session.live.elapsedS, elapsed)
                session.resume()
                try await waitFor("恢复") { session.live.elapsedS > elapsed }
                XCTAssertLessThan(session.live.elapsedS - elapsed, 0.5, "暂停时间不参与积分")
                session.stop()
                try await waitFor("停止") { session.phase == .stopped }
                XCTAssertFalse(session.live.isLive)
                XCTAssertNotNil(session.live.coordinate)
            } else {
                try await waitFor("自然到达") { session.phase == .stopped }
                XCTAssertEqual(session.live.walkedM, route.totalLengthM, accuracy: 0.01)
            }
            session.cleanup()
            XCTAssertTrue(session.isCleaning)
            XCTAssertNotEqual(session.phase, .cleaned)
            try await waitFor("确认清理") { session.phase == .cleaned }
            XCTAssertNil(session.live.coordinate)
            XCTAssertTrue(session.deviceConnected)
        }
    }

    func testAndroidSwitchKeepsRouteAndProtectsCleanup() async throws {
        let client = testClient()
        defer { client.stop() }
        let route = RouteModel()
        route.add(GeoPoint(lat: 30, lon: 104))
        route.add(GeoPoint(lat: 30.001, lon: 104))
        let session = SessionController(sidecar: client, route: route)
        session.bootstrap()
        try await waitFor("初次连接") { session.deviceConnected }
        session.selectPlatform(.android)
        XCTAssertFalse(session.deviceConnected)
        try await waitFor("Android 连接") { session.deviceName == "Android 测试机" }
        XCTAssertEqual(route.points.count, 2)
        session.prepare()
        try await waitFor("预置") { session.phase == .prepared }
        session.selectPlatform(.ios)
        XCTAssertEqual(session.platform, .android)
        session.stop()
        try await waitFor("停止") { session.phase == .stopped }
        XCTAssertFalse(session.canSwitchPlatform)
        session.cleanup()
        try await waitFor("清理") { session.phase == .cleaned }
        session.selectPlatform(.ios)
        try await waitFor("返回 iPhone") { session.deviceName == "测试设备" }
        XCTAssertEqual(session.platform, .ios)
        XCTAssertTrue(session.canPrepare)
    }

    private func mapView(in view: NSView) -> PenMapView? {
        if let map = view as? PenMapView { return map }
        for child in view.subviews {
            if let found = mapView(in: child) { return found }
        }
        return nil
    }

    private struct DrawingView: View {
        @ObservedObject var route: RouteModel
        var fitRequest = 0
        var currentPosition: GeoPoint?

        var body: some View {
            RouteCanvas(isPenActive: true, route: route, currentPosition: currentPosition,
                        fitRequest: fitRequest, onPick: route.add)
        }
    }

    func testMapCoordinateReferencePointsAndBypass() {
        // 对照 geo.py 的江安、望江和北京参考值，正反向分别验算。
        let pairs = [
            (30.56016929447, 103.99550627764, 30.557533, 103.997792),
            (30.63062713469, 104.08231161786, 30.628212, 104.084842),
            (39.9163, 116.3972, 39.917704, 116.403444)
        ]
        for (lat, lon, mapLat, mapLon) in pairs {
            let gps = GeoPoint(lat: lat, lon: lon)
            let display = MapCoordinates.gcj02.toMap(gps)
            XCTAssertEqual(display.lat, mapLat, accuracy: 0.000001)
            XCTAssertEqual(display.lon, mapLon, accuracy: 0.000001)
            let decoded = MapCoordinates.gcj02.toGPS(GeoPoint(lat: mapLat, lon: mapLon))
            XCTAssertEqual(decoded.lat, gps.lat, accuracy: 0.000001)
            XCTAssertEqual(decoded.lon, gps.lon, accuracy: 0.000001)
            XCTAssertEqual(MapCoordinates.wgs84.toMap(gps), gps)
            XCTAssertEqual(MapCoordinates.wgs84.toGPS(gps), gps)
        }
        let london = GeoPoint(lat: 51.5074, lon: -0.1278)
        XCTAssertEqual(MapCoordinates.gcj02.toMap(london), london)
        XCTAssertEqual(MapCoordinates.gcj02.toGPS(london), london)
    }

    func testMapClickToDeviceAndBack() async throws {
        let audit = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let client = testClient(audit: audit)
        let route = RouteModel()
        let session = SessionController(sidecar: client, route: route)
        let host = NSHostingView(rootView: DrawingView(route: route))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            client.stop()
            try? FileManager.default.removeItem(at: audit)
        }
        session.bootstrap()
        try await waitFor("侧车和地图就绪") {
            session.deviceConnected && self.mapView(in: host)?.penHandler != nil
        }
        let map = try XCTUnwrap(mapView(in: host))
        let field = CLLocationCoordinate2D(latitude: 30.628212, longitude: 104.084842)
        map.setRegion(MKCoordinateRegion(center: field, latitudinalMeters: 700, longitudinalMeters: 800),
                      animated: false)
        let origin = map.convert(field, toPointTo: map)
        map.penHandler?(origin)
        map.penHandler?(CGPoint(x: origin.x + 100, y: origin.y + 50))
        try await waitFor("折线和起点") { !map.overlays.isEmpty && route.isRoutable }
        let line = try XCTUnwrap(map.overlays.first as? MKPolyline)
        func check(_ coordinate: CLLocationCoordinate2D) {
            XCTAssertEqual(coordinate.latitude, field.latitude, accuracy: 0.000001)
            XCTAssertEqual(coordinate.longitude, field.longitude, accuracy: 0.000001)
        }
        check(line.points()[0].coordinate)
        check(try XCTUnwrap(map.annotations.first { $0 is RouteCanvas.DeviceAnnotation }).coordinate)
        session.prepare()
        try await waitFor("预置") { session.phase == .prepared }
        let calls = try String(contentsOf: audit, encoding: .utf8).split(separator: "\n")
        let sent = try XCTUnwrap(calls.first { $0.hasPrefix("set ") }).split(separator: " ")
        XCTAssertEqual(try XCTUnwrap(Double(sent[1])), 30.63062713, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(Double(sent[2])), 104.08231162, accuracy: 0.000001)
        host.rootView.currentPosition = try XCTUnwrap(session.live.coordinate)
        try await waitFor("设备位置回显") {
            map.annotations.contains { $0 is RouteCanvas.CurrentPositionAnnotation }
        }
        let marker = try XCTUnwrap(map.annotations.first { $0 is RouteCanvas.CurrentPositionAnnotation })
        check(marker.coordinate)
        // 同一橙色标记在后续 tick 走坐标更新分支，也必须按底图显示。
        host.rootView.currentPosition = route.points[1]
        try await waitFor("移动标记和折线终点对齐") {
            let pixel = map.convert(marker.coordinate, toPointTo: map)
            return abs(pixel.x - origin.x - 100) < 0.5 && abs(pixel.y - origin.y - 50) < 0.5
        }
        session.cleanup()
        try await waitFor("清理回执") { session.phase == .cleaned }
    }

    func testDrawingKeepsViewportUntilExplicitFit() async throws {
        let route = RouteModel()
        let host = NSHostingView(rootView: DrawingView(route: route))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await waitFor("钢笔视图就绪") { self.mapView(in: host)?.penHandler != nil }
        let map = try XCTUnwrap(mapView(in: host))
        map.setRegion(MKCoordinateRegion(center: .init(latitude: 30.55, longitude: 104),
                                         span: .init(latitudeDelta: 0.01, longitudeDelta: 0.01)),
                      animated: false)
        let original = map.visibleMapRect
        func checkViewport() {
            let rect = map.visibleMapRect
            let tolerance = original.width / map.bounds.width * 0.5
            XCTAssertEqual(rect.width, original.width, accuracy: tolerance)
            XCTAssertEqual(rect.height, original.height, accuracy: tolerance)
            XCTAssertEqual(rect.midX, original.midX, accuracy: tolerance)
            XCTAssertEqual(rect.midY, original.midY, accuracy: tolerance)
        }
        func waitForPoints(_ count: Int) async throws {
            try await waitFor("重绘 \(count) 个点") {
                map.annotations.filter { $0 is RouteCanvas.PointAnnotation }.count == count
            }
            checkViewport()
        }
        for (index, point) in [CGPoint(x: 180, y: 240), CGPoint(x: 230, y: 260),
                               CGPoint(x: 300, y: 340)].enumerated() {
            map.penHandler?(point)
            try await waitForPoints(index + 1)
        }
        route.undo()
        try await waitForPoints(2)
        route.undo()
        try await waitForPoints(1)
        map.penHandler?(CGPoint(x: 270, y: 260))
        try await waitForPoints(2)
        host.rootView.fitRequest += 1
        try await waitFor("手动显示全程") { map.visibleMapRect.width < original.width * 0.5 }
    }

    func testWindowUpdatesRouteWhenVertexCountIsUnchanged() async throws {
        let client = testClient()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 820),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: MainView(sidecar: client))
        window.title = "VRun"
        window.contentView = host
        window.center()
        if ProcessInfo.processInfo.environment["VRUN_LAYOUT_DIR"] != nil {
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.orderFrontRegardless()
        } else {
            window.orderFront(nil)
        }
        defer {
            window.orderOut(nil)
            window.contentView = nil
            client.stop()
        }
        try await waitFor("窗口启动") { (client.delegate as? SessionController)?.deviceConnected == true }
        let session = try XCTUnwrap(client.delegate as? SessionController)
        let map = try XCTUnwrap(mapView(in: host))
        func snapshot(_ name: String) async throws {
            guard let directory = ProcessInfo.processInfo.environment["VRUN_LAYOUT_DIR"] else { return }
            try await Task.sleep(for: .milliseconds(name == "idle" ? 1200 : 3800))
            // 仅截取当前测试创建的窗口，包含 MapKit 的独立渲染图层。
            let available = try await SCShareableContent.currentProcess
            let ownWindow = try XCTUnwrap(available.windows.first { $0.windowID == window.windowNumber })
            let filter = SCContentFilter(desktopIndependentWindow: ownWindow)
            let config = SCStreamConfiguration()
            config.width = Int(ownWindow.frame.width * 2)
            config.height = Int(ownWindow.frame.height * 2)
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let shot = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let image = NSBitmapImageRep(cgImage: shot)
            try image.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
        window.appearance = NSAppearance(named: .aqua)
        try await snapshot("idle")
        let route = session.route
        route.add(GeoPoint(lat: 30.555, lon: 103.991))
        route.add(GeoPoint(lat: 30.5553, lon: 103.9906))
        route.add(GeoPoint(lat: 30.5557, lon: 103.9908))
        route.add(GeoPoint(lat: 30.5559, lon: 103.9914))
        route.add(GeoPoint(lat: 30.5556, lon: 103.9917))
        route.add(GeoPoint(lat: 30.5552, lon: 103.99155))
        try await waitFor("初始折线") { !map.overlays.isEmpty }
        let initial = try XCTUnwrap(map.overlays.first?.boundingMapRect.width)
        XCTAssertTrue(route.scaled(to: 3000))
        try await waitFor("缩放后的折线") { (map.overlays.first?.boundingMapRect.width ?? 0) > 8 * initial }
        XCTAssertTrue(map.annotations.contains { $0 is RouteCanvas.DeviceAnnotation })
        session.prepare()
        try await waitFor("预置") { session.phase == .prepared }
        session.start()
        try await waitFor("更新进度") { session.live.elapsedS > 0.5 }
        XCTAssertTrue(map.annotations.contains { $0 is RouteCanvas.CurrentPositionAnnotation })
        try await snapshot("running")
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 900, height: 600))
        try await waitFor("缩小窗口后整条路线仍在地图可见范围内") {
            guard map.bounds.width < 600, let bounds = map.overlays.first?.boundingMapRect else { return false }
            let frame = map.convert(MKCoordinateRegion(bounds), toRectTo: map)
            return frame.minX > 20 && frame.maxX < map.bounds.width - 20 &&
                   frame.minY > 90 && frame.maxY < map.bounds.height - 215
        }
        try await snapshot("small")
        session.cleanup()
        try await waitFor("紧急清理") { session.phase == .cleaned }
    }

    func testFailedClearNeverShowsSuccess() throws {
        let session = SessionController(sidecar: SidecarClient(repoRoot: URL(fileURLWithPath: ".")),
                                        route: RouteModel())
        let data = Data(#"{"event":"device","connected":true,"cleared":false,"error":"通道断开"}"#.utf8)
        session.apply(try JSONDecoder().decode(SidecarEvent.self, from: data))
        XCTAssertEqual(session.phase, .failed)
        XCTAssertTrue(session.progressText.contains("未确认"))
    }

    func testTrimAndScaleKeepAnchor() {
        let route = RouteModel()
        let start = GeoPoint(lat: 30, lon: 104)
        let turn = GeoPoint(lat: 30.001, lon: 104)
        route.add(start)
        route.add(turn)
        route.add(GeoPoint(lat: 30.001, lon: 104.001))
        XCTAssertTrue(route.trim(to: 150))
        XCTAssertEqual(route.points[0], start)
        XCTAssertEqual(route.points[1], turn)
        XCTAssertEqual(route.totalLengthM, 150, accuracy: 0.001)
        XCTAssertFalse(route.trim(to: 200))
        XCTAssertTrue(route.scaled(to: 15_000))
        XCTAssertEqual(route.totalLengthM, 15_000, accuracy: 0.001)
        XCTAssertEqual(route.points[0].pair, [30, 104])
        XCTAssertFalse(route.scaled(to: .infinity))
    }
}
