import Foundation
import Observation
import SwiftUI

/// Ping 的测速点：飞牛（口径稳定）优先，飞牛不可达才回退手机本机
enum PingSource { case feiniu, local }

/// 设备可达状态（1.16 起的唯一口径，mi 定：「在线 通过 有延迟才算」）：
/// 控制面在线只是候选，必须实测到延迟才叫在线；控制面在线但双栈测过无回包叫「ICMP 不通」；
/// 还没测过的既不算在线也不算不通，叫「未测」；控制面离线就是离线（旧延迟一律不算数）。
enum DeviceReach: Equatable {
    case online       // 有实测延迟
    case icmpBlocked  // 控制面在线、双栈测过、无回包
    case untested     // 控制面在线、还没测过
    case offline      // 控制面离线

    /// 排序权重：真在线最前，ICMP 不通次之，未测再次，离线最后
    var rank: Int {
        switch self {
        case .online: return 0
        case .icmpBlocked: return 1
        case .untested: return 2
        case .offline: return 3
        }
    }

    /// 状态文案（卡片 VoiceOver / 详情主状态行共用）
    var label: String {
        switch self {
        case .online: return "在线"
        case .icmpBlocked: return "ICMP 不通"
        case .untested: return "未测"
        case .offline: return "离线"
        }
    }
}

@Observable
@MainActor
final class DeviceStore {
    var devices: [TSDevice] = []
    var pingMs: [String: Double] = [:]            // device.id -> 主值（有 v6 用 v6，否则 v4）
    var pingV4Ms: [String: Double] = [:]          // device.id -> IPv4 实测
    var pingV6Ms: [String: Double] = [:]          // device.id -> IPv6 实测
    var pingDone: Set<String> = []                // 至少完成过一轮实测的设备（区分「无响应」与「未测」）
    var pingSource: PingSource?                   // 最近一轮的测速点（展开区如实标注）
    var localMethod: [String: String] = [:]       // device.id -> 本机探测方式（当前主值是手机本机测得时才有，如「ICMPv4」「TCP 443」）
    var pingHistory: [String: [Double]] = [:]     // device.id -> 最近 15 次主值（飞牛不可达时的本机走势）
    var pinging: Set<String> = []
    var pinned: Set<String> = []
    var isLoading = false
    var errorText: String?
    var lastUpdated: Date?
    var hasKey: Bool { KeychainStore.apiKey != nil }

    // —— v1.4：飞牛 v2 带来的新口径（本机回退时一律清空，不混口径）——
    var statsByIP: [String: FeiniuPing.Stats] = [:]       // ip -> 丢包 / 抖动
    var pathByID: [String: FeiniuPing.PathInfo] = [:]     // device.id -> 飞牛→该设备的连接路径
    var series: [String: FeiniuPing.Series] = [:]         // device.id -> 飞牛记录的 24h 曲线
    var ports: [String: [Int]] = [:]                      // device.id -> 要探测的 TCP 端口
    var probeResults: [String: [Int: Double?]] = [:]      // device.id -> 端口 -> 连接耗时（nil = 不通）
    var probeUnavailable: Set<String> = []                // 探测过但飞牛不可达的设备
    private var seriesFetchedAt: [String: Date] = [:]     // device.id -> 24h 曲线上次拉取时间（1.29 加新鲜度门）

    private let client = TailscaleClient()
    private let pinKey = "tailscope.pinned"
    private let portsKey = "tailscope.ports"

    init() {
        pinned = Set(UserDefaults.standard.stringArray(forKey: pinKey) ?? [])
        ports = (UserDefaults.standard.dictionary(forKey: portsKey) as? [String: [Int]]) ?? [:]
    }

    // MARK: - 状态口径（1.16）

    /// 有延迟才算在线：控制面离线直接判离线（哪怕留着旧延迟值）；控制面在线时，
    /// 有主值 → 在线；测过无值 → ICMP 不通；没测过 → 未测。
    func reach(of d: TSDevice) -> DeviceReach {
        guard d.isOnline else { return .offline }
        if pingMs[d.id] != nil { return .online }
        if pingDone.contains(d.id) { return .icmpBlocked }
        return .untested
    }

    // MARK: - 数据

    func refresh() async {
        guard let key = KeychainStore.apiKey, !key.isEmpty else { errorText = TSClientError.noKey.localizedDescription; return }
        isLoading = true; errorText = nil
        defer { isLoading = false }
        do {
            devices = try await client.fetchDevices(apiKey: key)
            // 已转控制面离线的设备：旧延迟样本清掉，别拿上一轮的数字冒充现在在线
            for d in devices where !d.isOnline {
                pingMs[d.id] = nil; pingV4Ms[d.id] = nil; pingV6Ms[d.id] = nil
                pingDone.remove(d.id)
                localMethod[d.id] = nil
            }
            resort()
            lastUpdated = Date()
            Reminders.scheduleDeviceExpiry(devices)
            await pingAll()
        } catch { errorText = error.localizedDescription }
    }

