import SwiftUI

struct ContentView: View {
    @Environment(DeviceStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // 详情导航（1.26）：NavigationStack 的 path（元素 = 设备 id），点卡 push、返回 pop，
    // 展开/缩回由系统 zoom 过渡驱动；1.25 及之前的 ZStack overlay + detailID 形态退役
    @State private var path: [String] = []
    @Namespace private var zoomNS
    @State private var search = ""
    @State private var showSettings = false
    @State private var portsDevice: TSDevice?

    // 1.24：筛选分段控件（全部／仅在线）整组移除——首页默认全量显示，只剩搜索一条过滤路径（1.25 改回列表后保持）
    private var shown: [TSDevice] {
        store.devices.filter { d in
            search.isEmpty || d.displayName.localizedCaseInsensitiveContains(search) ||
            (d.ipv4?.contains(search) ?? false) || (d.dnsName?.localizedCaseInsensitiveContains(search) ?? false)
        }
    }

    // 分组跟 1.16 延迟口径走：在线（有延迟）/ ICMP 不通 / 未测 / 离线，空组不渲染；
    // 组内顺序沿用 store.resort（置顶 → reach rank → 组内延迟升序 → 名称）
    private var onlineShown: [TSDevice] { shown.filter { store.reach(of: $0) == .online } }
    private var blockedShown: [TSDevice] { shown.filter { store.reach(of: $0) == .icmpBlocked } }
    private var untestedShown: [TSDevice] { shown.filter { store.reach(of: $0) == .untested } }
    private var offlineShown: [TSDevice] { shown.filter { store.reach(of: $0) == .offline } }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if !store.hasKey && store.devices.isEmpty { onboarding.transition(.opacity) }
                else { list.transition(.opacity) }
            }
            // 页面底（1.27）：低饱和极光壁纸，给系统玻璃卡供折射采样（详情页用同一套 PageBackdrop）
            .background { PageBackdrop() }
            .animation(Motion.fade, value: store.hasKey)
            .navigationTitle("TailScope")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "key.horizontal") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        // 手动刷新（1.16）：触发轻震、刷完 success
                        Haptics.light()
                        Task { await store.refresh(); Haptics.done() }
                    } label: {
                        if store.isLoading { ProgressView().controlSize(.small) }
                        else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(store.isLoading)
                }
            }
            .task { if store.hasKey { await store.refresh() } }
            .onChange(of: showSettings) { _, presented in if !presented, store.hasKey { Task { await store.refresh() } } }
            // 详情走导航 push（1.26）：种子设备按 id 现查 store；详情页根上挂 zoom 过渡，
            // 与列表卡的 matchedTransitionSource 同 id 对位，展开/缩回系统驱动
            .navigationDestination(for: String.self) { id in
                if let d = store.devices.first(where: { $0.id == id }) {
                    DeviceDetail(device: d, zoomNS: zoomNS,
                                 onEditPorts: { dev in portsDevice = dev })
                        .environment(store)
                } else {
                    ContentUnavailableView("设备已不存在", systemImage: "network.slash",
                                           description: Text("它已从最新一次刷新里消失"))
                }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(item: $portsDevice) { d in PortsEditor(device: d).environment(store) }
    }

    private var onboarding: some View {
        VStack(spacing: 20) {
            Image(systemName: "network").font(.system(size: 52)).foregroundStyle(.secondary)
            Text("查看你的 Tailscale 内网").font(.title.weight(.semibold))
            Text("填一个只读 API Key，就能列出全部设备：在线状态、IPv4 / IPv6、MagicDNS 域名，并对在线设备实测 Ping。")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("填入 API Key") { showSettings = true }
                .buttonStyle(.glassProminent).controlSize(.large)
            Text("Ping 前提：这台 iPhone 的 Tailscale 已连接，否则 100.x 不通、延迟显示 —。")
                .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
        }
        .padding(28)
        .cardSurface()
        .padding(20)
    }

    // 首页（1.25 改回列表）：mi 定「还是改成列表，一行一个」——撤掉 1.23/1.24 的两列 mosaic 网格，
    // 回到 1.22 的系统 List 承载：一行一个设备、全宽行卡（DeviceCard + DeviceCardFace，与详情页头共用同一张脸），
    // 四组分组（在线 / ICMP 不通 / 未测 / 离线）。滚动/点按/横滑的仲裁全归系统 List；
    // 点按走系统 Button + CardPressStyle（1.22 按压反馈保留）；行横滑（重测/置顶）与长按菜单都在。
    // mosaic 的 GridCardSize 伪随机尺寸与网格错峰入场随网格一并退役，入场回到列表原有的逐行淡入。
    private var list: some View {
        List {
            compositionLine
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                .plainRow()

            if let err = store.errorText {
                Text(err).font(.caption).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .plainRow()
            }

            deviceGroup(title: "在线", devices: onlineShown, startIndex: 0)
            deviceGroup(title: "ICMP 不通", devices: blockedShown, startIndex: onlineShown.count)
            deviceGroup(title: "未测", devices: untestedShown, startIndex: onlineShown.count + blockedShown.count)
            deviceGroup(title: "离线", devices: offlineShown, startIndex: onlineShown.count + blockedShown.count + untestedShown.count)

            if shown.isEmpty && !store.isLoading {
                ContentUnavailableView("没有设备", systemImage: "network.slash",
                                       description: Text("换个搜索词或下拉刷新试试"))
                    .padding(.top, 40)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .plainRow()
            }

            // 底部留白（1.18）：搜索框是悬浮在列表底部的胶囊，会压住最后一张卡
            // （mi 真机截图：vultr 卡被压一角）——末尾垫一行透明占位，
            // 让最后一张卡能完整滚到搜索框上方停住；搜索框本身不动
            Color.clear
                .frame(height: 84)
                .listRowInsets(EdgeInsets())
                .plainRow()
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // 1.26：不再冻结列表——详情是导航 push、列表被整页盖住，旧 overlay 时代
        // 「冻结源卡防锚点被滚走」的 scrollDisabled 随 matchedGeometry 一并退役
        .searchable(text: $search, prompt: "搜设备名 / IP / DNS")
        .refreshable {
            // 下拉 = 手动刷新（1.16）：触发轻震、刷完 success 一次
            Haptics.light()
            await store.refresh()
            Haptics.done()
        }
        // 呼吸灯的全局时钟只挂一份（减弱动态时不挂，圆点自会静止）
        .overlay(alignment: .topLeading) { if !reduceMotion { BreathDriver() } }
    }

    /// 构成行：只报总数与更新时间（1.24 按 mi 指令去掉「在线 M 台」——在线数不在首页露出，1.25 保持）
    /// 1.27：内容一字不动，行身坐上系统玻璃——汇总头与设备卡同一套玻璃语言
    private var compositionLine: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("共 \(store.devices.count) 台")
                .font(.subheadline.weight(.semibold))
            Spacer()
            if let t = store.lastUpdated {
                Text("更新于 \(t.formatted(date: .omitted, time: .standard))")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        // 1.28：与卡面同一套大圆角语言——16 → 24 连续角
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// 分组：组标题带台数，空组不渲染；组内顺序由 store 排序保证（置顶 → 状态档 → 延迟升序）
    @ViewBuilder
    private func deviceGroup(title: String, devices: [TSDevice], startIndex: Int) -> some View {
        if !devices.isEmpty {
            HStack {
                Text("\(title) · \(devices.count)")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
            .plainRow()
            ForEach(Array(devices.enumerated()), id: \.element.id) { idx, d in
                deviceCard(d, index: startIndex + idx)
                    // 卡间距 1.28 由 12 放宽到 16（上卡底 6 + 本卡顶 10）：28 连续角占的
                    // 视觉体积更大，相邻玻璃边缘需要多一点呼吸；横向仍 16 与组标题对齐
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 6, trailing: 16))
                    .plainRow()
                    // 系统横滑：物理、与滚动的仲裁都是 iOS 自己的（全滑直接触发第一项）
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button {
                            // 手动测速（1.16）：触发轻震、测完 success 一次
                            Haptics.light()
                            Task {
                                await store.pingOne(d)
                                if path.contains(d.id) { await store.loadProbes(for: d) }
                                Haptics.done()
                            }
                        } label: { Label("重测", systemImage: "waveform.path.ecg") }
                        .tint(.blue)
                        Button { store.togglePin(d.id) } label: {
                            Label(store.pinned.contains(d.id) ? "取消置顶" : "置顶",
                                  systemImage: store.pinned.contains(d.id) ? "pin.slash" : "pin")
                        }
                        .tint(.orange)
                    }
            }
        }
    }

    private func deviceCard(_ d: TSDevice, index: Int) -> some View {
        DeviceCard(
            device: d,
            reach: store.reach(of: d),
            ping: store.pingMs[d.id],
            pingDone: store.pingDone.contains(d.id),
            isPinging: store.pinging.contains(d.id),
            isPinned: store.pinned.contains(d.id),
            entranceDelay: min(Double(index) * 0.07, 0.7),
            zoomNS: zoomNS,
            onTap: {
                // 点卡 → push 详情（1.26）：只往 path 里加 id，动画归系统 zoom 过渡管，
                // 不再包 withAnimation（旧 overlay 时代的弹簧/淡化由系统过渡取代，含减弱动态的系统降级）
                path.append(d.id)
            },
            onPing: {
                // 长按菜单「重新 Ping」= 手动测速（1.16）：触发轻震、测完 success 一次
                Haptics.light()
                Task {
                    await store.pingOne(d)
                    if path.contains(d.id) { await store.loadProbes(for: d) }
                    Haptics.done()
                }
            },
            onPin: { store.togglePin(d.id) },
            onEditPorts: { portsDevice = d }
        )
        // 身份带刷新时间戳：每次刷新整批重播入场动画，滚动重入不重播
        .id("\(d.id)@\(store.lastUpdated?.timeIntervalSince1970 ?? 0)")
        // 绝不能挂带 move 的 transition——整卡会从顶部滑入，就是「从天而降」（mi 两次否决，勿加回）
    }
}

