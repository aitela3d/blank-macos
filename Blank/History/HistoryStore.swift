import Foundation
import Observation

/// One finished rewrite.
struct HistoryEntry: Codable, Sendable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let sourceName: String
    let models: [String]
    let cost: Double
    let words: Int
    let preview: String
    /// Result text file inside the History folder.
    let resultFile: String
}

/// Local history of rewrites (last 50), in Application Support. Never calls the API.
@MainActor
@Observable
final class HistoryStore {
    static let limit = 50

    private(set) var entries: [HistoryEntry] = []
    @ObservationIgnored private let folder: URL

    init(folder: URL = AppPaths.history) {
        self.folder = AppPaths.ensure(folder)
        entries = AppPaths.readJSON([HistoryEntry].self, from: indexURL) ?? []
    }

    private var indexURL: URL { folder.appendingPathComponent("history.json") }

    func add(_ job: RewriteJob) {
        let text = job.document.resultText
        let id = UUID()
        let file = "\(id.uuidString).txt"
        do {
            try Data(text.utf8).write(to: folder.appendingPathComponent(file), options: .atomic)
        } catch {
            return
        }
        let entry = HistoryEntry(
            id: id, date: Date(), sourceName: job.document.sourceName,
            models: [job.options.primaryModel] + (job.options.secondModel.map { [$0] } ?? []),
            cost: job.spent, words: job.document.wordCount,
            preview: String(text.prefix(240)), resultFile: file
        )
        entries.insert(entry, at: 0)
        while entries.count > Self.limit {
            let removed = entries.removeLast()
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(removed.resultFile))
        }
        save()
    }

    func text(of entry: HistoryEntry) -> String {
        (try? String(contentsOf: folder.appendingPathComponent(entry.resultFile), encoding: .utf8)) ?? entry.preview
    }

    func remove(_ entry: HistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(entry.resultFile))
        save()
    }

    func clear() {
        for entry in entries {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(entry.resultFile))
        }
        entries.removeAll()
        save()
    }

    private func save() {
        try? AppPaths.writeJSON(entries, to: indexURL)
    }
}
