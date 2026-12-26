import SwiftUI

/// 整页详情（v1.10，mi 定的交互）：点卡片 → 卡面展开成整页详情；返回 → 平滑缩回列表原位。
/// 1.26：展开/缩回改走系统 zoom 导航过渡——本页是 NavigationStack push 进来的，
/// 根上挂 .navigationTransition(.zoom(sourceID:))，与列表卡的 matchedTransitionSource 同 id 对位，
/// 双向动画由系统驱动且可中断。旧实现（ZStack overlay + matchedGeometry 对位 + 两段式 close）
/// 退役：List 行被系统托管回收、源卡锚点提前离场，缩回时变形目标丢失——正是 1.25 真机
/// 「详情卡片突然消失、展开也不自然」的成因，不再调它的参数、整路换掉。
/// 返回路径统一走 dismiss()（= 导航 pop，zoom 反向动画完整播）：点页头/×、点空白、
/// 内容区从左往右滑（1.24 加、1.25 更正方向，仲裁见 swipeBackGesture）都汇到这一条。
/// 导航栏隐藏：详情保持 1.25 的整页无栏形态，系统边缘返回手势与本页右滑手势的
/// 分工见 swipeBackGesture 的注。
/// 页头与列表卡仍共用 DeviceCardFace（同一张脸，内容与布局未动）。
/// 1.21：撤掉 1.20 的整页渐变与毛玻璃（页面底回到系统底色 PageBackdrop、卡改实色卡面）。
/// 1.23：丢包率方块整卡删除（双栈卡下的丢包/抖动小字是数据行、保留）。
/// 1.24：整卡淡彩面撤掉，颜色只点缀数值文字（延迟分档色、丢包分档色、抖动青色）。
struct DeviceDetail: View {
    @Environment(DeviceStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    /// 打开详情时的那台设备（种子）；数据一律现查 store（刷新/Ping 的新值直接反映，不看快照）
    let device: TSDevice
    let zoomNS: Namespace.ID
    var onEditPorts: (TSDevice) -> Void

    @State private var sectionsShown = false
    @State private var copyTick = 0
    @State private var copiedValue: String?
    @State private var swipeAxis: Axis? // 右滑返回的方向锁定（锁住后本趟不再改判）
    @Environment(\.colorScheme) private var colorScheme

    /// 当前显示的设备本体：以种子 id 现查 store，查不到（已被刷新删掉）退回种子本身
    private var current: TSDevice { store.devices.first { $0.id == device.id } ?? device }

    private var ping: Double? { store.pingMs[current.id] }
    private var pingV4: Double? { store.pingV4Ms[current.id] }
    private var pingV6: Double? { store.pingV6Ms[current.id] }
    private var pingDone: Bool { store.pingDone.contains(current.id) }
    private var isPinned: Bool { store.pinned.contains(current.id) }
    private var reach: DeviceReach { store.reach(of: current) }
    private var isPinging: Bool { store.pinging.contains(current.id) }

    private var extras: DeviceExtras {
        DeviceExtras(
            statsV4: current.ipv4.flatMap { store.statsByIP[$0] },
            statsV6: current.ipv6.flatMap { store.statsByIP[$0] },
            path: store.pathByID[current.id],
            series: store.series[current.id],
            ports: store.ports[current.id] ?? [],
            probes: store.probeResults[current.id],
            probeUnavailable: store.probeUnavailable.contains(current.id)
        )
    }

    var body: some View {
        ZStack {
            // 页面底（1.27）：低饱和极光壁纸，与列表页同一套 PageBackdrop，钉在最底层不随内容滚动
            PageBackdrop()

            // 点空白处也返回：内容区铺满整屏高、点按空白即关闭；
            // 卡片里的按钮自己接点按（不触发这层），长按仍可选中文字复制
            GeometryReader { geo in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        heroFace
                        if sectionsShown {
                            sections.transition(.opacity)
                        }
                    }
                    .padding(16)
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                }
                .scrollDisabled(!sectionsShown) // 弹出动画期间不让页面乱滚，落定后放开
            }
            // 点空白处也能返回（mi 定的）：页面级点按关闭；信息卡自带一个空点按手势挡住自己，
            // 不让点卡内空白误关；卡内按钮比手势优先，不受影响
            .onTapGesture { close() }
        }
        // 右滑返回（1.24 按 mi 点名加，1.25 更正方向为从左往右滑）：simultaneous 只旁观、不接管——
        // 触发与防误触细节见 swipeBackGesture 的注
        .simultaneousGesture(swipeBackGesture)
        // 系统 zoom 过渡（1.26）：与列表卡 matchedTransitionSource 同 id 对位，展开/缩回系统驱动
        .navigationTransition(.zoom(sourceID: device.id, in: zoomNS))
        // 详情保持整页无栏（与 1.25 overlay 形态一致）：不让 push 带出系统导航栏压住页头
        .toolbar(.hidden, for: .navigationBar)
        .sensoryFeedback(.success, trigger: copyTick)
        .onAppear {
            // 详情区在 zoom 展开途中稍迟淡入（跟随感：先有整页、内容随即跟上，仍走同一条淡入）
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.fade.delay(0.18)) {
                sectionsShown = true
            }
        }
        // 详情数据按需加载（与原展开区同口径）：24h 曲线 + 端口探测
        .task(id: device.id) {
            let d = current
            Task { await store.loadHistory(for: d) }
            Task { await store.loadProbes(for: d) }
        }
    }

    // MARK: 页头（与列表卡同脸；1.26 起不再挂几何锚点——变形由页面级 zoom 过渡承担）

    private var heroFace: some View {
        // 页头点按关闭走系统 Button + CardPressStyle（1.22，与列表卡同一套按压反馈口径）；
        // close() 就是 dismiss()（导航 pop 本身幂等，与页面级点按同点触发也不重复关）
        Button(action: close) {
            DeviceCardFace(device: current, reach: reach, ping: ping, pingDone: pingDone,
                           isPinging: isPinging,
                           isPinned: isPinned, chevron: .close, showsLatencyCapsule: false,
                           showsStatusDot: false)
                .padding(16)
                // 系统玻璃卡面（1.27）：页头整卡可点按（点按返回）→ interactive 玻璃，与列表卡同款
                // 1.28：页头是整页最大的一张脸，圆角比内容卡再大一号（32 连续角）
                .cardSurface(cornerRadius: 32, interactive: true)
                .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
            .opacity(reach == .offline ? 0.72 : 1)
            .saturation(reach == .offline ? 0.55 : 1)
            // VoiceOver：页头合成一个按钮元素，双击返回（与列表卡同一口径）
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(current.displayName)，\(reach.label)")
            .accessibilityHint("返回列表")
            .accessibilityAddTraits(.isButton)
    }

    /// 右滑返回（1.24 加、1.25 更正方向）：详情内容区从左往右横滑过 60pt → 走 close()
    /// （= 导航 pop，zoom 缩回动画由系统完整播完）。1.24 的触发条件写的是
    /// translation ≤ -60（手指往左滑），方向反了；1.25 改认 translation ≥ +60（手指往右滑）。
    /// 防误触三条：①simultaneousGesture 只旁观，纵向滚动永远由 ScrollView 先走、手势不抢；
    /// ②方向锁定——位移过 24pt 后按 |dx| 与 |dy| 的 1.5 倍关系定轴，纵向占优本趟永不触发，
    /// 横向也要明显占优才算数；③onEnded 只认「已锁横向 + 右滑 ≥60pt」。
    /// 1.26 与系统边缘返回的分工：左边缘 24pt 条带内起手不触发本手势——那条带归系统
    /// 边缘返回（它同样驱动 zoom 的交互式缩回）；内容区起手才走本手势，两者不抢同一趟滑动，
    /// 避免程序 pop 与交互 pop 叠在一起把动画打断。本页导航栏隐藏，边缘返回是否可用
    /// 以系统行为为准；内容区右滑、点页头、点空白三条路径恒定可用。
    /// 点按、卡内按钮、复制、长按菜单都不产生 24pt 以上横移，不受影响；✕ 与点页头关闭保留。
    /// 只加这一条——1.20 那套切设备/下拉关闭不复活。
    private var swipeBackGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { v in
                guard swipeAxis == nil else { return }
                let dx = abs(v.translation.width), dy = abs(v.translation.height)
                if dx > dy * 1.5 { swipeAxis = .horizontal }
                else if dy > dx * 1.5 { swipeAxis = .vertical }
            }
            .onEnded { v in
                let axis = swipeAxis
                swipeAxis = nil
                guard axis == .horizontal, v.translation.width >= 60,
                      v.startLocation.x > 24 else { return }
                close()
            }
    }

    /// 返回 = 导航 pop（1.26）：旧两段式（内容先淡出 150ms 再移除 overlay、卡面弹簧缩回）
    /// 整体退役——缩回动画只有系统 zoom 这一条，单段、连续、可中断
    private func close() {
        dismiss()
    }

    // MARK: 详情区（1.17 仪表盘：主卡 / 双栈卡 / 走势卡 / 信息卡 / 动作行；1.23 起无丢包卡）

    private var sections: some View {
        VStack(alignment: .leading, spacing: 12) {
            heroCard
            HStack(alignment: .top, spacing: 12) {
                stackCard(title: "IPv4", ms: pingV4, stats: extras.statsV4, hasAddress: current.ipv4 != nil)
                stackCard(title: "IPv6", ms: pingV6, stats: extras.statsV6, hasAddress: current.ipv6 != nil)
            }
            if let s = extras.series, s.ms.count > 1 {
                chartCard(s)
            } else if (store.pingHistory[current.id] ?? []).count > 1 {
                sparkCard
            }
            infoCard
            actionsRow
        }
        .onTapGesture {} // 挡住页面级「点空白返回」：点在详情区范围内不关闭（按钮照常优先）
    }

    // MARK: 主卡（当前主延迟是唯一主角）

    /// 细字重的大数字 + 一行口径小字；没有实测延迟时主角就是状态本身（1.16 口径，不摆假数字）。
    /// 状态灯在右上角（1.19 从页头脸卡搬来，保留）。卡面是实色（1.24 撤掉 1.23 的状态淡彩面）；
    /// 主数字 60pt 本身就是主角、保持正文色，分档色只点缀小一号的数值（双栈卡、统计行、网格卡）
    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text("当前延迟").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                // 灯跟主数字同卡：「这个数是活的」一眼成立；口径与列表卡面同一颗组件
                ReachStatusDot(reach: reach, isPinging: isPinging)
            }
            if reach == .online, let ping {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(String(format: "%.0f", ping))
                        .font(.system(size: 60, weight: .light)).monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(Motion.snappy, value: ping)
                    Text("ms").font(.title3.weight(.light)).foregroundStyle(.secondary)
                }
            } else {
                Text(reach.label)
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(reach == .icmpBlocked ? .orange : .primary)
            }
            Text(heroCaption).font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 1.18 收紧（16 → 11），1.22 归一到 4pt 网格取 12：仍明显紧于原始 16，左右与字号不动
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .cardSurface()
    }

    /// 主卡口径行：测速点 · 主栈 · 路径——只写真有的数据，没有的段直接省，不编。
    /// 1.29：当前主值若是手机本机竞速探测测得的（测速点本机恒定走这条；飞牛没测到的设备
    /// 补测也走这条），口径段改写「本机测 + 方式」——方式是 TCP 时说明 ICMP 被这台设备拦了；
    /// 本机测的值不配飞牛视角的路径段（口径不同，不混）
    private var heroCaption: String {
        var parts: [String] = []
        if isPinging { parts.append("测速中") }
        if let m = store.localMethod[current.id] {
            parts.append(store.isServiceHost(current) ? "本机测（本机即飞牛测速点）" : "本机测")
            parts.append(m)
        } else {
            switch store.pingSource {
            case .feiniu: parts.append("飞牛测速")
            case .local: parts.append("本机测速（飞牛不可达回退）")
            case nil: break
            }
        }
        if current.ipv4 != nil || current.ipv6 != nil {
            parts.append(current.ipv6 != nil ? "主栈 IPv6" : "主栈 IPv4")
        }
        // 路径来自飞牛本机 tailscaled（飞牛 → 此设备），不是手机的；本机回退时没有，不估算
        if store.localMethod[current.id] == nil, let t = pathText { parts.append(t) }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    // MARK: 双栈小卡（一栈一个主数字）

    private func stackCard(title: String, ms: Double?, stats: FeiniuPing.Stats?, hasAddress: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            if !hasAddress {
                Text("—").font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
                Text("无此地址").font(.caption).foregroundStyle(.tertiary)
            } else if !pingDone {
                Text("—").font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
                Text("未测").font(.caption).foregroundStyle(.tertiary)
            } else if let ms {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    // 延迟数字点缀分档色（1.24）：与首页网格卡同一套 latencyTextColor，ms 单位同色降透明
                    Text(String(format: "%.0f", ms))
                        .font(.system(size: 34, weight: .light)).monospacedDigit()
                        .foregroundStyle(latencyTextColor(ms, scheme: colorScheme))
                        .contentTransition(.numericText())
                        .animation(Motion.snappy, value: ms)
                    Text("ms").font(.caption.weight(.light))
                        .foregroundStyle(latencyTextColor(ms, scheme: colorScheme).opacity(0.75))
                }
                if let stats, stats.loss != nil {
                    stackStatsText(stats).font(.caption)
                }
            } else {
                Text("不回 ICMP").font(.system(size: 20, weight: .light)).foregroundStyle(.orange)
                Text("已测 · 无回包").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .cardSurface()
    }

    /// 栈卡口径小字：丢包 / 抖动（飞牛口径才有，本机回退没有就不写）。
    /// 1.24 颜色点缀在数值上：丢包数字走 lossTextColor 分档（0% 次级色 / (0,5) 琥珀 / ≥5% 红），
    /// 抖动数字走安静的青色 jitterTextColor（不变档）；标签与单位保持三级色，不抢眼
    private func stackStatsText(_ stats: FeiniuPing.Stats) -> Text {
        guard let loss = stats.loss else { return Text("") }
        // 注：.tertiary 是 ShapeStyle 不是 Color，Text.foregroundColor 只收 Color，用 tertiaryLabel 等值替代
        let labelColor = Color(uiColor: .tertiaryLabel)
        var t = Text("丢包 ").foregroundColor(labelColor)
            + Text(String(format: "%.0f%%", loss)).foregroundColor(lossTextColor(loss, scheme: colorScheme))
        if let j = stats.jitter {
            t = t + Text(" · 抖动 ").foregroundColor(labelColor)
                + Text(String(format: "%.1f ms", j)).foregroundColor(jitterTextColor(scheme: colorScheme))
        }
        return t
    }

    // 丢包卡（1.17 的细刻度弧线表）已于 1.23 整卡移除（mi 指令）；LossGauge 组件留在
    // HistoryChart.swift 里未删、只是不再被引用——双栈卡下的「丢包/抖动」小字是数据行，不在此列

    // MARK: 走势卡

    private func chartCard(_ s: FeiniuPing.Series) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("24h 走势 · 飞牛记录").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            HistoryChart(series: s)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .cardSurface()
    }

    private var sparkCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("延迟走势").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Sparkline(values: store.pingHistory[current.id] ?? [], color: latencyColor(ping)).frame(height: 28)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .cardSurface()
    }

    // MARK: 信息卡（其余信息全降级为小字行，不和主数字抢眼）

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("控制面", current.isOnline ? "在线" : "离线")
            row("DNS", current.dnsName ?? "—", copyable: true)
            row("IPv4", current.ipv4 ?? "—", copyable: true)
            row("IPv6", current.ipv6 ?? "—", copyable: true)
            // 控制面口径：最近 DERP 区域 + 控制面延迟（API 给的真实字段，与实测路径是两回事）
            row("最近 DERP", current.bestDERP.map { "\($0.region) · 控制面 \(String(format: "%.0f", $0.ms)) ms" } ?? "—")
            if !extras.ports.isEmpty { row("TCP 端口", portsText) }
            if reach == .icmpBlocked {
                Text(store.pingSource == .feiniu
                     ? "控制面在线但不回 ICMP：这台设备没回显（防火墙或本机网络配置），不等于真离线。想再确认，在端口页加测一个 TCP 端口（如 22 / 80）。"
                     : "双栈都不回 ICMP：先确认这台 iPhone 的 Tailscale 已连接——本机 Ping 要经隧道才通。")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            row("系统", current.osDisplay)
            if let u = current.user.nonEmpty { row("所属账号", u) }
            if let v = current.clientVersion.nonEmpty { row("客户端", v + (current.updateAvailable == true ? "（有更新）" : "")) }
            if let t = keyExpiryText { row("密钥到期", t) }
            if let tags = current.tags, !tags.isEmpty { row("标签", tags.joined(separator: ", ")) }
            if !current.isOnline, let seen = current.lastSeen {
                row("最后在线", seen.formatted(.relative(presentation: .named)))
            }
        }
        .padding(16)
        .cardSurface()
    }

    // MARK: 动作行（三个动作等宽平铺，一行三列）

    private var actionsRow: some View {
        HStack(spacing: 8) {
            Button {
                // 手动测速（1.16）：触发轻震一次、测完 success 一次，只在这两个 commit 时刻
                Haptics.light()
                Task {
                    await store.pingOne(current)
                    await store.loadProbes(for: current)
                    Haptics.done()
                }
            } label: {
                // 点下立即切「测速中」：转圈 + 文案 + 禁用，出结果自动恢复
                if isPinging {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("测速中")
                    }
                } else {
                    Label("重新 Ping", systemImage: "waveform.path.ecg")
                }
            }
                .buttonStyle(.glass)
                .frame(maxWidth: .infinity)
                .disabled(isPinging)
            Button { store.togglePin(current.id) } label: {
                Label(isPinned ? "取消置顶" : "置顶", systemImage: isPinned ? "pin.slash" : "pin")
            }
            .buttonStyle(.glass)
            .frame(maxWidth: .infinity)
            Button { onEditPorts(current) } label: { Label("端口", systemImage: "network") }
                .buttonStyle(.glass)
                .frame(maxWidth: .infinity)
        }
    }

    /// 连接路径（飞牛 → 此设备）：直连带对端地址，中继带 DERP 区域
    private var pathText: String? {
        guard let p = extras.path else { return nil }
        switch p.kind {
        case "direct": return "直连" + (p.addr.map { " · \($0)" } ?? "")
        case "relay": return "中继 · DERP " + (p.relay ?? "?")
        case "self": return "飞牛本机"
        case "idle": return "暂无流量，路径未建立"
        default: return nil
        }
    }

    /// TCP 端口探测读数：22 ✓ 3 ms · 80 ✗
    private var portsText: String {
        if extras.probeUnavailable { return "需要飞牛测速点" }
        guard let probes = extras.probes else { return current.isOnline ? "探测中…" : "设备离线" }
        return extras.ports.map { (p: Int) -> String in
            if let entry = probes[p], let ms = entry { return String(format: "%d ✓ %.0f ms", p, ms) }
            return "\(p) ✗"
        }.joined(separator: " · ")
    }

    private var keyExpiryText: String? {
        guard let left = current.keyDaysLeft, let e = current.expires else { return nil }
        let date = e.formatted(date: .abbreviated, time: .omitted)
        return left < 0 ? "已过期（\(date)）" : "还剩 \(left) 天（\(date)）"
    }

    private func row(_ title: String, _ value: String, copyable: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            Text(value).font(.caption.monospaced()).monospacedDigit().textSelection(.enabled).lineLimit(2)
            Spacer(minLength: 0)
            if copyable, value != "—" {
                // 复制键：点按区 44×44 靠溢出实现，外层只占文字一行的高——
                // 1.12 曾把 44 的高直接占进行高，DNS/IPv4/IPv6 三行被撑得老开（mi 截图纠正）
                ZStack {
                    Button { copy(value) } label: {
                        Image(systemName: copiedValue == value ? "checkmark" : "doc.on.doc")
                            .font(.caption2)
                            .foregroundStyle(copiedValue == value ? .green : .secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(width: 44, height: 16)
            }
        }
    }

    private func copy(_ s: String) {
        UIPasteboard.general.string = s
        copyTick += 1
        copiedValue = s
        Task {
            try? await Task.sleep(for: .milliseconds(1200))
            if copiedValue == s { copiedValue = nil }
        }
    }

}
