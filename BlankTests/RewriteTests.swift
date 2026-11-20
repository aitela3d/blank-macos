import XCTest
@testable import Blank

/// Placeholders, chunking, post-processing and the OpenRouter pipeline against the mock server.
final class PlaceholderTests: XCTestCase {
    func testProtectAndRestoreRoundTrip() throws {
        let token = StructureToken.make(0)
        let blocks = [
            (id: 1, text: "В 2024 году выручка выросла на 15,5 % и составила $1 200 000."),
            (id: 2, text: "Он сказал: «Мы справимся» и ушёл\(token) домой. Цитата \"in English\" тоже."),
        ]
        let chunk = Placeholders.protect(blocks)
        XCTAssertFalse(chunk.text.contains("2024"))
        XCTAssertFalse(chunk.text.contains("15,5 %"))
        XCTAssertFalse(chunk.text.contains("«Мы справимся»"))
        XCTAssertFalse(chunk.text.contains("in English"))
        XCTAssertFalse(chunk.text.contains(String(token)))
        XCTAssertEqual(chunk.anchors.count, 2)

        let validated = try Placeholders.validate(chunk.text, chunk: chunk).get()
        let restored = try Placeholders.restore(validated, chunk: chunk).get()
        XCTAssertEqual(restored[1], blocks[0].text)
        XCTAssertEqual(restored[2], blocks[1].text)
    }

    func testValidationErrors() {
        let chunk = Placeholders.protect([(1, "Число 42 здесь."), (2, "Второй абзац 7.")])
        let text = chunk.text
        // Missing.
        let missing = text.replacingOccurrences(of: "⟦P2⟧", with: "")
        if case .failure(.missing) = Placeholders.validate(missing, chunk: chunk) {} else { XCTFail("missing not detected") }
        // Duplicated.
        let duplicated = text + " ⟦P2⟧"
        if case .failure(.duplicated) = Placeholders.validate(duplicated, chunk: chunk) {} else { XCTFail("duplicate not detected") }
        // Unknown.
        if case .failure(.unknown) = Placeholders.validate(text + " ⟦P99⟧", chunk: chunk) {} else { XCTFail("unknown not detected") }
        // Paragraph order swapped.
        let parts = text.components(separatedBy: "\n\n")
        if case .failure(.anchorsOutOfOrder) = Placeholders.validate(parts.reversed().joined(separator: "\n\n"), chunk: chunk) {} else {
            XCTFail("order not detected")
        }
        // Placeholder moved into the other paragraph.
        let moved = "⟦P1⟧ Число здесь.\n\n⟦P3⟧ Второй абзац ⟦P4⟧ и ⟦P2⟧."
        if case .failure(.misplaced) = Placeholders.validate(moved, chunk: chunk) {} else { XCTFail("misplaced not detected") }
        // Tolerates spaces inside brackets.
        let spaced = text.replacingOccurrences(of: "⟦P2⟧", with: "⟦ P2 ⟧")
        XCTAssertNoThrow(try Placeholders.validate(spaced, chunk: chunk).get())
    }

    func testStructureOrderMustStay() {
        let a = StructureToken.make(0), b = StructureToken.make(1)
        let chunk = Placeholders.protect([(1, "один\(a)два\(b)три")])
        // Swap the two structure placeholders.
        let swapped = chunk.text.replacingOccurrences(of: "⟦P2⟧", with: "#").replacingOccurrences(of: "⟦P3⟧", with: "⟦P2⟧")
            .replacingOccurrences(of: "#", with: "⟦P3⟧")
        guard case let .success(paragraphs) = Placeholders.validate(swapped, chunk: chunk) else { return XCTFail("validate") }
        if case .failure(.structureChanged) = Placeholders.restore(paragraphs, chunk: chunk) {} else { XCTFail("order change not detected") }
    }

    func testChunkerKeepsParagraphsWhole() {
        let paragraph = Array(repeating: "слово", count: 400).joined(separator: " ")
        let blocks = (0..<15).map { TextBlock(id: $0, role: .paragraph, text: paragraph, rewritable: true) }
        let chunks = Chunker.chunks(TextDocument(source: .pasted, sourceName: "x", blocks: blocks))
        XCTAssertEqual(chunks.flatMap { $0 }, Array(0..<15))
        for chunk in chunks.dropLast() {
            let words = chunk.count * 400
            XCTAssertTrue((1500...2500).contains(words), "\(words)")
        }
        // A single huge paragraph is never split.
        let huge = TextBlock(id: 0, role: .paragraph, text: Array(repeating: "w", count: 4000).joined(separator: " "), rewritable: true)
        XCTAssertEqual(Chunker.chunks(TextDocument(source: .pasted, sourceName: "x", blocks: [huge])), [[0]])
    }

