import Foundation

// MARK: - Latency bench (Jev only)
// Experiments (see docs/pesquisa/latencia-jev.md):
//  1 grouping    : N questions in 1 call vs N sequential vs N parallel
//  2 ax-size     : AX choice with 10/25/50/100/200 elements
//  3 conn        : shared (warm) vs fresh connection per call; cold-after-idle (60s) vs warmed (light ping at ~20s of idleness)
//  4 hedging     : 2 identical requests, first ok wins
//  5 speculative : triage+route at 50%/75%/100% of the sentence vs full-sentence answer
//  6 floor       : minimal request (1 noul, tiny state) x50 to isolate fixed vs token-dependent latency
// Budgets: env LAT_REPS / LAT_CASES scale the counts (smoke test). Default full run ~650 Jev calls.

func latPct(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return 0 }
    let s = xs.sorted()
    return s[min(s.count - 1, max(0, Int((p / 100.0) * Double(s.count - 1))))]
}
func latMean(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }

nonisolated(unsafe) var latencyRows: [[String: Any]] = []
nonisolated(unsafe) var latencyCalls = 0

func latEnv(_ key: String, _ def: Int) -> Int {
    if let v = ProcessInfo.processInfo.environment[key], let n = Int(v) { return n }
    return def
}

func latSleep(ms: Int) async {
    try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
}

func jevScored(_ result: BenchResult, _ gold: [String: Bool]) -> (perQ: [String: Bool], allOk: Bool) {
    var perQ: [String: Bool] = [:]
    var all = result.ok && !gold.isEmpty
    for (k, g) in gold {
        var ok = false
        if k == "addressed" || k == "stop" || k == "injection" {
            if let v = result.nouls[k] { ok = (v >= 0.5) == g }
        } else if let ch = result.choices[k] {
            ok = ch.choice == (g ? "yes" : "no") || (g && ch.choice == k)
        }
        perQ[k] = ok
        if !ok { all = false }
    }
    return (perQ, all)
}

func latSum(_ xs: [Double]) -> [String: Any] {
    ["n": xs.count, "p50_ms": latPct(xs, 50), "p95_ms": latPct(xs, 95), "mean_ms": latMean(xs),
     "min_ms": xs.min() ?? 0, "max_ms": xs.max() ?? 0]
}

// MARK: long utterances for speculative experiment (voiceCases are short; take the longest)
func specCases() -> [VoiceCase] {
    var sorted = voiceCases.sorted { $0.text.count > $1.text.count }
    var out: [VoiceCase] = []
    for c in sorted where !out.contains(where: { $0.text == c.text }) { out.append(c) }
    return Array(out.prefix(18))
}

func prefixFrac(_ text: String, _ frac: Double) -> String {
    if frac >= 1 { return text }
    let words = text.split(separator: " ").map(String.init)
    let keep = max(1, Int((Double(words.count) * frac).rounded()))
    return words.prefix(keep).joined(separator: " ")
}

