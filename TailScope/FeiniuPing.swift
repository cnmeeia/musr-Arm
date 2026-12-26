import Foundation

/// 飞牛测速点客户端（tailscope-ping v2）：Ping / 丢包抖动 / 连接路径 / 24h 历史 / TCP 端口探测。
/// 全部从飞牛的位置测，口径稳定；服务不可达时各接口返回 nil，上层回退本机 Ping 并标注。
enum FeiniuPing {
    static let endpointKey = "tailscope.pingEndpoint"
    static let defaultEndpoint = "http://100.64.0.1:18787"

    static var endpoint: String {
        let raw = UserDefaults.standard.string(forKey: endpointKey) ?? defaultEndpoint
        return raw.hasSuffix("/") ? String(raw.dropLast()) : raw
    }

    // MARK: 数据结构

    /// 一个地址的一轮实测：min 作主值，loss / jitter 补口径（count 发里丢了多少、波动多大）
    struct Stats: Decodable, Hashable {
        let min: Double?
        let avg: Double?
        let jitter: Double?
        let loss: Double?
        let sent: Int?
    }

    /// 连接路径——注意是「飞牛 → 该设备」的路径，不是手机的
    struct PathInfo: Decodable, Hashable {
        let kind: String      // direct / relay / idle / offline / self
        let addr: String?     // 直连时对端的公网地址:端口
        let relay: String?    // DERP 区域码，如 tok / hkg
    }

    struct Batch {
        var ms: [String: Double?]
        var stats: [String: Stats]
        var paths: [String: PathInfo]
    }

    struct Series: Decodable, Hashable {
        let start: Int
        let step: Int
        let ms: [Double?]
        let down: [Int]
        let min: Double?
        let max: Double?
        let avg: Double?
        let downMinutes: Int
        let samples: Int
    }

    private struct PingResponse: Decodable {
        let results: [String: Double?]
        let stats: [String: Stats]?
        let paths: [String: PathInfo]?
    }
    private struct ProbeResponse: Decodable { let results: [String: Double?] }

    // MARK: 请求

    private static func get(_ path: String, _ items: [URLQueryItem], timeout: TimeInterval) async -> Data? {
        guard var comps = URLComponents(string: endpoint + path) else { return nil }
        comps.queryItems = items
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return data
        } catch { return nil }
    }

    /// 批量测一组地址（每个 count 发）。整体失败（服务不可达）返回 nil，触发回退。
    static func ping(targets: [String], count: Int = 8) async -> Batch? {
        guard !targets.isEmpty else { return Batch(ms: [:], stats: [:], paths: [:]) }
        guard let data = await get("/ping", [
            URLQueryItem(name: "targets", value: targets.joined(separator: ",")),
            URLQueryItem(name: "count", value: String(count)),
        ], timeout: 15),
              let r = try? JSONDecoder().decode(PingResponse.self, from: data) else { return nil }
        return Batch(ms: r.results, stats: r.stats ?? [:], paths: r.paths ?? [:])
    }

    /// 飞牛后台每分钟记录的延迟曲线；服务不可达或没数据返回 nil
    static func history(ip: String, hours: Int = 24) async -> Series? {
        guard let data = await get("/history", [
            URLQueryItem(name: "ip", value: ip),
            URLQueryItem(name: "hours", value: String(hours)),
        ], timeout: 8),
              let s = try? JSONDecoder().decode(Series.self, from: data), s.samples > 0 else { return nil }
        return s
    }

    /// TCP 端口探测：返回 port -> 连接耗时 ms（nil = 不通）；服务不可达返回 nil
    static func probe(ip: String, ports: [Int]) async -> [Int: Double?]? {
        guard !ports.isEmpty,
              let data = await get("/probe", [
                URLQueryItem(name: "targets", value: ports.map { "\(ip):\($0)" }.joined(separator: ",")),
              ], timeout: 8),
              let r = try? JSONDecoder().decode(ProbeResponse.self, from: data) else { return nil }
        var out: [Int: Double?] = [:]
        for p in ports { out.updateValue(r.results["\(ip):\(p)"] ?? nil, forKey: p) }
        return out
    }

    /// 让飞牛发一条测试推送；返回是否发出（nil = 飞牛不可达）
    static func notifyTest() async -> Bool? {
        guard let data = await get("/notify-test", [], timeout: 12),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["sent"] as? Bool ?? false
    }
}
