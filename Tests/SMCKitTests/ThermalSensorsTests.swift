@testable import SMCKit
import XCTest

final class ThermalSensorsTests: XCTestCase {
    func testDisconnectedChannelsAreIgnored() {
        XCTAssertEqual(ThermalSensors.hottest([-9201.1, 72.4, 81.2, .nan, 200]), 81.2)
        XCTAssertNil(ThermalSensors.hottest([-9201.1, 0]))
    }

    func testOnlyDieSensorsMatch() {
        XCTAssertTrue(ThermalSensors.isDieSensor("PMU tdie8"))
        for name in ["PMU tcal", "PMU tdev1", "NAND CH0 temp", "gas gauge battery"] {
            XCTAssertFalse(ThermalSensors.isDieSensor(name))
        }
    }

    func testCoreCandidatesAreUniqueTpKeys() {
        let keys = ChipTemperature.candidateCoreKeys
        XCTAssertEqual(Set(keys).count, 62 * 62)
        XCTAssertTrue(keys.contains(SMCKey("Tp0e")))
    }
}