    func testPostProcessorRemovesDashes() {
        XCTAssertEqual(PostProcessor.clean("Это важно — очень важно."), "Это важно, очень важно.")
        XCTAssertEqual(PostProcessor.clean("Слова – тоже."), "Слова, тоже.")
        XCTAssertEqual(PostProcessor.clean("⟦P1⟧ — Привет, — сказал он."), "⟦P1⟧ — Привет, сказал он.")
        XCTAssertEqual(PostProcessor.clean("Годы ⟦P2⟧ были  трудными ."), "Годы ⟦P2⟧ были трудными.")
        XCTAssertEqual(PostProcessor.clean("красно—белый"), "красно-белый")
    }

    func testEstimateCountsBothPasses() {
        let document = PlainTextFormat.pasted("Первый абзац с текстом.\n\nВторой абзац с текстом.")
        XCTAssertNotNil(document)
        guard let document else { return }
        let price = ModelPrice(prompt: 0.000001, completion: 0.000002)
        var options = RewriteOptions(primaryModel: "a", secondModel: nil, level: .medium, style: .neutral, temperature: 1,
                                     systemPrompt: DefaultPrompt.system, stoplistRU: DefaultStoplists.russian,
                                     stoplistEN: DefaultStoplists.english, prices: ["a": price, "b": price])
        let single = CostEstimator.estimate(document, options: options)
        options.secondModel = "b"
        let double = CostEstimator.estimate(document, options: options)
        XCTAssertEqual(single.parts, 1)
        XCTAssertGreaterThan(double.cost, single.cost * 1.7)
        XCTAssertTrue(double.pricesKnown)
        options.selfCheck = true
        let checked = CostEstimator.estimate(document, options: options)
        XCTAssertGreaterThan(checked.cost, double.cost * 1.3, "self-check is counted as an upper bound")
    }

    @MainActor
    func testSettingsMigrateUneditedPromptAndStoplists() throws {
        let suite = "BlankSettingsMigration-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Values saved by an older version that the user never edited → the new defaults.
        defaults.set(DefaultPrompt.previous[0], forKey: "systemPrompt")
        defaults.set(DefaultStoplists.previousRussian[0], forKey: "stoplistRU")
        var settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.systemPrompt, DefaultPrompt.system)
        XCTAssertEqual(settings.stoplistRU, DefaultStoplists.russian)
        XCTAssertEqual(settings.stoplistEN, DefaultStoplists.english)
        XCTAssertTrue(settings.selfCheck)
        // Edited values are kept; values equal to the default are not stored.
        settings.systemPrompt = "My own prompt {stoplist}"
        settings.stoplistEN = ["delve"]
        settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.systemPrompt, "My own prompt {stoplist}")
        XCTAssertEqual(settings.stoplistEN, ["delve"])
        settings.systemPrompt = DefaultPrompt.system
        XCTAssertNil(defaults.string(forKey: "systemPrompt"))
    }

    func testDefaultStoplistsAndPrompt() {
        XCTAssertGreaterThanOrEqual(DefaultStoplists.russian.count, 140)
        XCTAssertGreaterThanOrEqual(DefaultStoplists.english.count, 140)
        XCTAssertEqual(Set(DefaultStoplists.russian).count, DefaultStoplists.russian.count, "duplicates in the Russian list")
        XCTAssertEqual(Set(DefaultStoplists.english).count, DefaultStoplists.english.count, "duplicates in the English list")
        for placeholder in ["{stoplist}", "{level}", "{style}", "{tips}", "⟦P12⟧"] {
            XCTAssertTrue(DefaultPrompt.system.contains(placeholder), placeholder)
        }
        let options = RewriteOptions(primaryModel: "a", secondModel: nil, level: .strong, style: .business, temperature: 1,
                                     systemPrompt: DefaultPrompt.system, stoplistRU: ["таким образом"], stoplistEN: ["delve"], prices: [:])
        let ru = PromptBuilder.system(options: options, language: "ru", pass: .first)
        XCTAssertTrue(ru.contains("\"таким образом\""))
        XCTAssertTrue(ru.contains("Russian"))
        XCTAssertTrue(ru.contains("канцелярит"), "Russian tips")
        XCTAssertTrue(ru.contains("rebuild every paragraph"), "strong level")
        XCTAssertTrue(ru.contains("experienced professional"), "business style")
        for placeholder in ["{stoplist}", "{level}", "{style}", "{tips}"] { XCTAssertFalse(ru.contains(placeholder), placeholder) }
        let en = PromptBuilder.system(options: options, language: "en", pass: .fix(["Too many sentences start with the same word."]))
        XCTAssertTrue(en.contains("contractions"), "English tips")
        XCTAssertTrue(en.contains("automatic check"))
        XCTAssertTrue(en.contains("Too many sentences start"))
        XCTAssertFalse(PromptBuilder.system(options: options, language: "de", pass: .first).contains("9."), "no tips for other languages")
        XCTAssertEqual(PromptBuilder.language(of: "Это обычный русский текст для проверки языка."), "ru")
        XCTAssertEqual(PromptBuilder.language(of: "This is a plain English text to detect the language."), "en")
    }
}

