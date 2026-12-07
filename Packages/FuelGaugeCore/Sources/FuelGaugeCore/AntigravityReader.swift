import Darwin
import Foundation

/// Reads the Gemini models' 5-hour and weekly limits from Google Antigravity. Antigravity keeps no usage on
/// disk, so this runs the installed `agy` CLI's `usage --json` command, which asks Google with Antigravity's own
/// sign-in. Fuel Gauge never reads Antigravity's credentials. Because it goes online, it's off until the person
/// turns it on.
public struct AntigravityReader: Sendable {
    public var executable: URL?
    public var timeout: TimeInterval

    public init(executable: URL? = Self.findExecutable(), timeout: TimeInterval = 20) {
        self.executable = executable
        self.timeout = timeout
    }

    public static func findExecutable() -> URL? {
        let home = URL.homeDirectory
        var directories = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        directories += [home.appending(path: ".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
        return directories.map { URL(filePath: $0).appending(path: "agy") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public var isInstalled: Bool {
        executable != nil
    }

    /// Blocking, bounded IO: call from a background task.
    public func read(now: Date = Date()) -> [Reading] {
        guard let executable, let data = run(executable) else { return [] }
        return Self.readings(from: data, at: now)
    }

    /// The Gemini group's limits. Antigravity also reports a group for Claude and GPT models; Fuel Gauge
    /// leaves it out, since those limits belong to the same account and would show as a second pair of
    /// 5-hour and weekly gauges with the same names.
    static func readings(from data: Data, at now: Date) -> [Reading] {
        guard let output = try? JSONDecoder().decode(Output.self, from: data),
              output.status == "SUCCESS", let groups = output.command?.data?.groups,
              let gemini = groups.first(where: { $0.name.localizedCaseInsensitiveContains("gemini") })
        else { return [] }
        return gemini.buckets.compactMap { bucket in
            guard let minutes = windowMinutes(bucket.window),
                  let resetsAt = try? Date(bucket.resetTime, strategy: .iso8601),
                  // An unused limit reports the Unix epoch as its reset.
                  resetsAt > Date(timeIntervalSince1970: 86400) else { return nil }
            let used = (1 - bucket.remainingFraction) * 100
            return Reading(
                provider: .antigravity, limit: bucket.id, windowMinutes: minutes,
                usedPercent: min(max(used, 0), 100), resetsAt: resetsAt, at: now
            )
        }
    }

    static func windowMinutes(_ window: String) -> Int? {
        switch window.lowercased() {
        case "weekly": 10080
        case "daily": 1440
        default:
            if window.hasSuffix("h"), let hours = Int(window.dropLast()) { hours * 60 } else { nil }
        }
    }

    private func run(_ executable: URL) -> Data? {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = ["usage", "--json"]
        process.currentDirectoryURL = URL.homeDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // Drain the pipe as it fills, so a large reply can't block the CLI.
        let collected = OutputBuffer()
        output.fileHandleForReading.readabilityHandler = { handle in collected.append(handle.availableData) }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            process.terminate()
            let grace = Date().addingTimeInterval(0.5)
            while process.isRunning && Date() < grace { Thread.sleep(forTimeInterval: 0.01) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            output.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        process.waitUntilExit()
        output.fileHandleForReading.readabilityHandler = nil
        collected.append(output.fileHandleForReading.readDataToEndOfFile())
        try? output.fileHandleForReading.close()
        return process.terminationStatus == 0 ? collected.data : nil
    }

    private final class OutputBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()

        func append(_ chunk: Data) {
            lock.lock()
            storage.append(chunk)
            lock.unlock()
        }

        var data: Data {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    private struct Output: Decodable {
        let status: String
        let command: Command?
    }

    private struct Command: Decodable {
        let data: CommandData?
    }

    private struct CommandData: Decodable {
        let groups: [Group]
    }

    private struct Group: Decodable {
        let name: String
        let buckets: [Bucket]
    }

    private struct Bucket: Decodable {
        let id: String
        let window: String
        let remainingFraction: Double
        let resetTime: String

        enum CodingKeys: String, CodingKey {
            case id, window
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
        }
    }
}
