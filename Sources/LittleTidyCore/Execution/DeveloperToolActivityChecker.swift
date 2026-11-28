import Foundation

public protocol DeveloperToolActivityChecking: Sendable {
    func isXcodeRunning() async -> Bool
    /// Paths currently open by any process of this user, or nil when the
    /// snapshot cannot be taken. Callers must treat nil as "in use".
    func openFileSnapshot() async -> OpenFileSnapshot?
    /// Whether a command-line test or build run (`xcodebuild`) is in progress.
    /// It can be creating or about to boot XCTest clones.
    func isXcodebuildRunning() async -> Bool
}

extension DeveloperToolActivityChecking {
    public func openFileSnapshot() async -> OpenFileSnapshot? { nil }
    public func isXcodebuildRunning() async -> Bool { false }
}

/// A process identified by `lsof` as holding an open file descriptor.
public struct OpenFileProcess: Equatable, Hashable, Sendable {
    public let pid: Int32
    public let command: String

    public init(pid: Int32, command: String) {
        self.pid = pid
        self.command = command
    }

    public var displayLabel: String {
        "\(command) (PID \(pid))"
    }
}

/// A single open file path paired with the owning process, when reported by `lsof`.
public struct OpenFileEntry: Equatable, Hashable, Sendable {
    public let path: String
    public let process: OpenFileProcess?

    public init(path: String, process: OpenFileProcess? = nil) {
        self.path = path
        self.process = process
    }
}

/// A point-in-time list of open file paths, used to decide whether a single
/// project's build data or a Simulator device is in use while Xcode runs.
public struct OpenFileSnapshot: Equatable, Sendable {
    public let paths: [String]
    public let entries: [OpenFileEntry]

    public init(paths: [String]) {
        self.paths = paths
        self.entries = paths.map { OpenFileEntry(path: $0) }
    }

    public init(entries: [OpenFileEntry]) {
        self.entries = entries
        self.paths = entries.map(\.path)
    }

    /// Parses `lsof -F pcn` (or `-F n`) output, where `p` starts a process
    /// record, `c` names its command, and `n` gives an open file path.
    public init(lsofOutput: Data) {
        var parsedEntries: [OpenFileEntry] = []
        var currentPID: Int32?
        var currentCommand: String?

        for line in String(decoding: lsofOutput, as: UTF8.self).split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p":
                currentPID = Int32(value)
                currentCommand = nil
            case "c":
                currentCommand = value
            case "n":
                guard value.hasPrefix("/") else { continue }
                let process: OpenFileProcess? = if let pid = currentPID, let command = currentCommand, !command.isEmpty {
                    OpenFileProcess(pid: pid, command: command)
                } else {
                    nil
                }
                parsedEntries.append(OpenFileEntry(path: value, process: process))
            default:
                continue
            }
        }
        self.entries = parsedEntries
        self.paths = parsedEntries.map(\.path)
    }

    public func containsPath(within url: URL) -> Bool {
        let (root, prefix) = Self.normalizedBounds(for: url)
        return paths.contains { $0 == root || $0.hasPrefix(prefix) }
    }

    /// Unique processes holding open files inside `url`, sorted for display.
    public func processes(within url: URL) -> [OpenFileProcess] {
        let (root, prefix) = Self.normalizedBounds(for: url)
        var seen: Set<OpenFileProcess> = []
        for entry in entries where entry.path == root || entry.path.hasPrefix(prefix) {
            if let process = entry.process {
                seen.insert(process)
            }
        }
        return seen.sorted { lhs, rhs in
            lhs.command == rhs.command
                ? lhs.pid < rhs.pid
                : lhs.command.localizedStandardCompare(rhs.command) == .orderedAscending
        }
    }

    private static func normalizedBounds(for url: URL) -> (root: String, prefix: String) {
        let root = url.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return (root, prefix)
    }
}

/// Checks the process table immediately before developer-storage cleanup.
/// Errors fail closed: if LittleTidy cannot prove Xcode is stopped, cleanup
/// remains blocked instead of risking files that Xcode may still be using.
public actor DeveloperToolActivityChecker: DeveloperToolActivityChecking {
    private let commandRunner: any DeveloperToolCommandRunning

    public init(commandRunner: any DeveloperToolCommandRunning = DeveloperToolCommandClient()) {
        self.commandRunner = commandRunner
    }

    public func isXcodeRunning() async -> Bool {
        await isProcessRunning("Xcode")
    }

    public func isXcodebuildRunning() async -> Bool {
        await isProcessRunning("xcodebuild")
    }

    /// Same fail-closed rule as Xcode: if the check cannot run, Mail counts as running.
    public func isMailRunning() async -> Bool {
        await isProcessRunning("Mail")
    }

    private func isProcessRunning(_ name: String) async -> Bool {
        do {
            _ = try await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/pgrep"),
                arguments: ["-x", name]
            )
            return true
        } catch DeveloperToolCommandError.failed(_, let exitCode, _) where exitCode == 1 {
            return false
        } catch {
            return true
        }
    }

    /// Lists every open file once (about half a second) instead of walking
    /// each candidate with `lsof +D`, which scales with the size of the tree.
    public func openFileSnapshot() async -> OpenFileSnapshot? {
        do {
            let result = try await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/sbin/lsof"),
                arguments: ["-n", "-P", "-F", "pcn"]
            )
            let snapshot = OpenFileSnapshot(lsofOutput: result.standardOutput)
            return snapshot.paths.isEmpty ? nil : snapshot
        } catch {
            return nil
        }
    }
}
