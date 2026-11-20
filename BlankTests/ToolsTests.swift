import XCTest
@testable import Blank

/// The bundled tools must work from inside the built Blank.app (tests are hosted in it).
final class ToolsTests: XCTestCase {
    func testToolsLiveInsideTheAppBundle() throws {
        let paths = try XCTUnwrap(ToolPaths.bundled())
        XCTAssertTrue(paths.root.path.contains("Blank.app/Contents/Resources/Tools"), paths.root.path)
        for url in [paths.perl, paths.exiftoolScript, paths.ffmpeg, paths.ffprobe] {
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: url.path), "\(url.path) not executable")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.licenses.appendingPathComponent("README.txt").path))
    }

    func testSelfCheckReportsAllVersions() async throws {
        let report = await SelfCheck.run(tools: Tools.bundled())
        XCTAssertTrue(report.allOK, report.failureDetails)
        XCTAssertEqual(report.version(of: .perl), "5.44.0")
        XCTAssertEqual(report.version(of: .exiftool), "13.64")
        XCTAssertEqual(report.version(of: .ffmpeg), "9.0.2")
        XCTAssertEqual(report.version(of: .ffprobe), "9.0.2")
    }

    func testBundledPerlIsNotTheSystemPerl() async throws {
        let tools = try XCTUnwrap(Tools.bundled())
        let result = try await tools.perl(["-e", "print $^X, qq{\\n}, join(qq{\\n}, @INC)"])
        XCTAssertTrue(result.succeeded)
        let lines = result.stdoutString.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.first?.contains("Blank.app/Contents/Resources/Tools/perl/bin/perl") ?? false, result.stdoutString)
        for inc in lines.dropFirst() {
            XCTAssertTrue(inc.contains("Blank.app/Contents/Resources/Tools/perl"), "@INC escapes the bundle: \(inc)")
        }
    }

    func testMissingToolsGiveReadableFailure() async {
        let fake = Tools(paths: ToolPaths(root: URL(fileURLWithPath: "/nonexistent/Tools")))
        let report = await SelfCheck.run(tools: fake)
        XCTAssertFalse(report.allOK)
        XCTAssertEqual(report.checks.count, 4)
        XCTAssertFalse(report.failureDetails.isEmpty)
    }

    func testProcessTimeoutAndCancel() async throws {
        let tools = try XCTUnwrap(Tools.bundled())
        do {
            _ = try await tools.perl(["-e", "sleep 30"], timeout: 1)
            XCTFail("expected timeout")
        } catch ProcessError.timedOut {
            // expected
        }
        let task = Task { try await tools.perl(["-e", "sleep 30"], timeout: 60) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch ProcessError.cancelled {
            // expected
        }
    }

    func testLargeOutputDoesNotDeadlock() async throws {
        let tools = try XCTUnwrap(Tools.bundled())
        // 5 MB on stdout and 1 MB on stderr at the same time.
        let result = try await tools.perl(["-e", "print STDOUT q{x} x 5_000_000; print STDERR q{y} x 1_000_000;"], timeout: 30)
        XCTAssertEqual(result.stdout.count, 5_000_000)
        XCTAssertEqual(result.stderr.count, 1_000_000)
    }

    func testFFVersionParsing() {
        XCTAssertEqual(SelfCheck.parseFFVersion("ffmpeg version 9.0.2-https://www.martin-riedl.de Copyright", prefix: "ffmpeg version "), "9.0.2")
        XCTAssertNil(SelfCheck.parseFFVersion("garbage", prefix: "ffmpeg version "))
    }
}
