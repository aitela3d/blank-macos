import AppKit
import Foundation
import Observation

/// Basic file-system facts shown in the panel header.
struct FileInfo: Sendable, Equatable {
    var size: Int64
    var created: Date?
    var modified: Date?

    static func read(_ url: URL) -> FileInfo {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
        return FileInfo(size: Int64(values?.fileSize ?? 0), created: values?.creationDate, modified: values?.contentModificationDate)
    }
}

/// One file in the Media list.
@MainActor
@Observable
final class MediaItem: Identifiable {
    enum LoadState {
        case loading
        case loaded(FileMetadata)
        case failed(String)
    }

    /// State of the last/current operation on this file.
    enum JobState: Equatable {
        case idle
        case queued
        case working(MediaCleaner.Stage)
        case done(notes: [String])
        case skipped(String)
        case failed(message: String, details: String)
        case cancelled
    }

    let id = UUID()
    private(set) var url: URL
    let format: MediaFormat
    var loadState: LoadState = .loading
    var info: FileInfo
    var job: JobState = .idle
    /// 0…1 while a long step (video masking) reports progress.
    var progress: Double?

    init(url: URL, format: MediaFormat) {
        self.url = url
        self.format = format
        info = FileInfo.read(url)
    }

    var name: String { url.lastPathComponent }
    var folder: String { url.deletingLastPathComponent().path }

    var metadata: FileMetadata? {
        if case let .loaded(metadata) = loadState { return metadata }
        return nil
    }

    var isLoading: Bool {
        if case .loading = loadState { return true }
        return false
    }

    /// Called after a file was processed and possibly renamed.
    func relocate(to newURL: URL) {
        url = newURL
        info = FileInfo.read(newURL)
    }
}

@MainActor
@Observable
final class MediaViewModel {
    var items: [MediaItem] = []
    var selection: Set<MediaItem.ID> = []
    var isScanning = false
    /// Short informational message (skipped files, limits…).
    var notice: String?

    // Processing
    var isProcessing = false
    var progressDone = 0
    var progressTotal = 0
    var summary: RunSummary?
    @ObservationIgnored private var runTask: Task<Void, Never>?

    /// Totals of the last run.
    struct RunSummary: Equatable {
        var done = 0
        var failed = 0
        var skipped = 0
        var cancelled = 0
    }

    /// Parallel files at most (keeps the Mac responsive).
    static let maxParallel = 4

    @ObservationIgnored private let toolsModel: ToolsModel
    @ObservationIgnored let settings: SettingsStore

    init(tools: ToolsModel, settings: SettingsStore) {
        toolsModel = tools
        self.settings = settings
    }

    var reader: MetadataReader? {
        toolsModel.tools.map { MetadataReader(tools: $0) }
    }

