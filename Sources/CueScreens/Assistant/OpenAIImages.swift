import Foundation

/// Graphics from OpenAI's image API: sermon title art, song backgrounds,
/// announcement slides. Saved into the library's Media folder.
enum OpenAIImages {
    enum Failure: LocalizedError {
        case noKey, http(Int, String), empty
        var errorDescription: String? {
            switch self {
            case .noKey: "No OpenAI API key. Add one in Settings, Assistant, to make graphics."
            case .http(let c, let b): "OpenAI returned \(c): \(b.prefix(300))"
            case .empty: "OpenAI returned no image."
            }
        }
    }

    /// Makes a landscape image and returns the saved file.
    static func generate(prompt: String, name: String) async throws -> URL {
        guard let key = Keychain.get(Keychain.openAI) else { throw Failure.noKey }
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/images/generations")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": AssistantPrefs.imageModel,
            "prompt": prompt,
            "size": "1536x1024",
            "n": 1,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure.http(code, String(data: data, encoding: .utf8) ?? "") }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (obj["data"] as? [[String: Any]])?.first else { throw Failure.empty }

        let png: Data
        if let b64 = first["b64_json"] as? String, let d = Data(base64Encoded: b64) {
            png = d
        } else if let urlString = first["url"] as? String, let url = URL(string: urlString) {
            png = try await URLSession.shared.data(from: url).0
        } else {
            throw Failure.empty
        }
        let safe = name.replacingOccurrences(of: "[^A-Za-z0-9 _-]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let stamp = Int(Date().timeIntervalSince1970)
        let url = Store.shared.mediaDir.appendingPathComponent("\(safe.isEmpty ? "Graphic" : safe) \(stamp).png")
        try png.write(to: url, options: .atomic)
        return url
    }
}
