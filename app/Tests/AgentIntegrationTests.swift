import Foundation
import XCTest

final class AgentIntegrationTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zydock-agent-integration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        try super.tearDownWithError()
    }

    @MainActor
    func testAgentConfigurationInstallMigrationAndCleanup() throws {
        try AgentIntegrationChecks.checkConfiguration(in: tempDirectory.appendingPathComponent("home"))
    }

    func testHookTrackingAndAntigravityApprovalMonitor() async throws {
        try await AgentIntegrationChecks.checkTracking(in: tempDirectory.appendingPathComponent("conversations"))
    }
}
