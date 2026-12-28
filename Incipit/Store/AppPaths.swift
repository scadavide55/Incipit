import Foundation

enum AppPaths {
    /// True inside a test run, in every build configuration.
    static let isTesting: Bool = {
        let environment = ProcessInfo.processInfo.environment
        return ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
            .contains { environment[$0] != nil } || NSClassFromString("XCTestCase") != nil
    }()

    /// A data folder other than the real one, so that a test copy starts from a clean
    /// state. Only debug builds accept it.
    private static var override: String? {
        #if DEBUG
        ProcessInfo.processInfo.environment["INCIPIT_HOME"]
        #else
        nil
        #endif
    }

    /// `~/Library/Application Support/Incipit`. Tests and test copies never get it.
    static let support: URL = {
        if let override { return URL(fileURLWithPath: override, isDirectory: true) }
        // Tests run inside the app and must never write to the user's folder.
        if isTesting {
            return FileManager.default.temporaryDirectory.appendingPathComponent("IncipitTests", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Incipit", isDirectory: true)
    }()

    /// Preferences. A test run or a test copy gets its own, so it leaves the real
    /// ones alone.
    static var defaults: UserDefaults {
        override != nil || isTesting ? testDefaults : .standard
    }

    static let testDefaultsName = "io.github.scadavide55.incipit.test"
    private static let testDefaults = UserDefaults(suiteName: testDefaultsName) ?? .standard

    static var models: URL { support.appendingPathComponent("Models", isDirectory: true) }
}
