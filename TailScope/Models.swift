import Foundation

extension Optional where Wrapped == String {
    /// 空串视同缺失：API 对个别节点（如 muse 这台 VM）os / clientVersion 回的是 "" 而不是 null，
    /// 不归一化就会在详情页渲染成一整行空白（2026-12-03 mi 截图）
    var nonEmpty: String? {
        guard let s = self, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return s
    }
}

/// Tailscale API v2 设备：GET /api/v2/tailnet/-/devices?fields=all
struct TSDevice: Codable, Identifiable, Hashable {
    let id: String
    var nodeId: String?
    var name: String?            // MagicDNS 全名，如 vultr.tail1234.ts.net
    var hostname: String?
    var os: String?
    var addresses: [String]?     // [IPv4 100.x, IPv6 fd7a:...]
    var connectedToControl: Bool?
    var lastSeen: Date?
    var user: String?
    var clientVersion: String?
    var updateAvailable: Bool?
    var tags: [String]?
    var clientConnectivity: ClientConnectivity?
    var expires: Date?                 // 设备密钥到期时间（API 在关闭到期时给 0001 年零值）
    var keyExpiryDisabled: Bool?

    struct ClientConnectivity: Codable, Hashable {
        struct Region: Codable, Hashable { var latencyMs: Double?; var preferred: Bool? }
        var latency: [String: Region]?
        var endpoints: [String]?
    }

    var isOnline: Bool { connectedToControl ?? false }
    /// 系统行显示值：空串/缺失统一成 "—"，不留空白行
    var osDisplay: String { os.nonEmpty ?? "—" }
    /// 设备密钥剩余天数：已关闭到期 / 零值 / 缺失 → nil；已过期给负数
    var keyDaysLeft: Int? {
        guard keyExpiryDisabled != true, let e = expires,
              Calendar.current.component(.year, from: e) > 2000 else { return nil }
        return Calendar.current.dateComponents([.day], from: .now, to: e).day
    }
    var ipv4: String? { addresses?.first { $0.contains(".") } }
    var ipv6: String? { addresses?.first { $0.contains(":") } }
    var dnsName: String? { name }
    var displayName: String {
        if let h = hostname, !h.isEmpty { return h }
        return name?.split(separator: ".").first.map(String.init) ?? "Unknown"
    }
    /// fields=all 才有：最低的 DERP 延迟（控制面测的，非本机直连 Ping）
    var bestDERP: (region: String, ms: Double)? {
        clientConnectivity?.latency?
            .compactMap { k, v in v.latencyMs.map { (k, $0) } }
            .min { $0.1 < $1.1 }
    }
    /// 品牌图标键：先按主机名/全名里的发行版关键词认（Ubuntu、Debian…），
    /// 认不出再按系统家族退（macOS/iOS→apple、linux→通用 Linux 企鹅）
    var brandKey: String? {
        let hay = ((hostname ?? "") + " " + (name ?? "")).lowercased()
        if hay.contains("ubuntu") { return "ubuntu" }
        if hay.contains("debian") { return "debian" }
        if hay.contains("raspberry") || hay.contains("raspbian") { return "raspberrypi" }
        if hay.contains("archlinux") || hay.contains("arch linux") { return "archlinux" }
        if hay.contains("fedora") { return "fedora" }
        if hay.contains("openwrt") || hay.contains("istoreos") { return "openwrt" }
        // 本人舰队里已确认的发行版：主机名不带发行版名、API 也不给字段，按名映射（mi 增删随时改这里）
        switch (hostname ?? "").lowercased() {
        case "vultr-jp-gpu": return "ubuntu" // Ubuntu 24.04
        case "free200": return "debian"      // Debian 13
        case "muse": return "linux"          // 本机 VM，API 不给 os 字段，按名认 Linux
        default: break
        }
        switch (os ?? "").lowercased() {
        case let s where s.contains("mac") || s.contains("ios") || s.contains("tvos"): return "apple"
        case let s where s.contains("windows"): return "windows"
        case let s where s.contains("android"): return "android"
        case let s where s.contains("linux"): return "linux"
        default: return nil
        }
    }
    var osSymbol: String {
        switch (os ?? "").lowercased() {
        case let s where s.contains("mac"): return "laptopcomputer"
        case let s where s.contains("ios"): return "iphone"
        case let s where s.contains("iphone"): return "iphone"
        case let s where s.contains("android"): return "phone.fill"
        case let s where s.contains("windows"): return "pc"
        case let s where s.contains("linux"): return "server.rack"
        default: return "desktopcomputer"
        }
    }
}

struct DevicesResponse: Codable { var devices: [TSDevice] }
