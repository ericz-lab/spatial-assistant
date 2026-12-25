// Starts the bun state server if nothing answers on the port, like Slice does.
//
// - Repo path: UserDefaults "RepoPath", else Info.plist "RoomRepoPath" (filled at build time).
// - Bun: UserDefaults "BunPath", else ~/.bun/bin/bun, /opt/homebrew/bin/bun, /usr/local/bin/bun.
// - Port: UserDefaults "ServerPort", else 4517.
// If something already answers GET /health on the port, the app uses it and never stops it.
// A server this app started is stopped when the app quits.

import Foundation
import Observation

@MainActor
@Observable
final class ServerManager {
    enum Phase: Equatable {
        case checking
        case starting
        /// Running; `ownedByApp` says whether this app started it.
        case running(ownedByApp: Bool)
        case failed(String)
    }

    private(set) var phase: Phase = .checking
    /// The last lines bun printed (stdout and stderr), newest last.
    private(set) var output: [String] = []

    let port: Int
    let repoPath: String
    let bunPath: String?

    private var process: Process?
    private var startedPID: Int32?
    private var monitor: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        let p = d.integer(forKey: "ServerPort")
        port = (1...65535).contains(p) ? p : 4517
        let plistRepo = Bundle.main.object(forInfoDictionaryKey: "RoomRepoPath") as? String
        let repo = d.string(forKey: "RepoPath").flatMap { $0.isEmpty ? nil : $0 } ?? plistRepo ?? FileManager.default.currentDirectoryPath
        repoPath = (repo as NSString).expandingTildeInPath.standardizedPath
        bunPath = Self.findBun(override: d.string(forKey: "BunPath"))
    }

    var statusText: String {
        switch phase {
        case .checking: "Server: checking port \(port)…"
        case .starting: "Server: starting bun…"
        case .running(true): "Server: running (started by this app, pid \(startedPID.map(String.init) ?? "?"))"
        case .running(false): "Server: running (already on port \(port))"
        case .failed(let why): "Server: failed — \(why)"
        }
    }

    var healthURL: URL { URL(string: "http://127.0.0.1:\(port)/health")! }
    var webSocketURL: URL { URL(string: "ws://localhost:\(port)/ws?role=console")! }

    static func findBun(override: String?) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let o = override, !o.isEmpty { candidates.append((o as NSString).expandingTildeInPath) }
        candidates += [
            (NSHomeDirectory() as NSString).appendingPathComponent(".bun/bin/bun"),
            "/opt/homebrew/bin/bun",
            "/usr/local/bin/bun",
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    /// Check the port; start bun if nobody answers. Safe to call again (Retry).
    func start() async {
        if case .running = phase, process?.isRunning ?? true { return }
        phase = .checking
        if await healthy() {
            log("server already answering on port \(port); using it")
            phase = .running(ownedByApp: false)
            watchExternal()
            return
        }
        guard let bun = bunPath else {
            phase = .failed("bun not found in ~/.bun/bin, /opt/homebrew/bin or /usr/local/bin (set the BunPath default)")
            return
        }
        let entry = (repoPath as NSString).appendingPathComponent("server/index.ts")
        guard FileManager.default.fileExists(atPath: entry) else {
            phase = .failed("no server/index.ts in \(repoPath) (set the RepoPath default)")
            return
        }
        phase = .starting
        output = []
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bun)
        p.arguments = ["server/index.ts"]
        p.currentDirectoryURL = URL(fileURLWithPath: repoPath)
        var env = ProcessInfo.processInfo.environment
        env["PORT"] = String(port)
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.append(text) }
        }
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor in self?.childExited(code: code) }
        }
        do {
            try p.run()
        } catch {
            phase = .failed("could not run \(bun): \(error.localizedDescription)")
            return
        }
        process = p
        startedPID = p.processIdentifier
        log("started bun pid \(p.processIdentifier) in \(repoPath) on port \(port)")
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(200))
            guard p.isRunning else { return } // childExited set .failed
            if await healthy() {
                phase = .running(ownedByApp: true)
                log("server is up")
                return
            }
        }
        phase = .failed("bun did not answer on port \(port) within 10 s")
    }

    /// Stop the child if this app started it (called on quit).
    func stopOwnedServer() {
        monitor?.cancel()
        guard let p = process, p.isRunning else { return }
        log("stopping bun pid \(p.processIdentifier)")
        p.terminationHandler = nil
        p.terminate()
        let deadline = Date().addingTimeInterval(2)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        process = nil
    }

    private func childExited(code: Int32) {
        process = nil
        let tail = output.suffix(3).joined(separator: " / ")
        phase = .failed("bun exited with code \(code)" + (tail.isEmpty ? "" : ": \(tail)"))
        log("bun exited with code \(code)")
    }

    /// Notice when an external server goes away, so the status says so.
    private func watchExternal() {
        monitor?.cancel()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                if case .running(false) = self.phase, !(await self.healthy()) {
                    self.phase = .failed("the server on port \(self.port) stopped answering")
                    return
                }
            }
        }
    }

    private func append(_ text: String) {
        for line in text.split(whereSeparator: \.isNewline) where !line.isEmpty {
            output.append(String(line))
            print("[bun] \(line)")
        }
        if output.count > 40 { output.removeFirst(output.count - 40) }
    }

    private func healthy() async -> Bool {
        var req = URLRequest(url: healthURL)
        req.timeoutInterval = 0.8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return String(data: data, encoding: .utf8)?.contains("\"ok\"") ?? false
    }

    func log(_ s: String) {
        print("RoomConsole: \(s)")
        fflush(stdout)
    }
}

private extension String {
    var standardizedPath: String { (self as NSString).standardizingPath }
}