final class OpenRouterPipelineTests: XCTestCase {
    private let options = RewriteOptions(primaryModel: "test/model-a", secondModel: nil, level: .medium, style: .neutral,
                                         temperature: 1.0, systemPrompt: DefaultPrompt.system, stoplistRU: DefaultStoplists.russian,
                                         stoplistEN: DefaultStoplists.english,
                                         prices: ["test/model-a": ModelPrice(prompt: 0.000001, completion: 0.000002)])

    private func blocks() -> [TextBlock] {
        [TextBlock(id: 1, role: .paragraph, text: "Первый абзац, 2024 год.", rewritable: true),
         TextBlock(id: 2, role: .paragraph, text: "Второй абзац «цитата».", rewritable: true)]
    }

    func testTestsNeverTouchTheRealKey() {
        XCTAssertEqual(KeychainStore.service, "local.blank.openrouter.tests")
    }

    func testModelsAndKey() async throws {
        MockOpenRouter.reset()
        let client = MockOpenRouter.client()
        let models = try await client.fetchModels()
        XCTAssertEqual(models.map(\.id), ["test/model-a", "test/model-b"])
        XCTAssertEqual(models.first?.promptPerMillion ?? 0, 1, accuracy: 0.0001)
        let valid = try await client.checkKey("good")
        XCTAssertTrue(valid)
        MockOpenRouter.reset { $0.keyValid = false }
        let invalid = try await client.checkKey("bad")
        XCTAssertFalse(invalid)
    }

    func testEngineRewritesAndRestores() async throws {
        MockOpenRouter.reset()
        let engine = RewriteEngine(client: MockOpenRouter.client())
        let outcome = try await engine.rewritePart(blocks: blocks(), before: "до", after: "после", options: options, key: "k")
        let texts = try XCTUnwrap(outcome.texts)
        XCTAssertEqual(texts[1], "ПЕРВЫЙ АБЗАЦ, 2024 ГОД.")
        XCTAssertEqual(texts[2], "ВТОРОЙ АБЗАЦ «цитата».", "protected quote must come back unchanged")
        XCTAssertEqual(outcome.cost, 0.001, accuracy: 1e-9)
        let call = try XCTUnwrap(MockOpenRouter.chatCalls.first)
        XCTAssertTrue(call.user?.contains("Context before") ?? false)
        XCTAssertFalse(call.user?.contains("2024") ?? true, "numbers must be hidden behind placeholders")
        XCTAssertTrue(call.system?.contains("Russian") ?? false)
    }

    func testPlaceholderLossIsRetriedThenSucceeds() async throws {
        MockOpenRouter.reset { $0.chatBehaviors = [.dropPlaceholder, .dropPlaceholder, .uppercase] }
        let outcome = try await RewriteEngine(client: MockOpenRouter.client())
            .rewritePart(blocks: blocks(), before: nil, after: nil, options: options, key: "k")
        XCTAssertNotNil(outcome.texts)
        XCTAssertEqual(MockOpenRouter.chatCalls.count, 3)
    }

    func testPartFailsAfterThreeAttemptsAndKeepsOriginal() async throws {
        MockOpenRouter.reset { $0.chatBehaviors = [.dropPlaceholder] }
        let outcome = try await RewriteEngine(client: MockOpenRouter.client())
            .rewritePart(blocks: blocks(), before: nil, after: nil, options: options, key: "k")
        XCTAssertNil(outcome.texts)
        XCTAssertEqual(MockOpenRouter.chatCalls.count, 3)
        XCTAssertNotNil(outcome.error)
    }

