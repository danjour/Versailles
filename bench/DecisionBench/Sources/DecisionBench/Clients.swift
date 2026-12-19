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

    private func postJSON(session: URLSession, url: URL, headers: [String: String], body: [String: Any]) async -> (Data?, Int, Double, String) {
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
        let (data, code, ms, err) = await postJSON(session: session, url: url, headers: ["x-goog-api-key": geminiKey], body: body)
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
        await jevWith(session: session, state: state, questions: questions, model: model, assets: assets)
    }

    /// One ephemeral session per call: forces a fresh TCP+TLS connection every time.
    public func jevFresh(state: Any, questions: [DecisionQuestion], model: String = "jev-1.16.0") async -> BenchResult {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        cfg.httpMaximumConnectionsPerHost = 1
        let s = URLSession(configuration: cfg)
        let r = await jevWith(session: s, state: state, questions: questions, model: model)
        s.invalidateAndCancel()
        return r
    }

    private func jevWith(session: URLSession, state: Any, questions: [DecisionQuestion], model: String = "jev-1.16.0", assets: [String: Any]? = nil) async -> BenchResult {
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
        let (data, code, ms, err) = await postJSON(session: session, url: url, headers: headers, body: body)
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

    /// Hedging: fire the same request twice, return the first ok answer.
    /// winnerWallMs = wall time from dispatch to first ok response.
    public func jevHedged(state: Any, questions: [DecisionQuestion], model: String = "jev-1.16.0") async -> (winner: BenchResult, winnerWallMs: Double, completedMs: [Double]) {
        let t0 = Date()
        var winner: BenchResult? = nil
        var winnerWallMs = 0.0
        var completed: [Double] = []
        await withTaskGroup(of: BenchResult.self) { group in
            for _ in 0..<2 {
                let st = state
                group.addTask { await self.jev(state: st, questions: questions, model: model) }
            }
            for await r in group {
                completed.append(r.latencyMs)
                if winner == nil && r.ok {
                    winner = r
                    winnerWallMs = Date().timeIntervalSince(t0) * 1000.0
                    break
                }
            }
        }
        if let w = winner { return (w, winnerWallMs, completed) }
        var err = BenchResult(); err.error = "hedge_no_winner"
        return (err, Date().timeIntervalSince(t0) * 1000.0, completed)
    }

    /// Run N independent Jev jobs concurrently; returns results in job order + total wall time.
    public func jevParallel(_ jobs: [(state: Any, questions: [DecisionQuestion])], model: String = "jev-1.16.0") async -> (results: [BenchResult], wallMs: Double) {
        let t0 = Date()
        var results = [BenchResult](repeating: BenchResult(), count: jobs.count)
        await withTaskGroup(of: (Int, BenchResult).self) { group in
            for (i, job) in jobs.enumerated() {
                let st = job.state; let qs = job.questions
                group.addTask { (i, await self.jev(state: st, questions: qs, model: model)) }
            }
            for await (i, r) in group { results[i] = r }
        }
        return (results, Date().timeIntervalSince(t0) * 1000.0)
    }
}
