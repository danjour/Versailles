import Foundation

public struct BenchResult: Sendable {
    public var ok: Bool = false
    public var latencyMs: Double = 0
    public var inputTokens: Int = 0
    public var outputTokens: Int = 0
    public var error: String = ""
    // generic answers
    public var nouls: [String: Double] = [:]
    public var choices: [String: (choice: String, confidence: Double)] = [:]
    public var box: (left: Double, top: Double, right: Double, bottom: Double, confidence: Double)? = nil
}

public enum Keys {
    public static func load() -> (gemini: String, typesafe: String) {
        let g = ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? ""
        let t = ProcessInfo.processInfo.environment["TYPESAFE_API_KEY"] ?? ""
        return (g, t)
    }
}

public struct DecisionQuestion: Sendable {
    public let key: String
    public let type: String // noul | choice | score | box
    public let instructions: String
    public let criteria: [String: String]? // for choice
    public init(key: String, type: String, instructions: String, criteria: [String: String]? = nil) {
        self.key = key; self.type = type; self.instructions = instructions; self.criteria = criteria
    }
}

public actor BenchClient {
    public let geminiKey: String
    public let typesafeKey: String
    private let session: URLSession

    public init(gemini: String, typesafe: String) {
        self.geminiKey = gemini; self.typesafeKey = typesafe
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: cfg)
    }

    private func postJSON(url: URL, headers: [String: String], body: [String: Any]) async -> (Data?, Int, Double, String) {
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes]) else {
            return (nil, 0, 0, "encode_failed")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        let t0 = Date()
        do {
            let (d, resp) = try await session.data(for: req)
            let ms = Date().timeIntervalSince(t0) * 1000.0
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (d, code, ms, "")
        } catch {
            return (nil, 0, Date().timeIntervalSince(t0) * 1000.0, "\(error)")
        }
    }

    // MARK: Gemini Decision 2
    // input: text string OR blocks [[type,data]]
    public func gemini(inputText: String, questions: [DecisionQuestion]) async -> BenchResult {
        await gemini(input: inputText, questions: questions)
    }

    public func gemini(input: Any, questions: [DecisionQuestion]) async -> BenchResult {
        var qs: [String: Any] = [:]
        for q in questions {
            var d: [String: Any] = ["type": q.type, "instructions": q.instructions]
            if let c = q.criteria { d["criteria"] = c }
            qs[q.key] = d
        }
        let body: [String: Any] = ["model": "gemini-decision-2", "input": input, "questions": qs]
        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!
        let (data, code, ms, err) = await postJSON(url: url, headers: ["x-goog-api-key": geminiKey], body: body)
        var r = BenchResult(latencyMs: ms)
        guard let data, code == 200, !err.isEmpty == false else {
            r.error = "HTTP \(code) \(err) \(String(data: data ?? Data(), encoding: .utf8)?.prefix(300) ?? "")"
            return r
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = root["answers"] as? [String: Any] else {
            r.error = "bad_json \(String(data: data, encoding: .utf8)?.prefix(300) ?? "")"
            return r
        }
        r.ok = true
        if let usage = root["usage"] as? [String: Any] {
            r.inputTokens = (usage["total_input_tokens"] as? NSNumber)?.intValue ?? (usage["input_tokens"] as? NSNumber)?.intValue ?? 0
            r.outputTokens = (usage["total_output_tokens"] as? NSNumber)?.intValue ?? 0
        }
        for q in questions {
            guard let obj = answers[q.key] as? [String: Any] else { continue }
            switch q.type {
            case "noul":
                if let v = (obj["noul"] as? NSNumber)?.doubleValue { r.nouls[q.key] = v }
            case "choice":
                if let ch = obj["choice"] as? String {
                    let conf = (obj["confidence"] as? NSNumber)?.doubleValue ?? 0
                    r.choices[q.key] = (ch, conf)
                }
            case "box":
                if let b = obj["box"] as? [String: Any],
                   let l = (b["left"] as? NSNumber)?.doubleValue,
                   let t = (b["top"] as? NSNumber)?.doubleValue,
                   let ri = (b["right"] as? NSNumber)?.doubleValue,
                   let bo = (b["bottom"] as? NSNumber)?.doubleValue {
                    let conf = (obj["confidence"] as? NSNumber)?.doubleValue ?? 0
                    r.box = (l, t, ri, bo, conf)
                }
            default: break
            }
        }
        return r
    }

    // MARK: Jev
    public func jev(state: Any, questions: [DecisionQuestion], model: String = "jev-1.16.0", assets: [String: Any]? = nil) async -> BenchResult {
        var qs: [String: Any] = [:]
        for q in questions {
            var d: [String: Any] = ["type": q.type, "instructions": q.instructions]
            if let c = q.criteria { d["criteria"] = c }
            qs[q.key] = d
        }
        var body: [String: Any] = ["model": model, "state": state, "questions": qs]
        if let assets { body["assets"] = assets }
        let url = URL(string: "https://api.typesafe.ai/v1/systemone")!
        var headers = ["Authorization": "Bearer \(typesafeKey)"]
        if assets != nil { headers["TypeSafe-Danger-Zone-Images"] = "true" }
        let (data, code, ms, err) = await postJSON(url: url, headers: headers, body: body)
        var r = BenchResult(latencyMs: ms)
        guard let data, code == 200 else {
            r.error = "HTTP \(code) \(err) \(String(data: data ?? Data(), encoding: .utf8)?.prefix(400) ?? "")"
            return r
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = root["answers"] as? [String: Any] else {
            r.error = "bad_json \(String(data: data, encoding: .utf8)?.prefix(300) ?? "")"
            return r
        }
        r.ok = true
        if let usage = root["usage"] as? [String: Any] {
            r.inputTokens = (usage["input_tokens"] as? NSNumber)?.intValue ?? 0
            r.outputTokens = (usage["output_tokens"] as? NSNumber)?.intValue ?? 0
        }
        for q in questions {
            guard let obj = answers[q.key] as? [String: Any] else { continue }
            switch q.type {
            case "noul":
                if let v = (obj["noul"] as? NSNumber)?.doubleValue { r.nouls[q.key] = v }
            case "choice":
                if let ch = obj["choice"] as? String {
                    let conf = (obj["confidence"] as? NSNumber)?.doubleValue ?? 0.5
                    r.choices[q.key] = (ch, conf)
                }
            case "box":
                let coords = (obj["box"] as? [String: Any]) ?? obj
                if let l = (coords["left"] as? NSNumber)?.doubleValue,
                   let t = (coords["top"] as? NSNumber)?.doubleValue,
                   let ri = (coords["right"] as? NSNumber)?.doubleValue,
                   let bo = (coords["bottom"] as? NSNumber)?.doubleValue {
                    let conf = (obj["confidence"] as? NSNumber)?.doubleValue ?? 0.75
                    r.box = (l, t, ri, bo, conf)
                }
            default: break
            }
        }
        return r
    }
}
