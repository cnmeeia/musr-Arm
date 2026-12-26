import SwiftUI

/// 延迟 → 分档色（图形用：波形线、胶囊底色）：<30 翠绿 / 30–100 琥珀 / >100 珊瑚红 / 无数据 灰
func latencyColor(_ ms: Double?) -> Color {
    guard let ms else { return .gray }
    if ms < 30 { return Color(red: 0.16, green: 0.82, blue: 0.52) }
    if ms <= 100 { return Color(red: 0.98, green: 0.68, blue: 0.22) }
    return Color(red: 1.0, green: 0.36, blue: 0.32)
}

/// 延迟 → 文字色（胶囊里的数字专用）：亮色直接当文字在浅色下只有约 2:1，不达 HIG 对比度——
/// 浅色模式换深一号的同色相（实算对白 6.4 / 5.9 / 5.8 : 1，均 ≥4.5），深色模式沿用亮色（对黑 10.6 / 11.1 / 6.9 : 1）。
/// 图形继续用亮色，文字单独达标，两不耽误（apple-design 审查 Lens 1，2026-12-02）。
func latencyTextColor(_ ms: Double?, scheme: ColorScheme) -> Color {
    guard let ms else { return .secondary }
    if scheme == .dark { return latencyColor(ms) }
    if ms < 30 { return Color(red: 0.043, green: 0.431, blue: 0.224) }   // #0B6E39
    if ms <= 100 { return Color(red: 0.541, green: 0.353, blue: 0.0) }    // #8A5A00
    return Color(red: 0.784, green: 0.118, blue: 0.118)                  // #C81E1E
}

/// 系统 → 图标 tile 系统色（macOS 蓝 / iOS 紫 / Linux 橙 / Windows 青 / Android 绿 / 其他灰）
func osTint(_ os: String?) -> Color {
    switch (os ?? "").lowercased() {
    case let s where s.contains("mac"): return .blue
    case let s where s.contains("ios") || s.contains("iphone"): return .purple
    case let s where s.contains("android"): return .green
    case let s where s.contains("windows"): return .teal
    case let s where s.contains("linux"): return .orange
    default: return .gray
    }
}