    /// 测速点本机（飞牛）：服务就跑在它身上，它测自己只有回环假值——认法与服务地址同源：
    /// 地址（设置里可改）的主机部分命中哪台设备的地址，哪台就是测速点本机
    func isServiceHost(_ d: TSDevice) -> Bool {
        guard let host = URLComponents(string: FeiniuPing.endpoint)?.host, !host.isEmpty else { return false }
        return d.ipv4 == host || d.ipv6 == host
    }

    func pingAll() async {
        let online = devices.filter { $0.isOnline }
        for d in online { pinging.insert(d.id) }
        defer { for d in online { pinging.remove(d.id) } }

        // 先走飞牛测速点：整批地址一次问完，口径统一。
        // 测速点本机的地址不进名单（1.29）：让飞牛 ping 它自己的 tailnet 地址只会得到 ~0ms
        // 回环值，不是测量；它改走手机本机竞速探测（见下），详情里标「本机测」
        let host = online.first(where: isServiceHost)
        let fleet = online.filter { !isServiceHost($0) }
        var targets: [String] = []
        for d in fleet {
            if let ip = d.ipv4 { targets.append(ip) }
            if let ip = d.ipv6 { targets.append(ip) }
        }
        if !targets.isEmpty, let batch = await FeiniuPing.ping(targets: targets) {
            pingSource = .feiniu
            apply(batch, to: fleet)
            // 本机补测名单：测速点本机（恒定）+ 飞牛这轮双栈都没测到的设备（口径不同的
            // 第二个机会：飞牛看不到的、手机同网段也许能看到；测到如实标本机测）
            var needLocal = fleet.filter { pingMs[$0.id] == nil }
            if let host { needLocal.append(host) }
            if !needLocal.isEmpty {
                await probeLocally(needLocal)
            }
            withAnimation(Motion.standard) { resort() } // 延迟口径落定后按新状态重排
            return
        }

        // 飞牛不可达 → 整批回退本机竞速探测（测速点会在展开区如实标注）
        pingSource = .local
        clearFeiniuOnlyData(for: online)
        await probeLocally(online)
        withAnimation(Motion.standard) { resort() }
    }

    /// 本机竞速探测一批设备：并发上限 8（全舰队一起挤隧道会抬高后测设备的延迟），逐台落值
    private func probeLocally(_ devs: [TSDevice]) async {
        for start in stride(from: 0, to: devs.count, by: 8) {
            let chunk = Array(devs[start..<min(start + 8, devs.count)])
            await withTaskGroup(of: (TSDevice, ProbeOutcome).self) { group in
                for d in chunk {
                    group.addTask { (d, await PingService.probe(ipv4: d.ipv4, ipv6: d.ipv6)) }
                }
                for await (d, outcome) in group { recordLocalProbe(d, outcome) }
            }
        }
    }

    /// 本机探测结果落值：双栈各归各槽；测到值 → 记方式（详情口径行用），并清掉飞牛口径的
    /// 丢包/路径旧值（它们描述的是飞牛→设备的视角，配手机测得的值会串口径）；没测到 → 清方式标记
    private func recordLocalProbe(_ d: TSDevice, _ outcome: ProbeOutcome) {
        if d.ipv4 != nil { recordPing(id: d.id, isV6: false, ms: outcome.v4) }
        if d.ipv6 != nil { recordPing(id: d.id, isV6: true, ms: outcome.v6) }
        if outcome.v4 != nil || outcome.v6 != nil {
            localMethod[d.id] = outcome.method
            if let ip = d.ipv4 { statsByIP[ip] = nil }
            if let ip = d.ipv6 { statsByIP[ip] = nil }
            pathByID[d.id] = nil
        } else {
            localMethod[d.id] = nil
        }
    }

    func pingOne(_ d: TSDevice) async {
        guard d.ipv4 != nil || d.ipv6 != nil else { return }
        pinging.insert(d.id)
        defer { pinging.remove(d.id) }

        // 测速点本机不问飞牛（问了只有回环假值，1.29）：直接本机竞速探测
        if isServiceHost(d) {
            recordLocalProbe(d, await PingService.probe(ipv4: d.ipv4, ipv6: d.ipv6))
            withAnimation(Motion.standard) { resort() }
            return
        }

        var targets: [String] = []
        if let ip = d.ipv4 { targets.append(ip) }
        if let ip = d.ipv6 { targets.append(ip) }
        if let batch = await FeiniuPing.ping(targets: targets) {
            pingSource = .feiniu
            apply(batch, to: [d])
            // 飞牛没测到 → 本机竞速补测（与整批刷新同一口径）
            if pingMs[d.id] == nil {
                recordLocalProbe(d, await PingService.probe(ipv4: d.ipv4, ipv6: d.ipv6))
            }
            withAnimation(Motion.standard) { resort() }
            return
        }

        pingSource = .local
        clearFeiniuOnlyData(for: [d])
        recordLocalProbe(d, await PingService.probe(ipv4: d.ipv4, ipv6: d.ipv6))
        withAnimation(Motion.standard) { resort() }
    }

