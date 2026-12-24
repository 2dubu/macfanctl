import ArgumentParser
import Darwin
import Foundation
import SMCKit

private nonisolated(unsafe) var perfShouldStop: sig_atomic_t = 0

struct PerfCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "perf",
        abstract: "Speed fans up early when the chip gets hot; leave macOS in control otherwise.",
        subcommands: [
            PerfOnCommand.self, PerfOffCommand.self, PerfStatusCommand.self, PerfRunCommand.self,
        ]
    )
}

struct PerfOptions: ParsableArguments {
    @Option(name: .long, help: "Temperature in °C at which fans speed up.")
    var start: Double = FanCurve().start

    @Option(name: .long, help: "Temperature in °C at which fans reach maximum.")
    var full: Double = FanCurve().full

    var curve: FanCurve { FanCurve(start: start, full: full) }

    func validate() throws {
        guard start.isFinite, full.isFinite, start >= 40, full <= 100, start < full else {
            throw ValidationError("Temperatures must satisfy 40 <= --start < --full <= 100.")
        }
    }
}

private func requireRoot(_ command: String) throws {
    guard geteuid() == 0 else {
        FileHandle.standardError.write(Data("Requires root. Run: sudo macfanctl \(command)\n".utf8))
        throw ExitCode(3)
    }
}

struct PerfOnCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "on",
        abstract: "Turn auto performance on, including after restarts. Requires root (sudo)."
    )

    @OptionGroup var options: PerfOptions

    func run() throws {
        try requireRoot("perf on")
        try FanControlConflict.check()
        let smc = try SMC()
        _ = try ChipTemperature(smc: smc).hottest()
        // The daemon yields to manual fans, so an earlier `set` or `max` would
        // keep it idle. Turning it on is an explicit request to replace them.
        try PerfDaemon.stop()
        try PerfFans(smc: smc).releaseAll()
        try PerfDaemon.install(curve: options.curve)
        print("Auto performance on (\(Int(options.start))–\(Int(options.full))°C)")
    }
}

struct PerfOffCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "off",
        abstract: "Turn auto performance off and return its fans to macOS. Requires root (sudo)."
    )

    func run() throws {
        try requireRoot("perf off")
        try PerfDaemon.uninstall()
        // Covers a daemon that was killed before it could clean up.
        try PerfFans(smc: SMC()).apply(level: nil)
        print("Auto performance off")
    }
}

struct PerfStatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show whether auto performance is on, with the current temperature and fans."
    )

    func run() throws {
        print("Perf:    \(PerfDaemon.isLoaded ? "on" : "off")")
        let smc = try SMC()
        print("Chip:    \(String(format: "%.1f", try ChipTemperature(smc: smc).hottest()))°C (hottest sensor)")
        print("Thermal: \(thermalStateName())")
        print("Log:     \(PerfDaemon.logPath)\n")
        print(renderFanTable(try smc.readFans()))
    }
}

