import Foundation

/// The hottest point on the chip, from CPU core (`Tp*`) and SoC die sensors.
/// Under load on M4 Pro, core sensors read about 25°C above the die sensors,
/// so die readings alone hide how hot the cores are.
public final class ChipTemperature {
    private let smc: SMC
    private let coreKeys: [SMCKey]
    private let die: ThermalSensors?

    /// Probes for core sensors once, which takes about half a second.
    public init(smc: SMC) throws {
        self.smc = smc
        coreKeys = Self.candidateCoreKeys.filter { key in
            (try? smc.read(key))?.dataTypeString == "flt "
        }
        die = try? ThermalSensors()
        if coreKeys.isEmpty && die == nil { throw ThermalSensors.SensorError.unavailable }
    }

    /// Either sensor group is enough on its own; throws when both fail.
    public func hottest() throws -> Double {
        var readings = coreKeys.compactMap { key in
            (try? smc.read(key).numeric).flatMap { $0 }.map { Double($0) }
        }
        if let die, let temperature = try? die.hottestDie() { readings.append(temperature) }
        guard let hottest = ThermalSensors.hottest(readings) else {
            throw ThermalSensors.SensorError.noReadings
        }
        return hottest
    }

    /// Core sensor names vary by chip, so every `Tp` suffix is a candidate.
    static let candidateCoreKeys: [SMCKey] = {
        let suffixes = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
        return suffixes.flatMap { a in suffixes.map { b in SMCKey("Tp\(a)\(b)") } }
    }()
}
