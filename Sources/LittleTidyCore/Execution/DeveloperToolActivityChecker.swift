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

/// The spelling the kernel, and so `lsof`, uses for a path. Foundation drops
/// the `/private` prefix of `/private/var`, `/private/tmp` and `/private/etc`.
enum KernelPath {
    static func canonical(_ path: String) -> String {
        for alias in ["/var", "/tmp", "/etc"] where path == alias || path.hasPrefix(alias + "/") {
            return "/private" + path
        }
        return path
    }

    /// Undoes the escapes `lsof` writes for bytes it does not consider
    /// printable, such as `\\xcc\\x81` for an accent. Which ones it escapes
    /// depends on the locale, and an app started from Finder has none.
    static func decodingLsofEscapes(_ value: String) -> String {
        guard value.utf8.contains(UInt8(ascii: "\\")) else { return value }
        let bytes = Array(value.utf8)
        let simple: [UInt8: UInt8] = [
            UInt8(ascii: "\\"): UInt8(ascii: "\\"), UInt8(ascii: "n"): 0x0A, UInt8(ascii: "t"): 0x09,
            UInt8(ascii: "r"): 0x0D, UInt8(ascii: "b"): 0x08, UInt8(ascii: "f"): 0x0C
        ]
        var decoded: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "\\"), index + 1 < bytes.count {
                if bytes[index + 1] == UInt8(ascii: "x"), index + 3 < bytes.count,
                   let byte = UInt8(String(decoding: bytes[(index + 2)...(index + 3)], as: UTF8.self), radix: 16) {
                    decoded.append(byte)
                    index += 4
                    continue
                }
                if let byte = simple[bytes[index + 1]] {
                    decoded.append(byte)
                    index += 2
                    continue
                }
            }
            decoded.append(bytes[index])
            index += 1
        }
        return String(decoding: decoded, as: UTF8.self)
    }
}

/// A point-in-time list of open file paths, used to decide whether a single
/// project's build data or a Simulator device is in use while Xcode runs.
public struct OpenFileSnapshot: Equatable, Sendable {
    public let paths: [String]
    public let entries: [OpenFileEntry]

    public init(paths: [String]) {
        self.init(entries: paths.map { OpenFileEntry(path: $0) })
    }

    public init(entries: [OpenFileEntry]) {
        self.entries = entries.map { OpenFileEntry(path: KernelPath.canonical($0.path), process: $0.process) }
        self.paths = self.entries.map(\.path)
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
                // A backslash can also be part of the name, so keep both readings.
                let decoded = KernelPath.decodingLsofEscapes(value)
                if decoded != value {
                    parsedEntries.append(OpenFileEntry(path: decoded, process: process))
                }
            default:
                continue
            }
        }
        self.init(entries: parsedEntries)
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
        let root = KernelPath.canonical(url.standardizedFileURL.resolvingSymlinksInPath().path)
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

    /// Lists every open file once (under a quarter of a second) instead of walking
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

extension OpenFileSnapshot {
    /// Whether an app's own program, or a helper app inside it, is running.
    /// Widgets, extensions and XPC services are ignored: macOS keeps them alive
    /// with the app closed, and the user has no way to quit them.
    func isAppRunning(_ app: URL) -> Bool {
        let root = KernelPath.canonical(app.standardizedFileURL.path)
        return paths.contains { path in
            guard path.hasPrefix(root + "/") else { return false }
            let parts = path.dropFirst(root.count + 1).split(separator: "/")
            if parts.contains(where: { $0.hasSuffix(".appex") || $0.hasSuffix(".xpc") }) { return false }
            // The app's own program, or that of a helper such as a login item.
            if parts.starts(with: ["Contents", "MacOS"]) { return true }
            if let helper = parts.lastIndex(where: { $0.hasSuffix(".app") }),
               parts[(helper + 1)...].starts(with: ["Contents", "MacOS"]) { return true }
            // iPhone and iPad apps keep their program in Wrapper/Name.app/.
            return parts.count == 3 && parts[0] == "Wrapper" && parts[1].hasSuffix(".app")
        }
    }
}