private extension View {
    /// List 行去系统样式：透明背景、无分隔线——行里装的是自绘实色卡
    func plainRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// 页面底（列表页与详情页共用一套，背景钉在最底层、滚动时不随内容动）。
/// 1.27 换装：系统玻璃卡要采样背景才有折射可看——纯色底 + 点阵在玻璃下只剩噪点，
/// 故整页底改为一片安静的低饱和极光壁纸：浅色是近白的冷灰打底 + 青绿/天蓝/薄荷/淡紫
/// 四团径向光晕缓缓铺开；深色按同一色相压深降饱和派生。克制是硬要求：它是给玻璃
/// 供料的背景，不是渐变秀场（1.20 整页渐变被否的教训不重演——那次是高饱和满屏渐变，
/// 这次是低饱和光晕、明度贴着原页面底走）。
/// 点阵底纹（1.21–1.26 的签名语言）随之退役：DotGrid 组件留在下方未删、只是不再被引用
/// （与 1.23 的 LossGauge 同例）。
struct PageBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                base
                blob(teal, x: w * 0.06, y: h * 0.08, d: w * 1.1)
                blob(sky, x: w * 0.96, y: h * 0.30, d: w * 1.2)
                blob(mint, x: w * 0.12, y: h * 0.74, d: w * 1.05)
                blob(lavender, x: w * 0.92, y: h * 0.94, d: w * 1.0)
            }
        }
        .ignoresSafeArea()
    }

    /// 一团光晕：径向渐变自带羽化边缘，不需要再叠模糊，静态层零动画、零持续开销
    private func blob(_ color: Color, x: CGFloat, y: CGFloat, d: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color, color.opacity(0)],
                                 center: .center, startRadius: 0, endRadius: d / 2))
            .frame(width: d, height: d)
            .position(x: x, y: y)
    }

    private var base: Color {
        scheme == .dark
            ? Color(red: 0.043, green: 0.055, blue: 0.075)   // 近黑冷灰，深色派生
            : Color(red: 0.937, green: 0.957, blue: 0.961)   // 近白冷灰，贴着原 #F5F5F7 的明度走
    }
    private var teal: Color {
        scheme == .dark ? Color(red: 0.10, green: 0.35, blue: 0.32).opacity(0.55)
                        : Color(red: 0.62, green: 0.85, blue: 0.78).opacity(0.50)
    }
    private var sky: Color {
        scheme == .dark ? Color(red: 0.10, green: 0.22, blue: 0.42).opacity(0.50)
                        : Color(red: 0.64, green: 0.79, blue: 0.94).opacity(0.45)
    }
    private var mint: Color {
        scheme == .dark ? Color(red: 0.08, green: 0.30, blue: 0.20).opacity(0.45)
                        : Color(red: 0.70, green: 0.88, blue: 0.72).opacity(0.38)
    }
    private var lavender: Color {
        scheme == .dark ? Color(red: 0.20, green: 0.16, blue: 0.38).opacity(0.40)
                        : Color(red: 0.78, green: 0.76, blue: 0.92).opacity(0.32)
    }
}

/// 点阵底纹（24pt 间距，签名语言；1.22 由 22 归一到 4pt 网格），深浅色自适应（列表与详情页共用）
struct DotGrid: View {
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 24, r: CGFloat = 1.1
            var y = step / 2
            while y < size.height {
                var x = step / 2
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                             with: .color(.primary.opacity(0.055)))
                    x += step
                }
                y += step
            }
        }
    }
}
