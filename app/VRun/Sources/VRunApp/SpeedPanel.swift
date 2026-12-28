import SwiftUI

struct SpeedPanel: View {
    @ObservedObject var session: SessionController
    @State private var showDetails = false

    var body: some View {
        let p = session.preview()
        VStack(alignment: .leading, spacing: 18) {
            speed(p)
            Divider()
            parameters
            Divider()
            SafetyBand(speed: session.speedKmh, sigmaV: p.sigmaV, band1: p.band1,
                       band2: p.band2, paceLinear: session.paceLinear)
            if session.distanceValid { diagnostics(p) }
        }
    }

    private func speed(_ p: SessionController.Preview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("目标速度").font(.headline)
                Spacer()
                Picker("滑块刻度", selection: $session.paceLinear) {
                    Text("配速轴").tag(true)
                    Text("速度轴").tag(false)
                }
                .labelsHidden().pickerStyle(.segmented)
                .controlSize(.small).frame(width: 124)
                .disabled(session.isSpeedLocked)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.1f", session.speedKmh))
                    .font(.system(size: 36, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("km/h").foregroundStyle(.secondary)
                Spacer()
                Text(p.paceStr)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("/km").foregroundStyle(.secondary)
            }
            .lineLimit(1)
            VStack(spacing: 4) {
                Slider(value: Binding(
                    get: { session.sliderFraction(for: session.speedKmh) },
                    set: { session.speedKmh = (session.speedForFraction($0) * 10).rounded() / 10 }
                ), in: 0...1)
                .accessibilityLabel("目标速度")
                .accessibilityValue(String(format: "%.1f 公里每小时", session.speedKmh))
                HStack {
                    Text(session.paceLinear ? "10:00 /km" : "6 km/h")
                    Spacer()
                    Text(session.paceLinear ? "3:32 /km" : "17 km/h")
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(session.isSpeedLocked)
            HStack(spacing: 5) {
                ForEach([7.0, 8.5, 10, 12, 14, 16.5], id: \.self) { speed in
                    PresetButton(text: String(format: "%g", speed),
                                 selected: abs(session.speedKmh - speed) < 0.05) {
                        session.speedKmh = speed
                    }
                }
            }
            .disabled(session.isSpeedLocked)
        }
    }

    private var parameters: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text("目标距离").font(.headline)
                Spacer()
                TextField("米数", value: $session.targetDistanceM,
                          format: .number.grouping(.never).precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 97)
                    .accessibilityLabel("目标距离，米")
                Text("米").foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                ForEach([3, 5, 10, 15], id: \.self) { km in
                    let meters = Double(km * 1000)
                    PresetButton(text: "\(km) km", selected: abs(session.targetDistanceM - meters) < 1) {
                        session.targetDistanceM = meters
                    }
                }
            }
            if !session.distanceValid {
                Text("请输入大于 0 的米数").font(.callout).foregroundStyle(Color.riskRed)
            }
            selection("采样率", values: [0.5, 1, 2, 5], binding: $session.sampleRate) {
                String(format: "%g Hz", $0)
            }
            selection("定位噪声", values: NoiseLevel.allCases, binding: $session.noise) { $0.label }
        }
        .disabled(session.isSpeedLocked)
    }

    private func selection<T: Hashable>(_ title: String, values: [T], binding: Binding<T>,
                                        label: @escaping (T) -> String) -> some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 56, alignment: .leading)
            HStack(spacing: 2) {
                ForEach(values, id: \.self) { value in
                    let selected = binding.wrappedValue == value
                    Button {
                        binding.wrappedValue = value
                    } label: {
                        Text(label(value))
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .lineLimit(1).minimumScaleFactor(0.9)
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .background(selected ? Color(nsColor: .controlBackgroundColor) : .clear,
                                        in: .rect(cornerRadius: 6))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title + " " + label(value))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3).background(.primary.opacity(0.07), in: .rect(cornerRadius: 9))
        }
        .disabled(session.isSpeedLocked)
    }

    private func diagnostics(_ p: SessionController.Preview) -> some View {
        let verdict = session.exact?.verdict ?? p.verdict
        let eta = session.exact?.etaStr ?? p.etaStr
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                Metric(title: "预计用时", value: eta)
                Metric(title: "匀速用时", value: p.naiveStr)
            }
            .help("按目标距离预览。预计用时包含起步和速度变化，真机按实际时间运行。")
            if session.exact != nil && session.driftSeconds > 1 {
                Text(String(format: "与本地预览相差 %.1f 秒，已采用积分结果", session.driftSeconds))
                    .font(.callout).foregroundStyle(Color.warnYellow)
            }
            DisclosureGroup(isExpanded: $showDetails) {
                VStack(alignment: .leading, spacing: 9) {
                    LabeledContent("预计用时来源", value: session.exact == nil ? "本地估算" : "积分校验")
                    LabeledContent("2σ 速度范围", value: String(format: "%.1f – %.1f km/h", p.span.lo, p.span.hi))
                    ForEach(Array(["距离 ≥ 3 km", "距离 ≤ 15 km", "速度 ≥ 6 km/h",
                                   "速度 ≤ 17 km/h", "用时 ≤ 2 小时"].enumerated()), id: \.offset) { i, name in
                        let key = "R\(i + 1)"
                        let outcome = verdict[key] ?? ""
                        HStack {
                            Text("\(key)  \(name)")
                            Spacer()
                            if outcome == "✓" {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.safeGreen)
                                    .accessibilityLabel("通过")
                            } else {
                                Text(outcome).foregroundStyle(outcome.hasPrefix("✗") ? Color.riskRed : Color.warnYellow)
                            }
                        }
                    }
                }
                .font(.callout).padding(.top, 8)
            } label: {
                HStack {
                    Text("规则预览").fontWeight(.medium)
                    Spacer()
                    Text("\(verdict.values.filter { $0 == "✓" }.count) / 5 通过")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}
