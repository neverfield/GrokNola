import Foundation

public struct XAIError: LocalizedError, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

public struct XAIClient: Sendable {
    public static let baseURL = URL(string: "https://api.x.ai/v1")!
    public static let transcribeModel = "grok-voice-transcribe-2.0"
    public static let keychainAccount = "xai_api_key"

    public let apiKey: String
    /// What requests from this client are for, so usage is logged against the right meeting and feature.
    public var usageContext: UsageContext?

    public init(apiKey: String, usageContext: UsageContext? = nil) {
        self.apiKey = apiKey
        self.usageContext = usageContext
    }

    public func tracking(_ kind: UsageKind) -> XAIClient {
        var copy = self
        copy.usageContext = UsageContext(kind: kind, meetingID: nil)
        return copy
    }

    public func tracking(_ kind: UsageKind, _ meeting: Meeting) -> XAIClient {
        var copy = self
        copy.usageContext = UsageContext(kind: kind, meetingID: meeting.id)
        return copy
    }

    /// The API key saved in Settings. The Keychain is the only source.
    public static func storedAPIKey() -> String? {
        guard let key = Keychain.get(keychainAccount), !key.isEmpty else { return nil }
        return key
    }

    public static func fromSettings() throws -> XAIClient {
        guard let key = storedAPIKey() else { throw XAIError(message: "Add your xAI API key in Settings.") }
        return XAIClient(apiKey: key)
    }

    // MARK: Chat

    public struct Message: Encodable, Sendable {
        public let role: String
        public let content: String

        public init(role: String, content: String) {
            self.role = role
            self.content = content
        }
    }

    public enum Part: Sendable {
        case text(String)
        case jpeg(Data)
    }

    public func chat(model: String, messages: [Message]) async throws -> String {
        try await chat(model: model, rawMessages: messages.map { ["role": $0.role, "content": $0.content] })
    }

    /// A system prompt plus one user message mixing text and images.
    public func chat(model: String, system: String, parts: [Part]) async throws -> String {
        let content: [[String: Any]] = parts.map { part in
            switch part {
            case .text(let text):
                return ["type": "text", "text": text]
            case .jpeg(let data):
                return ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(data.base64EncodedString())", "detail": "high"]]
            }
        }
        return try await chat(model: model, rawMessages: [
            ["role": "system", "content": system],
            ["role": "user", "content": content],
        ])
    }

