import Foundation

/// Runs the bundled `llama-server` for one model on a private localhost port.
final class LlamaServer: @unchecked Sendable {
    let port: Int
    let apiKey = UUID().uuidString
    private let process = Process()
    private let lifeline = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var recentLog: [String] = []

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    static var executableURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/llama/llama-server")
    }

    init(modelURL: URL, contextSize: Int) throws {
        port = try Self.freePort()
        // The shell stops the server if this app goes away for any reason: when the app
        // dies, its end of the pipe closes and `read` returns.
        let supervisor = """
        "$0" "$@" & server=$!
        exec 3<&0
        (read -r _ <&3; kill "$server" 2>/dev/null) & watcher=$!
        trap 'kill "$server" 2>/dev/null' TERM INT
        wait "$server"; status=$?
        kill "$watcher" 2>/dev/null
        exit $status
        """
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", supervisor, Self.executableURL.path,
            "--model", modelURL.path,
            "--host", "127.0.0.1",
            "--port", String(port),
            "--ctx-size", String(contextSize),
            "--parallel", "1",
            "--cache-ram", "0",
            "--no-ui",
            "--offline",
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["LLAMA_API_KEY"] = apiKey
        process.environment = environment
        process.standardInput = lifeline
        process.standardOutput = output
        process.standardError = output
    }

    /// Starts the process and returns once `/health` reports that the model is loaded.
    func start() async throws {
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                self?.record(String(decoding: data, as: UTF8.self))
            }
        }
        do {
            try process.run()
        } catch {
            throw BackendError("The model engine inside Incipit could not be started.")
        }

        let health = baseURL.appendingPathComponent("health")
        let deadline = Date().addingTimeInterval(300)
        while Date() < deadline {
            try Task.checkCancellation()
            guard process.isRunning else {
                throw BackendError(loadFailureMessage())
            }
            if let (_, response) = try? await URLSession.shared.data(from: health),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                return
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        stop()
        throw BackendError("The model took too long to load.")
    }

    var isRunning: Bool { process.isRunning }

    func stop() {
        try? lifeline.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    private func record(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        recentLog += text.split(separator: "\n").map(String.init)
        if recentLog.count > 60 { recentLog.removeFirst(recentLog.count - 60) }
    }

    private func loadFailureMessage() -> String {
        lock.lock()
        let log = recentLog.joined(separator: "\n").lowercased()
        lock.unlock()
        NSLog("llama-server exited while loading:\n%@", log)
        if log.contains("unknown model architecture") {
            return "This model uses an architecture that Incipit cannot run."
        }
        if log.contains("failed to allocate") || log.contains("out of memory") {
            return "There is not enough memory to load this model. Try a smaller one."
        }
        return "The model could not be loaded. The file may be damaged or incomplete."
    }

    private static func freePort() throws -> Int {
        let failure = BackendError("No free network port was available to start the model engine.")
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw failure }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard bound else { throw failure }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}
