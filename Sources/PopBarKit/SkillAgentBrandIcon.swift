import SwiftUI
import PopBarCore
import PopBarDesign

// MARK: - 8 个 AI Agent 的品牌配色与标志性矢量图标

private func hexNSColor(_ hex: UInt32) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: 1
    )
}

private func hexColor(_ hex: UInt32) -> Color {
    Color(nsColor: hexNSColor(hex))
}

extension SkillAgent {
    /// 各 Agent 标志性品牌色（用于矢量图标与状态角标）
    var brandColor: Color {
        switch self {
        case .claudeCode: return hexColor(0xD97757)
        case .codex: return hexColor(0x10A37F)
        case .cursor: return Color(nsColor: NSColor(name: NSColor.Name("popbar.agent.cursor")) { ap in
            let isDark = ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return hexNSColor(isDark ? 0xE2E8F0 : 0x1E293B)
        })
        case .antigravity: return hexColor(0x6366F1)
        case .openCode: return hexColor(0x0F9488)
        case .devin: return hexColor(0x06B6D4)
        case .commandCode: return hexColor(0x2563EB)
        case .pi: return hexColor(0xDB2777)
        }
    }

    var brandSoftColor: Color {
        brandColor.opacity(0.14)
    }
}

/// 纯 SwiftUI 矢量绘制的 8 家 Agent 标志性图标（零外部图片依赖，Retina 清晰）
struct AgentBrandIcon: View, Equatable {
    let agent: SkillAgent
    var size: CGFloat = 16
    var monochrome: Bool = false

    private var tint: Color {
        monochrome ? DS.muted : agent.brandColor
    }

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let s = min(w, h)
            let cx = w / 2
            let cy = h / 2

