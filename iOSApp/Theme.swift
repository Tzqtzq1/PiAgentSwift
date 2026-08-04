import SwiftUI
import Combine

/// 统一设计 token（配色/渐变/字重）。
/// 科技蓝配色：电光蓝为主，青蓝/深蓝为辅——冷静、高级、有 AI 科技感。
/// 改主题只改这一处，全 App 生效。
enum Theme {
    // 语义配色（科技蓝）
    static let primary   = Color(hex: 0x0A84FF)   // 电光蓝（主色/CTA）
    static let secondary = Color(hex: 0x00C7BE)   // 青蓝（辅助）
    static let accent    = Color(hex: 0x0040DD)   // 深蓝（强调）
    static let onPrimary = Color.white

    /// 品牌渐变：登录页背景、悬浮精灵统一用它。深蓝→电光蓝→青蓝，科技流光感。
    static let brandGradient = LinearGradient(
        colors: [Color(hex: 0x0040DD), Color(hex: 0x0A84FF), Color(hex: 0x00C7BE)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )

    /// 精灵/强调用的渐变（电光蓝→青蓝）。
    static let orbGradient = LinearGradient(
        colors: [primary, secondary],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )

    // 圆角 token（对齐现有用法，统一命名）
    enum Radius {
        static let card: CGFloat = 20
        static let button: CGFloat = 14
        static let bubble: CGFloat = 16
    }
}

extension Color {
    /// 从 0xRRGGBB 十六进制构造。
    init(hex: UInt, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

/// 流动的科技蓝渐变背景：渐变端点缓慢循环移动，产生"流光/呼吸"感。
/// 用于登录页背景。尊重 reduced-motion（关闭时静止）。
struct AnimatedBlueGradient: View {
    @State private var animate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LinearGradient(
            colors: [Color(hex: 0x0040DD), Color(hex: 0x0A84FF), Color(hex: 0x00C7BE)],
            startPoint: animate ? .topLeading : .bottomLeading,
            endPoint: animate ? .bottomTrailing : .topTrailing
        )
        .ignoresSafeArea()
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 6).repeatForever(autoreverses: true)) {
                animate = true
            }
        }
    }
}

/// AI 感的 typing 指示器：3 个点依次脉动（对标 ChatGPT/iMessage 的“正在输入”）。
/// agent 思考时显示，比单纯转圈更有“对话中”的感觉。
struct TypingIndicator: View {
    var color: Color = .white
    @State private var phase = 0

    private let timer = Timer.publish(every: 0.3, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { i in
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
                    .opacity(phase == i ? 1 : 0.35)
                    .scaleEffect(phase == i ? 1.2 : 0.8)
            }
        }
        .onReceive(timer) { _ in
            withAnimation(.easeInOut(duration: 0.25)) { phase = (phase + 1) % 3 }
        }
    }
}