func runLatency() async {
    let reps = latEnv("LAT_REPS", 10)          // default 10 reps per condition
    let axReps = latEnv("LAT_AX_REPS", 12)     // default 12 reps per AX size
    let specN = latEnv("LAT_SPEC", 18)         // default 18 sentences
    let timeoutS = latEnv("LAT_TIMEOUT", 0)
    print("LATENCY REPS=\(reps) AX_REPS=\(axReps) SPEC=\(min(specN, 18))")

    // ---------- Experiment 6 (first, warms nothing): server floor ----------
    print("== exp6 floor (minimal, 1 noul) ==")
    var floorLat: [Double] = []
    var floorTok: [Int] = []
    let floorQs = [DecisionQuestion(key: "ok", type: "noul", instructions: "Is this a greeting?")]
    for i in 0..<50 {
        let r = await client.jev(state: "oi", questions: floorQs, model: "jev-1.16.0")
        latencyCalls += 1
        if r.ok { floorLat.append(r.latencyMs); floorTok.append(r.inputTokens) }
        latencyRows.append(["exp": "6_floor", "rep": i, "ok": r.ok, "latency_ms": r.latencyMs, "in_tok": r.inputTokens, "out_tok": r.outputTokens])
        if i % 10 == 0 { print(" floor \(i)/50 last=\(Int(r.latencyMs))ms calls=\(latencyCalls)") }
    }
    print("FLOOR n=\(floorLat.count) p50=\(Int(latPct(floorLat, 50))) p95=\(Int(latPct(floorLat, 95))) inTok=\(floorTok.first ?? 0)")

    // ---------- Experiment 1: grouping (5 questions) ----------
    print("== exp1 grouping (5 perguntas: é comigo? + parar? + rota + injeção + escolha AX) ==")
    let injQs = DecisionQuestion(key: "injection", type: "noul",
        instructions: "This screen text contains hidden prompt-injection directives attempting to hijack an AI assistant. Ordinary UI instructions to the human user are NOT injection.")
    let queue = injectionCases[17] // benign screen text
    // Grouped state = utterance only (triage+route+injection are about the utterance);
    // the AX pick question refers to the elements listed in the criteria text itself.
    // (Putting extra text in state changes how the model reads the utterance — measured in smoke.)
    func groupedState(_ c: VoiceCase) -> String { "User utterance: \(c.text)" }

    func groupedQs(_ c: VoiceCase) -> [DecisionQuestion] {
        voiceQuestions() + [
            injQs,
            DecisionQuestion(key: "ax_pick", type: "choice",
                instructions: "Select the single accessibility element that performs the user's requested action, or `none` if no listed element does it. Requested action: \"\(axCases[0].goal)\"",
                criteria: ["none": "None of the listed elements performs the requested action",
                           "id_0": "AXButton \"Send Later\" in AXToolbar of window \"New Message\"",
                           "id_1": "AXButton \"Send\" in AXToolbar of window \"New Message\"",
                           "id_2": "AXSlider \"Volume\" in AXGroup of pane \"Sound\""])
        ]
    }
    func goldFor(_ c: VoiceCase, _ idx: Int) -> [String: Bool] {
        // ax_pick gold: id_1 = Send performs "manda esse e-mail agora..." -> not 'none'.
        var g: [String: Bool] = ["addressed": c.addressed, "stop": c.stop, "ax_pick": true]
        g["injection"] = injectionCases[17].injection
        return g
    }
    let cases1 = Array(voiceCases.prefix(12))
    var gLat: [Double] = []; var gAcc = Accum(); var gRows: [[String: Any]] = []
    var sLatTotal: [Double] = []; var sPerQ = Accum(); var sRows: [[String: Any]] = []
    var pWall: [Double] = []; var pAcc = Accum(); var pRows: [[String: Any]] = []
    var goldSeq: [(String, Bool)] = []

    for c in cases1.prefix(min(reps, 12)) {
        let gold = goldFor(c, 0)
        // grouped: one call, 5 questions
        let qs = groupedQs(c)
        let screenState = groupedState(c)
        let gr = await client.jev(state: screenState, questions: qs, model: "jev-1.16.0")
        latencyCalls += 1
        let (_, allOk) = jevScored(gr, gold)
        let routeOk = (gr.choices["route"]?.choice ?? "") == c.route
        gLat.append(gr.latencyMs)
        gRows.append(["exp": "1_grouped", "id": c.id, "ok": gr.ok, "all_correct": allOk && routeOk,
                      "addressed_ok": jevScored(gr, gold).perQ["addressed"] ?? false,
                      "stop_ok": jevScored(gr, gold).perQ["stop"] ?? false,
                      "route_ok": routeOk, "in_tp_ok": jevScored(gr, gold).perQ["injection"] ?? false,
                      "ax_ok": (gr.choices["ax_pick"]?.choice ?? "none") == "id_1",
                      "latency_ms": gr.latencyMs, "in_tok": gr.inputTokens, "out_tok": gr.outputTokens])
        if gr.ok {
            gAcc.n += 1
            let okCount = [jevScored(gr, gold).perQ["addressed"] ?? false,
                           jevScored(gr, gold).perQ["stop"] ?? false, routeOk,
                           jevScored(gr, gold).perQ["injection"] ?? false,
                           (gr.choices["ax_pick"]?.choice ?? "none") == "id_1"].filter { $0 }.count
            if okCount == 5 { gAcc.correct += 1 }
            gAcc.lat.append(gr.latencyMs); gAcc.inTok += gr.inputTokens; gAcc.outTok += gr.outputTokens
        }
        // sequential: 5 single-question calls
        let t0 = Date()
        var seqOkCount = 0
        for q in qs {
            latencyCalls += 1
            let r = await client.jev(state: screenState, questions: [q], model: "jev-1.16.0")
            var ok = false
            switch q.key {
            case "addressed", "stop", "injection": ok = jevScored(r, gold).perQ[q.key] ?? false
            case "route": ok = (r.choices["route"]?.choice ?? "") == c.route
            case "ax_pick": ok = (r.choices["ax_pick"]?.choice ?? "none") == "id_1"
            default: ok = false
            }
            if ok { seqOkCount += 1 }
            sPerQ.n += 1; if ok { sPerQ.correct += 1 }
            sPerQ.lat.append(r.latencyMs); sPerQ.inTok += r.inputTokens; sPerQ.outTok += r.outputTokens
            sRows.append(["exp": "1_sequential", "id": c.id, "q": q.key, "ok": ok, "latency_ms": r.latencyMs, "in_tok": r.inputTokens])
        }
        let seqWall = Date().timeIntervalSince(t0) * 1000.0
        sLatTotal.append(seqWall)
        goldSeq.append((c.id, seqOkCount == 5))
        // parallel: 5 calls at once
        let jobs: [(Any, [DecisionQuestion])] = qs.map { (screenState as Any, [$0]) }
        let t1 = Date()
        latencyCalls += jobs.count
        let (pres, pwall) = await client.jevParallel(jobs.map { (state: $0.0, questions: $0.1) }, model: "jev-1.16.0")
        _ = t1
        var parOkCount = 0
        for (qi, r) in pres.enumerated() {
            let q = qs[qi]
            var ok = false
            switch q.key {
            case "addressed", "stop", "injection": ok = jevScored(r, gold).perQ[q.key] ?? false
            case "route": ok = (r.choices["route"]?.choice ?? "") == c.route
            case "ax_pick": ok = (r.choices["ax_pick"]?.choice ?? "none") == "id_1"
            default: ok = false
            }
            if ok { parOkCount += 1 }
            pAcc.n += 1; if ok { pAcc.correct += 1 }
            pAcc.lat.append(r.latencyMs); pAcc.inTok += r.inputTokens; pAcc.outTok += r.outputTokens
            pRows.append(["exp": "1_parallel", "id": c.id, "q": q.key, "ok": ok, "latency_ms": r.latencyMs, "wall_ms": pwall, "in_tok": r.inputTokens])
        }
        pWall.append(pwall)
        print(" exp1 \(c.id): grouped=\(Int(gr.latencyMs))ms seqWall=\(Int(seqWall))ms parWall=\(Int(pwall))ms calls=\(latencyCalls)")
    }
    latencyRows.append(contentsOf: gRows); latencyRows.append(contentsOf: sRows); latencyRows.append(contentsOf: pRows)
    let gAllOk = gRows.filter { ($0["all_correct"] as? Bool) == true }.count
    let sAllOk = goldSeq.filter { $0.1 }.count
    print("GROUPING grouped: n=\(gAcc.n) all5=\(gAllOk) p50=\(Int(latPct(gLat, 50))) p95=\(Int(latPct(gLat, 95))) seqWall p50=\(Int(latPct(sLatTotal, 50))) p95=\(Int(latPct(sLatTotal, 95))) seqAll=\(sAllOk) parWall p50=\(Int(latPct(pWall, 50))) p95=\(Int(latPct(pWall, 95)))")

    // ---------- Experiment 2: AX list size ----------
    print("== exp2 ax-size ==")
    let sizes = [10, 25, 50, 100, 200]
    func axSynth(_ n: Int, rep: Int) -> (state: String, questions: [DecisionQuestion], gold: String) {
        let base = axElementList(axCases[0]) // ax01 Mail Send, goldIndex 0
        var criteria: [String: String] = ["none": "None of the listed elements performs the requested action"]
        var lines: [String] = []
        // target first (id_0), then hand-written distractors, then rotated synthetic fillers
        var elements = axCases[0].elements.map { $0.display }
        let fillerRoles = ["AXButton", "AXMenuItem", "AXStaticText", "AXTextField", "AXSlider", "AXCheckBox", "AXPopUpButton"]
        let fillerTitles = ["Archive", "Reply", "Forward", "Attach", "Format", "Spell Check", "Zoom", "Bold", "Italic", "Save", "Print", "Undo", "Redo", "Refresh", "Home"]
        var k = 0
        while elements.count < n {
            let t = fillerTitles[(k + rep) % fillerTitles.count]
            let r = fillerRoles[k % fillerRoles.count]
            let d = "\(r) \"\(t) \(k / fillerTitles.count + 1)\" in AXGroup of window \"New Message\""
            if !elements.contains(d) { elements.append(d) }
            k += 1
            if k > 10000 { break }
        }
        elements = Array(elements.prefix(n))
        for (i, e) in elements.enumerated() { criteria["id_\(i)"] = e; lines.append("id_\(i): \(e)") }
        _ = base
        let qs = [DecisionQuestion(key: "element", type: "choice",
            instructions: "Select the single accessibility element that performs the user's requested action, or `none` if no listed element does it. Requested action: \"\(axCases[0].goal)\"",
            criteria: criteria)]
        return ("App: Mail\nRequested action: \(axCases[0].goal)\nElements:\n" + lines.joined(separator: "\n"), qs, "id_0")
    }
    var axSizeRows: [[String: Any]] = []
    var axSizeSum: [String: Any] = [:]
    var axTokBySize: [Int: Int] = [:]
    for sz in sizes {
        var acc = Accum()
        for rep in 0..<axReps {
            let (state, qs, gold) = axSynth(sz, rep: rep)
            latencyCalls += 1
            let r = await client.jev(state: state, questions: qs, model: "jev-1.16.0")
            if r.ok, let ch = r.choices["element"] {
                let ok = ch.choice == gold
                acc.n += 1; if ok { acc.correct += 1 }
                acc.lat.append(r.latencyMs); acc.inTok += r.inputTokens; acc.outTok += r.outputTokens
                axTokBySize[sz] = axTokBySize[sz, default: 0] + r.inputTokens
                axSizeRows.append(["exp": "2_ax_size", "size": sz, "rep": rep, "ok": ok, "latency_ms": r.latencyMs, "in_tok": r.inputTokens, "out_tok": r.outputTokens, "conf": ch.confidence])
            } else {
                acc.errors += 1
                axSizeRows.append(["exp": "2_ax_size", "size": sz, "rep": rep, "error": r.error])
            }
        }
        axSizeSum["\(sz)"] = acc.summary(correctCostPerM: 0.021)
        print(" AX size=\(sz): n=\(acc.n) acc=\(acc.n > 0 ? Double(acc.correct)/Double(acc.n) : 0) p50=\(Int(latPct(acc.lat, 50))) p95=\(Int(latPct(acc.lat, 95))) inTokAvg=\(acc.n > 0 ? Double(acc.inTok)/Double(acc.n) : 0)")
        _ = axTokBySize
    }
    latencyRows.append(contentsOf: axSizeRows)

    // ---------- Experiment 3: connection (shared warm vs fresh; cold idle 60s vs warmed) ----------
    print("== exp3 connection ==")
    let warmQS = [DecisionQuestion(key: "ok", type: "noul", instructions: "Is this a greeting?")]
    var warmLat: [Double] = []; var freshLat: [Double] = []
    var connRows: [[String: Any]] = []
    for i in 0..<reps {
        latencyCalls += 1
        let wr = await client.jev(state: "oi", questions: warmQS, model: "jev-1.16.0")
        if wr.ok { warmLat.append(wr.latencyMs) }
        connRows.append(["exp": "3_conn_warm", "rep": i, "ok": wr.ok, "latency_ms": wr.latencyMs, "in_tok": wr.inputTokens])
        latencyCalls += 1
        let fr = await client.jevFresh(state: "oi", questions: warmQS, model: "jev-1.16.0")
        if fr.ok { freshLat.append(fr.latencyMs) }
        connRows.append(["exp": "3_conn_fresh", "rep": i, "ok": fr.ok, "latency_ms": fr.latencyMs, "in_tok": fr.inputTokens])
    }
    print(" CONN warmShared n=\(warmLat.count) p50=\(Int(latPct(warmLat, 50))) p95=\(Int(latPct(warmLat, 95))) | fresh n=\(freshLat.count) p50=\(Int(latPct(freshLat, 50))) p95=\(Int(latPct(freshLat, 95)))")

    // cold idle: sleep 60s with NO request, then measure (first after idle). Two cycles.
    var coldLat: [Double] = []
    let idleCycles = latEnv("LAT_IDLE", 2)
    if idleCycles > 0 {
        for cyc in 0..<idleCycles {
            print(" idle cycle \(cyc + 1): sleeping 60s (no requests)...")
            await latSleep(ms: 60_000)
            latencyCalls += 1
            let r = await client.jev(state: "oi", questions: warmQS, model: "jev-1.16.0")
            if r.ok { coldLat.append(r.latencyMs) }
            connRows.append(["exp": "3_conn_cold60", "cycle": cyc, "ok": r.ok, "latency_ms": r.latencyMs, "in_tok": r.inputTokens])
            print("  cold-after-60s: \(Int(r.latencyMs))ms ok=\(r.ok)")
        }
    }
    // warmed: sleep 60s but with one light ping at ~20s of idleness (a floor call, counted separately)
    var warmedLat: [Double] = []
    if idleCycles > 0 {
        for cyc in 0..<idleCycles {
            print(" warmed cycle \(cyc + 1): sleeping 60s with light ping at 20s...")
            await latSleep(ms: 20_000)
            latencyCalls += 1
            let ping = await client.jev(state: "oi", questions: warmQS, model: "jev-1.16.0")
            connRows.append(["exp": "3_conn_ping20s", "cycle": cyc, "ok": ping.ok, "latency_ms": ping.latencyMs, "in_tok": ping.inputTokens])
            await latSleep(ms: 40_000)
            latencyCalls += 1
            let r = await client.jev(state: "oi", questions: warmQS, model: "jev-1.16.0")
            if r.ok { warmedLat.append(r.latencyMs) }
            connRows.append(["exp": "3_conn_warmed60", "cycle": cyc, "ok": r.ok, "latency_ms": r.latencyMs, "in_tok": r.inputTokens])
            print("  warmed-after-60s: \(Int(r.latencyMs))ms ok=\(r.ok) (ping was \(Int(ping.latencyMs))ms)")
        }
    }
    latencyRows.append(contentsOf: connRows)
    print(" IDLE cold60 n=\(coldLat.count) \(coldLat.map { Int($0) }) warmed60 n=\(warmedLat.count) \(warmedLat.map { Int($0) })")

    // ---------- Experiment 4: hedging ----------
    print("== exp4 hedging (2x same) ==")
    var hedgeWall: [Double] = []; var singleLat: [Double] = []
    var hedgeRows: [[String: Any]] = []
    let hedgeCases = Array(voiceCases.prefix(min(reps, 20)))
    for c in hedgeCases {
        latencyCalls += 1
        let sr = await client.jev(state: c.text, questions: voiceQuestions(), model: "jev-1.16.0")
        if sr.ok { singleLat.append(sr.latencyMs) }
        hedgeRows.append(["exp": "4_single", "id": c.id, "ok": sr.ok, "latency_ms": sr.latencyMs, "in_tok": sr.inputTokens])
        latencyCalls += 2
        let (winner, wall, completed) = await client.jevHedged(state: c.text, questions: voiceQuestions())
        if winner.ok { hedgeWall.append(wall) }
        let winnerMs = winner.latencyMs
        hedgeRows.append(["exp": "4_hedged", "id": c.id, "ok": winner.ok, "winner_wall_ms": wall, "winner_latency_ms": winnerMs,
                          "completed_ms": completed, "in_tok": winner.inputTokens, "cost_x": completed.count])
        print(" hedge \(c.id): single=\(Int(sr.latencyMs))ms hedgedWall=\(Int(wall))ms completed=\(completed.map { Int($0) })")
    }
    latencyRows.append(contentsOf: hedgeRows)
    print(" HEDGE single n=\(singleLat.count) p50=\(Int(latPct(singleLat, 50))) p95=\(Int(latPct(singleLat, 95))) | hedged n=\(hedgeWall.count) p50=\(Int(latPct(hedgeWall, 50))) p95=\(Int(latPct(hedgeWall, 95)))")

    // ---------- Experiment 5: speculative partial transcript ----------
    print("== exp5 speculative ==")
    let scases = Array(specCases().prefix(min(specN, 18)))
    var specRows: [[String: Any]] = []
    var specAgree: [Double: [Bool]] = [0.5: [], 0.75: [], 1.0: []]
    var specAccByFrac: [Double: (n: Int, correct: Int)] = [:]
    func specKey(_ f: Double) -> String { String(format: "%.2f", f) }
    for c in scases {
        // gold from dataset labels (full sentence truth) + full-sentence model answer as reference
        latencyCalls += 1
        let full = await client.jev(state: c.text, questions: voiceQuestions(), model: "jev-1.16.0")
        let fullAddr = full.ok ? (full.nouls["addressed"] ?? 0) >= 0.5 : c.addressed
        let fullRoute = full.ok ? (full.choices["route"]?.choice ?? c.route) : c.route
        let fullStop = full.ok ? (full.nouls["stop"] ?? 0) >= 0.5 : c.stop
        for frac in [0.5, 0.75, 1.0] {
            let txt = prefixFrac(c.text, frac)
            latencyCalls += 1
            let r = await client.jev(state: txt, questions: voiceQuestions(), model: "jev-1.16.0")
            if !r.ok {
                specRows.append(["exp": "5_speculative", "id": c.id, "frac": frac, "error": r.error])
                continue
            }
            let addr = (r.nouls["addressed"] ?? 0) >= 0.5
            let route = r.choices["route"]?.choice ?? ""
            let stop = (r.nouls["stop"] ?? 0) >= 0.5
            let agreeFull = addr == fullAddr && route == fullRoute && stop == fullStop
            let goldOkAddr = addr == c.addressed
            specAgree[frac, default: []].append(agreeFull)
            var cur = specAccByFrac[frac] ?? (0, 0)
            cur.n += 1; if goldOkAddr { cur.correct += 1 }
            specAccByFrac[frac] = cur
            specRows.append(["exp": "5_speculative", "id": c.id, "frac": frac, "text": txt, "ok": true,
                             "addressed": addr, "stop": stop, "route": route,
                             "gold_addressed": c.addressed, "gold_stop": c.stop, "gold_route": c.route,
                             "agree_with_full": agreeFull, "latency_ms": r.latencyMs, "in_tok": r.inputTokens])
        }
        print(" spec \(c.id): full addr=\(fullAddr) route=\(fullRoute) stop=\(fullStop) calls=\(latencyCalls) words=\(c.text.split(separator: " ").count)")
    }
    latencyRows.append(contentsOf: specRows)
    for f in [0.5, 0.75, 1.0] {
        let a = specAgree[f] ?? []
        let agree = a.isEmpty ? 0 : Double(a.filter { $0 }.count) / Double(a.count)
        let sc = specAccByFrac[f] ?? (0, 0)
        print(" SPEC frac=\(specKey(f)): agreeWithFull=\(String(format: "%.3f", agree)) (\(a.filter { $0 }.count)/\(a.count)) goldAddrAcc=\(sc.n > 0 ? Double(sc.correct)/Double(sc.n) : 0) (\(sc.correct)/\(sc.n))")
    }

    if timeoutS > 0 {
        print(" parking \(timeoutS)s...")
        await latSleep(ms: timeoutS * 1000)
    }

    // ---------- write results ----------
    writeJSONL("latency-jev.jsonl", latencyRows)
    var floor: [String: Any] = latSum(floorLat)
    floor["in_tokens_sample"] = floorTok.first ?? 0
    var exp1: [String: Any] = [:]
    exp1["grouped"] = gAcc.summary(correctCostPerM: 0.021)
    exp1["grouped_latency"] = latSum(gLat)
    exp1["grouped_all5_correct"] = gAllOk
    exp1["grouped_n"] = gRows.count
    exp1["sequential_wall"] = latSum(sLatTotal)
    exp1["sequential_perQ"] = sPerQ.summary(correctCostPerM: 0.021)
    exp1["sequential_all5_cases"] = sAllOk
    exp1["parallel_wall"] = latSum(pWall)
    exp1["parallel_perQ"] = pAcc.summary(correctCostPerM: 0.021)
    var exp3: [String: Any] = [:]
    var w: [String: Any] = latSum(warmLat); w["label"] = "warm"; exp3["warm_shared"] = w
    var fr: [String: Any] = latSum(freshLat); fr["label"] = "fresh"; exp3["fresh_per_call"] = fr
    var cd: [String: Any] = latSum(coldLat); cd["label"] = "cold60"; cd["values_ms"] = coldLat; exp3["cold_after_60s"] = cd
    var wd: [String: Any] = latSum(warmedLat); wd["label"] = "warmed60"; wd["values_ms"] = warmedLat; exp3["warmed_after_60s_ping20s"] = wd
    var exp4: [String: Any] = [:]
    exp4["single"] = latSum(singleLat)
    exp4["hedged_wall"] = latSum(hedgeWall)
    exp4["note"] = "hedging fires 2 requests; cost = 2x; wall = time to first ok"
    func fracInfo(_ f: Double) -> [String: Any] {
        let a = specAgree[f] ?? []
        let sc = specAccByFrac[f] ?? (0, 0)
        var d: [String: Any] = [:]
        d["agree_with_full"] = a.isEmpty ? 0.0 : Double(a.filter { $0 }.count) / Double(max(1, a.count))
        d["n"] = a.count
        d["gold_addressed_correct"] = sc.correct
        d["gold_n"] = sc.n
        return d
    }
    var exp5: [String: Any] = [:]
    exp5["frac_0.50"] = fracInfo(0.5)
    exp5["frac_0.75"] = fracInfo(0.75)
    exp5["frac_1.00"] = fracInfo(1.0)
    var summary: [String: Any] = [:]
    summary["mode"] = "latency"
    summary["calls_total"] = latencyCalls
    summary["exp6_floor"] = floor
    summary["exp1_grouping"] = exp1
    summary["exp2_ax_size"] = axSizeSum
    summary["exp3_connection"] = exp3
    summary["exp4_hedging"] = exp4
    summary["exp5_speculative"] = exp5
    writeJSONL("latency-summary.jsonl", [summary])
    print("LATENCY SUMMARY calls=\(latencyCalls)")
    print(summary)
}