            switch agent {
            case .claudeCode:
                // Claude 标志性暖橙星爆（10 条放射圆头瓣）
                let rays = 10
                let innerR = s * 0.14
                let outerR = s * 0.45
                for i in 0..<rays {
                    let angle = (Double(i) / Double(rays)) * 2.0 * .pi - .pi / 2.0
                    let wobble: Double = (i % 2 == 0) ? 1.0 : 0.88
                    let p0 = CGPoint(x: cx + cos(angle) * innerR, y: cy + sin(angle) * innerR)
                    let p1 = CGPoint(x: cx + cos(angle) * outerR * wobble, y: cy + sin(angle) * outerR * wobble)
                    var ray = Path()
                    ray.move(to: p0)
                    ray.addLine(to: p1)
                    ctx.stroke(ray, with: .color(tint), style: StrokeStyle(lineWidth: s * 0.115, lineCap: .round))
                }
                let centerDot = Path(ellipseIn: CGRect(x: cx - s * 0.13, y: cy - s * 0.13, width: s * 0.26, height: s * 0.26))
                ctx.fill(centerDot, with: .color(tint))

            case .codex:
                // OpenAI / Codex 六边形交织花瓣环
                let petals = 6
                let r = s * 0.22
                let offset = s * 0.18
                for i in 0..<petals {
                    let a = (Double(i) / Double(petals)) * 2.0 * .pi
                    let px = cx + cos(a) * offset
                    let py = cy + sin(a) * offset
                    let circle = Path(ellipseIn: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
                    ctx.stroke(circle, with: .color(tint), lineWidth: max(1.0, s * 0.085))
                }

            case .cursor:
                // Cursor 3D 等轴棱面箭头徽标
                var top = Path()
                top.move(to: CGPoint(x: cx, y: s * 0.10))
                top.addLine(to: CGPoint(x: s * 0.86, y: s * 0.32))
                top.addLine(to: CGPoint(x: cx, y: s * 0.54))
                top.addLine(to: CGPoint(x: s * 0.14, y: s * 0.32))
                top.closeSubpath()

                var left = Path()
                left.move(to: CGPoint(x: s * 0.14, y: s * 0.32))
                left.addLine(to: CGPoint(x: cx, y: s * 0.54))
                left.addLine(to: CGPoint(x: cx, y: s * 0.90))
                left.addLine(to: CGPoint(x: s * 0.14, y: s * 0.68))
                left.closeSubpath()

                var right = Path()
                right.move(to: CGPoint(x: s * 0.86, y: s * 0.32))
                right.addLine(to: CGPoint(x: s * 0.86, y: s * 0.68))
                right.addLine(to: CGPoint(x: cx, y: s * 0.90))
                right.addLine(to: CGPoint(x: cx, y: s * 0.54))
                right.closeSubpath()

                ctx.fill(left, with: .color(tint.opacity(monochrome ? 0.55 : 0.72)))
                ctx.fill(right, with: .color(monochrome ? tint.opacity(0.85) : hexColor(0x4F46E5).opacity(0.9)))
                ctx.fill(top, with: .color(tint))

            case .antigravity:
                // Antigravity 悬浮双轨三角棱镜 `A`
                var arch = Path()
                arch.move(to: CGPoint(x: s * 0.17, y: s * 0.82))
                arch.addQuadCurve(to: CGPoint(x: s * 0.50, y: s * 0.14), control: CGPoint(x: s * 0.34, y: s * 0.24))
                arch.addQuadCurve(to: CGPoint(x: s * 0.83, y: s * 0.82), control: CGPoint(x: s * 0.66, y: s * 0.24))

                let shading: GraphicsContext.Shading = monochrome
                    ? .color(tint)
                    : .linearGradient(
                        Gradient(colors: [
                            hexColor(0x3B82F6),
                            hexColor(0x8B5CF6),
                        ]),
                        startPoint: CGPoint(x: s * 0.15, y: s * 0.82),
                        endPoint: CGPoint(x: s * 0.85, y: s * 0.18)
                    )
                ctx.stroke(arch, with: shading, style: StrokeStyle(lineWidth: max(1.6, s * 0.15), lineCap: .round, lineJoin: .round))

                var bar = Path()
                bar.move(to: CGPoint(x: s * 0.32, y: s * 0.62))
                bar.addQuadCurve(to: CGPoint(x: s * 0.68, y: s * 0.62), control: CGPoint(x: cx, y: s * 0.50))
                ctx.stroke(bar, with: shading, style: StrokeStyle(lineWidth: max(1.2, s * 0.11), lineCap: .round))

            case .openCode:
                // OpenCode 终端方框 + 内置竖块光标
                let outer = Path(roundedRect: CGRect(x: s * 0.14, y: s * 0.18, width: s * 0.72, height: s * 0.64), cornerRadius: s * 0.14)
                ctx.stroke(outer, with: .color(tint), lineWidth: max(1.3, s * 0.11))
                let inner = Path(roundedRect: CGRect(x: s * 0.34, y: s * 0.36, width: s * 0.32, height: s * 0.28), cornerRadius: s * 0.05)
                ctx.fill(inner, with: .color(tint.opacity(0.88)))

            case .devin:
                // Devin 几何星轨环 + 核心点
                let ring = Path(ellipseIn: CGRect(x: s * 0.16, y: s * 0.16, width: s * 0.68, height: s * 0.68))
                ctx.stroke(ring, with: .color(tint), style: StrokeStyle(lineWidth: max(1.2, s * 0.11), dash: [s * 0.34, s * 0.12]))
                let dArc = Path(roundedRect: CGRect(x: s * 0.34, y: s * 0.32, width: s * 0.34, height: s * 0.36), cornerRadius: s * 0.14)
                ctx.fill(dArc, with: .color(tint))

            case .commandCode:
                // Command Code 经典 ⌘ 结环符号
                let lw = max(1.1, s * 0.095)
                let box = Path(roundedRect: CGRect(x: s * 0.36, y: s * 0.36, width: s * 0.28, height: s * 0.28), cornerRadius: s * 0.02)
                ctx.stroke(box, with: .color(tint), lineWidth: lw)
                let loops: [CGPoint] = [
                    CGPoint(x: s * 0.25, y: s * 0.25),
                    CGPoint(x: s * 0.75, y: s * 0.25),
                    CGPoint(x: s * 0.25, y: s * 0.75),
                    CGPoint(x: s * 0.75, y: s * 0.75),
                ]
                let lr = s * 0.11
                for pt in loops {
                    let loop = Path(ellipseIn: CGRect(x: pt.x - lr, y: pt.y - lr, width: lr * 2, height: lr * 2))
                    ctx.stroke(loop, with: .color(tint), lineWidth: lw)
                }

            case .pi:
                // Pi 几何 π 字形
                var p = Path()
                p.move(to: CGPoint(x: s * 0.18, y: s * 0.30))
                p.addLine(to: CGPoint(x: s * 0.82, y: s * 0.30))
                p.move(to: CGPoint(x: s * 0.36, y: s * 0.30))
                p.addLine(to: CGPoint(x: s * 0.32, y: s * 0.78))
                p.move(to: CGPoint(x: s * 0.64, y: s * 0.30))
                p.addLine(to: CGPoint(x: s * 0.64, y: s * 0.68))
                p.addQuadCurve(to: CGPoint(x: s * 0.78, y: s * 0.76), control: CGPoint(x: s * 0.65, y: s * 0.80))
                ctx.stroke(p, with: .color(tint), style: StrokeStyle(lineWidth: max(1.3, s * 0.125), lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 全局矩阵折叠行右侧的固定 24×24 图标状态槽（8 个并排总宽 227pt，永不截断）
struct AgentStatusBadge: View, Equatable {
    let agent: SkillAgent
    let relation: SkillAgentRelation

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(backgroundColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: relation == .notLoaded ? 0 : 0.75)
                )
                .frame(width: 24, height: 24)

            AgentBrandIcon(agent: agent, size: 14, monochrome: useMonochrome)
                .opacity(iconOpacity)
                .frame(width: 24, height: 24)

            if let dotColor = cornerDotColor {
                Circle()
                    .fill(dotColor)
                    .overlay(Circle().strokeBorder(DS.surface, lineWidth: 1))
                    .frame(width: 7, height: 7)
                    .offset(x: 1.5, y: 1.5)
            }
        }
        .frame(width: 24, height: 24)
        .dsFastHelp(tooltipText)
    }

    private var status: SkillEntryStatus? { relation.status }

    private var useMonochrome: Bool {
        switch status {
        case nil, .disabledByConfig, .disabledFile: return true
        default: return false
        }
    }

    private var iconOpacity: Double {
        guard let status else { return 0.16 }
        switch status {
        case .active: return 1.0
        case .shadowed: return 0.72
        case .disabledByConfig, .disabledFile: return 0.36
        case .brokenSymlink: return 0.75
        }
    }

    private var backgroundColor: Color {
        guard let status else { return .clear }
        switch status {
        case .active: return agent.brandSoftColor
        case .shadowed: return DS.warningSoft
        case .disabledByConfig, .disabledFile: return DS.surface2
        case .brokenSymlink: return DS.dangerSoft
        }
    }

    private var borderColor: Color {
        guard let status else { return .clear }
        switch status {
        case .active: return agent.brandColor.opacity(0.28)
        case .shadowed: return DS.warning.opacity(0.35)
        case .disabledByConfig, .disabledFile: return DS.border
        case .brokenSymlink: return DS.danger.opacity(0.38)
        }
    }

    private var cornerDotColor: Color? {
        guard let status else { return nil }
        switch status {
        case .active:
            return relation.isNativeSymlink ? DS.accent : nil
        case .disabledByConfig, .disabledFile:
            return DS.muted
        case .shadowed:
            return DS.warning
        case .brokenSymlink:
            return DS.danger
        }
    }

    private var tooltipText: String {
        guard let status else {
            return "\(agent.displayName) · \(L10n.t("未接入", "Not loaded"))"
        }
        return "\(agent.displayName) · \(relation.shortSourceLabel)（\(status.label)）"
    }
}
