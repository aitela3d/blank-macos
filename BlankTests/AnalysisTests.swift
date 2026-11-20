import XCTest
@testable import Blank

final class AISignsTests: XCTestCase {
    func testCountsStoplistDashesAndMonotony() {
        let monotonous = (0..<8).map { _ in "Таким образом это важный аспект нашей работы сегодня." }.joined(separator: " ")
            + " Это — важно. Это – тоже."
        let report = AISigns.analyze(monotonous, stoplist: ["таким образом", "важный аспект", "уникальный"])
        XCTAssertEqual(report.stoplistHits.first { $0.phrase == "таким образом" }?.count, 8)
        XCTAssertEqual(report.stoplistHits.first { $0.phrase == "важный аспект" }?.count, 8)
        XCTAssertNil(report.stoplistHits.first { $0.phrase == "уникальный" })
        XCTAssertEqual(report.dashCount, 2)
        XCTAssertTrue(report.repeatedStarts.contains { $0.phrase == "таким" })
        XCTAssertGreaterThanOrEqual(report.level, 2)

        let varied = "Коротко. А вот это предложение гораздо длиннее, в нём много разных слов и мыслей подряд. Ещё одно. "
            + "Потом снова длинная фраза с подробностями о том, что происходило вчера вечером в городе. Да. Нормально."
        let human = AISigns.analyze(varied, stoplist: ["таким образом"])
        XCTAssertFalse(human.isMonotonous, "variation \(human.lengthVariation)")
        XCTAssertEqual(human.totalStoplistHits, 0)
    }

    func testWordBoundariesAndHighlight() {
        XCTAssertEqual(AISigns.ranges(of: "delve", in: "we delve in. delves too. undelve no.").count, 2)
        // The last word matches other endings; short stems and other words do not.
        XCTAssertEqual(AISigns.ranges(of: "уникальный", in: "Уникальным проектом, уникальность. Неуникальный.").count, 2)
        XCTAssertEqual(AISigns.ranges(of: "данный", in: "Данные и данный.").count, 1)
        XCTAssertEqual(AISigns.ranges(of: "играет важную роль", in: "Это играет важную роль и играл важные роли.").count, 1)
        XCTAssertEqual(AISigns.ranges(of: "не секрет, что", in: "Не секрет что всё ясно.").count, 1)
        XCTAssertEqual(AISigns.ranges(of: "всё чаще", in: "Мы всё чаще и все чаще.").count, 2, "ё and е are the same")
        XCTAssertEqual(AISigns.ranges(of: "it's worth noting", in: "It’s worth noting that…").count, 1)
        let text = "In essence — we delve."
        let attributed = AISigns.highlighted(text, stoplist: ["delve", "in essence"])
        XCTAssertEqual(String(attributed.characters), text)
        let marked = attributed.runs.filter { $0.backgroundColor != nil }.count
        XCTAssertGreaterThanOrEqual(marked, 3)
    }
}

final class WordDiffTests: XCTestCase {
    func testTokensAreLossless() {
        let text = "Привет, мир! 2024 год — «цитата»…"
        XCTAssertEqual(WordDiff.tokens(text).joined(), text)
    }

    func testCompareMarksChangedWords() {
        let (left, right, share) = WordDiff.compare("Кошка сидит на окне.", "Кошка лежит на подоконнике.")
        XCTAssertEqual(String(left.characters), "Кошка сидит на окне.")
        XCTAssertEqual(String(right.characters), "Кошка лежит на подоконнике.")
        let leftMarked = left.runs.filter { $0.backgroundColor != nil }.map { String(left[$0.range].characters) }
        let rightMarked = right.runs.filter { $0.backgroundColor != nil }.map { String(right[$0.range].characters) }
        XCTAssertEqual(Set(leftMarked), ["сидит", "окне"])
        XCTAssertEqual(Set(rightMarked), ["лежит", "подоконнике"])
        XCTAssertEqual(share, 0.5, accuracy: 0.001)
    }
}

@MainActor
final class HistoryTests: XCTestCase {
    func testAddLimitAndClear() throws {
        let folder = try TestSupport.makeTempDirectory("BlankHistory")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(folder: folder)
        var document = try XCTUnwrap(PlainTextFormat.pasted("Исходный абзац.\n\nВторой абзац."))
        document.blocks[0].rewritten = "Новый абзац."
        let options = RewriteOptions(primaryModel: "a/1", secondModel: "b/2", level: .medium, style: .neutral, temperature: 1,
                                     systemPrompt: DefaultPrompt.system, stoplistRU: [], stoplistEN: [], prices: [:])
        for i in 0..<55 {
            var job = RewriteJob(id: UUID(), createdAt: Date(), document: document, originalFileName: nil, options: options,
                                 parts: [], status: .completed)
            job.spent = Double(i) / 1000
            store.add(job)
        }
        XCTAssertEqual(store.entries.count, HistoryStore.limit)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".txt") }
        XCTAssertEqual(files.count, HistoryStore.limit, "old result files must be deleted")
        let newest = try XCTUnwrap(store.entries.first)
        XCTAssertEqual(newest.models, ["a/1", "b/2"])
        XCTAssertEqual(newest.cost, 0.054, accuracy: 1e-9)
        XCTAssertTrue(store.text(of: newest).hasPrefix("Новый абзац."))
        // Reload from disk.
        XCTAssertEqual(HistoryStore(folder: folder).entries.count, HistoryStore.limit)
        store.clear()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".txt") }.isEmpty)
    }

    func testSettingsDefaultsForText() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BlankSettingsTest-\(UUID().uuidString)"))
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.temperature, 1.0)
        XCTAssertEqual(settings.monthlyLimit, 2.0)
        XCTAssertEqual(settings.systemPrompt, DefaultPrompt.system)
        XCTAssertEqual(settings.stoplistRU, DefaultStoplists.russian)
        XCTAssertTrue(settings.rememberKey)
        XCTAssertEqual(settings.originalHandling, .trash)
        XCTAssertTrue(settings.renameFiles)
        XCTAssertEqual(settings.maskLevel, .medium)
        XCTAssertFalse(settings.maskIncludeVideo)
        settings.toggleFavorite("x/model")
        XCTAssertEqual(settings.primaryModel, "x/model")
        settings.toggleFavorite("x/model")
        XCTAssertEqual(settings.primaryModel, "")
    }
}
