import Darwin
import Foundation

/// Output of a finished child process.
struct ProcessResult: Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data

    var succeeded: Bool { exitCode == 0 }
    var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    var stderrString: String { String(decoding: stderr, as: UTF8.self) }
}

enum ProcessError: Error, Sendable, LocalizedError {
    case launchFailed(executable: String, reason: String)
    case timedOut(executable: String, seconds: Int)
    case cancelled

    var errorDescription: String? {
        switch self {
        case let .launchFailed(executable, reason): "Cannot launch \(executable): \(reason)"
        case let .timedOut(executable, seconds): "\(executable) did not finish in \(seconds) s"
        case .cancelled: "Cancelled"
        }
    }
}

/// Runs a bundled executable directly (no shell), with a clean environment, timeout and
/// cooperative cancellation. Output pipes are drained on background threads so a chatty
/// child can never dead-lock on a full pipe.
enum ProcessRunner {
    /// Minimal, predictable environment for child processes (no user PERL5LIB, no Homebrew PATH).
    static func baseEnvironment() -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var env: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8",
            "LC_ALL": "en_US.UTF-8",
        ]
        if let home = inherited["HOME"] { env["HOME"] = home }
        if let tmp = inherited["TMPDIR"] { env["TMPDIR"] = tmp }
        return env
    }

    static func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        stdin: Data? = nil,
        timeout: TimeInterval = 600,
        onStdoutLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        try Task.checkCancellation()
        let job = ProcessJob(
            executable: executable,
            arguments: arguments,
            environment: environment ?? baseEnvironment(),
            currentDirectory: currentDirectory,
            stdin: stdin,
            timeout: timeout,
            onStdoutLine: onStdoutLine
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessResult, Error>) in
                job.start { result in continuation.resume(with: result) }
            }
        } onCancel: {
            job.cancel()
        }
    }
}

/// One child process. All mutable state is guarded by `lock`.
private final class ProcessJob: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private let executableName: String
    private let stdin: Data?
    private let timeout: TimeInterval
    private let onStdoutLine: (@Sendable (String) -> Void)?
    private var lineBuffer = Data()

    private var stdoutData = Data()
    private var stderrData = Data()
    private var didTimeOut = false
    private var didCancel = false
    private var started = false
    private var finished = false
    private var watchdog: DispatchWorkItem?

    init(executable: URL, arguments: [String], environment: [String: String], currentDirectory: URL?, stdin: Data?,
         timeout: TimeInterval, onStdoutLine: (@Sendable (String) -> Void)?) {
        executableName = executable.lastPathComponent
        self.stdin = stdin
        self.timeout = timeout
        self.onStdoutLine = onStdoutLine
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
    }

    func start(completion: @escaping @Sendable (Result<ProcessResult, Error>) -> Void) {
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let inPipe: Pipe? = stdin == nil ? nil : Pipe()
        if let inPipe {
            process.standardInput = inPipe
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        let group = DispatchGroup()
        group.enter() // termination
        process.terminationHandler = { _ in group.leave() }

        lock.lock()
        if didCancel {
            lock.unlock()
            group.leave()
            completion(.failure(ProcessError.cancelled))
            return
        }
        do {
            try process.run()
            started = true
            lock.unlock()
        } catch {
            lock.unlock()
            group.leave()
            completion(.failure(ProcessError.launchFailed(executable: executableName, reason: error.localizedDescription)))
            return
        }

        // Drain both pipes until EOF on background threads.
        group.enter()
        if let onStdoutLine {
            // Streaming mode (progress): deliver complete lines as they arrive.
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let handle = outPipe.fileHandleForReading
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    let lines: [String] = lock.withLock {
                        lineBuffer.append(chunk)
                        var out: [String] = []
                        while let newline = lineBuffer.firstIndex(of: 0x0A) {
                            out.append(String(decoding: lineBuffer[lineBuffer.startIndex..<newline], as: UTF8.self))
                            lineBuffer.removeSubrange(lineBuffer.startIndex...newline)
                        }
                        return out
                    }
                    lines.forEach(onStdoutLine)
                }
                group.leave()
            }
        } else {
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                lock.withLock { stdoutData = data }
                group.leave()
            }
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            lock.withLock { stderrData = data }
            group.leave()
        }
        if let inPipe, let stdin {
            DispatchQueue.global(qos: .userInitiated).async {
                let handle = inPipe.fileHandleForWriting
                // Ignore EPIPE if the child exits early.
                try? handle.write(contentsOf: stdin)
                try? handle.close()
            }
        }

        // Timeout watchdog. Cancelled as soon as the process ends, so finished jobs (and their
        // output) are not kept in memory until the timeout.
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let shouldKill = lock.withLock { () -> Bool in
                guard !finished else { return false }
                didTimeOut = true
                return true
            }
            if shouldKill { terminate() }
        }
        lock.withLock { self.watchdog = watchdog }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)

        group.notify(queue: .global()) { [self] in
            let (result, timedOut, cancelled) = lock.withLock { () -> (ProcessResult, Bool, Bool) in
                finished = true
                self.watchdog?.cancel()
                self.watchdog = nil
                return (
                    ProcessResult(exitCode: process.terminationStatus, stdout: stdoutData, stderr: stderrData),
                    didTimeOut,
                    didCancel
                )
            }
            if cancelled {
                completion(.failure(ProcessError.cancelled))
            } else if timedOut {
                completion(.failure(ProcessError.timedOut(executable: executableName, seconds: Int(timeout))))
            } else {
                completion(.success(result))
            }
        }
    }

    func cancel() {
        let running = lock.withLock { () -> Bool in
            didCancel = true
            return started && !finished
        }
        if running { terminate() }
    }

    /// SIGTERM, then SIGKILL after a short grace period. The process is signalled only while it is
    /// still ours and running: after it ends, its number may already belong to another program.
    private func terminate() {
        send(SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in send(SIGKILL) }
    }

    private func send(_ signal: Int32) {
        lock.withLock {
            guard started, !finished, process.isRunning else { return }
            let pid = process.processIdentifier
            if pid > 0 { kill(pid, signal) }
        }
    }
}
