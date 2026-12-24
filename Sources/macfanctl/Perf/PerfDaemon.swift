import Darwin
import Foundation

/// Installs auto performance as a LaunchDaemon. The daemon runs a root-owned copy of
/// this binary, so root never executes a file in a user-writable Homebrew
/// directory at boot and `brew upgrade` cannot remove it mid-run.
enum PerfDaemon {
    static let label = "com.2dubu.macfanctl.perf"
    static let binaryPath = "/Library/PrivilegedHelperTools/\(label)"
    static let plistPath = "/Library/LaunchDaemons/\(label).plist"
    static let logPath = "/var/log/macfanctl-perf.log"

    enum DaemonError: Error, CustomStringConvertible {
        case launchctl(String)
        case stopTimedOut

        var description: String {
            switch self {
            case .launchctl(let message): return "launchctl failed: \(message)"
            case .stopTimedOut: return "Auto performance did not stop within 40 seconds."
            }
        }
    }

    static var isLoaded: Bool {
        (try? launchctl(["print", "system/\(label)"]).status) == 0
    }

    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: plistPath) || isLoaded
    }

    static func plist(curve: FanCurve) -> [String: Any] {
        [
            "Label": label,
            "ProgramArguments": [
                binaryPath, "perf", "run", "--daemon",
                "--start", String(curve.start), "--full", String(curve.full),
            ],
            "RunAtLoad": true,
            // Relaunch after a crash so fans are never left at a stale speed.
            "KeepAlive": true,
            // Keep sampling while builds saturate the CPU.
            "ProcessType": "Interactive",
            // Returning each fan to auto may take up to 10 seconds.
            "ExitTimeOut": 30,
            "StandardOutPath": logPath,
            "StandardErrorPath": logPath,
        ]
    }

    static func install(curve: FanCurve) throws {
        let binary = try Data(contentsOf: URL(fileURLWithPath: SetupCommand.executablePath()))
        let plist = try PropertyListSerialization.data(
            fromPropertyList: plist(curve: curve), format: .xml, options: 0
        )
        try stop()
        try FileManager.default.createDirectory(
            atPath: "/Library/PrivilegedHelperTools", withIntermediateDirectories: true
        )
        try write(binary, to: binaryPath, permissions: 0o755)
        try write(plist, to: plistPath, permissions: 0o644)
        let result = try launchctl(["bootstrap", "system", plistPath])
        guard result.status == 0 else { throw DaemonError.launchctl(result.output) }
    }

    static func uninstall() throws {
        try stop()
        for path in [plistPath, binaryPath] where FileManager.default.fileExists(atPath: path) {
            try FileManager.default.removeItem(atPath: path)
        }
    }

    static func stop() throws {
        guard isLoaded else { return }
        // bootout can report "in progress" while the job shuts down cleanly.
        _ = try launchctl(["bootout", "system/\(label)"])
        for _ in 0..<200 {
            if !isLoaded { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw DaemonError.stopTimedOut
    }

    private static func write(_ data: Data, to path: String, permissions: Int) throws {
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        try FileManager.default.setAttributes([
            .posixPermissions: NSNumber(value: permissions),
            .ownerAccountID: NSNumber(value: 0),
            .groupOwnerAccountID: NSNumber(value: 0),
        ], ofItemAtPath: path)
    }

    private static func launchctl(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
