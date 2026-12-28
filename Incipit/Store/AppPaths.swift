import Foundation

enum AppPaths {
    /// `~/Library/Application Support/Incipit`. Debug builds accept `INCIPIT_HOME`
    /// so that tests can start from a clean state without touching real data.
    static let support: URL = {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["INCIPIT_HOME"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        // Tests run inside the app and must never write to the user's folder.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory.appendingPathComponent("IncipitTests", isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Incipit", isDirectory: true)
    }()

    /// Preferences. A test run with `INCIPIT_HOME` or under XCTest gets its own,
    /// so it starts clean and leaves the real ones alone.
    static var defaults: UserDefaults {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["INCIPIT_HOME"] != nil || environment["XCTestConfigurationFilePath"] != nil {
            return testDefaults
        }
        #endif
        return .standard
    }

    #if DEBUG
    static let testDefaultsName = "io.github.scadavide55.incipit.test"
    private static let testDefaults = UserDefaults(suiteName: testDefaultsName) ?? .standard
    #endif

    static var models: URL { support.appendingPathComponent("Models", isDirectory: true) }
}
