import Foundation

final class CodexTelemetryStore {
    static let idPattern = #"(?:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}|thr_[a-z0-9]+)"#
    private static let rolloutPattern = try! NSRegularExpression(
        pattern: "-(" + idPattern + #")\.jsonl(?:\.zst)?$"#, options: .caseInsensitive
    )

    private struct Rollout {
        var updated = Date.distantPast
        var size = 0
        var fileID: NSObject?
        var offset: UInt64 = 0
        var window = 0
        var used: Int?
        var input = 0
        var cached = 0
        var output = 0
        var delta = 0
        var model = ""
        var turns = 0
        var samples = 0
        var compactions = 0
        var pendingCompact = false
        var subagent = false
        var title = ""

        mutating func apply(_ row: [String: Any]) {
            guard let payload = row["payload"] as? [String: Any] else { return }
            switch row["type"] as? String {
            case "session_meta":
                subagent = (payload["source"] as? [String: Any])?["subagent"] != nil
                window = Self.positive(payload["context_window"]) ?? window
            case "turn_context":
                model = payload["model"] as? String ?? model
            case "compacted":
                markCompacted()
            case "event_msg":
                switch payload["type"] as? String {
                case "context_compacted":
                    markCompacted()
                case "task_started":
                    window = Self.positive(payload["model_context_window"]) ?? window
                case "user_message":
                    turns += 1
                    if title.isEmpty, let message = payload["message"] as? String {
                        title = String(message.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(120))
                    }
                case "token_count":
                    updateUsage(payload["info"] as? [String: Any])
                default: break
                }
            default: break
            }
        }

        private mutating func markCompacted() {
            if !pendingCompact { compactions += 1 }
            pendingCompact = true
        }

        private mutating func updateUsage(_ info: [String: Any]?) {
            guard let info else { return }
            window = Self.positive(info["model_context_window"]) ?? window
            guard let last = info["last_token_usage"] as? [String: Any],
                  let total = last["total_tokens"] as? Int, total >= 0 else { return }
            let newInput = last["input_tokens"] as? Int ?? 0
            let newCache = last["cached_input_tokens"] as? Int ?? 0
            let newOutput = last["output_tokens"] as? Int ?? 0
            if used != total || input != newInput || cached != newCache || output != newOutput {
                delta = used.map { total - $0 } ?? 0
                samples += 1
            }
            used = total
            input = max(0, newInput)
            cached = max(0, newCache)
            output = max(0, newOutput)
            pendingCompact = false
        }

        private static func positive(_ value: Any?) -> Int? {
            guard let count = value as? Int, count > 0 else { return nil }
            return count
        }
    }

