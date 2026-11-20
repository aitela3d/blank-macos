import XCTest
@testable import Blank

/// The real queue of the app (MediaViewModel): 200 files, ≤4 at a time, cancel.
@MainActor
final class BatchTests: XCTestCase {
    private var dir: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        dir = try TestSupport.makeTempDirectory("BlankBatchTests")
        defaults = try XCTUnwrap(UserDefaults(suiteName: "BlankBatchTests-\(UUID().uuidString)"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeModel() async throws -> MediaViewModel {
        let settings = SettingsStore(defaults: defaults)
        settings.originalHandling = .delete
        settings.renameFiles = true
        let tools = ToolsModel()
        await tools.runCheck()
        XCTAssertTrue(tools.isReady)
        return MediaViewModel(tools: tools, settings: settings)
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func makeFiles(_ count: Int) throws {
        for i in 0..<count {
            let url = dir.appendingPathComponent("Снимок \(String(format: "%03d", i)).jpg")
            try FixtureFactory.makeJPEG(at: url, width: 48, height: 32)
        }
    }

    func testBatchOf200Files() async throws {
        try makeFiles(200)
        let model = try await makeModel()
        model.add(urls: [dir])
        try await waitUntil(timeout: 120) { model.items.count == 200 && model.items.allSatisfy { !$0.isLoading } }
        XCTAssertEqual(model.items.count, 200)
        model.selection = []
        let started = Date()
        model.clean(.boom)
        XCTAssertTrue(model.isProcessing)
        var maxWorking = 0
        while model.isProcessing {
            maxWorking = max(maxWorking, model.items.filter { if case .working = $0.job { true } else { false } }.count)
            try await Task.sleep(nanoseconds: 20_000_000)
            if Date().timeIntervalSince(started) > 600 { return XCTFail("batch too slow") }
        }
        XCTAssertLessThanOrEqual(maxWorking, MediaViewModel.maxParallel, "more than 4 files at once")
        XCTAssertEqual(model.summary?.done, 200, "\(String(describing: model.summary))")
        XCTAssertEqual(model.progressDone, 200)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names.count, 200, "files lost or duplicated")
        XCTAssertEqual(Set(names).count, 200)
        XCTAssertTrue(names.allSatisfy { $0.range(of: #"^[a-z0-9]{8}\.jpg$"#, options: .regularExpression) != nil })
        for item in model.items {
            XCTAssertEqual(item.metadata?.informativeCount, 0, item.name)
        }
        print("200 files in \(Int(Date().timeIntervalSince(started))) s")
    }

    func testCancelStopsAndLeavesUnprocessedFilesUntouched() async throws {
        try makeFiles(60)
        let model = try await makeModel()
        model.add(urls: [dir])
        try await waitUntil(timeout: 60) { model.items.count == 60 && model.items.allSatisfy { !$0.isLoading } }
        model.selection = [] // all files
        model.clean(.boom)
        try await waitUntil(timeout: 60) { model.progressDone >= 5 }
        model.cancel()
        try await waitUntil(timeout: 60) { !model.isProcessing }
        let summary = try XCTUnwrap(model.summary)
        XCTAssertGreaterThan(summary.cancelled, 0, "\(summary)")
        XCTAssertEqual(summary.done + summary.cancelled + summary.failed, 60, "\(summary)")
        XCTAssertEqual(summary.failed, 0)
        // No temp files, nothing lost: processed files renamed, the rest still have their names.
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names.count, 60)
        let untouched = names.filter { $0.hasPrefix("Снимок ") }.count
        XCTAssertEqual(untouched, summary.cancelled)
    }

    func testRemovingFromListNeverTouchesFiles() async throws {
        try makeFiles(3)
        let model = try await makeModel()
        model.add(urls: [dir])
        try await waitUntil(timeout: 30) { model.items.count == 3 }
        model.clearList()
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 3)
    }
}