    private func chat(model: String, rawMessages: [[String: Any]]) async throws -> String {
        struct Response: Decodable {
            struct Choice: Decodable {
                struct Content: Decodable { let content: String? }
                let message: Content
            }
            struct Usage: Decodable {
                struct PromptDetails: Decodable { let cached_tokens: Int? }
                let prompt_tokens: Int?
                let completion_tokens: Int?
                let prompt_tokens_details: PromptDetails?
                let cost_in_usd_ticks: Int64?
            }
            let choices: [Choice]
            let usage: Usage?
        }
        var request = makeRequest("chat/completions", timeout: 600)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "stream": false, "messages": rawMessages])
        let (data, response) = try await Network.session.data(for: request)
        try Self.check(response, data)
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        if let usage = decoded.usage {
            UsageRecorder.recordChat(
                model: model,
                inputTokens: usage.prompt_tokens,
                cachedTokens: usage.prompt_tokens_details?.cached_tokens,
                outputTokens: usage.completion_tokens,
                costTicks: usage.cost_in_usd_ticks,
                context: usageContext
            )
        }
        guard let text = decoded.choices.first?.message.content, !text.isEmpty else {
            throw XAIError(message: "Grok returned an empty reply.")
        }
        return text
    }

    /// Streams the visible reply as it is generated. `extra` adds body fields such as `reasoning_effort`.
    /// Usage from the final chunk is recorded when the stream ends, including after cancellation.
    public func streamChat(model: String, messages: [Message], extra: [String: Any] = [:], conversationID: String? = nil) -> AsyncThrowingStream<String, Error> {
        var body: [String: Any] = [
            "model": model,
            "stream": true,
            "stream_options": ["include_usage": true],
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
        ]
        body.merge(extra) { _, new in new }
        var request = makeRequest("chat/completions", timeout: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let conversationID { request.setValue(conversationID, forHTTPHeaderField: "x-grok-conv-id") }
        let encoded = Result { try JSONSerialization.data(withJSONObject: body) }
        request.httpBody = try? encoded.get()
        let prepared = request
        let context = usageContext

        return AsyncThrowingStream { continuation in
            let task = Task {
                var usage: ChatUsage?
                defer {
                    if let usage {
                        UsageRecorder.recordChat(
                            model: model,
                            inputTokens: usage.promptTokens,
                            cachedTokens: usage.cachedTokens,
                            outputTokens: usage.completionTokens,
                            costTicks: usage.costTicks,
                            context: context
                        )
                    }
                }
                do {
                    _ = try encoded.get()
                    let (bytes, response) = try await Network.session.bytes(for: prepared)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var data = Data()
                        for try await byte in bytes {
                            data.append(byte)
                            if data.count >= Network.maxErrorBody { break }
                        }
                        try Self.check(response, data)
                    }
                    lines: for try await line in bytes.lines {
                        for event in try ChatStreamParser.events(fromLine: line) {
                            switch event {
                            case .delta(let text): continuation.yield(text)
                            case .usage(let u): usage = u
                            case .done: break lines
                            }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func listModelCount() async throws -> Int {
        struct Response: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        let (data, response) = try await Network.session.data(for: makeRequest("models", timeout: 30))
        try Self.check(response, data)
        return try JSONDecoder().decode(Response.self, from: data).data.count
    }

    // MARK: Batch speech-to-text

    public struct STTWord: Decodable, Sendable {
        public let text: String
        public let start: Double
        public let end: Double
        public let speaker: Int?

        public init(text: String, start: Double, end: Double, speaker: Int? = nil) {
            self.text = text
            self.start = start
            self.end = end
            self.speaker = speaker
        }
    }

    public struct STTResult: Decodable, Sendable {
        public let text: String
        public let duration: Double?
        public let words: [STTWord]?

        public init(text: String, duration: Double? = nil, words: [STTWord]? = nil) {
            self.text = text
            self.duration = duration
            self.words = words
        }
    }

    public static let uploadFilePrefix = "groknotes-"
    public static let uploadFileExtension = "multipart"

    /// Removes upload bodies a crash left in the temporary folder. They hold a meeting's audio in plain form.
    public static func removeUploadLeftovers() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        for url in (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        where url.lastPathComponent.hasPrefix(uploadFilePrefix) && url.pathExtension == uploadFileExtension {
            try? fm.removeItem(at: url)
        }
    }

    /// Streams the multipart body from disk so long recordings are not loaded into memory. The body holds the
    /// audio in plain form, so only the owner can read it, and it is removed after the upload or at the next launch.
    public func transcribe(fileURL: URL, diarize: Bool, language: String?, keyterms: [String]) async throws -> STTResult {
        let boundary = "\(Self.uploadFilePrefix)\(UUID().uuidString)"
        let bodyURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(boundary).\(Self.uploadFileExtension)")
        FileManager.default.createFile(atPath: bodyURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        defer { try? FileManager.default.removeItem(at: bodyURL) }

        let out = try FileHandle(forWritingTo: bodyURL)
        func write(_ s: String) { out.write(Data(s.utf8)) }
        func field(_ name: String, _ value: String) {
            write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        field("model", Self.transcribeModel)
        if diarize { field("diarize", "true") }
        if let language, !language.isEmpty { field("language", language) }
        for term in keyterms { field("keyterm", term) }
        // The API requires `file` to be the last field.
        write("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(fileURL.lastPathComponent)\"\r\nContent-Type: audio/wav\r\n\r\n")
        let input = try FileHandle(forReadingFrom: fileURL)
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { out.write(chunk) }
        try input.close()
        write("\r\n--\(boundary)--\r\n")
        try out.close()

        var request = makeRequest("stt", timeout: 1800)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await Network.session.upload(for: request, fromFile: bodyURL)
        try Self.check(response, data)
        let result = try JSONDecoder().decode(STTResult.self, from: data)
        let seconds = result.duration ?? Double((try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0) / 32_000
        UsageRecorder.recordTranscription(kind: .batchTranscription, seconds: seconds, context: usageContext)
        return result
    }

    // MARK: Helpers

    private func makeRequest(_ path: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: Self.baseURL.appendingPathComponent(path))
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        var detail = String(data: data, encoding: .utf8) ?? ""
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = obj["error"] as? String { detail = error }
            if let error = obj["error"] as? [String: Any], let message = error["message"] as? String { detail = message }
        }
        throw XAIError(message: "xAI API \(http.statusCode): \(detail.prefix(300))")
    }
}