extension View {
    /// 原生 Liquid Glass 卡面（1.27，mi 点名参考 Liquid Glass 设计系统换装）：
    /// 走 iOS 26 系统 .glassEffect——真实折射/背景模糊/动态高光全由系统玻璃承担，
    /// 不是 1.16–1.20 那种自绘毛玻璃贴膜（1.21 撤掉的是假玻璃，不是系统玻璃）。
    /// 可点按的卡（列表卡整卡是 Button、详情页头）传 interactive: true，玻璃自带按压响应，
    /// 与 CardPressStyle 的 0.97 缩放叠加；纯展示卡（详情各卡）用常规玻璃。
    /// 圆角：1.22–1.27 是 18；1.28 按 mi 发的三张设计参考图（大而软的连续圆角卡）
    /// 放大到 28 且改 .continuous 连续曲率——普通圆弧在大半径下发硬，连续角才有图里
    /// 那种「squircle」的软。玻璃形状与卡面同心；颜色纪律不变，玻璃保持清透不上彩。
    func cardSurface(cornerRadius: CGFloat = 28, interactive: Bool = false) -> some View {
        let glass: Glass = interactive ? .regular.interactive() : .regular
        return glassEffect(glass, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// 丢包率 → 文字色（1.24）：颜色只点缀在数字上（1.23 的整卡淡彩面已撤）。
/// 0% 是正常态，用次级正文色（克制，不另给一个绿）；(0, 5) 琥珀、≥5% 红；
/// 浅色换深一号保对比度（与 latencyTextColor 同一组实测值），深色用亮色
func lossTextColor(_ loss: Double, scheme: ColorScheme) -> Color {
    if loss <= 0 { return .secondary }
    if scheme == .dark {
        return loss < 5 ? Color(red: 0.98, green: 0.68, blue: 0.22) : Color(red: 1.0, green: 0.36, blue: 0.32)
    }
    return loss < 5 ? Color(red: 0.541, green: 0.353, blue: 0.0) : Color(red: 0.784, green: 0.118, blue: 0.118)
}

/// 抖动 → 点缀色（1.24）：安静的青/teal 次级色，不随数值变档、纯点缀；
/// 浅色压深保对比度，深色用系统 teal
func jitterTextColor(scheme: ColorScheme) -> Color {
    scheme == .dark ? .teal : Color(red: 0.0, green: 0.42, blue: 0.45)
}

/// 卡面按压反馈（1.22 按 Apple 27 技能补回）：技能口径 scale 0.97 / 160 ms。
/// 走系统 ButtonStyle——手势仲裁仍归 List/Button 系统管，不是自制手势（避 v1.7/1.8 前科）；
/// 1.21 撤玻璃时连带丢的正是这层反馈。Reduce Motion 时不缩放（沿用全 App 的 RM 立场）
struct CardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

// MARK: - 呼吸状态灯（全局单一时钟：所有圆点共用一个相位源，不再每卡一个 TimelineView 吃帧）

@Observable
final class BreathClock {
    static let shared = BreathClock()
    var date = Date()
    private init() {}
}

/// 挂在列表根上，全 App 只跑这一个逐帧时钟，只写相位、只驱动圆点重绘
struct BreathDriver: View {
    var body: some View {
        // 呼吸是 2.4s 一轮的慢正弦：12Hz 采样在视觉上与逐帧无差，
        // 但逐帧时钟每帧写一次 @Observable date，全列表的圆点每帧都重算——
        // 12Hz 把无效刷新砍掉约 5–10 倍（120Hz 屏上尤其明显）
        TimelineView(.periodic(from: Date(), by: 1.0 / 12.0)) { ctx in
            Color.clear
                .frame(width: 0, height: 0)
                .onChange(of: ctx.date) { _, d in BreathClock.shared.date = d }
        }
        .allowsHitTesting(false)
    }
}

struct BreathingDot: View {
    let online: Bool
    let pinging: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if online {
            // 慢呼吸：静息 2.4s 一轮，测速时 1.0s；只有点本身明暗缩放，不扩散光环、不发光
            // 减弱动态时静止在中间相位，不再明暗变化
            let s: Double = {
                if reduceMotion { return 0.5 }
                let period = pinging ? 1.0 : 2.4
                return sin(BreathClock.shared.date.timeIntervalSinceReferenceDate * 2 * Double.pi / period)
            }()
            Circle()
                .fill(Color.green)
                .frame(width: 8, height: 8)
                .scaleEffect(1 + 0.16 * s)
                .opacity(0.72 + 0.28 * s)
                .accessibilityLabel("在线")
        } else {
            Circle()
                .fill(Color.gray.opacity(0.45))
                .frame(width: 8, height: 8)
                .accessibilityLabel("离线")
        }
    }
}

/// 状态灯（1.16 延迟口径，列表卡面与详情主卡共用同一颗）：绿呼吸只给实测到延迟的；
/// ICMP 不通是琥珀静止点（在网但 ping 不通，和离线的灰点一眼可分）；未测/离线都是灰静止点。
/// 呼吸相位走全局 BreathClock（12Hz），Reduce Motion 时 BreathingDot 内部静止在中间相位
struct ReachStatusDot: View {
    let reach: DeviceReach
    let isPinging: Bool

    var body: some View {
        switch reach {
        case .online:
            BreathingDot(online: true, pinging: isPinging)
        case .icmpBlocked:
            Circle()
                .fill(Color.orange)
                .frame(width: 8, height: 8)
                .accessibilityLabel("ICMP 不通")
        case .untested:
            Circle()
                .fill(Color.gray.opacity(0.45))
                .frame(width: 8, height: 8)
                .accessibilityLabel("未测")
        case .offline:
            BreathingDot(online: false, pinging: false)
        }
    }
}

// MARK: - 延迟迷你波形

struct Sparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { geo in
            linePath(in: geo.size).stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .animation(Motion.snappy, value: values) // 新点进来整体平滑左移重绘
        .drawingGroup() // 光栅化路径，减少滚动/动画时的重绘开销
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let lo = values.min() ?? 0, hi = values.max() ?? 1
        let range = max(hi - lo, 1)
        return values.enumerated().map { i, v in
            CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1),
                    y: size.height - 3 - CGFloat((v - lo) / range) * (size.height - 6))
        }
    }

    private func linePath(in size: CGSize) -> Path {
        let pts = points(in: size)
        var p = Path()
        guard let first = pts.first else { return p }
        p.move(to: first)
        for i in 1..<pts.count { // 中点二次曲线平滑
            let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
            p.addQuadCurve(to: mid, control: pts[i - 1])
            if i == pts.count - 1 { p.addLine(to: pts[i]) }
        }
        return p
    }
}

// MARK: - 飞牛 v2 带来的附加数据（本机回退时全为空，卡片自动少显示几行，不混口径）

struct DeviceExtras {
    var statsV4: FeiniuPing.Stats?
    var statsV6: FeiniuPing.Stats?
    var path: FeiniuPing.PathInfo?
    var series: FeiniuPing.Series?
    var ports: [Int] = []
    var probes: [Int: Double?]?
    var probeUnavailable = false
}

