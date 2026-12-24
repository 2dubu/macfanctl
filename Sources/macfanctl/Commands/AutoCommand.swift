import ArgumentParser
import Darwin
import Foundation
import SMCKit

struct AutoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "auto",
        abstract: "Restore automatic fan control and turn auto performance off. Requires root (sudo)."
    )

    @Option(name: .long, help: "Fan index (0-based). Omit to restore all fans; with an index, auto performance stays on.")
    var fan: Int?

    func run() throws {
        let smc: SMC
        do {
            smc = try SMC()
        } catch {
            FileHandle.standardError.write(Data("Failed to open SMC: \(error)\n".utf8))
            throw ExitCode(2)
        }

        // Otherwise auto performance would take the fans back within seconds.
        // Still release the fans if this fails, then report the failure.
        var perfError: (any Error)?
        if fan == nil, geteuid() == 0, PerfDaemon.isInstalled {
            do {
                try PerfDaemon.uninstall()
                print("Auto performance off")
            } catch {
                perfError = error
            }
        }

        let targets: [Int]
        if let fan {
            targets = [fan]
        } else {
            let count = (try? smc.read(.fanCount).ui8).map(Int.init) ?? 0
            targets = Array(0..<count)
        }

        for index in targets {
            do {
                try smc.restoreFanAuto(index: index)
                print("Fan \(index): auto")
            } catch SMCError.permissionDenied {
                FileHandle.standardError.write(Data("\(SMCError.permissionDenied)\n".utf8))
                throw ExitCode(3)
            } catch {
                FileHandle.standardError.write(Data("Fan \(index): \(error)\n".utf8))
                throw ExitCode(2)
            }
        }

        // Ftst is shared by all fans. Preserve it if another fan is still manual.
        do {
            try smc.resetFanTestUnlock()
        } catch {
            FileHandle.standardError.write(Data("Could not finish releasing the fan-test unlock: \(error)\n".utf8))
            throw ExitCode(2)
        }

        if let perfError {
            FileHandle.standardError.write(Data("Could not turn auto performance off: \(perfError)\n".utf8))
            throw ExitCode(2)
        }
    }
}
