import CoreFoundation
import Darwin
import Foundation

/// Reads SoC die temperatures from the Apple Silicon HID sensor hub.
/// Reading does not require root. The IOHIDEventSystemClient functions are not
/// in the public SDK, so they are resolved at runtime and fail gracefully.
public final class ThermalSensors {
    public enum SensorError: Error, CustomStringConvertible {
        case unavailable
        case noReadings

        public var description: String {
            switch self {
            case .unavailable: return "Temperature sensors are unavailable on this Mac."
            case .noReadings: return "No valid SoC temperature reading."
            }
        }
    }

    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatching = @convention(c) (CFTypeRef, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEvent = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias FloatValue = @convention(c) (CFTypeRef, Int32) -> Double

    private static let temperatureEvent: Int64 = 15

    private let client: CFTypeRef
    private let copyServices: CopyServices
    private let copyProperty: CopyProperty
    private let copyEvent: CopyEvent
    private let floatValue: FloatValue

    public init() throws {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let create = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let setMatching = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let copyServices = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let copyProperty = dlsym(handle, "IOHIDServiceClientCopyProperty"),
              let copyEvent = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let floatValue = dlsym(handle, "IOHIDEventGetFloatValue"),
              let client = unsafeBitCast(create, to: Create.self)(kCFAllocatorDefault)?.takeRetainedValue()
        else { throw SensorError.unavailable }

        self.client = client
        self.copyServices = unsafeBitCast(copyServices, to: CopyServices.self)
        self.copyProperty = unsafeBitCast(copyProperty, to: CopyProperty.self)
        self.copyEvent = unsafeBitCast(copyEvent, to: CopyEvent.self)
        self.floatValue = unsafeBitCast(floatValue, to: FloatValue.self)
        // Apple vendor usage page, temperature sensor usage.
        _ = unsafeBitCast(setMatching, to: SetMatching.self)(
            client, ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5] as CFDictionary
        )
    }

    /// The hottest valid SoC die reading, in °C.
    public func hottestDie() throws -> Double {
        // The event system hands back autoreleased objects; a long-running
        // caller has no run loop to drain them.
        try autoreleasepool {
            guard let services = copyServices(client)?.takeRetainedValue() as [CFTypeRef]? else {
                throw SensorError.unavailable
            }
            let readings = services.compactMap { service -> Double? in
                guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String,
                      Self.isDieSensor(name),
                      let event = copyEvent(service, Self.temperatureEvent, 0, 0)?.takeRetainedValue()
                else { return nil }
                return floatValue(event, Int32(Self.temperatureEvent << 16))
            }
            guard let hottest = Self.hottest(readings) else { throw SensorError.noReadings }
            return hottest
        }
    }

    /// `PMU tdie*` was verified on M4 Pro. The `MTR Temp` names are reported
    /// for M1-generation chips and are unverified here.
    static func isDieSensor(_ name: String) -> Bool {
        name.contains("tdie") || name.contains("MTR Temp")
    }

    /// Disconnected channels report values such as -9201, so drop anything
    /// outside a physically plausible range.
    static func hottest(_ readings: [Double]) -> Double? {
        readings.filter { $0.isFinite && $0 > 0 && $0 < 130 }.max()
    }
}
