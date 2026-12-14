import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct CoachError: LocalizedError {
    public var errorDescription: String?
}

/// Client for the SmartPrompter server, which plans the outline before recording and steers the prompter during it.
public struct Coach: Sendable {
    public var server: URL
    public var token: String

    public init(server: URL, token: String) {
        self.server = server
        self.token = token
    }

    public func plan(_ brief: Brief) async throws -> Outline {
        struct Body: Encodable { var brief: Brief }
        return try await post("v1/plan", Body(brief: brief), timeout: 45)
    }

    public func update(
        brief: Brief,
        outline: Outline,
        currentBeat: Int,
        transcript: String,
        elapsed: Double,
        wordsPerMinute: Int?,
        silence: Double?,
        cue: String,
        frame: Data?
    ) async throws -> CoachUpdate {
        struct Body: Encodable {
            var brief: Brief
            var outline: Outline
            var currentBeat: Int
            var transcript: String
            var elapsed: Double
            var wordsPerMinute: Int?
            var silence: Double?
            var cue: String
            var frame: String?
        }
        let body = Body(
            brief: brief, outline: outline, currentBeat: currentBeat, transcript: transcript,
            elapsed: elapsed, wordsPerMinute: wordsPerMinute, silence: silence, cue: cue, frame: frame?.base64EncodedString()
        )
        return try await post("v1/coach", body, timeout: 20)
    }

    /// Asks for a cut list for a finished take, given every word spoken and the video's length in seconds.
    public func edit(brief: Brief, outline: Outline, words: [TranscriptWord], duration: Double) async throws -> EditPlan {
        struct Body: Encodable {
            var brief: Brief
            var outline: Outline
            var words: [TranscriptWord]
            var duration: Double
        }
        return try await post("v1/edit", Body(brief: brief, outline: outline, words: words, duration: duration), timeout: 120)
    }

    /// New cut points and captions for the speaker's own choice of kept words. `plan` supplies everything else.
    public func recut(_ plan: EditPlan, runs: [[Int]], words: [TranscriptWord], duration: Double) async throws -> EditPlan {
        struct Body: Encodable {
            var words: [TranscriptWord]
            var duration: Double
            var runs: [[Int]]
            var fixes: [CaptionFix]
        }
        struct Reply: Decodable {
            var keep: [TimeSpan]
            var captions: [Caption]
            var runs: [[Int]]
        }
        let reply: Reply = try await post("v1/recut", Body(words: words, duration: duration, runs: runs, fixes: plan.fixes), timeout: 20)
        var changed = plan
        changed.keep = reply.keep
        changed.captions = reply.captions
        changed.runs = reply.runs
        return changed
    }

    private func post<Body: Encodable, Reply: Decodable>(_ path: String, _ body: Body, timeout: TimeInterval) async throws -> Reply {
        let (data, response) = try await URLSession.shared.data(for: request(path, body, timeout: timeout))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let reason = (try? JSONDecoder().decode([String: String].self, from: data))?["error"] ?? "HTTP \(status)"
            throw CoachError(errorDescription: "The server said: \(reason)")
        }
        return try JSONDecoder().decode(Reply.self, from: data)
    }

    func request<Body: Encodable>(_ path: String, _ body: Body, timeout: TimeInterval) throws -> URLRequest {
        var request = URLRequest(url: server.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }
}