    private let home: URL
    private var logs: [URL: Rollout] = [:]
    private var titleSignature: Date?
    private var titles: [String: String] = [:]
    private let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .fileResourceIdentifierKey]
    private let zstd = [
        Bundle.main.url(forAuxiliaryExecutable: "zstd")?.path, "/opt/homebrew/bin/zstd", "/usr/local/bin/zstd",
        "/usr/bin/zstd",
    ].compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }

    init() {
        let environment = ProcessInfo.processInfo.environment
        if let custom = environment["CODEX_HOME"], !custom.isEmpty {
            home = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        }
    }

    func updatePeakBudget(profileBucket: String, newBudget: Int) {
        UserDefaults.standard.set(newBudget, forKey: "CodexOrb.budget")
    }

    func collect(requestedConvId: String?, autoFollow: Bool, windowMatchedConvId: String? = nil) -> TelemetrySnapshot {
        let budget = UserDefaults.standard.object(forKey: "CodexOrb.budget") as? Int ?? 160_000
        let activeId = autoFollow ? windowMatchedConvId : requestedConvId
        let requiredIDs = Set([requestedConvId, activeId].compactMap { $0 })
        let root = home.appendingPathComponent("sessions", isDirectory: true)
        let keys = self.keys
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                   options: .skipsHiddenFiles)
        refreshTitles()
        let candidates: [(id: String, url: URL, stats: URLResourceValues)] = (files?.allObjects ?? []).compactMap { item in
            guard let url = item as? URL, url.lastPathComponent.hasPrefix("rollout-"),
                  let id = Self.id(from: url.lastPathComponent),
                  let stats = try? url.resourceValues(forKeys: keys), (stats.fileSize ?? 0) > 0 else { return nil }
            return (id, url, stats)
        }.sorted { ($0.stats.contentModificationDate ?? .distantPast) > ($1.stats.contentModificationDate ?? .distantPast) }

        var conversations: [ConversationTelemetry] = []
        var seen = Set<String>()
        var visited = Set<URL>()
        for candidate in candidates {
            if conversations.count >= 18 && !requiredIDs.contains(candidate.id) { continue }
            guard !seen.contains(candidate.id),
                  let rollout = read(candidate.url, stats: candidate.stats) else { continue }
            seen.insert(candidate.id)
            visited.insert(candidate.url)
            if !rollout.subagent { conversations.append(telemetry(id: candidate.id, rollout: rollout, budget: max(1, budget))) }
            if conversations.count >= 18 && requiredIDs.isSubset(of: seen) { break }
        }
        logs = logs.filter { visited.contains($0.key) }
        let matched = activeId.flatMap { id in conversations.first { $0.conversationId == id } }
        let active = !autoFollow && activeId != nil ? matched : matched
            ?? conversations.first { $0.level != .idle } ?? conversations.first
        return TelemetrySnapshot(collectedAt: Date(), autoFollow: autoFollow,
                                 followSource: autoFollow ? (matched == nil ? .recentFallback : .windowSync) : .pinned,
                                 active: active, conversations: conversations)
    }

    static func id(from filename: String) -> String? {
        let text = filename as NSString
        guard let match = rolloutPattern.firstMatch(in: filename, range: NSRange(location: 0, length: text.length))
        else { return nil }
        return text.substring(with: match.range(at: 1)).lowercased()
    }

    private func refreshTitles() {
        let index = home.appendingPathComponent("session_index.jsonl")
        guard let modified = try? index.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              modified != titleSignature, let data = try? Data(contentsOf: index) else { return }
        titleSignature = modified
        titles = [:]
        for line in data.split(separator: 10) {
            guard let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let id = row["id"] as? String, let name = row["thread_name"] as? String, !name.isEmpty else { continue }
            titles[id.lowercased()] = name
        }
    }

    private func read(_ url: URL, stats: URLResourceValues) -> Rollout? {
        let size = stats.fileSize ?? 0
        let updated = stats.contentModificationDate ?? .distantPast
        let fileID = stats.fileResourceIdentifier as? NSObject
        let cached = logs[url]
        if let cached, cached.size == size, cached.updated == updated, cached.fileID == fileID { return cached }
        let compressed = url.pathExtension == "zst"
        var rollout = Rollout()
        if !compressed, let cached, size > cached.size, cached.fileID == fileID { rollout = cached }
        let data: Data
        if compressed {
            guard let contents = decompress(url) else { return nil }
            data = contents
        } else {
            guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? file.close() }
            guard (try? file.seek(toOffset: rollout.offset)) != nil else { return nil }
            data = (try? file.readToEnd()) ?? Data()
        }
        let complete = compressed ? data.endIndex : data.lastIndex(of: 10).map { $0 + 1 } ?? data.startIndex
        for line in data[..<complete].split(separator: 10) {
            guard let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            rollout.apply(row)
        }
        rollout.offset += UInt64(complete - data.startIndex)
        rollout.fileID = fileID
        rollout.size = size
        rollout.updated = updated
        logs[url] = rollout
        return rollout
    }

    private func decompress(_ url: URL) -> Data? {
        guard let zstd else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: zstd)
        process.arguments = ["-d", "-c", "--", url.path]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    private func telemetry(id: String, rollout: Rollout, budget: Int) -> ConversationTelemetry {
        let used = rollout.used ?? 0
        let ratio = Double(used) / Double(budget)
        let windowRatio = rollout.window > 0 ? Double(used) / Double(rollout.window) : 0
        let th = Thresholds()
        let level: ContextLevel
        let label: String
        if rollout.used == nil {
            (level, label) = (.idle, "等待对话")
        } else if ratio >= th.resetBudgetRatio || windowRatio >= th.resetWindowRatio {
            (level, label) = (.reset, "高危降智区")
        } else if ratio >= th.compactBudgetRatio || windowRatio >= th.compactWindowRatio {
            (level, label) = (.compact, "最佳压缩点")
        } else if ratio >= th.warmBudgetRatio || windowRatio >= th.warmWindowRatio {
            (level, label) = (.warm, "注意区")
        } else {
            (level, label) = (.peak, "满血区")
        }
        let shortId = String(id.prefix(8))
        let title = titles[id] ?? (rollout.title.isEmpty ? "会话 \(shortId)" : rollout.title)
        return ConversationTelemetry(
            conversationId: id, shortId: shortId, title: title, isSideQuestion: false, updatedAt: rollout.updated,
            model: rollout.model, profileBucket: rollout.window < 900_000 ? "200k" : "1m",
            usedTokens: used, inputTokens: rollout.input, cacheReadTokens: rollout.cached, outputTokens: rollout.output,
            promptTokens: rollout.input, cacheHitPct: rollout.input > 0
                ? min(100, Double(rollout.cached) / Double(rollout.input) * 100) : 0,
            windowTokens: rollout.window, peakBudgetTokens: budget, windowRatio: windowRatio, budgetRatio: ratio,
            level: level, levelLabel: label,
            recommendation: rollout.pendingCompact ? "压缩后等待新的 Token 采样。" : "双击悬浮球压缩当前监控会话。",
            turnsCount: rollout.turns, modelCallsCount: rollout.samples, compactionCount: rollout.compactions,
            deltaTokens: rollout.delta, isEstimatedPostCompact: false, preCompactTokens: 0, fingerprints: []
        )
    }
}
