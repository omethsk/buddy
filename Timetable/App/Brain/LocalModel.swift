import Foundation

/// Talks to a local LM Studio server through its OpenAI-compatible endpoints.
struct LocalModel {
    var server: String
    var model: String

    struct Message: Codable, Equatable {
        var role: String
        var content: String
    }

    enum Failure: LocalizedError {
        case offline, noChatModel, bad(String)
        var errorDescription: String? {
            switch self {
            case .offline: "LM Studio isn't running. Open it and start the local server (Developer tab)."
            case .noChatModel: "No chat model is loaded in LM Studio. Load Gemma there first."
            case .bad(let s): s
            }
        }
    }

    private var base: URL? { URL(string: server.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/v1", with: "")) }

    /// Model ids LM Studio reports, chat models first.
    func listModels() async throws -> [String] {
        guard let u = base?.appendingPathComponent("v1/models") else { throw Failure.offline }
        struct R: Decodable { struct M: Decodable { let id: String }; let data: [M] }
        let r: R = try await get(u)
        return r.data.map(\.id)
    }

    // MARK: Loading and unloading (LM Studio's native API)

    struct Installed: Decodable {
        struct Instance: Decodable { let id: String }
        let type: String
        let key: String
        let loaded_instances: [Instance]
    }

    /// Every model LM Studio has on disk, with which ones are in memory.
    func installed() async throws -> [Installed] {
        guard let u = base?.appendingPathComponent("api/v1/models") else { throw Failure.offline }
        struct R: Decodable { let models: [Installed] }
        let r: R = try await get(u)
        return r.models
    }

    /// The chat model to use: the configured one, else whichever is loaded, else Qwen, else Gemma, else the first installed.
    func chatModelKey() async throws -> Installed {
        let llms = try await installed().filter { $0.type == "llm" }
        if !model.isEmpty, let m = llms.first(where: { $0.key == model || $0.loaded_instances.contains { $0.id == model } }) { return m }
        guard let m = llms.first(where: { !$0.loaded_instances.isEmpty }) 
            ?? llms.first(where: { $0.key.lowercased().contains("qwen") })
            ?? llms.first(where: { $0.key.lowercased().contains("gemma") }) ?? llms.first
        else { throw Failure.noChatModel }
        return m
    }

    /// Loads the chat model into memory if it isn't already. Returns true if it had to load.
    @discardableResult
    func ensureLoaded() async throws -> Bool {
        let m = try await chatModelKey()
        guard m.loaded_instances.isEmpty, let u = base?.appendingPathComponent("api/v1/models/load") else { return false }
        struct Body: Encodable { let model: String }
        struct R: Decodable { let status: String? }
        let _: R = try await post(u, Body(model: m.key), timeout: 300)
        return true
    }

    /// Frees the chat model's memory. The file stays on disk. Returns true if anything was unloaded.
    @discardableResult
    func unload() async -> Bool {
        guard let m = try? await chatModelKey(), let u = base?.appendingPathComponent("api/v1/models/unload") else { return false }
        struct Body: Encodable { let instance_id: String }
        struct R: Decodable { let instance_id: String? }
        var any = false
        for i in m.loaded_instances {
            if (try? await post(u, Body(instance_id: i.id), timeout: 30) as R) != nil { any = true }
        }
        return any
    }

    static func isEmbedding(_ id: String) -> Bool { id.lowercased().contains("embed") }

    /// `think` lets a thinking model (Qwen 3.5) reason before answering: smarter but slower, so only for planning questions.
    func chat(_ messages: [Message], temperature: Double = 0.4, maxTokens: Int = 500, think: Bool = false) async throws -> String {
        guard let u = base?.appendingPathComponent("v1/chat/completions") else { throw Failure.offline }
        let m = try await chatModelKey().key
        // reasoning_effort "none" stops thinking models spending the whole budget on hidden reasoning.
        struct Body: Encodable { let model: String; let messages: [Message]; let temperature: Double; let max_tokens: Int; let stream = false; let reasoning_effort: String }
        struct R: Decodable { struct C: Decodable { let message: Message }; let choices: [C] }
        let r: R = try await post(u, Body(model: m, messages: Self.wellFormed(messages), temperature: temperature, max_tokens: think ? maxTokens + 3000 : maxTokens,
                                          reasoning_effort: think ? "medium" : "none"), timeout: think ? 300 : 120)
        guard let text = r.choices.first?.message.content else { throw Failure.bad("The model returned nothing.") }
        return Self.stripThinking(text)
    }

    /// Qwen's template rejects a conversation where an assistant message comes before any user message, which
    /// happens when history starts with a morning briefing. Those openers move into the system message as context,
    /// and neighbouring messages from the same side are joined.
    static func wellFormed(_ messages: [Message]) -> [Message] {
        var out: [Message] = []
        var openers: [String] = []
        for m in messages {
            if m.role == "assistant", !out.contains(where: { $0.role == "user" }) { openers.append(m.content); continue }
            if let last = out.last, last.role == m.role { out[out.count - 1].content += "\n\n" + m.content } else { out.append(m) }
        }
        guard !openers.isEmpty else { return out }
        let context = "Messages you already sent them earlier:\n" + openers.joined(separator: "\n\n")
        if out.first?.role == "system" { out[0].content += "\n\n" + context } else { out.insert(.init(role: "system", content: context), at: 0) }
        return out
    }

    /// Embedding vectors, or nil when no embedding model is loaded (search then falls back to keywords).
    func embed(_ texts: [String]) async -> [[Double]]? {
        guard !texts.isEmpty, let u = base?.appendingPathComponent("v1/embeddings"),
              let ids = try? await listModels(), let em = ids.first(where: Self.isEmbedding) else { return nil }
        struct Body: Encodable { let model: String; let input: [String] }
        struct R: Decodable { struct D: Decodable { let embedding: [Double]; let index: Int }; let data: [D] }
        guard let r: R = try? await post(u, Body(model: em, input: texts), timeout: 60) else { return nil }
        return r.data.sorted { $0.index < $1.index }.map(\.embedding)
    }

    /// Some models wrap reasoning in <think>…</think>; only the answer is shown.
    static func stripThinking(_ s: String) -> String {
        var t = s
        while let a = t.range(of: "<think>"), let b = t.range(of: "</think>", range: a.upperBound..<t.endIndex) {
            t.removeSubrange(a.lowerBound..<b.upperBound)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func get<R: Decodable>(_ u: URL) async throws -> R {
        var req = URLRequest(url: u)
        req.timeoutInterval = 4
        return try await send(req)
    }

    private func post<B: Encodable, R: Decodable>(_ u: URL, _ body: B, timeout: TimeInterval = 120) async throws -> R {
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        return try await send(req)
    }

    private func send<R: Decodable>(_ req: URLRequest) async throws -> R {
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) } catch { throw Failure.offline }
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 {
            // LM Studio sends "error" as a plain string; other servers as an object with a message.
            let msg = (try? JSONDecoder().decode(APIError.self, from: data))?.error.message
                ?? (try? JSONDecoder().decode(PlainError.self, from: data))?.error.components(separatedBy: "\n").first
                ?? "LM Studio error \(h.statusCode)"
            throw Failure.bad(msg)
        }
        do { return try JSONDecoder().decode(R.self, from: data) } catch { throw Failure.bad("Unexpected reply from LM Studio.") }
    }
}

private struct APIError: Decodable {
    struct I: Decodable { let message: String }
    let error: I
}

private struct PlainError: Decodable { let error: String }

/// Cosine similarity for embedding search.
func cosine(_ a: [Double], _ b: [Double]) -> Double {
    guard a.count == b.count, !a.isEmpty else { return 0 }
    var d = 0.0, na = 0.0, nb = 0.0
    for i in a.indices { d += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
    return na == 0 || nb == 0 ? 0 : d / (na.squareRoot() * nb.squareRoot())
}
