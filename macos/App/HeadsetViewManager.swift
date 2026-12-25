// The "Headset view" panel's back end: starts UxPlay (an AirPlay receiver) so
// Vision Pro's "Mirror My View" lands in this window instead of UxPlay's own.
//
// UxPlay's mirror pipeline is `appsrc ! … decoder ! videoconvert ! videoscale ! <-vs>`;
// our -vs turns that into JPEG frames on a local TCP port, which MJPEGClient reads:
//   videoconvert ! videoscale ! video/x-raw,width=960,pixel-aspect-ratio=1/1
//     ! jpegenc quality=70 ! multipartmux boundary=frame ! tcpserversink host=127.0.0.1 port=<port>
// (UxPlay appends " sync=false", which lands on tcpserversink.)
//
// - Binary: UserDefaults "UxPlayPath", else ~/.local/bin/uxplay, /opt/homebrew/bin/uxplay, /usr/local/bin/uxplay.
// - Port: UserDefaults "HeadsetViewPort", else 4518.
// - Something already listening on the port, or a uxplay already running with our
//   pipeline: use it, never stop it. Another uxplay (its own window): say so, don't start a second.
// - The uxplay this app started is stopped on quit: one SIGINT, then SIGKILL after 2 s.

import Darwin
import Foundation
import Observation

@MainActor
@Observable
final class HeadsetViewManager {
    enum Phase: Equatable {
        case idle
        case notInstalled
        /// A uxplay without our pipeline is running (it shows its own window).
        case otherReceiver(pid: Int32)
        case starting(since: Date)
        /// The receiver is up; `ownedByApp` says whether this app started it.
        case ready(ownedByApp: Bool)
        case failed(String)
    }

    static let receiverName = "Room View"

    private(set) var phase: Phase = .idle
    /// The last lines uxplay printed, newest last.
    private(set) var output: [String] = []
    private(set) var frame: HeadsetFrame?
    private(set) var lastFrameAt: Date?
    private(set) var fps: Double = 0
    /// uxplay said a client started mirroring (cleared when it reports the client gone or the frame socket closes).
    private(set) var mirroring = false
    /// "Apple Vision Pro" etc., from uxplay's "connection request from …" line.
    private(set) var clientName: String?
    /// Ticks once a second so time-based status text ("no new frame for 5 s") updates.
    private(set) var now = Date()
    /// UI: show the picture large next to the grid.
    var enlarged = false

    let port: Int
    let uxplayPath: String?

