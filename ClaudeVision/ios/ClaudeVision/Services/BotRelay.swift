import SwiftUI
import CryptoKit
import Security

/// Phrase gate for the Existing Grok Bot relay ("Ask my bot …").
enum BotVoice {
    /// Apple Speech often swaps "bot" for these. Applied only to the invocation prefix,
    /// never to words inside the question (e.g. "ask my bot about my boss").
    private static let botAlternates =
        #"bot|boss|bought|both|bob|boat|butt|bud|box|bart|pot|body|baud|bott|bop|bark"#

    private static var invocationRegex: String {
        #"^\s*(?:(?:please|can you|could you|hey)\s+)?ask\s+(?:my(?:\s+grok)?|grok|the)\s+(?:"#
            + botAlternates + #")"#
    }

    /// Normalize a mis-heard invocation to "Ask my bot …" when a request follows.
    static func correctInvocation(_ raw: String) -> String {
        let re = invocationRegex + #"(?!['’])(?=[\s,.:;!?-]+[^\s\p{P}])"#
        guard let prefix = raw.range(of: re, options: [.caseInsensitive, .regularExpression]) else { return raw }
        return "Ask my bot" + raw[prefix.upperBound...]
    }

    /// Returns the question after a recognized "Ask my bot" prefix (including STT mishears), or nil.
    static func request(_ raw: String, enabled: Bool) -> String? {
        guard enabled else { return nil }
        let input = correctInvocation(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let re = #"^(?:(?:please|can you|could you)\s+)?ask\s+(?:my(?:\s+grok)?|grok|the)\s+(?:"#
            + botAlternates + #")\b"#
        guard let r = input.range(of: re, options: [.anchored, .caseInsensitive, .regularExpression]),
              r.upperBound == input.endIndex || input[r.upperBound].isWhitespace || input[r.upperBound].isPunctuation
        else { return nil }

        let question = String(input[r.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return question.isEmpty ? nil : question
    }
}

private final class NoBotRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Webhook → Grok Bot routine → Mac MCP `openvision_reply` → spoken answer on the phone.
struct BotRelay: Codable {
    var webhook = ""
    var key = ""
    var tunnel = ""

    static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ClaudeVision.botRelay",
            kSecAttrAccount as String: "routine"
        ]
    }

    static func load() -> Self? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    struct Problem: LocalizedError {
        var text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    private func https(_ value: String) throws -> URL {
        guard let url = URL(string: value), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, url.fragment == nil else {
            throw Problem("Use the full HTTPS URLs from Grok Bot and the tunnel.")
        }
        return url
    }

    private static func randomSecret() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    mutating func save() throws {
        webhook = webhook.trimmingCharacters(in: .whitespacesAndNewlines)
        tunnel = tunnel.trimmingCharacters(in: .whitespacesAndNewlines)
        key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.lowercased().hasPrefix("bearer ") { key = String(key.dropFirst(7)) }
        if key.lowercased().hasPrefix("authorization: bearer ") { key = String(key.dropFirst(22)) }
        let relay = try https(tunnel)
        let target = try https(webhook)
        guard target.host != relay.host, !target.path.isEmpty, !key.isEmpty, !key.contains(where: \.isWhitespace),
              relay.query == nil, ["", "/", "/mcp"].contains(relay.path) else {
            throw Problem("Check the routine URL, key and tunnel. The routine URL must come from Grok Bot.")
        }
        if relay.path == "/mcp" { tunnel = relay.deletingLastPathComponent().absoluteString }
        let attrs: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(self),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var code = SecItemUpdate(Self.query as CFDictionary, attrs as CFDictionary)
        if code == errSecItemNotFound {
            code = SecItemAdd(Self.query.merging(attrs) { _, new in new } as CFDictionary, nil)
        }
        guard code == errSecSuccess else { throw Problem("Could not save the routine in Keychain.") }
        UserDefaults.standard.set(true, forKey: "existingBot.enabled")
    }

    static func disconnect() {
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.set(false, forKey: "existingBot.enabled")
    }

    func ask(_ question: String, onStatus: (@MainActor (String) -> Void)? = nil) async throws -> String {
        await onStatus?("Checking the Mac tunnel…")
        guard !question.isEmpty else { throw Problem("Say ask my bot followed by your question.") }
        let relay = try https(tunnel)
        let target = try https(webhook)
        let session = URLSession(configuration: .ephemeral, delegate: NoBotRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var health = URLRequest(url: relay.appendingPathComponent("health"), timeoutInterval: 8)
        health.cachePolicy = .reloadIgnoringLocalCacheData
        let (hello, status) = try await session.data(for: health)
        let service = (try? JSONSerialization.jsonObject(with: hello) as? [String: Any])?["service"] as? String
        guard (status as? HTTPURLResponse)?.statusCode == 200,
              service == "OpenVision" || service == "VisionClaude"
        else { throw Problem("The Mac relay is offline. Check the tunnel URL.") }
        try Task.checkCancellation()

        let secret = SHA256.hash(data: Data(Self.randomSecret().utf8)).map { String(format: "%02x", $0) }.joined()
        let id = SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined()
        var post = URLRequest(url: target, timeoutInterval: 20)
        post.httpMethod = "POST"
        post.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.httpBody = try JSONEncoder().encode([
            "request_id": id,
            "question": String(question.prefix(1500)),
            "source": "visionclaude"
        ])
        await onStatus?("Mac relay reached. Sending the request to Grok Bot…")
        let (_, ack) = try await session.data(for: post)
        guard (ack as? HTTPURLResponse)?.statusCode == 200 else {
            throw Problem("Grok Bot rejected the webhook. Check the routine URL, key and status.")
        }

        var read = URLRequest(url: relay.appendingPathComponent("reply"), timeoutInterval: 8)
        read.httpMethod = "POST"
        read.httpBody = Data("{}".utf8)
        read.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            let remaining = max(0, Int(ceil(deadline.timeIntervalSinceNow)))
            await onStatus?(
                "Webhook accepted. Waiting for openvision_reply (\(remaining)s left). Check the Grok Bot routine for an approval prompt."
            )
            try await Task.sleep(nanoseconds: 2_000_000_000)
            let (data, response) = try await session.data(for: read)
            if (response as? HTTPURLResponse)?.statusCode == 204 { continue }
            struct Reply: Decodable { let answer: String }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let answer = try? JSONDecoder().decode(Reply.self, from: data).answer else {
                throw Problem("The reply connector is unavailable. Check your Mac.")
            }
            return String(answer.prefix(2000))
        }
        throw Problem(
            "Webhook accepted, but no matching reply arrived. Check the latest routine run in Grok Bot. It must call openvision_reply with the original request_id."
        )
    }
}

struct BotRelayView: View {
    @State private var relay = BotRelay.load() ?? BotRelay()
    @State private var feedback = ""
    @State private var test: Task<Void, Never>?
    @AppStorage("existingBot.enabled") private var enabled = false

    private var busy: Bool { test != nil }

    var body: some View {
        Form {
            Section {
                SecureField("Routine webhook URL", text: $relay.webhook)
                SecureField("Routine key", text: $relay.key)
                TextField("Mac tunnel URL", text: $relay.tunnel)
            } header: {
                Text("Grok Bot routine")
            } footer: {
                Text("Use the HTTPS webhook and key from your Bot’s routine. Paste only the tunnel base address (from Start test.command) in the last field. Keep the iPhone unlocked and the Mac awake.")
            }
            .disabled(busy)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)

            Section {
                Button("Save and enable") {
                    do {
                        try relay.save()
                        feedback = "Saved. Test the connection below."
                    } catch {
                        feedback = error.localizedDescription
                    }
                }
                if enabled {
                    Button("Test saved connection") {
                        guard let saved = BotRelay.load() else {
                            feedback = "Unlock and save the settings again."
                            return
                        }
                        test = Task { @MainActor in
                            defer { test = nil }
                            do {
                                let result = try await saved.ask(
                                    "Connection test. Call the OpenVision tool openvision_reply exactly once with the webhook request_id unchanged and answer set to VisionClaude connected. Do not use Gmail or other tools. A chat response alone will not reach the phone.",
                                    onStatus: { feedback = $0 }
                                )
                                feedback = "Reply received. " + result
                            } catch {
                                feedback = Task.isCancelled
                                    ? "Stopped waiting. A submitted routine may still finish."
                                    : error.localizedDescription
                            }
                        }
                    }
                    Button("Disconnect", role: .destructive) {
                        BotRelay.disconnect()
                        relay = BotRelay()
                        feedback = ""
                    }
                }
            }
            .disabled(busy)

            Section {
                if busy {
                    HStack {
                        ProgressView()
                        Spacer()
                        Button("Cancel test") { test?.cancel() }
                    }
                }
                if !feedback.isEmpty { Text(feedback) }
            } footer: {
                Text("Say “Hey Jarvis, ask my bot” followed by your question. Replies pass through the Mac tunnel. Speech stays on this phone. Your bot may keep its own history. Start the Mac connector from ClaudeVision/GrokBotConnector.")
            }
        }
        .onDisappear { test?.cancel() }
        .navigationTitle("Existing Grok Bot")
    }
}