    /// 把飞牛一批结果落到各设备：延迟主值、丢包抖动、连接路径
    private func apply(_ batch: FeiniuPing.Batch, to devs: [TSDevice]) {
        for d in devs {
            if let ip = d.ipv4 {
                recordPing(id: d.id, isV6: false, ms: batch.ms[ip] ?? nil)
                statsByIP[ip] = batch.stats[ip]
            }
            if let ip = d.ipv6 {
                recordPing(id: d.id, isV6: true, ms: batch.ms[ip] ?? nil)
                statsByIP[ip] = batch.stats[ip]
            }
            if let p = (d.ipv4.flatMap { batch.paths[$0] }) ?? (d.ipv6.flatMap { batch.paths[$0] }) {
                pathByID[d.id] = p
            } else {
                pathByID[d.id] = nil
            }
            // 飞牛这轮给出了值 → 当前主值回到飞牛口径，清掉上一轮可能留下的本机测标记
            if pingMs[d.id] != nil { localMethod[d.id] = nil }
        }
    }

    /// 本机回退时，飞牛才有的口径（丢包抖动 / 路径）旧值会误导，清掉
    private func clearFeiniuOnlyData(for devs: [TSDevice]) {
        for d in devs {
            if let ip = d.ipv4 { statsByIP[ip] = nil }
            if let ip = d.ipv6 { statsByIP[ip] = nil }
            pathByID[d.id] = nil
        }
    }

    private func recordPing(id: String, isV6: Bool, ms: Double?) {
        pingDone.insert(id)
        if isV6 { pingV6Ms[id] = ms } else { pingV4Ms[id] = ms }
        // 主值口径：有 IPv6 结果优先 IPv6，否则 IPv4
        let primary = pingV6Ms[id] ?? pingV4Ms[id]
        withAnimation(Motion.snappy) {
            pingMs[id] = primary
            // 历史只记主栈（有 v6 地址记 v6，否则记 v4），避免双栈把同一轮记两次
            let isPrimaryFamily = (devices.first { $0.id == id }?.ipv6 != nil) ? isV6 : !isV6
            if let ms, isPrimaryFamily {
                var h = pingHistory[id] ?? []
                h.append(ms)
                pingHistory[id] = Array(h.suffix(15))
            }
        }
    }

    // MARK: - 展开时按需拉取（飞牛）

    /// 24h 走势：飞牛后台每分钟记录；用 IPv4 作口径（与展开区标注一致）。
    /// 1.29 加新鲜度门：源头本身就是 60s 一条的分钟级数据，已有曲线且 60s 内拉过就不再整段重拉 24h
    func loadHistory(for d: TSDevice) async {
        // 测速点本机没有飞牛记录：服务端 poller 明确排除 self，它的 24h 曲线恒为空，不必问
        guard !isServiceHost(d), let ip = d.ipv4 ?? d.ipv6 else { return }
        if series[d.id] != nil, let at = seriesFetchedAt[d.id], Date().timeIntervalSince(at) < 60 { return }
        if let s = await FeiniuPing.history(ip: ip) {
            series[d.id] = s
            seriesFetchedAt[d.id] = Date()
        } else {
            series[d.id] = nil
            seriesFetchedAt[d.id] = nil
        }
    }

    func loadProbes(for d: TSDevice) async {
        guard d.isOnline, let ip = d.ipv4, let list = ports[d.id], !list.isEmpty else { return }
        if let r = await FeiniuPing.probe(ip: ip, ports: list) {
            probeResults[d.id] = r
            probeUnavailable.remove(d.id)
        } else {
            probeResults[d.id] = nil
            probeUnavailable.insert(d.id)
        }
    }

    func setPorts(_ id: String, _ list: [Int]) {
        if list.isEmpty { ports[id] = nil; probeResults[id] = nil } else { ports[id] = list }
        UserDefaults.standard.set(ports, forKey: portsKey)
    }

    // MARK: - 置顶 / 排序

    func togglePin(_ id: String) {
        if pinned.contains(id) { pinned.remove(id) } else { pinned.insert(id) }
        UserDefaults.standard.set(Array(pinned), forKey: pinKey)
        withAnimation(Motion.standard) { resort() }
    }

    private func resort() {
        // 置顶仍最优先（用户手动意图）；其后按 1.16 延迟口径：在先、ICMP 不通次之、未测再次、离线最后；
        // 1.21 起同组内按延迟升序（快在前），没有延迟值的（不通/未测/离线）用 +∞ 落到同档末尾、回退按名称排
        devices.sort {
            (pinned.contains($0.id) ? 0 : 1, reach(of: $0).rank, pingMs[$0.id] ?? .infinity, $0.displayName.lowercased()) <
            (pinned.contains($1.id) ? 0 : 1, reach(of: $1).rank, pingMs[$1.id] ?? .infinity, $1.displayName.lowercased())
        }
    }

    /// 「在线」计数跟新口径走：只有实测到延迟的才算
    var onlineCount: Int { devices.filter { reach(of: $0) == .online }.count }
}
