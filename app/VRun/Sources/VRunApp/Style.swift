import SwiftUI

extension Color {
    static let safeGreen = Color(nsColor: .systemGreen)
    static let warnYellow = Color(nsColor: .systemOrange)
    static let riskRed = Color(nsColor: .systemRed)

    static func safety(_ c: SafetyColor) -> Color {
        switch c {
        case .green: .safeGreen
        case .yellow: .warnYellow
        case .red: .riskRed
        }
    }

    static func level(_ l: LogLevel) -> Color {
        switch l {
        case .info: .accentColor
        case .success: .safeGreen
        case .warn: .warnYellow
        case .error: .riskRed
        case .debug: .secondary
        }
    }
}

extension View {
    /// 用不透明的底色隔开地图文字，主窗口与深色模式共用系统色。
    func mapPanel(radius: CGFloat = 16) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.96), in: shape)
            .background(.regularMaterial, in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.09)) }
            .shadow(color: .black.opacity(0.15), radius: 9, y: 3)
    }
}

/// 数字与单位分开排，进度变化时保持各列位置稳定。
struct Metric: View {
    let title: String
    let value: String
    var unit: String = ""
    var size: CGFloat = 21

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: size, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if !unit.isEmpty { Text(unit).font(.callout).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.76)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 等宽快选按钮，保留键盘焦点、辅助功能和禁用状态。
struct PresetButton: View {
    let text: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .monospacedDigit()
                .frame(maxWidth: .infinity, minHeight: 26)
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .background(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.055),
                            in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
