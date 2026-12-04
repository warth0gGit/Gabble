import Foundation

/// True while the unit tests run inside IBM Warble. The app then skips
/// anything that waits for a person (an alert) or starts the pages' server,
/// so the tests can connect and run.
enum TestRun {
    static let isActive: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil
            || env["XCTestBundlePath"] != nil
            || env["XCTestSessionIdentifier"] != nil
            || NSClassFromString("XCTestCase") != nil
    }()
}