    /// The single selected item (panel shows it); nil for none or multiple.
    var focusedItem: MediaItem? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return items.first { $0.id == id }
    }

    var selectedItems: [MediaItem] {
        items.filter { selection.contains($0.id) }
    }

    /// Actions apply to the selection, or to every file when nothing is selected.
    var targetItems: [MediaItem] {
        selection.isEmpty ? items : selectedItems
    }

    // MARK: - Adding

    func add(urls: [URL]) {
        guard !urls.isEmpty else { return }
        isScanning = true
        notice = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { FileScanner.scan(urls) }.value
            let existing = Set(items.map { $0.url.standardizedFileURL.path })
            var added: [MediaItem] = []
            for url in result.files where !existing.contains(url.path) {
                guard let format = MediaFormat(url: url) else { continue }
                added.append(MediaItem(url: url, format: format))
            }
            items.append(contentsOf: added)
            isScanning = false
            var messages: [String] = []
            if result.unsupportedCount > 0 { messages.append(L("media.notice.unsupported", result.unsupportedCount)) }
            if result.hitLimit { messages.append(L("media.notice.limit", FileScanner.maxFiles)) }
            if result.files.isEmpty && result.unsupportedCount == 0 { messages.append(L("media.notice.nothing")) }
            notice = messages.isEmpty ? nil : messages.joined(separator: " ")
            if selection.isEmpty, let first = added.first { selection = [first.id] }
            await loadMetadata(for: added)
        }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = L("common.add")
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in self?.add(urls: urls) }
        }
    }

    // MARK: - Metadata

    func loadMetadata(for targets: [MediaItem]) async {
        guard !targets.isEmpty else { return }
        for item in targets { item.loadState = .loading }
        guard let reader else {
            for item in targets { item.loadState = .failed(L("tools.failed.title")) }
            return
        }
        let urls = targets.map(\.url)
        let results = await reader.read(urls)
        for item in targets {
            switch results[item.url] {
            case let .success(metadata)?:
                item.loadState = .loaded(metadata)
            case let .failure(error)?:
                item.loadState = .failed(error.localizedDescription)
            case nil:
                item.loadState = .failed(L("media.error.read"))
            }
            item.info = FileInfo.read(item.url)
        }
    }

    func reload(_ targets: [MediaItem]) {
        Task { await loadMetadata(for: targets) }
    }

    // MARK: - Processing

    var canProcess: Bool {
        !isProcessing && toolsModel.tools != nil && !toolsModel.hasFailed && !targetItems.isEmpty
    }

    /// Boom and presets.
    func clean(_ preset: CleanPreset) {
        let options = CleanOptions(preset: preset, handling: settings.originalHandling, rename: settings.renameFiles, mask: nil)
        run(targetItems, options: options)
    }

    // MARK: - Masking

    /// Parameters per file; shown in the preview and used when masking is applied.
    var maskParams: [MediaItem.ID: MaskParams] = [:]

    func params(for item: MediaItem, level: MaskLevel) -> MaskParams {
        if let existing = maskParams[item.id], existing.level == level { return existing }
        let fresh = MaskParams.random(level: level)
        maskParams[item.id] = fresh
        return fresh
    }

    func regenerateParams(for item: MediaItem, level: MaskLevel) {
        maskParams[item.id] = MaskParams.random(level: level)
    }

    /// Masks photos (and videos when enabled), then runs Boom on the result.
    func mask() {
        guard let tools = toolsModel.tools, !isProcessing else { return }
        let level = settings.maskLevel
        let includeVideo = settings.maskIncludeVideo
        var eligible: [MediaItem] = []
        for item in targetItems {
            if item.format.isMaskablePhoto || (includeVideo && item.format.kind == .video) {
                eligible.append(item)
            } else if item.format.kind == .raw {
                item.job = .skipped(L("mask.skip.raw"))
            } else if item.format.kind == .video {
                item.job = .skipped(L("mask.skip.video"))
            } else {
                item.job = .skipped(L("mask.skip.format"))
            }
        }
        var paramsByID: [MediaItem.ID: MaskParams] = [:]
        for item in eligible { paramsByID[item.id] = params(for: item, level: level) }
        let options = CleanOptions(preset: .boom, handling: settings.originalHandling, rename: settings.renameFiles,
                                   mask: MaskRequest(level: level, includeVideo: includeVideo))
        let model = self
        run(eligible, options: options, transformFor: { item in
            guard let params = paramsByID[item.id] else { return nil }
            let id = item.id
            let onProgress: @Sendable (Double) -> Void = { value in
                Task { @MainActor in model.items.first { $0.id == id }?.progress = value }
            }
            return MaskTransform.make(params: params, tools: tools, onProgress: onProgress)
        }, cleanMetadata: true)
        for item in eligible { maskParams[item.id] = nil }
    }

    /// Manual edit of one field (delete or change), through the safe pipeline.
    func edit(_ item: MediaItem, field: MetadataField, action: FieldEditor.Action) {
        guard let tools = toolsModel.tools, !isProcessing else { return }
        let options = CleanOptions(preset: .boom, handling: settings.originalHandling, rename: false, mask: nil)
        run([item], options: options, transform: FieldEditor.transform(field: field, action: action, tools: tools), cleanMetadata: false)
    }

    /// Batch edit of the target files. Formats that cannot take these fields are skipped.
    func applyBatch(_ edit: BatchEdit) {
        guard let tools = toolsModel.tools, !isProcessing else { return }
        let targets = targetItems
        let supported = targets.filter { edit.exiftoolArgs(for: $0.format) != nil }
        for item in targets where edit.exiftoolArgs(for: item.format) == nil {
            item.job = .skipped(L("edit.error.format"))
        }
        let options = CleanOptions(preset: .boom, handling: settings.originalHandling, rename: false, mask: nil)
        run(supported, options: options, transform: edit.transform(tools: tools), cleanMetadata: false)
    }

    /// Runs the safe pipeline over `targets`, at most `maxParallel` at a time.
    func run(_ targets: [MediaItem], options: CleanOptions, transform: MediaCleaner.Transform? = nil, cleanMetadata: Bool = true) {
        run(targets, options: options, transformFor: { _ in transform }, cleanMetadata: cleanMetadata)
    }

    /// Same, with a transform chosen per file (masking uses each file's own parameters).
    func run(_ targets: [MediaItem], options: CleanOptions, transformFor: @escaping (MediaItem) -> MediaCleaner.Transform?,
             cleanMetadata: Bool) {
        guard !isProcessing, let tools = toolsModel.tools else { return }
        let ready = targets.filter { !$0.isLoading }
        guard !ready.isEmpty else { return }
        isProcessing = true
        progressDone = 0
        progressTotal = ready.count
        summary = nil
        for item in ready { item.job = .queued }
        let cleaner = MediaCleaner(tools: tools)
        runTask = Task { [weak self] in
            await self?.runJobs(ready, cleaner: cleaner, options: options, transformFor: transformFor, cleanMetadata: cleanMetadata)
        }
    }

    func cancel() {
        runTask?.cancel()
    }

    private func runJobs(_ targets: [MediaItem], cleaner: MediaCleaner, options: CleanOptions,
                         transformFor: (MediaItem) -> MediaCleaner.Transform?, cleanMetadata: Bool) async {
        var summary = RunSummary()
        await withTaskGroup(of: (MediaItem.ID, FileJobResult).self) { group in
            var pending = targets[...]
            var started = 0
            while started < Self.maxParallel, let item = pending.popFirst() {
                addJob(item, to: &group, cleaner: cleaner, options: options, transform: transformFor(item), cleanMetadata: cleanMetadata)
                started += 1
            }
            for await (id, result) in group {
                apply(result, to: id, summary: &summary)
                progressDone += 1
                if !Task.isCancelled, let item = pending.popFirst() {
                    addJob(item, to: &group, cleaner: cleaner, options: options, transform: transformFor(item), cleanMetadata: cleanMetadata)
                }
            }
        }
        for item in targets where item.job == .queued {
            item.job = .cancelled
            summary.cancelled += 1
        }
        self.summary = summary
        isProcessing = false
        runTask = nil
    }

    private func addJob(_ item: MediaItem, to group: inout TaskGroup<(MediaItem.ID, FileJobResult)>, cleaner: MediaCleaner,
                        options: CleanOptions, transform: MediaCleaner.Transform?, cleanMetadata: Bool) {
        let id = item.id, url = item.url, format = item.format, before = item.metadata
        item.job = .working(.preparing)
        item.progress = nil
        let onStage: @Sendable (MediaCleaner.Stage) -> Void = { stage in
            Task { @MainActor in self.setStage(stage, for: id) }
        }
        group.addTask {
            let result = await cleaner.process(url: url, format: format, options: options, before: before,
                                               transform: transform, cleanMetadata: cleanMetadata, stage: onStage)
            return (id, result)
        }
    }

    private func setStage(_ stage: MediaCleaner.Stage, for id: MediaItem.ID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if case .working = item.job { item.job = .working(stage) }
    }

    private func apply(_ result: FileJobResult, to id: MediaItem.ID, summary: inout RunSummary) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        switch result.status {
        case .done:
            if let final = result.finalURL { item.relocate(to: final) }
            if let remaining = result.remaining {
                item.loadState = .loaded(remaining)
            } else {
                reload([item])
            }
            item.job = .done(notes: result.notes)
            summary.done += 1
        case .skipped:
            item.job = .skipped(result.message ?? "")
            summary.skipped += 1
        case .failed:
            if result.message == L("clean.error.cancelled") {
                item.job = .cancelled
                summary.cancelled += 1
            } else {
                item.job = .failed(message: result.message ?? L("clean.error.generic"), details: result.details ?? "")
                summary.failed += 1
            }
        }
    }

    // MARK: - Removing from the list (files on disk are never touched here)

    func removeFromList(_ ids: Set<MediaItem.ID>) {
        guard !isProcessing else { return }
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
    }

    func clearList() {
        guard !isProcessing else { return }
        items.removeAll()
        selection.removeAll()
        notice = nil
    }

    func revealInFinder(_ item: MediaItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func openInMaps(_ gps: GPSCoordinate) {
        guard let url = gps.mapsURL else { return }
        NSWorkspace.shared.open(url)
    }
}