// MARK: - 卡面（列表卡与详情页共用同一张脸——整页弹出的几何变形就靠这张脸在两处对位）

enum FaceChevron { case down, close }

struct DeviceCardFace: View {
    let device: TSDevice
    let reach: DeviceReach
    let ping: Double?
    let pingDone: Bool
    let isPinging: Bool
    let isPinned: Bool
    var chevron: FaceChevron = .down
    /// 详情页头关掉延迟胶囊（1.18）：紧接着的主卡就是同一个延迟大数字，两卡相邻不重复；
    /// 列表卡面保留胶囊。状态灯、名称、IP 不受影响
    var showsLatencyCapsule: Bool = true
    /// 详情页头关掉状态灯（1.19）：灯搬家到详情主卡右上角（跟主数字在一起）；
    /// 列表卡面保留状态灯（默认 true，别把列表的灯弄丢）
    var showsStatusDot: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // 品牌图标 tile：Ubuntu / Debian / Apple 等真品牌字形，认不出退回 SF 符号
            BrandTile(device: device)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    // 字阶归一（1.22）：.headline 是 17pt，不在技能字阶 28/15/13/12 内 → 15 semibold
                    Text(device.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if isPinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.orange) }
                    if device.updateAvailable == true {
                        Image(systemName: "arrow.up.circle.fill").font(.caption2).foregroundStyle(.blue)
                            .accessibilityLabel("客户端有更新")
                    }
                    if let left = device.keyDaysLeft, left <= 14 {
                        Image(systemName: "key.fill").font(.caption2).foregroundStyle(left < 0 ? .red : .orange)
                            .accessibilityLabel(left < 0 ? "设备密钥已过期" : "设备密钥即将到期")
                    }
                }
                ipLine
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                // 状态只用一颗灯表达，不再堆「在线/离线」文字（详情页头关灯，灯在主卡上）
                if showsStatusDot { statusDot }
                if showsLatencyCapsule { latencyCapsule }
            }
            Image(systemName: chevron == .down ? "chevron.down" : "xmark")
                .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
    }

    /// 状态灯本体抽成共用组件 ReachStatusDot（1.19）：详情主卡右上角用的是同一颗
    private var statusDot: some View {
        ReachStatusDot(reach: reach, isPinging: isPinging)
    }

    /// 卡面 IP 只展示：点击是打开整页详情，复制在详情页与长按菜单里
    @ViewBuilder private var ipLine: some View {
        if let ip = device.ipv4 {
            Text(ip)
                .font(.subheadline.monospaced()).monospacedDigit()
                .foregroundStyle(.secondary)
        } else {
            Text("无 IPv4").font(.subheadline).foregroundStyle(.tertiary)
        }
    }

    /// 延迟胶囊（1.16 口径）：有延迟才出数字；测过无回包叫「ICMP 不通」；没测过叫「未测」；
    /// 离线不出胶囊。延迟位永远不摆假数字——不通/未测时这里就是文案，没有 ms
    @ViewBuilder private var latencyCapsule: some View {
        if reach == .online, let ping {
            let c = latencyColor(ping)
            // 延迟数字细字重、「ms」降级为小字（风机大屏口径）；1.21 按 mi 反馈从 17pt 降一档到 15pt，收回卡面占比
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(String(format: "%.0f", ping))
                    .font(.system(size: 15, weight: .light)).monospacedDigit()
                    .foregroundStyle(latencyTextColor(ping, scheme: colorScheme))
                    .contentTransition(.numericText())
                    .animation(Motion.snappy, value: ping)
                Text("ms")
                    .font(.caption)
                    .foregroundStyle(latencyTextColor(ping, scheme: colorScheme).opacity(0.75))
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(c.opacity(0.13), in: .capsule)
        } else if isPinging, reach != .offline {
            plainCapsule("测速中")
        } else if reach == .icmpBlocked {
            // 控制面在线但双栈都没回包：叫「ICMP 不通」不叫「无响应」——
            // 在线是控制面给的，ping 是 ICMP 回显，两者不是一回事
            // （istore 那次是 tailscale0 没挂上地址、echo 无人应答，2026-12-04 实测定位）
            plainCapsule("ICMP 不通")
        } else if reach == .untested {
            plainCapsule("未测")
        }
    }

    private func plainCapsule(_ text: String) -> some View {
        // 状态胶囊（1.27）：ultraThinMaterial 贴膜换系统玻璃胶囊，与卡面同一套玻璃语言
        Text(text).font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .glassEffect(.regular, in: .capsule)
    }
}
// MARK: - 设备卡（列表行：只有卡面；点开是整页详情，不再原地展开）
// 1.25：主页改回列表，本结构体（1.22 原样）复用；1.23/1.24 的 mosaic 网格卡
// （DeviceGridCard + GridCardSize 伪随机尺寸）整套退役删除——尺寸派档、错峰入场随之作废，
// 入场回到本卡自带的逐行淡入（只透明度、不位移）。卡面内容与数字配色未动。
// 1.26：展开/缩回改走系统 zoom 导航过渡——本卡只挂 matchedTransitionSource 作变形源，
// 点按仍是本卡的 Button（CardPressStyle/长按菜单不变），onTap 由 ContentView 改为往
// NavigationStack 的 path 里 push；旧 matchedGeometryEffect 锚点退役（List 行会被系统
// 托管回收、源锚点提前离场，正是 1.25「详情突然消失、展开跳变」的成因）。

