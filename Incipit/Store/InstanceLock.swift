import AppKit

/// Only one Incipit may use a data folder: two would write over each other's texts.
/// The lock is held on a file there and ends with the process, however it ends.
final class InstanceLock {
    private let descriptor: Int32

    /// Fails only when another instance holds the folder. A folder that cannot be
    /// locked at all does not keep the app from opening.
    init?(folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Closed on exec, so the model engine does not keep the folder locked.
        descriptor = open(folder.appendingPathComponent("instance.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if descriptor >= 0 && flock(descriptor, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK {
            close(descriptor)
            return nil
        }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    // MARK: Handing over to the running instance

    static let showRequest = Notification.Name("io.github.scadavide55.incipit.show")

    static func name(of folder: URL) -> String { folder.resolvingSymlinksInPath().path }

    /// Asks the instance that holds the folder to come to the front, then quits.
    static func handOver(folder: URL) -> Never {
        let application = NSApplication.shared
        let delegate = HandOver(folder: folder)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(0)
    }

    private final class HandOver: NSObject, NSApplicationDelegate {
        let folder: URL
        init(folder: URL) { self.folder = folder }

        func applicationDidFinishLaunching(_ notification: Notification) {
            // This process was just opened, so it may pass the front on.
            if let identifier = Bundle.main.bundleIdentifier {
                NSApp.yieldActivation(toApplicationWithBundleIdentifier: identifier)
            }
            DistributedNotificationCenter.default().postNotificationName(
                InstanceLock.showRequest, object: InstanceLock.name(of: folder),
                userInfo: nil, deliverImmediately: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
        }
    }
}
