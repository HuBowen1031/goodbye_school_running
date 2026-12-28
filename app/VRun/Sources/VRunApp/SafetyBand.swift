import SwiftUI

/// 两个区间与上方滑块共用横轴。绿区为空时保留黄色和红色的原意。
struct SafetyBand: View {
    let speed: Double
    let sigmaV: Double
    let band1: ClosedRange<Double>?
    let band2: ClosedRange<Double>?
    let paceLinear: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("噪声安全带").font(.headline)
                Spacer()
                Text(String(format: "σ %.2f km/h", sigmaV))
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                let width = geo.size.width
                let x = fraction(speed) * width
                ZStack(alignment: .leading) {
                    Color.riskRed.opacity(0.76)
                    if let band1 { segment(band1, width: width, color: .warnYellow) }
                    if let band2 { segment(band2, width: width, color: .safeGreen) }
                }
                .clipShape(Capsule())
                .overlay(alignment: .leading) {
                    Capsule().fill(.primary)
                        .frame(width: 4, height: 18)
                        .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)).padding(-1.5))
                        .offset(x: min(max(x - 2, 0), max(0, width - 4)))
                }
            }
            .frame(height: 9).padding(.vertical, 4)
            HStack(spacing: 14) {
                legend(.safeGreen, "2σ 内")
                legend(.warnYellow, "仅 1σ 内")
                legend(.riskRed, "可能越界")
            }
            if band2 == nil {
                Text("当前没有满足 2σ 的速度区间，可降低采样率或噪声。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help("按相邻坐标推算速度。绿色在 2σ 波动下仍落在 6–17 km/h，橙色仅满足 1σ。")
    }

    private func fraction(_ v: Double) -> CGFloat {
        CGFloat(PreviewMath.sliderFraction(for: min(max(v, Rules.vMin), Rules.vMax), paceLinear: paceLinear))
    }

    private func segment(_ band: ClosedRange<Double>, width: CGFloat, color: Color) -> some View {
        let start = fraction(band.lowerBound) * width
        return color.frame(width: max(fraction(band.upperBound) * width - start, 0))
            .offset(x: start)
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
    }
}
