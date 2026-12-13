import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Providers that expose an OpenAI-compatible chat completions endpoint.
public enum Provider: String, CaseIterable, Identifiable, Sendable {
    case anthropic, openRouter, openAI, gemini

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openRouter: "OpenRouter"
        case .openAI: "OpenAI"
        case .gemini: "Gemini"
        }
    }

    public var baseURL: URL {
        switch self {
        case .anthropic: URL(string: "https://api.anthropic.com/v1")!
        case .openRouter: URL(string: "https://openrouter.ai/api/v1")!
        case .openAI: URL(string: "https://api.openai.com/v1")!
        case .gemini: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!
        }
    }

    /// A small, fast model to start from; editable in Settings.
    public var defaultModel: String {
        switch self {
        case .anthropic: "claude-haiku-5-5"
        case .openRouter: "anthropic/claude-haiku-5.5"
        case .openAI: "gpt-5-mini"
        case .gemini: "gemini-flash-latest"
        }
    }
}

public struct LLMError: LocalizedError {
    public var errorDescription: String?
}

public struct LLMClient: Sendable {
    public var baseURL: URL
    public var apiKey: String
    public var model: String

    public init(baseURL: URL, apiKey: String, model: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }

    public func complete(system: String, user: String, jpeg: Data? = nil) async throws -> String {
        let (data, response) = try await URLSession.shared.data(for: request(system: system, user: user, jpeg: jpeg))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw LLMError(errorDescription: "\(model) returned HTTP \(status): \(body.prefix(200))")
        }
        return try Self.content(from: data)
    }

    func request(system: String, user: String, jpeg: Data?) throws -> URLRequest {
        var userContent: [[String: Any]] = [["type": "text", "text": user]]
        if let jpeg {
            let url = "data:image/jpeg;base64," + jpeg.base64EncodedString()
            userContent.append(["type": "image_url", "image_url": ["url": url]])
        }
        let body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": userContent],
            ],
        ]
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func content(from data: Data) throws -> String {
        struct Response: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { var content: String }
                var message: Message
            }
            var choices: [Choice]
        }
        guard let text = try JSONDecoder().decode(Response.self, from: data).choices.first?.message.content else {
            throw LLMError(errorDescription: "The model returned no choices.")
        }
        return text
    }
}
