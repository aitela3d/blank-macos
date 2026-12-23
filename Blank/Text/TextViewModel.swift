import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class TextViewModel {
    /// The loaded document (rewritten text is stored inside its blocks).
    var document: TextDocument?
    /// Private copy of an imported DOCX/EPUB, needed to export with the original structure.
    var originalCopy: URL?
    var pasteText = ""
    var isLoading = false
    var error: CleanError?
    var exportFormat: TextExportFormat = .txt
    var exportMessage: Phrase?

    enum ViewMode: String, CaseIterable, Identifiable {
        case original, result, compare
        var id: String { rawValue }
    }

    // Rewrite state
    var job: RewriteJob?
    var isRunning = false
    var rewriteError: Phrase?
    var rewriteNotice: [Phrase]?
    var estimate: RewriteEstimate?
    /// Set when the monthly limit would be exceeded; the UI asks for confirmation.
    var pendingConfirmation: RewriteEstimate?
    var viewMode: ViewMode = .original
    var highlightSigns = false
    var signsOriginal: AISignsReport?
    var signsResult: AISignsReport?
    @ObservationIgnored private var signsTask: Task<Void, Never>?

    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored let openRouter: OpenRouterModel
    @ObservationIgnored private var runTask: Task<Void, Never>?
    /// Called when a job completes (history).
    @ObservationIgnored var onCompleted: ((RewriteJob) -> Void)?

    init(settings: SettingsStore, openRouter: OpenRouterModel) {
        self.settings = settings
        self.openRouter = openRouter
    }

    // MARK: - Input

    func load(url: URL) {
        guard !isRunning else {
            error = CleanError(Phrase("text.error.running"))
            return
        }
        guard TextSourceFormat(url: url) != nil else {
            error = CleanError(Phrase("text.error.format"))
            return
        }
        isLoading = true
        error = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<(TextDocument, URL?), Error> in
                do {
                    let document = try TextExporter.load(url)
                    var copy: URL?
                    if document.source == .docx || document.source == .epub {
                        let folder = AppPaths.ensure(AppPaths.jobs.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true))
                        let target = folder.appendingPathComponent("source.\(url.pathExtension.lowercased())")
                        try FileManager.default.copyItem(at: url, to: target)
                        copy = target
                    }
                    return .success((document, copy))
                } catch {
                    return .failure(error)
                }
            }.value
            isLoading = false
            switch result {
            case let .success((document, copy)):
                setDocument(document, original: copy)
            case let .failure(failure):
                error = CleanError((failure as? TextImportError)?.phrase ?? Phrase("text.error.import"), details: failure.localizedDescription)
            }
        }
    }

    func usePastedText() {
        guard let document = PlainTextFormat.pasted(pasteText) else {
            error = CleanError(Phrase("text.error.empty"))
            return
        }
        setDocument(document, original: nil)
    }

    func pasteFromClipboard() {
        if let string = NSPasteboard.general.string(forType: .string) {
            pasteText = string
        }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["txt", "md", "markdown", "docx", "pdf", "epub"].compactMap { UTType(filenameExtension: $0) }
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.load(url: url) }
        }
    }

    func setDocument(_ document: TextDocument, original: URL?) {
        guard !isRunning else { return }
        if let job, job.status != .completed { JobStore.remove(job.id) }
        job = nil
        self.document = document
        originalCopy = original
        exportFormat = TextExportFormat.defaultFor(document.source)
        error = nil
        exportMessage = nil
        rewriteError = nil
        rewriteNotice = nil
        viewMode = .original
        refreshEstimate()
        refreshSigns()
    }

    /// Recomputes the AI-signs counters in the background.
    func refreshSigns() {
        signsTask?.cancel()
        guard let document else {
            signsOriginal = nil
            signsResult = nil
            return
        }
        let stoplist = settings.stoplistRU + settings.stoplistEN
        signsTask = Task { [weak self] in
            let reports = await Task.detached(priority: .utility) { () -> (AISignsReport, AISignsReport?) in
                let original = AISigns.analyze(document.rewritableBlocks.map(\.plainText).joined(separator: "\n"), stoplist: stoplist)
                let hasResult = document.blocks.contains { $0.rewritten != nil }
                let result = hasResult
                    ? AISigns.analyze(document.rewritableBlocks.map { $0.plainRewritten ?? $0.plainText }.joined(separator: "\n"), stoplist: stoplist)
                    : nil
                return (original, result)
            }.value
            guard !Task.isCancelled else { return }
            self?.signsOriginal = reports.0
            self?.signsResult = reports.1
        }
    }

    func reset() {
        guard !isRunning else { return }
        if let job, job.status != .completed { JobStore.remove(job.id) }
        job = nil
        document = nil
        originalCopy = nil
        error = nil
        exportMessage = nil
        rewriteError = nil
        rewriteNotice = nil
        estimate = nil
        viewMode = .original
    }

    // MARK: - Rewrite

    var hasResult: Bool { document?.blocks.contains { $0.rewritten != nil } ?? false }

    func refreshEstimate() {
        guard let document, let options = openRouter.options() else {
            estimate = nil
            return
        }
        estimate = CostEstimator.estimate(document, options: options)
    }

    /// Unfinished job from a previous session (lost connection, quit, crash).
    func restoreUnfinished() {
        guard document == nil, var saved = JobStore.latestUnfinished() else { return }
        saved.status = .paused
        job = saved
        document = saved.document
        originalCopy = saved.originalURL
        refreshSigns()
        exportFormat = TextExportFormat.defaultFor(saved.document.source)
        viewMode = .result
        rewriteNotice = [Phrase("rewrite.restored", saved.doneParts, saved.parts.count)]
        try? JobStore.save(saved)
    }

    /// Start: checks key, model and the monthly limit.
    func requestRewrite() {
        guard let document, !isRunning else { return }
        guard openRouter.hasKey else {
            rewriteError = Phrase("or.error.nokey")
            return
        }
        guard let options = openRouter.options() else {
            rewriteError = Phrase("rewrite.error.nomodel")
            return
        }
        let estimate = CostEstimator.estimate(document, options: options)
        self.estimate = estimate
        if openRouter.spend.thisMonth + estimate.cost > settings.monthlyLimit {
            pendingConfirmation = estimate
            return
        }
        begin(options: options)
    }

    func confirmOverLimit() {
        pendingConfirmation = nil
        guard let options = openRouter.options() else { return }
        begin(options: options)
    }

    private func begin(options: RewriteOptions) {
        guard var document else { return }
        for index in document.blocks.indices {
            document.blocks[index].rewritten = nil
            document.blocks[index].failed = false
        }
        let id = UUID()
        var originalName: String?
        if let source = originalCopy {
            let name = "source.\(source.pathExtension)"
            let target = JobStore.folder(id).appendingPathComponent(name)
            if (try? FileManager.default.copyItem(at: source, to: target)) != nil {
                originalName = name
                originalCopy = target
            }
        }
        let parts = Chunker.chunks(document).map { RewriteJob.Part(blockIDs: $0) }
        let newJob = RewriteJob(id: id, createdAt: Date(), document: document, originalFileName: originalName,
                                options: options, parts: parts, status: .running)
        if let old = job, old.status != .completed { JobStore.remove(old.id) }
        job = newJob
        self.document = document
        try? JobStore.save(newJob)
        rewriteError = nil
        rewriteNotice = nil
        viewMode = .result
        run()
    }

    func pause() {
        runTask?.cancel()
    }

    func resume() {
        guard var job, !isRunning, !job.isFinished else { return }
        if !openRouter.hasKey {
            rewriteError = Phrase("or.error.nokey")
            return
        }
        job.status = .running
        self.job = job
        try? JobStore.save(job)
        rewriteError = nil
        run()
    }

    /// Forget an unfinished job (the text stays as it is now).
    func discardJob() {
        runTask?.cancel()
        if let job { JobStore.remove(job.id) }
        job = nil
        rewriteNotice = nil
    }

    private func run() {
        isRunning = true
        let key = openRouter.apiKey
        let engine = RewriteEngine(client: openRouter.client)
        runTask = Task { [weak self] in
            await self?.runLoop(engine: engine, key: key)
        }
    }

    private func runLoop(engine: RewriteEngine, key: String) async {
        defer {
            isRunning = false
            runTask = nil
        }
        guard var job else { return }
        while let index = job.parts.firstIndex(where: { $0.status == .pending }) {
            if Task.isCancelled { break }
            let part = job.parts[index]
            let byID = Dictionary(uniqueKeysWithValues: job.document.blocks.map { ($0.id, $0) })
            let blocks = part.blockIDs.compactMap { byID[$0] }
            let before = index > 0 ? PromptBuilder.context(job.parts[index - 1].blockIDs.compactMap { byID[$0] }, fromEnd: true) : nil
            let after = index + 1 < job.parts.count ? PromptBuilder.context(job.parts[index + 1].blockIDs.compactMap { byID[$0] }, fromEnd: false) : nil
            do {
                let outcome = try await engine.rewritePart(blocks: blocks, before: before, after: after, options: job.options, key: key)
                job.parts[index].cost += outcome.cost
                job.spent += outcome.cost
                openRouter.spend.add(outcome.cost)
                guard self.job?.id == job.id else { return }
                if let texts = outcome.texts {
                    for blockIndex in job.document.blocks.indices {
                        if let text = texts[job.document.blocks[blockIndex].id] {
                            job.document.blocks[blockIndex].rewritten = text
                            job.document.blocks[blockIndex].failed = false
                        }
                    }
                    job.parts[index].status = .done
                    if !outcome.notes.isEmpty { rewriteNotice = outcome.notes }
                } else {
                    for blockIndex in job.document.blocks.indices where part.blockIDs.contains(job.document.blocks[blockIndex].id) {
                        job.document.blocks[blockIndex].failed = true
                    }
                    job.parts[index].status = .failed
                    job.parts[index].lastError = outcome.error
                }
                try? JobStore.save(job)
                self.job = job
                document = job.document
                refreshSigns()
            } catch {
                var reason = error
                if let interrupted = error as? PartInterrupted {
                    // Paid requests count even when the part will be done again.
                    job.parts[index].cost += interrupted.cost
                    job.spent += interrupted.cost
                    openRouter.spend.add(interrupted.cost)
                    reason = interrupted.underlying
                }
                if !(reason is CancellationError), !Task.isCancelled { rewriteError = Phrase(reason) }
                break
            }
        }
        // Discarded or replaced while the last request was running: nothing to keep.
        guard self.job?.id == job.id else { return }
        job.status = job.isFinished ? .completed : .paused
        try? JobStore.save(job)
        self.job = job
        document = job.document
        if job.status == .completed {
            if job.failedParts > 0 { rewriteNotice = [Phrase("rewrite.done.partial", job.failedParts)] }
            onCompleted?(job)
        }
    }

    // MARK: - Export

    var availableExportFormats: [TextExportFormat] {
        document.map { TextExportFormat.available(for: $0.source) } ?? []
    }

    func export() {
        guard let document else { return }
        let format = exportFormat
        let panel = NSSavePanel()
        let base = (document.displayName as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(base.isEmpty ? "text" : base).\(format.fileExtension)"
        if let type = UTType(filenameExtension: format.fileExtension) { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        let original = originalCopy
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try TextExporter.export(document, as: format, original: original, to: url)
                    }.value
                    self?.exportMessage = Phrase("text.export.done", url.lastPathComponent)
                } catch {
                    self?.error = CleanError(Phrase("text.error.export"), details: error.localizedDescription)
                }
            }
        }
    }
}
