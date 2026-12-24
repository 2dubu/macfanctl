@testable import macfanctl
import XCTest

final class FanCurveTests: XCTestCase {
    private func run(_ c: inout FanCurveController, _ temperature: Double, seconds: Int) -> Double? {
        var level: Double?
        for _ in 0..<(seconds / 2) { level = c.update(temperature: temperature, elapsed: 2) }
        return level
    }

    func testLevelRampsFromFloorToMaximum() {
        let curve = FanCurve()
        XCTAssertEqual(curve.level(at: 40), 0.6)
        XCTAssertEqual(curve.level(at: 56.5), 0.8, accuracy: 0.001)
        XCTAssertEqual(curve.level(at: 90), 1)
    }

    func testBriefSpikeDoesNotEngage() {
        var c = FanCurveController(curve: FanCurve())
        XCTAssertNil(run(&c, 40, seconds: 10))
        XCTAssertNil(run(&c, 95, seconds: 4))
        XCTAssertNil(run(&c, 40, seconds: 10))
    }

    func testSustainedHeatReachesMaximumWithinTwentySeconds() {
        var c = FanCurveController(curve: FanCurve())
        _ = run(&c, 40, seconds: 10)
        XCTAssertEqual(run(&c, 85, seconds: 20), 1)
    }

    func testShortPauseKeepsFansFast() {
        var c = FanCurveController(curve: FanCurve())
        _ = run(&c, 85, seconds: 60)
        XCTAssertEqual(run(&c, 40, seconds: 20), 1)
    }

    func testExtremeHeatDoesNotDelaySlowdown() {
        var c = FanCurveController(curve: FanCurve())
        _ = run(&c, 108, seconds: 60)
        XCTAssertEqual(run(&c, 40, seconds: 90), 0.6)
    }

    func testReleasesOnlyAfterThreeCoolMinutes() {
        var c = FanCurveController(curve: FanCurve())
        _ = run(&c, 85, seconds: 60)
        XCTAssertNotNil(run(&c, 40, seconds: 178))
        XCTAssertNil(run(&c, 40, seconds: 2))
    }

    func testWarmReadingRestartsReleaseTimer() {
        var c = FanCurveController(curve: FanCurve())
        _ = run(&c, 85, seconds: 60)
        _ = run(&c, 40, seconds: 170)
        _ = run(&c, 47, seconds: 2)
        XCTAssertNotNil(run(&c, 40, seconds: 170))
    }

    func testTargetsAreMarkedAndWithinMaximum() {
        for maxRPM in [5777, 5700, 5799, 5800, 6550] {
            for step in 60...100 {
                let target = FanCurveAction.curveTarget(level: Double(step) / 100, maxRPM: maxRPM)
                XCTAssertLessThan(target, maxRPM)
                XCTAssertTrue(FanCurveAction.isCurveTarget(target, maxRPM: maxRPM))
            }
            XCTAssertFalse(FanCurveAction.isCurveTarget(maxRPM, maxRPM: maxRPM))
        }
    }

    func testManualSettingsAreLeftAlone() {
        for target in [4500, 5777] {
            XCTAssertEqual(FanCurveAction.resolve(level: 1, mode: 1, target: target, maxRPM: 5777), .yield)
            XCTAssertEqual(FanCurveAction.resolve(level: nil, mode: 1, target: target, maxRPM: 5777), .yield)
        }
    }

    func testOwnFansAreReleasedOrMaintained() {
        XCTAssertEqual(FanCurveAction.resolve(level: nil, mode: 1, target: 5776, maxRPM: 5777), .release)
        XCTAssertEqual(FanCurveAction.resolve(level: 1, mode: 1, target: 5776, maxRPM: 5777), .none)
        XCTAssertEqual(FanCurveAction.resolve(level: 0.6, mode: 1, target: 5776, maxRPM: 5777), .set(3499))
    }

    func testFirmwareResetIsReappliedAndAutoIsUntouched() {
        XCTAssertEqual(FanCurveAction.resolve(level: 1, mode: 3, target: 0, maxRPM: 5777), .set(5776))
        XCTAssertEqual(FanCurveAction.resolve(level: nil, mode: 0, target: 2799, maxRPM: 5777), .none)
    }

    func testOptionsRejectInvalidRange() {
        XCTAssertThrowsError(try PerfRunCommand.parse(["--start", "80", "--full", "70"]))
        XCTAssertNoThrow(try PerfRunCommand.parse(["--start", "55", "--full", "70", "--dry-run"]))
    }

    func testDaemonArgumentsParse() throws {
        let arguments = try XCTUnwrap(
            PerfDaemon.plist(curve: FanCurve(start: 55, full: 70))["ProgramArguments"] as? [String]
        )
        let command = try XCTUnwrap(MacFanCtl.parseAsRoot(Array(arguments.dropFirst())) as? PerfRunCommand)
        XCTAssertEqual(command.options.curve, FanCurve(start: 55, full: 70))
        XCTAssertTrue(command.daemon)
    }
}
