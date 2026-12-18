import Foundation

struct ClaudeConfig: Codable {
    var gatewayHost: String = "your-mac.local"
    var gatewayPort: Int = 18790
    var videoFrameInterval: TimeInterval = 1.0
    var videoJPEGQuality: Double = 0.85
    var speechPauseThreshold: TimeInterval = 1.5
    var elevenLabsAPIKey: String = ""
    var elevenLabsVoiceId: String = "21m00Tcm4TlvDq8ikWAM" // Rachel (default)
    var channelToken: String = ""

    /// Host as typed, cleaned up: no spaces, no "http://" or "ws://", no ":port", no "/path".
    var cleanHost: String {
        var h = gatewayHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = h.range(of: "://") { h = String(h[r.upperBound...]) }
        if let slash = h.firstIndex(of: "/") { h = String(h[..<slash]) }
        if let colon = h.lastIndex(of: ":"), h.filter({ $0 == ":" }).count == 1 { h = String(h[..<colon]) }
        h = h.filter { !$0.isWhitespace }
        return h.isEmpty ? "localhost" : h
    }

    var cleanToken: String {
        channelToken.filter { !$0.isWhitespace }
    }

    var baseURL: URL {
        URL(string: "http://\(cleanHost):\(gatewayPort)") ?? URL(string: "http://localhost:18790")!
    }

    var wsURL: URL {
        var comps = URLComponents()
        comps.scheme = "ws"
        comps.host = cleanHost
        comps.port = gatewayPort
        comps.path = "/ws"
        if !cleanToken.isEmpty {
            comps.queryItems = [URLQueryItem(name: "token", value: cleanToken)]
        }
        return comps.url ?? URL(string: "ws://localhost:18790/ws")!
    }

    var chatURL: URL { baseURL.appendingPathComponent("chat") }
    var healthURL: URL { baseURL.appendingPathComponent("health") }
    var toolsURL: URL { baseURL.appendingPathComponent("tools") }

    // MARK: - Persistence

    private static let storageKey = "ClaudeConfig"

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    static func load() -> ClaudeConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let config = try? JSONDecoder().decode(ClaudeConfig.self, from: data) else {
            return ClaudeConfig()
        }
        return config
    }
}
