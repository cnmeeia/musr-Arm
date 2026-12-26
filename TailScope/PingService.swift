import Foundation
import Darwin
import Network

/// 本机探测结果（竞速版）：双栈各自的实测值 + 主值的取得方式。
/// method 只描述主值（口径与 DeviceStore 一致：有 v6 用 v6）：「ICMPv4」/「ICMPv6」/「TCP 443」——
/// 出现 TCP 说明这台设备把 ICMP 拦了、只有服务端口通（istore 的典型形态），详情页如实标注。
struct ProbeOutcome {
    var v4: Double?
    var v6: Double?
    var method: String?
}

/// 手机本机探测（1.29 换竞速引擎，设计借自 mi 提供的并行实现版）：
/// - ICMPv4 与 ICMPv6 **同时**发（单发定胜负，超时 700ms），两条车道都收齐才定双栈口径；
/// - TCP 握手（443/80/22/8080 四口竞速）延迟 400ms 启动做对冲：ICMP 全灭时它已经在路上，
///   不用等 ICMP 超时完才开始——单台总耗时上限 ≈ 400 + 900 ≈ 1.3s（旧串行三连发版单栈最坏 2.4s）；
/// - 计时用 ContinuousClock 单调时钟，不受系统时间跳变影响。
/// 前提不变：本机 Tailscale 已连接，100.x / fd7a: 的流量才会经隧道走；没连时全灭属正常。
/// ICMP 走 SOCK_DGRAM（内核填 ID 与校验和），无需任何 entitlement。
enum PingService {
    static func probe(ipv4: String?, ipv6: String?) async -> ProbeOutcome {
        // TCP 对冲车道先挂起：400ms 后启动，ICMP 已命中就直接取消、不发包
        let hedge = Task { () -> (ms: Double, port: UInt16, isV6: Bool)? in
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return nil }
            if let v4 = ipv4, let r = await tcpFallback(host: v4) { return (r.ms, r.port, false) }
            if Task.isCancelled { return nil }
            if let v6 = ipv6, let r = await tcpFallback(host: v6) { return (r.ms, r.port, true) }
            return nil
        }

        // ICMP 双车道同时发，各自单发 700ms 上限，两条都收齐（命中即回、未命中等满超时）
        async let v4shot: Double? = {
            guard let ipv4 else { return nil }
            return await icmp(ip: ipv4, isV6: false)
        }()
        async let v6shot: Double? = {
            guard let ipv6 else { return nil }
            return await icmp(ip: ipv6, isV6: true)
        }()
        let v4 = await v4shot
        let v6 = await v6shot

        if v4 != nil || v6 != nil {
            hedge.cancel()
            return ProbeOutcome(v4: v4, v6: v6, method: v6 != nil ? "ICMPv6" : "ICMPv4")
        }
        // ICMP 全灭才等对冲车道：它 400ms 已启动，这时多半快有结果了
        if let hit = await hedge.value {
            return ProbeOutcome(v4: hit.isV6 ? nil : hit.ms,
                                v6: hit.isV6 ? hit.ms : nil,
                                method: "TCP \(hit.port)")
        }
        return ProbeOutcome(v4: nil, v6: nil, method: nil)
    }

    // MARK: - ICMP（v4/v6 共用，单发）

    private static func icmp(ip: String, isV6: Bool) async -> Double? {
        await Task.detached(priority: .utility) { pingOnce(ip: ip, isV6: isV6) }.value
    }

    private static func pingOnce(ip: String, isV6: Bool) -> Double? {
        var storage = sockaddr_storage()
        let sockLen: socklen_t
        let proto: Int32
        let replyType: UInt8
        if isV6 {
            var a = sockaddr_in6()
            a.sin6_family = sa_family_t(AF_INET6)
            guard inet_pton(AF_INET6, ip, &a.sin6_addr) == 1 else { return nil }
            memcpy(&storage, &a, MemoryLayout<sockaddr_in6>.size)
            sockLen = socklen_t(MemoryLayout<sockaddr_in6>.size)
            proto = IPPROTO_ICMPV6
            replyType = 129 // ICMPv6 Echo Reply
        } else {
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET)
            guard inet_pton(AF_INET, ip, &a.sin_addr) == 1 else { return nil }
            memcpy(&storage, &a, MemoryLayout<sockaddr_in>.size)
            sockLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            proto = IPPROTO_ICMP
            replyType = 0 // ICMP Echo Reply
        }

        let fd = socket(isV6 ? AF_INET6 : AF_INET, SOCK_DGRAM, proto)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 700_000) // 单发超时 700ms（旧版 800ms×3 连发是耗时主因）
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var packet = [UInt8](repeating: 0xAB, count: 32)
        packet[0] = isV6 ? 128 : 8 // Echo Request；校验和与 ID 由内核填，序号恒 0（单发无串包问题）
        packet[1] = 0

        let clock = ContinuousClock()
        let start = clock.now
        let sent = packet.withUnsafeBytes { p in
            withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, p.baseAddress, p.count, 0, $0, sockLen)
                }
            }
        }
        guard sent > 0 else { return nil }

        var buf = [UInt8](repeating: 0, count: 512)
        let n = recv(fd, &buf, buf.count, 0)
        guard n >= 8, buf[0] == replyType else { return nil }
        return elapsedMs(from: start, clock: clock)
    }

    // MARK: - TCP 对冲（ICMP 被设备防火墙拦时，如 iStore）

    /// 四个常用端口同时握手，第一个连通的胜出；全灭返回 nil
    private static func tcpFallback(host: String) async -> (ms: Double, port: UInt16)? {
        await withTaskGroup(of: (UInt16, Double?).self) { group in
            for port in [UInt16(443), 80, 22, 8080] {
                group.addTask { (port, await tcpProbe(host: host, port: port)) }
            }
            for await (port, ms) in group {
                if let ms { group.cancelAll(); return (ms, port) }
            }
            return nil
        }
    }

    private static func tcpProbe(host: String, port: UInt16) async -> Double? {
        await withCheckedContinuation { cont in
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let box = ResumeBox()
            let clock = ContinuousClock()
            let start = clock.now
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if box.claim() { conn.cancel(); cont.resume(returning: elapsedMs(from: start, clock: clock)) }
                case .failed, .cancelled:
                    if box.claim() { cont.resume(returning: nil) }
                default: break
                }
            }
            conn.start(queue: .global(qos: .utility))
            Task {
                try? await Task.sleep(for: .milliseconds(900))
                if box.claim() { conn.cancel(); cont.resume(returning: nil) }
            }
        }
    }

    private static func elapsedMs(from start: ContinuousClock.Instant, clock: ContinuousClock) -> Double {
        let d = start.duration(to: clock.now)
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }
}

/// TCP 探测的 resume 竞争：状态回调与 900ms 看门狗谁先到谁赢，只 resume 一次
private final class ResumeBox: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true; return true
    }
}
