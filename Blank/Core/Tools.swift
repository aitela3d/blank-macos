import Foundation

/// Locations of the tools bundled in `Blank.app/Contents/Resources/Tools`.
struct ToolPaths: Sendable, Equatable {
    let root: URL

    var perl: URL { root.appendingPathComponent("perl/bin/perl") }
    var exiftoolScript: URL { root.appendingPathComponent("exiftool/exiftool") }
    var ffmpeg: URL { root.appendingPathComponent("ffmpeg/ffmpeg") }
    var ffprobe: URL { root.appendingPathComponent("ffmpeg/ffprobe") }
    var licenses: URL { root.appendingPathComponent("licenses", isDirectory: true) }

    /// Tools inside the running app bundle (also used by tests, which are hosted in Blank.app).
    static func bundled(_ bundle: Bundle = .main) -> ToolPaths? {
        guard let resources = bundle.resourceURL else { return nil }
        return ToolPaths(root: resources.appendingPathComponent("Tools", isDirectory: true))
    }
}

/// Thin wrappers that run the bundled tools. ExifTool always runs through the bundled Perl
/// and never loads a user configuration file.
struct Tools: Sendable {
    let paths: ToolPaths

    static func bundled() -> Tools? {
        ToolPaths.bundled().map { Tools(paths: $0) }
    }

    /// Runs exiftool with `arguments` (after the hermetic `-config ''`).
    func exiftool(_ arguments: [String], stdin: Data? = nil, timeout: TimeInterval = 300) async throws -> ProcessResult {
        var env = ProcessRunner.baseEnvironment()
        // Make sure no user Perl settings leak in.
        env["PERL5LIB"] = nil
        env["PERL5OPT"] = nil
        return try await ProcessRunner.run(
            paths.perl,
            arguments: [paths.exiftoolScript.path, "-config", ""] + arguments,
            environment: env,
            stdin: stdin,
            timeout: timeout
        )
    }

    func ffmpeg(_ arguments: [String], timeout: TimeInterval = 3600,
                onStdoutLine: (@Sendable (String) -> Void)? = nil) async throws -> ProcessResult {
        try await ProcessRunner.run(paths.ffmpeg, arguments: ["-hide_banner", "-nostdin"] + arguments, timeout: timeout,
                                    onStdoutLine: onStdoutLine)
    }

    func ffprobe(_ arguments: [String], timeout: TimeInterval = 120) async throws -> ProcessResult {
        try await ProcessRunner.run(paths.ffprobe, arguments: ["-hide_banner"] + arguments, timeout: timeout)
    }

    func perl(_ arguments: [String], timeout: TimeInterval = 60) async throws -> ProcessResult {
        var env = ProcessRunner.baseEnvironment()
        env["PERL5LIB"] = nil
        env["PERL5OPT"] = nil
        return try await ProcessRunner.run(paths.perl, arguments: arguments, environment: env, timeout: timeout)
    }
}
