import Foundation

struct ModelProfile {
    let match: String
    let windowTokens: Int
    let peakBudgetTokens: Int
}

struct Thresholds {
    var warmBudgetRatio: Double = 0.50
    var compactBudgetRatio: Double = 0.80
    var resetBudgetRatio: Double = 1.15
    var warmWindowRatio: Double = 0.25
    var compactWindowRatio: Double = 0.40
    var resetWindowRatio: Double = 0.60
}

struct MeterSettings {
    var defaultWindowTokens: Int = 1_000_000
    var defaultPeakBudgetTokens: Int = 200_000
    var profiles: [ModelProfile] = [
        ModelProfile(match: "gemini", windowTokens: 1_000_000, peakBudgetTokens: 200_000),
        ModelProfile(match: "claude.*1m", windowTokens: 1_000_000, peakBudgetTokens: 200_000),
        ModelProfile(match: "claude", windowTokens: 200_000, peakBudgetTokens: 100_000),
        ModelProfile(match: "gpt-4\\.1", windowTokens: 1_000_000, peakBudgetTokens: 200_000),
        ModelProfile(match: "gpt-5|codex", windowTokens: 400_000, peakBudgetTokens: 160_000),
        ModelProfile(match: "o1|o3|o4", windowTokens: 200_000, peakBudgetTokens: 100_000),
        ModelProfile(match: "gpt-4o", windowTokens: 128_000, peakBudgetTokens: 64_000),
    ]
    var thresholds = Thresholds()
}

enum ContextLevel: String {
    case idle
    case peak
    case warm
    case compact
    case reset
}

enum FollowSource: String {
    case windowSync = "窗口跟随"
    case recentFallback = "活跃跟随"
    case pinned = "已锁定"
}

struct ConversationTelemetry {
    let conversationId: String
    let shortId: String
    let title: String
    let isSideQuestion: Bool
    let updatedAt: Date
    let model: String
    let profileBucket: String
    let usedTokens: Int
    let inputTokens: Int
    let cacheReadTokens: Int
    let outputTokens: Int
    let promptTokens: Int
    let cacheHitPct: Double
    let windowTokens: Int
    let peakBudgetTokens: Int
    let windowRatio: Double
    let budgetRatio: Double
    let level: ContextLevel
    let levelLabel: String
    let recommendation: String
    let turnsCount: Int
    let modelCallsCount: Int
    let compactionCount: Int
    let deltaTokens: Int
    let isEstimatedPostCompact: Bool
    let preCompactTokens: Int
    /// Distinctive normalized substrings (from user turns & recent assistant replies)
    /// used to match whichever conversation is currently displayed on screen.
    let fingerprints: [String]
}

struct TelemetrySnapshot {
    let collectedAt: Date
    let autoFollow: Bool
    let followSource: FollowSource
    let active: ConversationTelemetry?
    let conversations: [ConversationTelemetry]
}

final class TelemetryStore {
    private let brainDir: URL
    private let settingsURL: URL

    private struct CachedParsed {
        let mtime: TimeInterval
        let size: UInt64
        let parsed: ParsedTranscript
    }

    private struct ParsedTranscript {
        let conversationId: String
        let title: String
        let isSideQuestion: Bool
        let updatedAt: Date
        let turnsCount: Int
        let modelCallsCount: Int
        let compactionCount: Int
        let deltaTokens: Int
        let model: String
        let usedTokens: Int
        let inputTokens: Int
        let cacheReadTokens: Int
        let outputTokens: Int
        let promptTokens: Int
        let cacheHitPct: Double
        let hasResponse: Bool
        let isEstimatedPostCompact: Bool
        let preCompactTokens: Int
        let fingerprints: [String]
    }