    func testDoublePassUsesSecondModel() async throws {
        MockOpenRouter.reset { $0.chatBehaviors = [.uppercase, .echo] }
        var double = options
        double.secondModel = "test/model-b"
        let outcome = try await RewriteEngine(client: MockOpenRouter.client())
            .rewritePart(blocks: blocks(), before: nil, after: nil, options: double, key: "k")
        XCTAssertEqual(MockOpenRouter.chatCalls.map(\.model), ["test/model-a", "test/model-b"])
        XCTAssertEqual(outcome.texts?[1], "ПЕРВЫЙ АБЗАЦ, 2024 ГОД.")
        XCTAssertTrue(MockOpenRouter.chatCalls.last?.system?.contains("humanizing") ?? false)
        XCTAssertEqual(outcome.cost, 0.002, accuracy: 1e-9)
    }

    func testSelfCheckFixesRemainingSigns() async throws {
        MockOpenRouter.reset { $0.chatBehaviors = [.echo, .uppercase] }
        var checked = options
        checked.selfCheck = true
        let blocks = [TextBlock(id: 1, role: .paragraph, text: "Таким образом, это уникальный проект.", rewritable: true)]
        let outcome = try await RewriteEngine(client: MockOpenRouter.client())
            .rewritePart(blocks: blocks, before: nil, after: nil, options: checked, key: "k")
        XCTAssertEqual(MockOpenRouter.chatCalls.count, 2)
        let fix = try XCTUnwrap(MockOpenRouter.chatCalls.last?.system)
        XCTAssertTrue(fix.contains("automatic check"))
        XCTAssertTrue(fix.contains("\"таким образом\"") && fix.contains("\"уникальный\""), fix)
        XCTAssertEqual(outcome.texts?[1], "ТАКИМ ОБРАЗОМ, ЭТО УНИКАЛЬНЫЙ ПРОЕКТ.", "an edit that is not worse is kept")
        XCTAssertEqual(outcome.cost, 0.002, accuracy: 1e-9)
    }

    func testSelfCheckKeepsResultWhenEditIsWorse() async throws {
        MockOpenRouter.reset { $0.chatBehaviors = [.echo, .append(" В целом, это эффективный подход.")] }
        var checked = options
        checked.selfCheck = true
        let blocks = [TextBlock(id: 1, role: .paragraph, text: "Таким образом, проект готов.", rewritable: true)]
        let outcome = try await RewriteEngine(client: MockOpenRouter.client())
            .rewritePart(blocks: blocks, before: nil, after: nil, options: checked, key: "k")
        XCTAssertEqual(MockOpenRouter.chatCalls.count, 2)
        XCTAssertEqual(outcome.texts?[1], "Таким образом, проект готов.")
    }

    func testSelfCheckSkippedWhenTextLooksFine() async throws {
        MockOpenRouter.reset { $0.chatBehaviors = [.echo] }
        var checked = options
        checked.selfCheck = true
        _ = try await RewriteEngine(client: MockOpenRouter.client())
            .rewritePart(blocks: blocks(), before: nil, after: nil, options: checked, key: "k")
        XCTAssertEqual(MockOpenRouter.chatCalls.count, 1)
    }

    func testTransientErrorsAreRetriedFatalAreNot() async throws {
        MockOpenRouter.reset { $0.chatBehaviors = [.http(503), .offline, .uppercase] }
        let outcome = try await RewriteEngine(client: MockOpenRouter.client())
            .rewritePart(blocks: blocks(), before: nil, after: nil, options: options, key: "k")
        XCTAssertNotNil(outcome.texts)
        XCTAssertEqual(MockOpenRouter.chatCalls.count, 3)

        MockOpenRouter.reset { $0.chatBehaviors = [.http(401)] }
        do {
            _ = try await RewriteEngine(client: MockOpenRouter.client())
                .rewritePart(blocks: blocks(), before: nil, after: nil, options: options, key: "k")
            XCTFail("401 must stop")
        } catch let error as OpenRouterError {
            XCTAssertEqual(error, .invalidKey)
        }
        XCTAssertEqual(MockOpenRouter.chatCalls.count, 1)
    }
}

