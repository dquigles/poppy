import Foundation

/// What `poppy-thread` asks the app, and the app's answers (DESIGN §9.19).
nonisolated struct ThreadRequest: Codable, Sendable {
    /// The asking session (`POPPY_SESSION`).
    var session: String
    var op: String
    var title: String?
    var text: String?
    /// The thread's id, for everything but `start` and `list`.
    var thread: String?
    /// In the chat's own folder instead of a worktree.
    var here: Bool?

    nonisolated struct Reply: Codable, Sendable {
        var ok: Bool
        var message: String
        /// Poppy's pid when a report will follow in `reportURL`.
        var pid: Int32?
    }

    static let filePrefix = "thread-"

    /// Written by `poppy-thread` in the same private folder as the `poppy` command's requests.
    static func isRequestFile(_ url: URL) -> Bool {
        url.isFileURL
            && url.deletingLastPathComponent().resolvingSymlinksInPath().path
                == LaunchRequest.directoryURL.resolvingSymlinksInPath().path
            && url.lastPathComponent.hasPrefix(filePrefix)
            && url.pathExtension == LaunchRequest.fileExtension
    }

    static func replyURL(for request: URL) -> URL { request.appendingPathExtension("reply") }
    static func reportURL(for request: URL) -> URL { request.appendingPathExtension("report") }
}

/// `poppy-thread`: how a chat's agent starts threads and gets their reports. Poppy's own
/// binary started with `--thread`. `start`, `send` and `wait` run until the thread's turn
/// ends and print its report, so an agent runs them in the background and is told when
/// they finish (DESIGN §9.19).
nonisolated enum ThreadClient {
    static let flag = "--thread"
    static let replyTimeout: TimeInterval = 60

    static let usage = """
    Usage: poppy-thread start [--here] "title"   (the task on stdin)
           poppy-thread send <id>                (the message on stdin)
           poppy-thread wait <id>
           poppy-thread list
           poppy-thread close <id>
           poppy-thread notes [--save]           (a parent chat's notes; the new ones on stdin)
    """

    static func run(_ arguments: [String]) -> Int32 {
        guard let session = ProcessInfo.processInfo.environment["POPPY_SESSION"], !session.isEmpty else {
            return fail("only works in a chat running in Poppy")
        }
        guard var request = parse(arguments, session: session) else { return fail(usage) }
        if let input = ["start": "task", "send": "message", "save-notes": "notes"][request.op] {
            guard isatty(0) == 0 else { return fail("give the \(input) on stdin") }
            request.text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard request.text?.isEmpty == false else { return fail("nothing on stdin") }
        }
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return fail("needs the bundled app") }

        let file = LaunchRequest.directoryURL.appendingPathComponent(ThreadRequest.filePrefix + UUID().uuidString)
            .appendingPathExtension(LaunchRequest.fileExtension)
        let (reply, report) = (ThreadRequest.replyURL(for: file), ThreadRequest.reportURL(for: file))
        defer { for url in [file, reply, report] { try? FileManager.default.removeItem(at: url) } }
        guard let data = try? JSONEncoder().encode(request),
              FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            return fail("could not write \(file.path)")
        }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-a", bundle.path, file.path]
        do {
            try open.run()
            open.waitUntilExit()
        } catch {
            return fail("could not reach Poppy: \(error.localizedDescription)")
        }

        let deadline = Date().addingTimeInterval(replyTimeout)
        while !FileManager.default.fileExists(atPath: reply.path) {
            guard Date() < deadline else { return fail("Poppy didn't answer within \(Int(replyTimeout)) s") }
            usleep(100_000)
        }
        guard let answer = read(reply) else { return fail("Poppy's answer couldn't be read") }
        guard answer.ok else { return fail(answer.message) }
        print(answer.message)
        guard let pid = answer.pid else { return 0 }
        fflush(stdout)
        while !FileManager.default.fileExists(atPath: report.path) {
            if kill(pid, 0) != 0, errno == ESRCH {
                return fail("Poppy quit. The thread's conversation comes back when Poppy reopens; 'send' it a message to go on.")
            }
            usleep(500_000)
        }
        guard let result = read(report) else { return fail("the report couldn't be read") }
        print("\n" + result.message)
        return result.ok ? 0 : 1
    }

    static func parse(_ arguments: [String], session: String) -> ThreadRequest? {
        guard let op = arguments.first else { return nil }
        var rest = Array(arguments.dropFirst())
        var request = ThreadRequest(session: session, op: op)
        switch op {
        case "start":
            if let flag = rest.firstIndex(of: "--here") {
                rest.remove(at: flag)
                request.here = true
            }
            guard rest.count == 1, !rest[0].hasPrefix("-"),
                  !rest[0].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            request.title = rest[0]
        case "send", "wait", "close":
            guard rest.count == 1 else { return nil }
            request.thread = rest[0]
        case "list":
            guard rest.isEmpty else { return nil }
        case "notes":
            guard rest.isEmpty || rest == ["--save"] else { return nil }
            if !rest.isEmpty { request.op = "save-notes" }
        default: return nil
        }
        return request
    }

    private static func read(_ url: URL) -> ThreadRequest.Reply? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ThreadRequest.Reply.self, from: $0) }
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data("poppy-thread: \(message)\n".utf8))
        return 1
    }
}