struct DeviceCard: View {
    let device: TSDevice
    let reach: DeviceReach
    let ping: Double?
    let pingDone: Bool
    let isPinging: Bool
    let isPinned: Bool
    let entranceDelay: Double
    let zoomNS: Namespace.ID
    var onTap: () -> Void
    var onPing: () -> Void
    var onPin: () -> Void
    var onEditPorts: () -> Void

    @State private var copyTick = 0
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 点按走系统 Button + CardPressStyle（1.22）：技能口径的按压反馈 0.97/160ms 由 ButtonStyle 承担，
        // 手势仲裁仍是 List/Button 系统的，不用自制手势（v1.7/1.8 教训）；长按菜单挂在 Button 上照常
        Button(action: onTap) {
            DeviceCardFace(device: device, reach: reach, ping: ping, pingDone: pingDone,
                           isPinging: isPinging, isPinned: isPinned)
                .padding(16)
                // 系统玻璃卡面（1.27）：整卡可点按 → interactive 玻璃
                .cardSurface(interactive: true)
                .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
            .opacity(reach == .offline ? 0.72 : 1)               // 离线整体微降
            .saturation(reach == .offline ? 0.55 : 1)             // 离线降饱和（一眼区分活跃节点）
            // 系统 zoom 过渡的变形源（1.26）：点按 push 后系统把这张卡放大成整页详情、
            // 返回时再缩回原位，双向由系统驱动且可中断；id 与详情页的
            // navigationTransition(.zoom(sourceID:)) 同值对位
            .matchedTransitionSource(id: device.id, in: zoomNS)
            .contextMenu { contextItems }
            // VoiceOver：整卡合成一个按钮元素，一次读完「名字+状态+延迟」，双击即打开详情
            // （审查 Lens 1：此前 VO 逐个碎片读、点开动作不可见）
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilitySummary)
            .accessibilityHint("查看详情")
            .accessibilityAddTraits(.isButton)
            .sensoryFeedback(.success, trigger: copyTick)
            // 入场：一行一行顺序显现——只淡入、不位移（不要从上掉下来的感觉），滑动重入不重播
            // 减弱动态时不延迟、不渐变，直接显示
            .opacity(entered ? 1 : 0)
            .onAppear {
                if reduceMotion { entered = true }
                else { withAnimation(.easeOut(duration: 0.3).delay(entranceDelay)) { entered = true } }
            }
    }

    /// VoiceOver 一句话摘要：设备名 + 延迟口径状态 + 延迟（有才说）
    private var accessibilitySummary: String {
        var s = "\(device.displayName)，\(reach.label)"
        if reach == .online, let ping { s += "，延迟 \(Int(ping.rounded())) 毫秒" }
        if isPinned { s += "，已置顶" }
        return s
    }

    // MARK: 长按菜单

    @ViewBuilder private var contextItems: some View {
        if let ip = device.ipv4 {
            Button { copy(ip) } label: { Label("复制 IPv4", systemImage: "doc.on.doc") }
        }
        if let dns = device.dnsName {
            Button { copy(dns) } label: { Label("复制 MagicDNS", systemImage: "link") }
        }
        if let ip = device.ipv4 {
            Link(destination: URL(string: "ssh://\(ip)")!) { Label("SSH 连接", systemImage: "terminal") }
        }
        Button { onPing() } label: { Label("重新 Ping", systemImage: "waveform.path.ecg") }
        Button { onEditPorts() } label: { Label("探测端口…", systemImage: "network") }
        Button { onPin() } label: { Label(isPinned ? "取消置顶" : "置顶收藏", systemImage: isPinned ? "pin.slash" : "pin") }
    }

    private func copy(_ s: String) {
        UIPasteboard.general.string = s
        copyTick += 1 // 震动反馈在 body 的 sensoryFeedback 上
    }
}