struct PerfRunCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run auto performance in the foreground. Requires root (sudo) unless --dry-run."
    )

    @OptionGroup var options: PerfOptions

    @Flag(name: .long, help: "Log decisions without changing any fan.")
    var dryRun = false

    @Flag(name: .long, help: .hidden)
    var daemon = false

    private static let interval = 2.0
    private static let heartbeat = 60.0
    private static let conflictCheckInterval = 10.0
    private static let maxSensorFailures = 3
    private static let maxLogBytes: off_t = 5_000_000

    func run() throws {
        if !dryRun { try requireRoot("perf run") }
        setvbuf(stdout, nil, _IOLBF, 0)

        perfShouldStop = 0
        signal(SIGINT) { _ in perfShouldStop = 1 }
        signal(SIGTERM) { _ in perfShouldStop = 1 }

        let fans = PerfFans(smc: try SMC())
        // Every way out of the loop, including errors, returns our fans to macOS.
        defer {
            if !dryRun {
                do { try fans.apply(level: nil) } catch { log("cleanup failed: \(error)") }
            }
        }

        let sensors = try ChipTemperature(smc: fans.smc)
        var controller = FanCurveController(curve: options.curve)
        var sensorFailures = 0
        var conflict: String?
        var lastConflictCheck = -Double.infinity
        var lastTick = ProcessInfo.processInfo.systemUptime
        var lastLog = -Double.infinity
        var lastSummary = ""

        while perfShouldStop == 0 {
            let now = ProcessInfo.processInfo.systemUptime
            // A stalled tick must not count as a long hot or cool period.
            let elapsed = min(now - lastTick, Self.interval * 2)
            lastTick = now

            if now - lastConflictCheck >= Self.conflictCheckInterval {
                lastConflictCheck = now
                do { try FanControlConflict.check(); conflict = nil } catch { conflict = "\(error)" }
            }

            var level: Double?
            var reading = "--"
            var hold = false
            do {
                let temperature = try sensors.hottest()
                sensorFailures = 0
                reading = String(format: "%.1f", temperature)
                level = controller.update(temperature: temperature, elapsed: elapsed)
            } catch {
                sensorFailures += 1
                // Ride out a brief glitch; past that, macOS must take over.
                hold = sensorFailures < Self.maxSensorFailures
                if !hold { controller.reset() }
            }
            if conflict != nil { level = nil; hold = false }

            var summary = conflict.map { "standby: \($0)" }
                ?? level.map { "perf \(Int(($0 * 100).rounded()))%" }
                ?? (hold ? "sensor retry" : "macOS auto")
            if !hold {
                do {
                    let yielded = try fans.apply(level: level, dryRun: dryRun)
                    if !yielded.isEmpty { summary += " (manual fans left alone: \(yielded))" }
                } catch {
                    summary += " (error: \(error))"
                }
            }

            if summary != lastSummary || now - lastLog >= Self.heartbeat {
                if daemon { truncateLogIfNeeded() }
                let rpm = ((try? fans.smc.readFans()) ?? []).map { String($0.actualRPM) }.joined(separator: "/")
                log("\(reading)°C fans=\(rpm) thermal=\(thermalStateName()) \(summary)")
                lastSummary = summary
                lastLog = now
            }

            let wake = now + Self.interval
            while perfShouldStop == 0 && ProcessInfo.processInfo.systemUptime < wake {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
    }

    private func log(_ message: String) {
        print("\(Date().formatted(.iso8601)) \(message)")
    }

    /// launchd opens the log in append mode, so truncating in place is safe.
    private func truncateLogIfNeeded() {
        var info = stat()
        if fstat(STDOUT_FILENO, &info) == 0, info.st_size > Self.maxLogBytes {
            ftruncate(STDOUT_FILENO, 0)
        }
    }
}

/// macOS's own view of thermal pressure, for correlating with slowdowns.
private func thermalStateName() -> String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "serious"
    case .critical: return "critical"
    @unknown default: return "unknown"
    }
}

/// Applies a curve level to live fans, re-reading each fan's state every time
/// so firmware resets are repaired and manual commands are respected.
struct PerfFans {
    let smc: SMC

    /// Returns every manual fan to macOS, whichever command set it.
    func releaseAll() throws {
        for index in 0..<Int(try smc.read(.fanCount).ui8 ?? 0)
        where try smc.read(smc.resolveModeKey(forFan: index)).ui8 == 1 {
            try smc.restoreFanAuto(index: index)
        }
        try smc.resetFanTestUnlock()
    }

    /// Returns the indices of fans held by another manual command.
    @discardableResult
    func apply(level: Double?, dryRun: Bool = false) throws -> [Int] {
        var yielded: [Int] = []
        var released = false
        var firstError: (any Error)?

        for index in 0..<Int(try smc.read(.fanCount).ui8 ?? 0) {
            // One failing fan must not stop the others from being handled.
            do {
                guard let mode = try smc.read(smc.resolveModeKey(forFan: index)).ui8,
                      let target = try smc.read(.fanTarget(index)).numeric,
                      let maxRPM = try smc.read(.fanMax(index)).numeric, maxRPM > 100
                else { continue }
                switch FanCurveAction.resolve(
                    level: level, mode: mode, target: Int(target), maxRPM: Int(maxRPM)
                ) {
                case .none: break
                case .yield: yielded.append(index)
                case .set(let rpm):
                    if !dryRun { try smc.setFanTarget(index: index, rpm: rpm) }
                case .release:
                    if !dryRun { try smc.restoreFanAuto(index: index); released = true }
                }
            } catch {
                firstError = firstError ?? error
            }
        }
        if released { try smc.resetFanTestUnlock() }
        if let firstError { throw firstError }
        return yielded
    }
}
