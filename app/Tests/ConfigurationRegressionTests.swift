import AVFoundation
import CoreLocation
import EventKit
import Foundation
import XCTest

final class ConfigurationRegressionTests: XCTestCase {
    func testCodexConfigWriteFailureRestoresExistingHooks() throws {
        try checkCodexRollback(originalHooks: Data("{\"otherSetting\":true}\n".utf8))
    }

    func testCodexConfigWriteFailureRemovesNewHooksFile() throws {
        try checkCodexRollback(originalHooks: nil)
    }

    private func checkCodexRollback(originalHooks: Data?) throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let codex = home.appendingPathComponent(".codex", isDirectory: true)
        let config = codex.appendingPathComponent("config.toml")
        let hooks = codex.appendingPathComponent("hooks.json")
        let originalConfig = Data("model = \"keep\"\n".utf8)
        try files.createDirectory(at: codex, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: home) }
        try originalConfig.write(to: config)
        try originalHooks?.write(to: hooks)

        enum WriteFailure: Error, Equatable {
            case config
        }

        let installer = HookInstaller(home: home) { data, destination in
            if destination.lastPathComponent == config.lastPathComponent {
                let stagedHooks = try Data(contentsOf: hooks)
                XCTAssertNotEqual(stagedHooks, originalHooks)
                throw WriteFailure.config
            }
            try data.write(to: destination, options: .atomic)
        }
        XCTAssertThrowsError(try installer.install(for: .codex)) { error in
            XCTAssertEqual(error as? WriteFailure, .config)
        }
        XCTAssertEqual(try Data(contentsOf: config), originalConfig)
        if let originalHooks {
            XCTAssertEqual(try Data(contentsOf: hooks), originalHooks)
        } else {
            XCTAssertFalse(files.fileExists(atPath: hooks.path))
        }
    }

    func testCalendarRequiresFullAccess() {
        XCTAssertEqual(PermissionsManager.calendarStatus(for: .notDetermined), .notDetermined)
        XCTAssertEqual(PermissionsManager.calendarStatus(for: .fullAccess), .authorized)
        XCTAssertEqual(PermissionsManager.calendarStatus(for: .writeOnly), .denied)
        XCTAssertEqual(PermissionsManager.calendarStatus(for: .restricted), .denied)
        XCTAssertEqual(PermissionsManager.calendarStatus(for: .denied), .denied)
    }

    func testLocationPermissionMapping() {
        XCTAssertEqual(PermissionsManager.locationStatus(for: .notDetermined), .notDetermined)
        XCTAssertEqual(PermissionsManager.locationStatus(for: .authorizedAlways), .authorized)
        XCTAssertEqual(PermissionsManager.locationStatus(for: .restricted), .denied)
        XCTAssertEqual(PermissionsManager.locationStatus(for: .denied), .denied)
    }

    func testCameraPermissionMapping() {
        XCTAssertEqual(PermissionsManager.cameraStatus(for: .notDetermined), .notDetermined)
        XCTAssertEqual(PermissionsManager.cameraStatus(for: .authorized), .authorized)
        XCTAssertEqual(PermissionsManager.cameraStatus(for: .restricted), .denied)
        XCTAssertEqual(PermissionsManager.cameraStatus(for: .denied), .denied)
    }
}
