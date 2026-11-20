import Foundation
import Observation

/// Result of checking one bundled tool.
struct ToolCheck: Sendable, Identifiable, Equatable {
    enum Tool: String, Sendable, CaseIterable {
        case perl = "Perl"
        case exiftool = "ExifTool"
        case ffmpeg = "FFmpeg"
        case ffprobe = "FFprobe"
    }

    let tool: Tool
    let version: String?
    let error: String?

    var id: String { tool.rawValue }
    var isOK: Bool { version != nil && error == nil }
}

struct SelfCheckReport: Sendable, Equatable {
    let checks: [ToolCheck]

    var allOK: Bool { !checks.isEmpty && checks.allSatisfy(\.isOK) }

    func version(of tool: ToolCheck.Tool) -> String? {
        checks.first { $0.tool == tool }?.version
    }

    /// Technical description of failures for the details disclosure.
    var failureDetails: String {
        checks.filter { !$0.isOK }
            .map { "\($0.tool.rawValue): \($0.error ?? "no version reported")" }
            .joined(separator: "\n")
    }
}

/// Launch self-check: every bundled tool must start and report its version.
enum SelfCheck {
    static func run(tools: Tools?) async -> SelfCheckReport {
        guard let tools else {
            return SelfCheckReport(checks: ToolCheck.Tool.allCases.map {
                ToolCheck(tool: $0, version: nil, error: "Tools folder not found in the app bundle")
            })
        }
        async let perl = check(.perl) {
            let result = try await tools.perl(["-e", "print substr($^V, 1)"], timeout: 30)
            return result.succeeded ? result.stdoutString : nil
        }
        async let exiftool = check(.exiftool) {
            let result = try await tools.exiftool(["-ver"], timeout: 30)
            return result.succeeded ? result.stdoutString : nil
        }
        async let ffmpeg = check(.ffmpeg) {
            let result = try await tools.ffmpeg(["-version"], timeout: 30)
            return result.succeeded ? parseFFVersion(result.stdoutString, prefix: "ffmpeg version ") : nil
        }
        async let ffprobe = check(.ffprobe) {
            let result = try await tools.ffprobe(["-version"], timeout: 30)
            return result.succeeded ? parseFFVersion(result.stdoutString, prefix: "ffprobe version ") : nil
        }
        return await SelfCheckReport(checks: [perl, exiftool, ffmpeg, ffprobe])
    }

    /// One check with a single retry: a busy Mac can make the very first launch slow.
    private static func check(_ tool: ToolCheck.Tool, _ body: @Sendable () async throws -> String?) async -> ToolCheck {
        let first = await attempt(tool, body)
        if first.isOK || Task.isCancelled { return first }
        try? await Task.sleep(nanoseconds: 500_000_000)
        return await attempt(tool, body)
    }

    private static func attempt(_ tool: ToolCheck.Tool, _ body: @Sendable () async throws -> String?) async -> ToolCheck {
        do {
            guard let raw = try await body() else {
                return ToolCheck(tool: tool, version: nil, error: "exited with an error")
            }
            let version = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !version.isEmpty else {
                return ToolCheck(tool: tool, version: nil, error: "empty version output")
            }
            return ToolCheck(tool: tool, version: version, error: nil)
        } catch {
            return ToolCheck(tool: tool, version: nil, error: error.localizedDescription)
        }
    }

    /// "ffmpeg version 9.0.2-https://www.martin-riedl.de Copyright…" → "9.0.2".
    static func parseFFVersion(_ output: String, prefix: String) -> String? {
        guard let line = output.split(separator: "\n").first, line.hasPrefix(prefix) else { return nil }
        let rest = line.dropFirst(prefix.count)
        let token = rest.split(separator: " ").first.map(String.init) ?? ""
        let version = token.split(separator: "-").first.map(String.init) ?? token
        return version.isEmpty ? nil : version
    }
}

/// Observable status of the bundled tools, checked once at launch.
@MainActor
@Observable
final class ToolsModel {
    enum State: Equatable {
        case checking
        case finished(SelfCheckReport)
    }

    private(set) var state: State = .checking
    let tools: Tools?

    init(tools: Tools? = Tools.bundled()) {
        self.tools = tools
    }

    var report: SelfCheckReport? {
        if case let .finished(report) = state { return report }
        return nil
    }

    /// True once all tools answered. While checking, actions stay enabled-but-waiting.
    var isReady: Bool { report?.allOK ?? false }
    var hasFailed: Bool { report.map { !$0.allOK } ?? false }

    func runCheck() async {
        state = .checking
        let tools = self.tools
        let report = await SelfCheck.run(tools: tools)
        state = .finished(report)
    }
}