    private var cache: [String: CachedParsed] = [:]
    private let uuidRegex = try! NSRegularExpression(
        pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
        options: [.caseInsensitive]
    )
    private let userReqRegex = try! NSRegularExpression(
        pattern: "<USER_REQUEST>\\s*(.*?)\\s*</USER_REQUEST>",
        options: [.dotMatchesLineSeparators]
    )
    private let mentionRegex = try! NSRegularExpression(pattern: "@\\[[^\\]]*\\]", options: [])
    private let markdownNoiseRegex = try! NSRegularExpression(pattern: "[`*#>_\\[\\]()]+", options: [])
    private let wsRegex = try! NSRegularExpression(pattern: "\\s+", options: [])

    private let genericTokens: Set<String> = [
        "继续", "好的", "好", "ok", "yes", "no", "a吧", "b吧", "hello", "hi", "/compact", "(无文本请求)"
    ]

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.brainDir = home.appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)
        self.settingsURL = home.appendingPathComponent(".gemini/config/plugins/context-meter/settings.json")
    }

    func loadSettings() -> MeterSettings {
        var settings = MeterSettings()
        guard let data = try? Data(contentsOf: settingsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return settings
        }
        if let v = json["default_window_tokens"] as? Int { settings.defaultWindowTokens = v }
        if let v = json["default_peak_budget_tokens"] as? Int { settings.defaultPeakBudgetTokens = v }
        if let arr = json["model_profiles"] as? [[String: Any]] {
            let loaded: [ModelProfile] = arr.compactMap { item in
                guard let m = item["match"] as? String else { return nil }
                let w = (item["window_tokens"] as? Int) ?? settings.defaultWindowTokens
                let p = (item["peak_budget_tokens"] as? Int) ?? settings.defaultPeakBudgetTokens
                return ModelProfile(match: m, windowTokens: w, peakBudgetTokens: p)
            }
            if !loaded.isEmpty { settings.profiles = loaded }
        }
        if let th = json["thresholds"] as? [String: Any] {
            if let v = th["warm_budget_ratio"] as? Double { settings.thresholds.warmBudgetRatio = v }
            if let v = th["compact_budget_ratio"] as? Double { settings.thresholds.compactBudgetRatio = v }
            if let v = th["reset_budget_ratio"] as? Double { settings.thresholds.resetBudgetRatio = v }
            if let v = th["warm_window_ratio"] as? Double { settings.thresholds.warmWindowRatio = v }
            if let v = th["compact_window_ratio"] as? Double { settings.thresholds.compactWindowRatio = v }
            if let v = th["reset_window_ratio"] as? Double { settings.thresholds.resetWindowRatio = v }
        }
        return settings
    }

    func updatePeakBudget(profileBucket: String, newBudget: Int) {
        var rootDict: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            rootDict = json
        }
        let clamped = max(20_000, min(1_000_000, newBudget))
        if profileBucket == "1m" {
            rootDict["default_peak_budget_tokens"] = clamped
        }
        if var profiles = rootDict["model_profiles"] as? [[String: Any]] {
            for idx in profiles.indices {
                let win = (profiles[idx]["window_tokens"] as? Int) ?? 0
                if profileBucket == "1m" && win >= 900_000 {
                    profiles[idx]["peak_budget_tokens"] = clamped
                } else if profileBucket == "200k" && win >= 180_000 && win < 900_000 {
                    profiles[idx]["peak_budget_tokens"] = clamped
                }
            }
            rootDict["model_profiles"] = profiles
        }
        let dir = settingsURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let outData = try? JSONSerialization.data(withJSONObject: rootDict, options: [.prettyPrinted, .sortedKeys]) {
            let tmp = settingsURL.appendingPathExtension("tmp")
            try? outData.write(to: tmp, options: .atomic)
            _ = try? FileManager.default.replaceItemAt(settingsURL, withItemAt: tmp)
        }
    }

    private func resolveProfile(model: String, settings: MeterSettings) -> (Int, Int, String) {
        let lower = model.lowercased()
        let fullRange = NSRange(lower.startIndex..<lower.endIndex, in: lower)
        for p in settings.profiles {
            if let rx = try? NSRegularExpression(pattern: p.match, options: [.caseInsensitive]),
               rx.firstMatch(in: lower, options: [], range: fullRange) != nil {
                let bucket = p.windowTokens >= 900_000 ? "1m" : (p.windowTokens >= 180_000 ? "200k" : "other")
                return (p.windowTokens, p.peakBudgetTokens, bucket)
            }
        }
        let bucket = settings.defaultWindowTokens >= 900_000 ? "1m" : "200k"
        return (settings.defaultWindowTokens, settings.defaultPeakBudgetTokens, bucket)
    }

    private func cleanRawText(_ raw: String, maxLen: Int) -> String {
        let nsRaw = raw as NSString
        let range = NSRange(location: 0, length: nsRaw.length)
        var text = raw
        if let m = userReqRegex.firstMatch(in: raw, options: [], range: range), m.numberOfRanges > 1 {
            text = nsRaw.substring(with: m.range(at: 1))
        }
        text = mentionRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: ""
        )
        text = wsRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: " "
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "(无文本请求)" }
        if text.count > maxLen {
            return String(text.prefix(maxLen)) + "…"
        }
        return text
    }

    private func normalizeForFingerprint(_ text: String) -> String {
        var s = markdownNoiseRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: " "
        )
        s = wsRegex.stringByReplacingMatches(
            in: s,
            options: [],
            range: NSRange(location: 0, length: (s as NSString).length),
            withTemplate: " "
        ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return s
    }

    private func extractSnippets(from text: String, maxCount: Int = 2) -> [String] {
        let norm = normalizeForFingerprint(text)
        guard norm.count >= 6, !genericTokens.contains(norm) else { return [] }
        // Split by sentence boundaries / newlines so partial visible sentences match cleanly
        let parts = norm.components(separatedBy: CharacterSet(charactersIn: "。！？!?；;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 6 && !genericTokens.contains($0) }
        var out: [String] = []
        for p in parts.prefix(maxCount) {
            out.append(String(p.prefix(28)))
        }
        if out.isEmpty {
            out.append(String(norm.prefix(28)))
        }
        return out
    }

    private func parseTranscript(convId: String, fileURL: URL, mtime: TimeInterval, size: UInt64) -> ParsedTranscript {
        let key = fileURL.path
        if let c = cache[key], c.mtime == mtime, c.size == size {
            return c.parsed
        }

        var title = ""
        var lastUserPreview = ""
        var isSideQuestion = false
        var turnsCount = 0
        var compactionCount = 0
        var firstStepIndex: Int?
        var firstPromptTokens = 0
        var lastModel = "unknown"

        var usedSeries: [Int] = []
        var lastPointWasEstimated = false

        var hasResponse = false
        var latestUsed = 0
        var latestInput = 0
        var latestCache = 0
        var latestOutput = 0
        var latestPrompt = 0
        var latestCachePct = 0.0
        var latestIsEst = false
        var latestPreCompact = 0

        var userTexts: [String] = []
        var assistantTexts: [String] = []

        if let rawStr = try? String(contentsOf: fileURL, encoding: .utf8) {
            rawStr.enumerateLines { line, _ in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      let data = trimmed.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return
                }
                let stepIdx = obj["step_index"] as? Int
                if firstStepIndex == nil, let si = stepIdx {
                    firstStepIndex = si
                    if si > 2 { isSideQuestion = true }
                }
                let etype = (obj["type"] as? String) ?? ""
                if etype == "USER_INPUT" {
                    turnsCount += 1
                    let content = (obj["content"] as? String) ?? ""
                    let cleaned = self.cleanRawText(content, maxLen: 44)
                    if title.isEmpty && cleaned != "(无文本请求)" { title = cleaned }
                    if cleaned != "(无文本请求)" {
                        lastUserPreview = cleaned
                        let fullUser = self.cleanRawText(content, maxLen: 120)
                        userTexts.append(fullUser)
                    }
                } else if etype == "CHECKPOINT" {
                    compactionCount += 1
                    var preCompact = hasResponse ? latestUsed : 0
                    if preCompact == 0 {
                        let cIn = (obj["input_tokens"] as? Int) ?? 0
                        let cCache = (obj["cache_read_tokens"] as? Int) ?? 0
                        preCompact = cIn + cCache
                    }
                    let ckptChars = ((obj["content"] as? String) ?? "").count
                    let baselineSys = (10_000...28_000).contains(firstPromptTokens) ? firstPromptTokens : 18_000
                    let estSummary = max(1_200, Int(Double(ckptChars) * 0.65))
                    let estUsed = baselineSys + estSummary
                    usedSeries.append(estUsed)
                    lastPointWasEstimated = true

                    hasResponse = true
                    latestUsed = estUsed
                    latestInput = estUsed
                    latestCache = 0
                    latestOutput = 0
                    latestPrompt = estUsed
                    latestCachePct = 0.0
                    latestIsEst = true
                    latestPreCompact = preCompact
                } else if etype == "PLANNER_RESPONSE" {
                    if let respText = obj["content"] as? String, !respText.isEmpty {
                        assistantTexts.append(String(respText.prefix(160)))
                    }
                    if obj["input_tokens"] != nil || obj["cache_read_tokens"] != nil {
                        let inp = (obj["input_tokens"] as? Int) ?? 0
                        let cacheRead = (obj["cache_read_tokens"] as? Int) ?? 0
                        let out = (obj["output_tokens"] as? Int) ?? 0
                        let prompt = inp + cacheRead
                        let used = prompt + out
                        if firstPromptTokens == 0 && prompt > 0 { firstPromptTokens = prompt }
                        if let m = obj["model"] as? String, !m.isEmpty { lastModel = m }
                        let cachePct = prompt > 0 ? (Double(cacheRead) / Double(prompt) * 100.0) : 0.0

                        if lastPointWasEstimated && !usedSeries.isEmpty {
                            usedSeries.removeLast()
                        }
                        usedSeries.append(used)
                        lastPointWasEstimated = false

                        hasResponse = true
                        latestUsed = used
                        latestInput = inp
                        latestCache = cacheRead
                        latestOutput = out
                        latestPrompt = prompt
                        latestCachePct = cachePct
                        latestIsEst = false
                        latestPreCompact = 0
                    }
                }
            }
        }

        // Build distinctive fingerprints prioritizing recent turns (visible at bottom of chat!) + first turns
        var fpSet = Set<String>()
        var fps: [String] = []
        let recentUsers = Array(userTexts.suffix(6).reversed())
        let earlyUsers = Array(userTexts.prefix(2))
        let recentAssist = Array(assistantTexts.suffix(3).reversed())
        for src in recentUsers + recentAssist + earlyUsers {
            for snip in extractSnippets(from: src, maxCount: 2) {
                if !fpSet.contains(snip) {
                    fpSet.insert(snip)
                    fps.append(snip)
                }
            }
            if fps.count >= 12 { break }
        }

        let delta = usedSeries.count >= 2 ? (usedSeries[usedSeries.count - 1] - usedSeries[usedSeries.count - 2]) : 0
        let parsed = ParsedTranscript(
            conversationId: convId,
            title: !title.isEmpty ? title : (!lastUserPreview.isEmpty ? lastUserPreview : "Session \(convId.prefix(8))"),
            isSideQuestion: isSideQuestion,
            updatedAt: Date(timeIntervalSince1970: mtime),
            turnsCount: turnsCount,
            modelCallsCount: usedSeries.count,
            compactionCount: compactionCount,
            deltaTokens: delta,
            model: lastModel,
            usedTokens: latestUsed,
            inputTokens: latestInput,
            cacheReadTokens: latestCache,
            outputTokens: latestOutput,
            promptTokens: latestPrompt,
            cacheHitPct: latestCachePct,
            hasResponse: hasResponse,
            isEstimatedPostCompact: latestIsEst,
            preCompactTokens: latestPreCompact,
            fingerprints: fps
        )

        if cache.count > 80 { cache.removeAll() }
        cache[key] = CachedParsed(mtime: mtime, size: size, parsed: parsed)
        return parsed
    }

    private func enrich(_ p: ParsedTranscript, settings: MeterSettings) -> ConversationTelemetry {
        let th = settings.thresholds
        if !p.hasResponse {
            let win = settings.defaultWindowTokens
            let peak = settings.defaultPeakBudgetTokens
            return ConversationTelemetry(
                conversationId: p.conversationId,
                shortId: String(p.conversationId.prefix(8)),
                title: p.title,
                isSideQuestion: p.isSideQuestion,
                updatedAt: p.updatedAt,
                model: "待首轮响应",
                profileBucket: win >= 900_000 ? "1m" : "200k",
                usedTokens: 0,
                inputTokens: 0,
                cacheReadTokens: 0,
                outputTokens: 0,
                promptTokens: 0,
                cacheHitPct: 0,
                windowTokens: win,
                peakBudgetTokens: peak,
                windowRatio: 0,
                budgetRatio: 0,
                level: .idle,
                levelLabel: "等待对话",
                recommendation: "发送一条消息后自动开始监控。",
                turnsCount: p.turnsCount,
                modelCallsCount: p.modelCallsCount,
                compactionCount: p.compactionCount,
                deltaTokens: 0,
                isEstimatedPostCompact: false,
                preCompactTokens: 0,
                fingerprints: p.fingerprints
            )
        }

        let (win, peak, bucket) = resolveProfile(model: p.model, settings: settings)
        let winRatio = win > 0 ? Double(p.usedTokens) / Double(win) : 0
        let budgetRatio = peak > 0 ? Double(p.usedTokens) / Double(peak) : 0

        let level: ContextLevel
        let label: String
        let rec: String

        if p.isEstimatedPostCompact {
            level = .peak
            label = "刚完成压缩"
            if p.preCompactTokens > 0 {
                rec = "已从 \(fmtTokens(p.preCompactTokens)) 压至约 \(fmtTokens(p.usedTokens))，下轮对话自动校准精确值。"
            } else {
                rec = "刚完成 /compact（估算约 \(fmtTokens(p.usedTokens))），下轮对话自动校准。"
            }
        } else if budgetRatio >= th.resetBudgetRatio || winRatio >= th.resetWindowRatio {
            level = .reset
            label = "高危降智区"
            rec = "推理锐度下降，建议立即双击悬浮球 /compact 或落盘换新窗。"
        } else if budgetRatio >= th.compactBudgetRatio || winRatio >= th.compactWindowRatio {
            level = .compact
            label = "最佳压缩点"
            rec = "已达 80% 最佳压缩水位，双击悬浮球即可直接触发 /compact。"
        } else if budgetRatio >= th.warmBudgetRatio || winRatio >= th.warmWindowRatio {
            level = .warm
            label = "注意区"
            rec = "同一子任务可继续推进；切换新阶段前建议先压缩或换窗。"
        } else {
            level = .peak
            label = "满血区"
            rec = "上下文纯净、信噪比高，可放心推进任务。"
        }

        return ConversationTelemetry(
            conversationId: p.conversationId,
            shortId: String(p.conversationId.prefix(8)),
            title: p.title,
            isSideQuestion: p.isSideQuestion,
            updatedAt: p.updatedAt,
            model: p.model,
            profileBucket: bucket,
            usedTokens: p.usedTokens,
            inputTokens: p.inputTokens,
            cacheReadTokens: p.cacheReadTokens,
            outputTokens: p.outputTokens,
            promptTokens: p.promptTokens,
            cacheHitPct: p.cacheHitPct,
            windowTokens: win,
            peakBudgetTokens: peak,
            windowRatio: winRatio,
            budgetRatio: budgetRatio,
            level: level,
            levelLabel: label,
            recommendation: rec,
            turnsCount: p.turnsCount,
            modelCallsCount: p.modelCallsCount,
            compactionCount: p.compactionCount,
            deltaTokens: p.deltaTokens,
            isEstimatedPostCompact: p.isEstimatedPostCompact,
            preCompactTokens: p.preCompactTokens,
            fingerprints: p.fingerprints
        )
    }

    func collect(
        requestedConvId: String?,
        autoFollow: Bool,
        windowMatchedConvId: String? = nil
    ) -> TelemetrySnapshot {
        let settings = loadSettings()
        let fm = FileManager.default
        var candidates: [(mtime: TimeInterval, size: UInt64, convId: String, url: URL)] = []

        if let entries = try? fm.contentsOfDirectory(at: brainDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for dir in entries {
                let name = dir.lastPathComponent
                let range = NSRange(name.startIndex..<name.endIndex, in: name)
                guard uuidRegex.firstMatch(in: name, options: [], range: range) != nil else { continue }
                let logURL = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                guard let attrs = try? fm.attributesOfItem(atPath: logURL.path),
                      let modDate = attrs[.modificationDate] as? Date,
                      let size = attrs[.size] as? UInt64,
                      size > 0 else {
                    continue
                }
                candidates.append((modDate.timeIntervalSince1970, size, name, logURL))
            }
        }

        candidates.sort { $0.mtime > $1.mtime }
        let top = candidates.prefix(24)

        var list: [ConversationTelemetry] = []
        var byId: [String: ConversationTelemetry] = [:]
        for item in top {
            let parsed = parseTranscript(convId: item.convId, fileURL: item.url, mtime: item.mtime, size: item.size)
            let enriched = enrich(parsed, settings: settings)
            list.append(enriched)
            byId[item.convId] = enriched
        }

        var active: ConversationTelemetry?
        var source: FollowSource = .recentFallback

        if let req = requestedConvId, !autoFollow {
            if let found = byId[req] {
                active = found
            } else if let cand = candidates.first(where: { $0.convId == req }) {
                let parsed = parseTranscript(convId: cand.convId, fileURL: cand.url, mtime: cand.mtime, size: cand.size)
                active = enrich(parsed, settings: settings)
            }
            source = .pinned
        } else if let matched = windowMatchedConvId, let found = byId[matched] {
            active = found
            source = .windowSync
        }

        if active == nil {
            active = list.first(where: { $0.level != .idle }) ?? list.first
            source = autoFollow ? .recentFallback : .pinned
        }

        return TelemetrySnapshot(
            collectedAt: Date(),
            autoFollow: autoFollow,
            followSource: source,
            active: active,
            conversations: list
        )
    }
}

func fmtTokens(_ n: Int) -> String {
    let absVal = abs(n)
    let sign = n < 0 ? "-" : ""
    if absVal >= 1_000_000 {
        let v = Double(absVal) / 1_000_000.0
        return v < 10 ? String(format: "%@%.2fM", sign, v) : String(format: "%@%.0fM", sign, v)
    }
    if absVal >= 1_000 {
        let v = Double(absVal) / 1_000.0
        return v < 100 ? String(format: "%@%.1fk", sign, v) : String(format: "%@%.0fk", sign, v)
    }
    return "\(sign)\(absVal)"
}

func fmtAgo(_ date: Date, now: Date = Date()) -> String {
    let sec = max(0, Int(now.timeIntervalSince(date)))
    if sec < 8 { return "刚刚" }
    if sec < 60 { return "\(sec)s前" }
    let m = sec / 60
    if m < 60 { return "\(m)m前" }
    let h = m / 60
    if h < 24 { return "\(h)h前" }
    return "\(h / 24)d前"
}