/// The Text tab view model end to end: limit, persistence, pause and continue after a "restart".
@MainActor
final class RewriteJobTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        root = try TestSupport.makeTempDirectory("BlankRewriteJobs")
        AppPaths.setRootOverride(root)
        defaults = try XCTUnwrap(UserDefaults(suiteName: "BlankRewriteTests-\(UUID().uuidString)"))
    }

    override func tearDown() async throws {
        AppPaths.setRootOverride(nil)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeModel() async -> TextViewModel {
        let settings = SettingsStore(defaults: defaults)
        settings.rememberKey = false
        settings.selfCheck = false
        let openRouter = OpenRouterModel(settings: settings, client: MockOpenRouter.client(),
                                         spend: SpendTracker(url: root.appendingPathComponent("spend.json")),
                                         cacheURL: root.appendingPathComponent("models.json"))
        await openRouter.refreshModels()
        openRouter.setKey("sk-or-test")
        settings.toggleFavorite("test/model-a")
        settings.toggleFavorite("test/model-b")
        settings.primaryModel = "test/model-a"
        return TextViewModel(settings: settings, openRouter: openRouter)
    }

    private func waitUntil(_ timeout: TimeInterval = 30, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Many paragraphs → several parts.
    private func longText(paragraphs: Int = 12, words: Int = 300) -> String {
        (0..<paragraphs).map { i in "Абзац \(i + 1). " + Array(repeating: "текст", count: words).joined(separator: " ") + "." }
            .joined(separator: "\n\n")
    }

    func testFullRewriteSavesJobAndSpending() async throws {
        MockOpenRouter.reset()
        let model = await makeModel()
        model.pasteText = longText()
        model.usePastedText()
        model.requestRewrite()
        try await waitUntil { !model.isRunning && model.job?.status == .completed }
        let document = try XCTUnwrap(model.document)
        XCTAssertTrue(document.rewritableBlocks.allSatisfy { $0.rewritten?.hasPrefix("АБЗАЦ") ?? false })
        let job = try XCTUnwrap(model.job)
        XCTAssertGreaterThan(job.parts.count, 1)
        XCTAssertEqual(MockOpenRouter.chatCalls.count, job.parts.count)
        XCTAssertEqual(model.openRouter.spend.thisMonth, 0.001 * Double(job.parts.count), accuracy: 1e-9)
        let saved = try XCTUnwrap(AppPaths.readJSON(RewriteJob.self, from: job.folder.appendingPathComponent("job.json")))
        XCTAssertEqual(saved.status, .completed)
    }

    func testMonthlyLimitAsksForConfirmation() async throws {
        MockOpenRouter.reset()
        let model = await makeModel()
        model.settings.monthlyLimit = 0
        model.pasteText = longText(paragraphs: 2, words: 50)
        model.usePastedText()
        model.requestRewrite()
        XCTAssertNotNil(model.pendingConfirmation)
        XCTAssertFalse(model.isRunning)
        XCTAssertTrue(MockOpenRouter.chatCalls.isEmpty)
        model.confirmOverLimit()
        try await waitUntil { !model.isRunning && model.job?.status == .completed }
    }

    func testPauseAndContinueAfterRestart() async throws {
        MockOpenRouter.reset { $0.delay = 0.3 }
        let first = await makeModel()
        first.pasteText = longText()
        first.usePastedText()
        first.requestRewrite()
        try await waitUntil { (first.job?.doneParts ?? 0) >= 1 }
        first.pause()
        try await waitUntil { !first.isRunning }
        let paused = try XCTUnwrap(first.job)
        XCTAssertEqual(paused.status, .paused)
        XCTAssertLessThan(paused.doneParts, paused.parts.count)
        let doneBefore = paused.doneParts

        // "Restart": a fresh view model finds the job on disk.
        MockOpenRouter.reset()
        let second = await makeModel()
        second.restoreUnfinished()
        let restored = try XCTUnwrap(second.job)
        XCTAssertEqual(restored.id, paused.id)
        XCTAssertEqual(restored.doneParts, doneBefore)
        XCTAssertNotNil(second.rewriteNotice)
        second.resume()
        try await waitUntil { !second.isRunning && second.job?.status == .completed }
        XCTAssertEqual(MockOpenRouter.chatCalls.count, restored.parts.count - doneBefore, "finished parts must not be sent again")
        XCTAssertTrue(second.document?.rewritableBlocks.allSatisfy { $0.rewritten != nil } ?? false)
    }

    func testNetworkLossPausesWithMessage() async throws {
        MockOpenRouter.reset { $0.chatBehaviors = [.offline] }
        let model = await makeModel()
        model.pasteText = longText(paragraphs: 2, words: 30)
        model.usePastedText()
        model.requestRewrite()
        try await waitUntil { !model.isRunning }
        XCTAssertEqual(model.job?.status, .paused)
        XCTAssertNotNil(model.rewriteError)
        MockOpenRouter.reset()
        model.resume()
        try await waitUntil { !model.isRunning && model.job?.status == .completed }
    }

    func testDocxRewriteKeepsFormattingEndToEnd() async throws {
        MockOpenRouter.reset()
        let dir = try TestSupport.makeTempDirectory("BlankRewriteDocx")
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("rich.docx")
        try TextFormatTests.richDocx(at: source)
        let model = await makeModel()
        model.setDocument(try DocxText.load(source), original: source)
        model.requestRewrite()
        try await waitUntil { !model.isRunning && model.job?.status == .completed }
        let out = dir.appendingPathComponent("out.docx")
        try TextExporter.export(try XCTUnwrap(model.document), as: .docx, original: model.originalCopy, to: out)
        let xml = String(decoding: try XCTUnwrap(ZipPackage.readEntry(out, path: "word/document.xml")), as: UTF8.self)
        XCTAssertTrue(xml.contains("<w:rPr><w:b/></w:rPr><w:t xml:space=\"preserve\">ЖИРНОЕ СЛОВО</w:t>"))
        XCTAssertTrue(xml.contains(TextFormatTests.table))
        XCTAssertTrue(xml.contains("r:embed=\"rIdImg\""))
    }

    func testEpubRewriteEndToEnd() async throws {
        MockOpenRouter.reset()
        let dir = try TestSupport.makeTempDirectory("BlankRewriteEpub")
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("book.epub")
        try TextFormatTests.epub(at: source)
        let model = await makeModel()
        model.setDocument(try EpubText.load(source), original: source)
        model.requestRewrite()
        try await waitUntil { !model.isRunning && model.job?.status == .completed }
        let out = dir.appendingPathComponent("out.epub")
        try TextExporter.export(try XCTUnwrap(model.document), as: .epub, original: model.originalCopy, to: out)
        let items = try ZipPackage.read(out)
        XCTAssertEqual(items.first?.path, "mimetype")
        let chapter = String(decoding: try XCTUnwrap(items.first { $0.path.hasSuffix("chapter 1.xhtml") }).data, as: UTF8.self)
        XCTAssertTrue(chapter.contains("<em>ВАЖНЫЙ</em>"))
        XCTAssertTrue(chapter.contains("<td>Табличный текст</td>"), "table text must stay")
        XCTAssertTrue(chapter.contains("<pre>код не трогать</pre>"))
    }

    func testPDFRewriteExportsDocxAndRecordsHistory() async throws {
        MockOpenRouter.reset()
        let dir = try TestSupport.makeTempDirectory("BlankRewritePDF")
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("doc.pdf")
        try await FixtureFactory.makePDF(at: source)
        let model = await makeModel()
        let history = HistoryStore(folder: root.appendingPathComponent("History"))
        model.onCompleted = { history.add($0) }
        model.setDocument(try PDFText.load(source), original: nil)
        XCTAssertEqual(model.exportFormat, .docx, "PDF exports to DOCX by default")
        model.requestRewrite()
        try await waitUntil { !model.isRunning && model.job?.status == .completed }
        XCTAssertEqual(history.entries.count, 1)
        XCTAssertEqual(history.entries.first?.sourceName, "doc.pdf")
        let out = dir.appendingPathComponent("out.docx")
        try TextExporter.export(try XCTUnwrap(model.document), as: .docx, original: nil, to: out)
        let reloaded = try DocxText.load(out)
        XCTAssertTrue(reloaded.blocks.contains { $0.plainText.contains("HELLO PDF WORLD") })
    }

    func testEnglishTextUsesEnglishStoplist() async throws {
        MockOpenRouter.reset()
        let model = await makeModel()
        model.pasteText = "We delve into the topic today. It is a plain English paragraph for the test."
        model.usePastedText()
        model.requestRewrite()
        try await waitUntil { !model.isRunning && model.job?.status == .completed }
        let system = try XCTUnwrap(MockOpenRouter.chatCalls.first?.system)
        XCTAssertTrue(system.contains("\"delve\""))
        XCTAssertFalse(system.contains("\"таким образом\""))
        XCTAssertTrue(system.contains("English"))
    }
}
