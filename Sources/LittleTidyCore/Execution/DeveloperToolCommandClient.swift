import Foundation
import Synchronization

public struct DeveloperToolCommandResult: Equatable, Sendable {
    public let standardOutput: Data
    public let standardError: Data
    public let exitCode: Int32

    public init(standardOutput: Data, standardError: Data = Data(), exitCode: Int32 = 0) {
        self.standardOutput = standardOutput
        self.standardError = standardError
        self.exitCode = exitCode
    }
}

public enum DeveloperToolCommandError: LocalizedError, Equatable {
    case unavailable(String)
    case failed(executable: String, exitCode: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let executable):
            "Required developer tool is unavailable: \(executable)"
        case .failed(let executable, let exitCode, let message):
            "\(executable) failed with exit code \(exitCode): \(message)"
        }
    }
}

public protocol DeveloperToolCommandRunning: Sendable {
    @discardableResult
    func run(executable: URL, arguments: [String]) async throws -> DeveloperToolCommandResult
}

public actor DeveloperToolCommandClient: DeveloperToolCommandRunning {
    public init() {}

    public func run(executable: URL, arguments: [String]) async throws -> DeveloperToolCommandResult {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw DeveloperToolCommandError.unavailable(executable.path)
        }

        try Task.checkCancellation()
        let command = PipedCommand(executable: executable, arguments: arguments)
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Reading blocks, so it stays off Swift's shared concurrency threads.
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try command.run() })
                }
            }
        } onCancel: {
            command.cancel()
        }
        try Task.checkCancellation()

        guard result.exitCode == 0 else {
            throw DeveloperToolCommandError.failed(
                executable: executable.path,
                exitCode: result.exitCode,
                message: String(decoding: result.standardError, as: UTF8.self)
            )
        }
        return result
    }
}

/// One run of a tool. Both pipes are read at the same time: a tool that fills
/// one while nobody reads it stops, and would wait forever.
private final class PipedCommand: @unchecked Sendable {
    private let lock = NSLock()
    private let process = Process()
    private let stdout = Pipe()
    private let stderr = Pipe()
    private var isCancelled = false
    private var errorOutput = Data()

    init(executable: URL, arguments: [String]) {
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = stdout
        process.standardError = stderr
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            if process.isRunning { process.terminate() }
        }
    }

    func run() throws -> DeveloperToolCommandResult {
        try lock.withLock {
            if isCancelled { throw CancellationError() }
            try process.run()
        }
        let errorsRead = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: errorsRead) {
            let data = self.stderr.fileHandleForReading.readDataToEndOfFile()
            self.lock.withLock { self.errorOutput = data }
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        errorsRead.wait()
        process.waitUntilExit()
        return DeveloperToolCommandResult(
            standardOutput: output,
            standardError: lock.withLock { errorOutput },
            exitCode: process.terminationStatus
        )
    }
}

/// Runs `du` for code that is not async, and stops it when the current task
/// is cancelled. Measuring a large folder can take minutes.
enum DiskUsageCommand {
    static func run(arguments: [String]) -> DeveloperToolCommandResult? {
        guard !Task.isCancelled else { return nil }
        let command = PipedCommand(executable: URL(fileURLWithPath: "/usr/bin/du"), arguments: arguments)
        let finished = DispatchSemaphore(value: 0)
        let result = Mutex<DeveloperToolCommandResult?>(nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let output = try? command.run()
            result.withLock { $0 = output }
            finished.signal()
        }
        while finished.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
            if Task.isCancelled { command.cancel() }
        }
        return result.withLock { $0 }
    }
}
