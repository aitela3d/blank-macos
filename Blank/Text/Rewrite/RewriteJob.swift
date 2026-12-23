import Foundation

/// A rewrite in progress. Saved after every part, so it can continue after a lost connection or a restart.
struct RewriteJob: Codable, Sendable, Identifiable, Equatable {
    enum Status: String, Codable, Sendable {
        case running, paused, completed
    }

    enum PartStatus: String, Codable, Sendable {
        case pending, done, failed
    }

    struct Part: Codable, Sendable, Equatable {
        var blockIDs: [Int]
        var status: PartStatus = .pending
        var cost: Double = 0
        var lastError: String?
    }

    var id: UUID
    var createdAt: Date
    var document: TextDocument
    /// Copy of the original DOCX/EPUB inside the job folder.
    var originalFileName: String?
    var options: RewriteOptions
    var parts: [Part]
    var status: Status
    var spent: Double = 0

    var doneParts: Int { parts.filter { $0.status != .pending }.count }
    var failedParts: Int { parts.filter { $0.status == .failed }.count }
    var isFinished: Bool { parts.allSatisfy { $0.status != .pending } }

    var folder: URL { JobStore.folder(id) }
    var originalURL: URL? { originalFileName.map { folder.appendingPathComponent($0) } }
}

enum JobStore {
    static func folder(_ id: UUID) -> URL {
        AppPaths.ensure(AppPaths.jobs.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    static func save(_ job: RewriteJob) throws {
        try AppPaths.writeJSON(job, to: folder(job.id).appendingPathComponent("job.json"))
    }

    /// Most recent job that was not completed.
    static func latestUnfinished() -> RewriteJob? {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: AppPaths.jobs, includingPropertiesForKeys: nil) else { return nil }
        return folders
            .compactMap { AppPaths.readJSON(RewriteJob.self, from: $0.appendingPathComponent("job.json")) }
            .filter { $0.status != .completed }
            .max { $0.createdAt < $1.createdAt }
    }

    static func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: AppPaths.jobs.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    /// Removes leftovers: completed jobs and import folders older than a week.
    static func cleanup(keeping: Set<UUID> = []) {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: AppPaths.jobs, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        for folder in folders {
            if let id = UUID(uuidString: folder.lastPathComponent), keeping.contains(id) { continue }
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            let job = AppPaths.readJSON(RewriteJob.self, from: folder.appendingPathComponent("job.json"))
            if job?.status == .completed || (job == nil && modified < weekAgo) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }
}

/// Result of rewriting one part.
struct PartOutcome: Sendable {
    /// Rewritten text (with structure tokens) per block id; nil when the part failed.
    var texts: [Int: String]?
    var cost: Double
    var error: String?
    var notes: [Phrase] = []
}

/// A part stopped (no network, pause…) after some of its requests were already paid for.
struct PartInterrupted: Error, Sendable {
    let cost: Double
    let underlying: any Error
}

/// Sends one part through one or two models and checks the placeholders.
struct RewriteEngine: Sendable {
    let client: OpenRouterClient
    static let maxAttempts = 3

    func rewritePart(blocks: [TextBlock], before: String?, after: String?, options: RewriteOptions, key: String) async throws -> PartOutcome {
        var cost = 0.0
        do {
            return try await rewritePart(blocks: blocks, before: before, after: after, options: options, key: key, cost: &cost)
        } catch {
            throw cost > 0 ? PartInterrupted(cost: cost, underlying: error) : error
        }
    }

    private func rewritePart(blocks: [TextBlock], before: String?, after: String?, options: RewriteOptions, key: String,
                             cost: inout Double) async throws -> PartOutcome {
        let protected = Placeholders.protect(blocks.map { ($0.id, $0.text) })
        let language = PromptBuilder.language(of: StructureToken.strip(blocks.map(\.text).joined(separator: "\n")))
        var lastError: String?

        // Pass 1.
        let system1 = PromptBuilder.system(options: options, language: language, pass: .first)
        let user1 = PromptBuilder.user(text: protected.text, contextBefore: before, contextAfter: after)
        guard let first = try await attempt(model: options.primaryModel, system: system1, user: user1, options: options,
                                            key: key, chunk: protected, cost: &cost, lastError: &lastError) else {
            return PartOutcome(texts: nil, cost: cost, error: lastError)
        }
        var final = first
        var notes: [Phrase] = []

        // Pass 2: humanizing edit by the second model, on the already protected text.
        if let second = options.secondModel {
            let system2 = PromptBuilder.system(options: options, language: language, pass: .second)
            let user2 = PromptBuilder.user(text: first.text, contextBefore: nil, contextAfter: nil)
            if let polished = try await attempt(model: second, system: system2, user: user2, options: options,
                                                key: key, chunk: protected, cost: &cost, lastError: &lastError) {
                final = polished
            } else {
                notes.append(Phrase("rewrite.note.second.failed"))
            }
        }

        // Self-check: one targeted edit when the offline check still finds machine-like signs.
        // The edit is kept only if it did not make the signs worse; a failed edit changes nothing.
        if options.usesSelfCheck {
            let stoplist = PromptBuilder.stoplist(for: language, options: options)
            let report = Self.report(final, stoplist: stoplist)
            let issues = report.issuesForFix
            if !issues.isEmpty {
                let system3 = PromptBuilder.system(options: options, language: language, pass: .fix(issues))
                let user3 = PromptBuilder.user(text: final.text, contextBefore: nil, contextAfter: nil)
                var fixError: String?
                if let fixed = try await attempt(model: options.secondModel ?? options.primaryModel, system: system3, user: user3,
                                                 options: options, key: key, chunk: protected, cost: &cost, lastError: &fixError),
                   Self.report(fixed, stoplist: stoplist).issueScore <= report.issueScore {
                    final = fixed
                }
            }
        }
        return PartOutcome(texts: final.restored, cost: cost, error: nil, notes: notes)
    }

    private static func report(_ attempt: Attempt, stoplist: [String]) -> AISignsReport {
        let text = attempt.restored.sorted { $0.key < $1.key }.map { StructureToken.strip($0.value) }.joined(separator: "\n")
        return AISigns.analyze(text, stoplist: stoplist)
    }

    private struct Attempt {
        let text: String
        let restored: [Int: String]
    }

    /// Up to `maxAttempts` requests until the answer keeps every placeholder in place.
    private func attempt(model: String, system: String, user: String, options: RewriteOptions, key: String,
                         chunk: ProtectedChunk, cost: inout Double, lastError: inout String?) async throws -> Attempt? {
        for _ in 0..<Self.maxAttempts {
            try Task.checkCancellation()
            let result = try await client.chat(model: model, system: system, user: user, temperature: options.temperature, key: key)
            cost += result.cost ?? Self.computedCost(result, price: options.prices[model])
            if result.isTruncated {
                lastError = OpenRouterError.truncated.localizedDescription
                continue
            }
            let cleaned = PostProcessor.clean(result.content)
            switch Placeholders.validate(cleaned, chunk: chunk) {
            case let .failure(error):
                lastError = error.localizedDescription
            case let .success(paragraphs):
                switch Placeholders.restore(paragraphs, chunk: chunk) {
                case let .failure(error):
                    lastError = error.localizedDescription
                case let .success(restored):
                    let text = paragraphs.map { "\(Placeholders.token(anchor(for: $0.blockID, in: chunk))) \($0.text)" }.joined(separator: "\n\n")
                    return Attempt(text: text, restored: restored)
                }
            }
        }
        return nil
    }

    private func anchor(for blockID: Int, in chunk: ProtectedChunk) -> Int {
        chunk.anchors.first { chunk.owner[$0] == blockID } ?? 0
    }

    static func computedCost(_ result: ChatResult, price: ModelPrice?) -> Double {
        guard let price else { return 0 }
        return Double(result.promptTokens) * price.prompt + Double(result.completionTokens) * price.completion
    }
}
