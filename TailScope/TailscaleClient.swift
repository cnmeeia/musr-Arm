import Foundation

enum TSClientError: LocalizedError {
    case noKey, http(Int), badData
    var errorDescription: String? {
        switch self {
        case .noKey: return "还没填 API Key"
        case .http(let c): return "Tailscale API 返回 \(c)（401 多半是 Key 过期/无 devices:read 权限）"
        case .badData: return "返回数据解析失败"
        }
    }
}

struct TailscaleClient {
    /// tailnet 用 "-" = Key 所属的默认 tailnet，不用记 tailnet 名
    func fetchDevices(apiKey: String) async throws -> [TSDevice] {
        var comps = URLComponents(string: "https://api.tailscale.com/api/v2/tailnet/-/devices")!
        comps.queryItems = [URLQueryItem(name: "fields", value: "all")]
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 15
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw TSClientError.badData }
        guard http.statusCode == 200 else { throw TSClientError.http(http.statusCode) }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .custom { d in
            let s = try d.singleValueContainer().decode(String.self)
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let dt = f.date(from: s) { return dt }
            f.formatOptions = [.withInternetDateTime]
            if let dt = f.date(from: s) { return dt }
            throw TSClientError.badData
        }
        return try dec.decode(DevicesResponse.self, from: data).devices
    }
}
