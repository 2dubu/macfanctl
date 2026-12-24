import Foundation

/// Temperature thresholds, in °C, and the speed at which the curve begins.
struct FanCurve: Equatable {
    var start = 50.0
    var full = 63.0
    /// Fraction of each fan's maximum RPM used as soon as the curve engages.
    var floor = 0.6

    var release: Double { start - 5 }

    func level(at temperature: Double) -> Double {
        let progress = min(max((temperature - start) / (full - start), 0), 1)
        return floor + (1 - floor) * progress
    }
}

/// Decides when to take the fans from macOS and how fast to run them.
/// Speeds rise quickly and fall slowly, so pauses between build steps are
/// spent cooling the chip instead of spinning down.
struct FanCurveController {
    static let engageDelay = 5.0
    static let releaseDelay = 180.0
    static let coolingRate = 0.25 // °C per second
    /// Heat beyond this many °C above `full` is forgotten, so fans hold their
    /// maximum for about 20 seconds after a load ends, however hot it ran.
    static let headroom = 5.0

    let curve: FanCurve
    private(set) var isEngaged = false
    private var smoothed: Double?
    private var hotFor = 0.0
    private var coolFor = 0.0

    init(curve: FanCurve) { self.curve = curve }

    /// Returns a fraction of maximum RPM, or nil to leave macOS in control.
    mutating func update(temperature: Double, elapsed: Double) -> Double? {
        let previous = smoothed ?? temperature
        let rising = temperature >= previous
            ? (previous + temperature) / 2
            : max(temperature, previous - Self.coolingRate * elapsed)
        let current = min(rising, curve.full + Self.headroom)
        smoothed = current

        if isEngaged {
            coolFor = temperature < curve.release ? coolFor + elapsed : 0
            if coolFor >= Self.releaseDelay { reset() }
        } else {
            hotFor = temperature >= curve.start ? hotFor + elapsed : 0
            if hotFor >= Self.engageDelay { isEngaged = true; coolFor = 0 }
        }
        return isEngaged ? curve.level(at: current) : nil
    }

    mutating func reset() {
        self = FanCurveController(curve: curve)
    }
}

/// What to do with one fan, given its live SMC state.
enum FanCurveAction: Equatable {
    case none
    case set(Int)
    case release
    /// Another command, such as `macfanctl set`, holds this fan.
    case yield

    static func resolve(level: Double?, mode: UInt8, target: Int, maxRPM: Int) -> FanCurveAction {
        let isManual = mode == 1
        if isManual && !isCurveTarget(target, maxRPM: maxRPM) { return .yield }
        guard let level else { return isManual ? .release : .none }
        let desired = curveTarget(level: level, maxRPM: maxRPM)
        return isManual && target == desired ? .none : .set(desired)
    }

    /// Curve targets always sit 1 RPM below a multiple of 100 or below the
    /// maximum. The SMC does not record who wrote a target, so this marks ours:
    /// after a crash a restarted curve can reclaim its own fans while leaving
    /// ordinary `set` and `max` values alone.
    static func curveTarget(level: Double, maxRPM: Int) -> Int {
        let hundreds = Int((Double(maxRPM) * level / 100).rounded(.up))
        return min(hundreds * 100, maxRPM) - 1
    }

    static func isCurveTarget(_ target: Int, maxRPM: Int) -> Bool {
        target != maxRPM && (target == maxRPM - 1 || target % 100 == 99)
    }
}
