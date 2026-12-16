import Foundation

/// The Messages API over HTTP (there is no official Swift SDK), streamed.
/// Content blocks are kept as raw JSON dictionaries so thinking blocks and
/// their signatures go back to the API exactly as they came.
struct ClaudeClient {
    var apiKey: String
    var model: String
    var effort: String

    struct Reply {
        var content: [[String: Any]]
        var stopReason: String
        var stopDetails: [String: Any]?
    }

    enum Failure: LocalizedError {
        case http(Int, String)
        case stream(String)
        var errorDescription: String? {
            switch self {
            case .http(let code, let body):
                switch code {
                case 401: return "Claude did not accept the API key. Check it in Settings, Assistant."
                case 429: return "Claude is rate limited right now. Try again in a moment."
                case 529, 503: return "Claude is overloaded right now. Try again in a moment."
                default: return "Claude returned \(code): \(body.prefix(300))"
                }
            case .stream(let s): return "Claude's reply was cut off: \(s)"
            }
        }
    }

    /// One request. `onText` receives visible text as it arrives.
    func send(system: [[String: Any]], tools: [[String: Any]], messages: [[String: Any]],
              onText: @escaping @Sendable (String) -> Void) async throws -> Reply {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        // Server side fallback: a declined request is re-run on Anthropic's
        // recommended model instead of coming back as a refusal.
        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 64000,
            "stream": true,
            "system": system,
            "tools": tools,
            "messages": messages,
            "thinking": ["type": "adaptive"],
            "output_config": ["effort": effort],
            "fallbacks": "default",
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            var text = ""
            for try await line in bytes.lines { text += line }
            throw Failure.http(status, text)
        }

        var blocks: [Int: [String: Any]] = [:]
        var partialJSON: [Int: String] = [:]
        var stopReason = ""
        var stopDetails: [String: Any]?
        var event = ""

        for try await line in bytes.lines {
            if line.hasPrefix("event:") { event = line.dropFirst(6).trimmingCharacters(in: .whitespaces); continue }
            guard line.hasPrefix("data:") else { continue }
            let data = Data(line.dropFirst(5).utf8)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let type = obj["type"] as? String ?? event
            switch type {
            case "content_block_start":
                if let i = obj["index"] as? Int, let b = obj["content_block"] as? [String: Any] {
                    blocks[i] = b
                    if b["type"] as? String == "tool_use" { partialJSON[i] = "" }
                }
            case "content_block_delta":
                guard let i = obj["index"] as? Int, let d = obj["delta"] as? [String: Any] else { break }
                var b = blocks[i] ?? [:]
                switch d["type"] as? String {
                case "text_delta":
                    let t = d["text"] as? String ?? ""
                    b["text"] = (b["text"] as? String ?? "") + t
                    onText(t)
                case "thinking_delta":
                    b["thinking"] = (b["thinking"] as? String ?? "") + (d["thinking"] as? String ?? "")
                case "signature_delta":
                    b["signature"] = (b["signature"] as? String ?? "") + (d["signature"] as? String ?? "")
                case "input_json_delta":
                    partialJSON[i, default: ""] += d["partial_json"] as? String ?? ""
                default: break
                }
                blocks[i] = b
            case "content_block_stop":
                if let i = obj["index"] as? Int, let json = partialJSON[i] {
                    // Parsed here; a truncated or invalid input is flagged and
                    // answered with an error result rather than run.
                    if json.isEmpty {
                        blocks[i]?["input"] = [String: Any]()
                    } else if let v = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] {
                        blocks[i]?["input"] = v
                    } else {
                        blocks[i]?["input"] = [String: Any]()
                        blocks[i]?["_invalid_input"] = true
                    }
                }
            case "message_delta":
                if let d = obj["delta"] as? [String: Any] {
                    if let s = d["stop_reason"] as? String { stopReason = s }
                    if let sd = d["stop_details"] as? [String: Any] { stopDetails = sd }
                }
            case "error":
                let msg = (obj["error"] as? [String: Any])?["message"] as? String ?? "unknown error"
                throw Failure.stream(msg)
            default: break
            }
        }
        let content = blocks.keys.sorted().compactMap { blocks[$0] }
        return Reply(content: content, stopReason: stopReason, stopDetails: stopDetails)
    }

    /// What goes back into the conversation. After a fallback, blocks the
    /// declined model produced before the last fallback marker are dropped
    /// (thinking and tool calls), as the API requires; everything else is
    /// echoed unchanged.
    static func echo(_ content: [[String: Any]]) -> [[String: Any]] {
        let clean = content.map { b -> [String: Any] in var b = b; b.removeValue(forKey: "_invalid_input"); return b }
        guard let last = clean.lastIndex(where: { $0["type"] as? String == "fallback" }) else { return clean }
        let dropped: Set<String> = ["thinking", "redacted_thinking", "tool_use", "server_tool_use"]
        return clean.enumerated().compactMap { i, b in
            (i < last && dropped.contains(b["type"] as? String ?? "")) ? nil : b
        }
    }
}