    private let client: MJPEGClient
    private var process: Process?
    private var startedPID: Int32?
    private var ptySource: DispatchSourceRead?
    private var frameTimes: [Date] = []
    private var ticker: Task<Void, Never>?
    private var startTimeout: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        let p = d.integer(forKey: "HeadsetViewPort")
        port = (1...65535).contains(p) ? p : 4518
        uxplayPath = Self.findUxPlay(override: d.string(forKey: "UxPlayPath"))
        client = MJPEGClient(port: port)
        client.onFrame = { [weak self] f in self?.received(f) }
        client.onConnection = { [weak self] open in self?.streamSocket(open: open) }
    }

    static func findUxPlay(override: String?) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let o = override, !o.isEmpty { candidates.append((o as NSString).expandingTildeInPath) }
        candidates += [
            (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin/uxplay"),
            "/opt/homebrew/bin/uxplay",
            "/usr/local/bin/uxplay",
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    var videoSinkPipeline: String {
        "videoconvert ! videoscale ! video/x-raw,width=960,pixel-aspect-ratio=1/1 ! jpegenc quality=70"
            + " ! multipartmux boundary=frame ! tcpserversink host=127.0.0.1 port=\(port)"
    }

    var arguments: [String] {
        // "-nc no": on macOS UxPlay defaults to -nc, which rebuilds the video pipeline only
        // after the first mirroring stop, so from the third session on no frames arrive.
        // "-nc no" rebuilds it after every stop; -nc works around closing a window we don't have.
        ["-n", Self.receiverName, "-nh", "-as", "0", "-nc", "no", "-vs", videoSinkPipeline]
    }

    var isLive: Bool {
        guard let t = lastFrameAt else { return false }
        return now.timeIntervalSince(t) < 2
    }

    var canRetry: Bool {
        switch phase {
        case .failed, .otherReceiver: true
        default: false
        }
    }

    // MARK: status text

    var statusText: String {
        switch phase {
        case .idle:
            return "Headset view: off"
        case .notInstalled:
            return "uxplay not installed (see agent/README.md)"
        case .otherReceiver(let pid):
            return "Another uxplay (pid \(pid)) is running in its own window — quit it, then Retry"
        case .starting(let since):
            let s = max(0, Int(now.timeIntervalSince(since)))
            return "Starting receiver… \(s) s (the first start can take about 30 s)"
        case .failed(let why):
            return "Receiver failed — \(why)"
        case .ready:
            if isLive, let f = frame {
                return "Live · \(f.image.width)×\(f.image.height) · \(Int(fps.rounded())) fps"
            }
            let howTo = "on Vision Pro: Control Center → Mirror My View → \(Self.receiverName)"
            if let t = lastFrameAt {
                return "No new picture for \(Int(now.timeIntervalSince(t))) s — \(howTo)"
            }
            if mirroring {
                return "Headset connected\(clientName.map { " (\($0))" } ?? "") — waiting for picture…"
            }
            return "Waiting for headset — \(howTo)"
        }
    }

    // MARK: start / stop

    /// Find or start the receiver and begin reading frames. Safe to call again (Retry).
    func start() async {
        if let p = process, p.isRunning { return }
        startTicker()
        let port = port
        if await Task.detached(operation: { Self.isListening(port: port) }).value {
            log("headset view: something already listens on port \(port); using it")
            phase = .ready(ownedByApp: false)
            client.start()
            return
        }
        guard let uxplay = uxplayPath else {
            phase = .notInstalled
            return
        }
        let marker = "port=\(port)"
        let others = await Task.detached(operation: { Self.runningUxPlays() }).value
        if let ours = others.first(where: { $0.command.contains("tcpserversink") && $0.command.contains(marker) }) {
            log("headset view: uxplay pid \(ours.pid) already runs with our pipeline; using it")
            phase = .ready(ownedByApp: false)
            client.start()
            return
        }
        if let other = others.first {
            log("headset view: another uxplay (pid \(other.pid)) is running: \(other.command)")
            phase = .otherReceiver(pid: other.pid)
            return
        }
        launch(uxplay)
    }

    func retry() {
        stopOwnedReceiver()
        phase = .idle
        Task { await start() }
    }

    /// Stop the uxplay this app started (called on quit). One SIGINT — the Ctrl-C
    /// path, which quits UxPlay's main loop and runs its normal cleanup — then
    /// SIGKILL if it is still there after 2 s. No second signal: during cleanup
    /// UxPlay's plain CtrlHandler is installed and would run cleanup() again.
    func stopOwnedReceiver() {
        client.stop()
        startTimeout?.cancel()
        guard let p = process else { return }
        process = nil
        p.terminationHandler = nil
        if p.isRunning {
            log("stopping uxplay pid \(p.processIdentifier)")
            kill(p.processIdentifier, SIGINT)
            let deadline = Date().addingTimeInterval(2)
            while p.isRunning && Date() < deadline { usleep(20_000) }
            if p.isRunning {
                log("uxplay did not exit after SIGINT; sending SIGKILL")
                kill(p.processIdentifier, SIGKILL)
            }
        }
        ptySource?.cancel()
        ptySource = nil
    }

    private func launch(_ uxplay: String) {
        output = []
        mirroring = false
        clientName = nil
        // A pseudo-terminal, not a pipe: UxPlay prints with printf, which is
        // block-buffered into a pipe, so its status lines would arrive late.
        guard let (master, slave) = Self.openPTY() else {
            phase = .failed("could not open a pseudo-terminal for uxplay's output")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: uxplay)
        p.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        // Launched from Finder the PATH is minimal; UxPlay and GStreamer come from Homebrew.
        let path = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + path
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let slaveHandle = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
        p.standardOutput = slaveHandle
        p.standardError = slaveHandle
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            let reason = proc.terminationReason
            Task { @MainActor in self?.childExited(code: code, signaled: reason == .uncaughtSignal) }
        }
        do {
            try p.run()
        } catch {
            close(slave); close(master)
            phase = .failed("could not run \(uxplay): \(error.localizedDescription)")
            return
        }
        close(slave) // the child has its own copy; reads on master end with EIO when it exits
        readOutput(master)
        process = p
        startedPID = p.processIdentifier
        phase = .starting(since: Date())
        log("started uxplay pid \(p.processIdentifier): \(uxplay) \(arguments.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " "))")
        client.start() // keeps retrying until tcpserversink listens (while mirroring)
        startTimeout?.cancel()
        startTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            guard let self, !Task.isCancelled, case .starting = self.phase else { return }
            self.phase = .failed("no \"Initialized server socket(s)\" from uxplay within 120 s" + self.lastLineSuffix)
        }
    }

    private var lastLineSuffix: String {
        output.last.map { ": \($0)" } ?? ""
    }

    private func childExited(code: Int32, signaled: Bool) {
        process = nil
        startTimeout?.cancel()
        mirroring = false
        let how = signaled ? "was killed by signal \(code)" : "exited with code \(code)"
        phase = .failed("uxplay \(how)" + lastLineSuffix)
        log("uxplay \(how)")
    }

    // MARK: uxplay output

    private func readOutput(_ fd: Int32) {
        ptySource = Self.makeLineReader(fd: fd) { [weak self] lines in
            Task { @MainActor in self?.handle(lines) }
        }
    }

    /// Nonisolated on purpose: a handler closure made inside a @MainActor method
    /// would be main-actor isolated, and Swift 6 traps when it runs on the read queue.
    nonisolated private static func makeLineReader(fd: Int32, onLines: @escaping @Sendable ([String]) -> Void) -> DispatchSourceRead {
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "RoomConsole.uxplay.out"))
        let splitter = LineSplitter()
        src.setEventHandler { [weak src] in
            var buf = [UInt8](repeating: 0, count: 4096)
            let n = read(fd, &buf, buf.count)
            guard n > 0 else { src?.cancel(); return }
            let lines = splitter.feed(buf[0..<n])
            if !lines.isEmpty { onLines(lines) }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        return src
    }

    private func handle(_ lines: [String]) {
        for line in lines {
            print("[uxplay] \(line)")
            output.append(line)
            if line.contains("Initialized server socket(s)"), case .starting = phase {
                phase = .ready(ownedByApp: true)
                startTimeout?.cancel()
                log("uxplay is ready: AirPlay receiver \"\(Self.receiverName)\"")
            }
            if let r = line.range(of: "connection request from ") {
                var name = String(line[r.upperBound...])
                if let cut = name.range(of: " with deviceID") { name = String(name[..<cut.lowerBound]) }
                clientName = name.trimmingCharacters(in: .whitespaces)
            }
            if line.contains("raop_rtp_mirror starting mirroring") { mirroring = true }
            if line.contains("tcp socket was closed by client") || line.contains("lost connection with client") {
                mirroring = false
            }
        }
        fflush(stdout)
        if output.count > 40 { output.removeFirst(output.count - 40) }
    }

    // MARK: frames

    private func received(_ f: HeadsetFrame) {
        let t = Date()
        frame = f
        lastFrameAt = t
        now = t
        frameTimes.append(t)
        frameTimes.removeAll { t.timeIntervalSince($0) > 2 }
        if let first = frameTimes.first, frameTimes.count > 1 {
            fps = Double(frameTimes.count - 1) / max(t.timeIntervalSince(first), 0.001)
        }
    }

    private func streamSocket(open: Bool) {
        // The frame socket closing after it was open means UxPlay tore its pipeline
        // down, i.e. mirroring stopped. Opening says nothing (tcpserversink may
        // listen before any headset connects), nor does a refused connect.
        if !open && streamOpen { mirroring = false }
        streamOpen = open
    }

    private var streamOpen = false

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                self.now = Date()
            }
        }
    }

    // MARK: helpers

    nonisolated static func isListening(port: Int) -> Bool {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return r == 0
    }

    struct RunningProcess: Sendable {
        let pid: Int32
        let command: String
    }

    /// Other uxplay processes (by executable name), with their command lines.
    nonisolated static func runningUxPlays() -> [RunningProcess] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axww", "-o", "pid=,comm=,args="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let me = getpid()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 2, let pid = Int32(parts[0]), pid != me,
                  (String(parts[1]) as NSString).lastPathComponent == "uxplay" else { return nil }
            return RunningProcess(pid: pid, command: (parts.count > 2 ? String(parts[2]) : String(parts[1])).trimmingCharacters(in: .whitespaces))
        }
    }

    nonisolated static func openPTY() -> (master: Int32, slave: Int32)? {
        let m = posix_openpt(O_RDWR | O_NOCTTY)
        guard m >= 0 else { return nil }
        guard grantpt(m) == 0, unlockpt(m) == 0, let name = ptsname(m) else { close(m); return nil }
        let s = open(name, O_RDWR | O_NOCTTY)
        guard s >= 0 else { close(m); return nil }
        return (m, s)
    }

    func log(_ s: String) {
        print("RoomConsole: \(s)")
        fflush(stdout)
    }
}

/// Splits terminal output into lines (handles "\r\n" from the pty). Used on one queue only.
private final class LineSplitter: @unchecked Sendable {
    private var pending: [UInt8] = []

    func feed(_ bytes: ArraySlice<UInt8>) -> [String] {
        pending.append(contentsOf: bytes)
        var lines: [String] = []
        while let i = pending.firstIndex(of: 0x0A) {
            var line = pending[..<i]
            if line.last == 0x0D { line = line.dropLast() }
            let s = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { lines.append(s) }
            pending.removeSubrange(...i)
        }
        if pending.count > 16_384 { pending.removeAll() }
        return lines
    }
}
