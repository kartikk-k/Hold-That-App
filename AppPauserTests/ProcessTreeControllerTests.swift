import Darwin
import XCTest
@testable import AppPauser

final class ProcessTreeControllerTests: XCTestCase {
    func testPauseAndResumeProcess() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()

        let controller = ProcessTreeController()
        let record = try controller.pause(
            rootPID: process.processIdentifier,
            name: "Test Process",
            bundleIdentifier: nil
        )

        XCTAssertEqual(record.rootPID, process.processIdentifier)
        XCTAssertTrue(record.processIDs.contains(process.processIdentifier))
        XCTAssertTrue(controller.isRunning(process.processIdentifier))

        try controller.resume(record)
        process.terminate()
        process.waitUntilExit()
        XCTAssertFalse(process.isRunning)
    }

    func testPauseRecordRoundTrip() {
        let suiteName = "AppPauserTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let record = PausedProcessRecord(
            rootPID: 123,
            processIDs: [124, 123],
            name: "Example",
            bundleIdentifier: "com.example.app"
        )

        PauseRecordStore.save([record.rootPID: record], defaults: defaults)
        XCTAssertEqual(PauseRecordStore.load(defaults: defaults), [record.rootPID: record])
    }

    func testFindsAndPausesChildProcesses() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 30 & wait"]
        try process.run()
        usleep(100_000)

        let controller = ProcessTreeController()
        let children = controller.descendants(of: process.processIdentifier)
        XCTAssertFalse(children.isEmpty)

        let record = try controller.pause(
            rootPID: process.processIdentifier,
            name: "Process Tree",
            bundleIdentifier: nil
        )
        XCTAssertTrue(record.processIDs.contains(process.processIdentifier))
        XCTAssertTrue(children.allSatisfy(record.processIDs.contains))

        try controller.resume(record)
        process.terminate()
        process.waitUntilExit()
    }
}

