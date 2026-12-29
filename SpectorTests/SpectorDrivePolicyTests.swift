import XCTest
@testable import Spector

final class SpectorDrivePolicyTests: XCTestCase {
    func testOnlyPassengerWaitingPhasesPermitDrive() {
        XCTAssertTrue(SpectorDriveLaunch.permitted(.searching))
        XCTAssertTrue(SpectorDriveLaunch.permitted(.assigned))
        for phase: RidePhase in [.arrived, .inProgress, .completed, .cancelled] {
            XCTAssertFalse(SpectorDriveLaunch.permitted(phase))
        }
    }
}
