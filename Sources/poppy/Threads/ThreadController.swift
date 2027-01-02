import Foundation

/// Threads: sessions a chat's agent starts with `poppy-thread`, each a Claude Code session
/// of its own, nested under the chat in the sidebar, reporting back when its turn ends
/// (DESIGN §9.19).
final class ThreadController {
    private weak var manager: PillManager?
    /// Report files wanted by running `poppy-thread` commands, by thread, since when.
    private var waiting: [UUID: [(url: URL, since: Date)]] = [:]
    /// Messages for threads that are busy, oldest first: each goes in when the turn before
    /// it ends, so its report is the answer to it and not to the earlier work.
    private var queued: [UUID: [(url: URL, text: String)]] = [:]
    private var timer: Timer?
    /// Runs instead of Claude, without the task (Poppy Dev's scripted tests).
    var testCommand: String?
    static let maxThreads = 8
    static let maxText = 100_000
    static let maxReport = 20_000
    /// Under the 10,000 characters at which Claude Code cuts a hook's output.
    static let maxNotes = 8_000
    /// A thread that hasn't taken its task by now is probably asking something no hook reports.
    static let startTimeout: TimeInterval = 90

    /// The instructions Claude gets at the start of a chat (`StatusHooks.threadsCommand`);
    /// nil without the bundled app.
    private(set) static var instructionsPath: String?
    /// The same for a parent chat, which gives work to threads without being asked.
    private(set) static var parentInstructionsPath: String?

    init(manager: PillManager) {
        self.manager = manager
        if manager.config.threads { Self.install() }
    }

    // MARK: Requests

    func handle(_ url: URL) {
        guard let data = try? Data(contentsOf: url), let request = try? JSONDecoder().decode(ThreadRequest.self, from: data) else {
            answer(url, .init(ok: false, message: "the request couldn't be read"))
            return
        }
        guard let manager, manager.config.threads else {
            answer(url, .init(ok: false, message: "threads are off in Poppy's config.json"))
            return
        }
        guard let chat = manager.allSessions.first(where: { $0.id.uuidString == request.session }), chat.parentID == nil else {
            answer(url, .init(ok: false, message: "this chat isn't open in Poppy, or is a thread itself"))
            return
        }
        appLog("threads: \(request.op) from \"\(chat.name)\"")
        let threads = manager.allSessions.filter { $0.parentID == chat.id }
        switch request.op {
        case "start":
            start(request, from: chat, count: threads.count, url)
            return
        case "list":
            answer(url, .init(ok: true, message: threads.isEmpty ? "no threads" : threads.map(Self.listing).joined(separator: "\n")))
            return
        case "notes", "save-notes":
            notes(request, of: chat, url)
            return
        default: break
        }
        guard let wanted = request.thread?.lowercased(), let thread = threads.first(where: { Self.shortID($0) == wanted }) else {
            answer(url, .init(ok: false, message: "no thread \(request.thread ?? "") in this chat; see 'list'"))
            return
        }
        switch request.op {
        case "send":
            guard !thread.exited, let text = request.text else {
                answer(url, .init(ok: false, message: "that thread's agent has exited"))
                return
            }
            let paused = thread.stopReport?.isPaused == true && thread.status != .working && thread.status != .waiting
            if !paused, Self.isBusy(thread) || waiting[thread.id] != nil {
                queued[thread.id, default: []].append((url, text))
                answer(url, .init(ok: true, message: "Thread \(Self.shortID(thread)) is \(Self.describe(thread)); it gets this next.",
                                  pid: ProcessInfo.processInfo.processIdentifier))
                startTimer()
            } else {
                deliver(text, to: thread)
                wait(for: thread, url, message: "Sent to thread \(Self.shortID(thread)).")
            }
        case "wait":
            if Self.isBusy(thread) {
                wait(for: thread, url, message: "Waiting for thread \(Self.shortID(thread)).")
            } else {
                Task { answer(url, .init(ok: true, message: await report(thread))) }
            }
        case "close":
            guard !Self.isBusy(thread) else {
                answer(url, .init(ok: false, message: "that thread is still \(Self.describe(thread))"))
                return
            }
            let name = thread.name
            manager.pills.first { $0.allSessions.contains { $0 === thread } }?.closeFinished(thread)
            answer(url, .init(ok: true, message: "Closed \"\(name)\". Its branch and folder are removed only if everything in them is merged."))
        default:
            answer(url, .init(ok: false, message: "unknown request"))
        }
    }

    /// A parent chat's notes: what it has to know after its conversation was compacted or
    /// cleared. Claude gets them back from the SessionStart hook.
    private func notes(_ request: ThreadRequest, of chat: TerminalSession, _ url: URL) {
        guard chat.isParentChat else {
            answer(url, .init(ok: false, message: "only a parent chat has notes"))
            return
        }
        guard request.op == "save-notes" else {
            let text = (try? String(contentsOf: chat.notesFile, encoding: .utf8)) ?? ""
            answer(url, .init(ok: true, message: text.isEmpty ? "no notes yet" : text))
            return
        }
        let text = request.text ?? ""
        guard !text.isEmpty, text.count <= Self.maxNotes else {
            answer(url, .init(ok: false, message: "not saved: the notes are \(text.count) characters, and can be 1 to \(Self.maxNotes). "
                              + "Drop what's finished or no longer matters."))
            return
        }
        do {
            try FileManager.default.createDirectory(at: TerminalSession.threadDirectory, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: chat.notesFile, options: .atomic)
            answer(url, .init(ok: true, message: "Notes saved."))
        } catch {
            answer(url, .init(ok: false, message: "the notes couldn't be saved: \(error.localizedDescription)"))
        }
    }

    private func start(_ request: ThreadRequest, from chat: TerminalSession, count: Int, _ url: URL) {
        guard count + starting < Self.maxThreads else {
            answer(url, .init(ok: false, message: "this chat already has \(Self.maxThreads) threads; close one first"))
            return
        }
        guard let title = request.title, let text = request.text, text.count <= Self.maxText else {
            answer(url, .init(ok: false, message: "the task is missing or too long"))
            return
        }
        let directory = chat.workingDirectory
        let here = request.here == true
        starting += 1
        Task {
            defer { starting -= 1 }
            let made = await Task.detached { Result { here ? nil : try ThreadWorktree.create(title: title, in: directory) } }.value
            let worktree: ThreadWorktree?
            switch made {
            case .success(let value): worktree = value
            case .failure(let error):
                answer(url, .init(ok: false, message: (error as? ThreadWorktree.Failure)?.message ?? "\(error)"))
                return
            }
            // The chat may have closed, or moved to another pill, while git ran.
            guard let manager, let pill = manager.pills.first(where: { $0.allSessions.contains { $0 === chat } }) else {
                answer(url, .init(ok: false, message: "the chat closed"))
                return
            }
            let command = testCommand ?? (Harness(command: chat.command) == .claude ? chat.command : manager.claudeCommand)
            guard let first = firstCommand(command, task: Self.task(text, worktree: worktree)) else {
                answer(url, .init(ok: false, message: "couldn't write the task"))
                return
            }
            let thread = pill.addThread(of: chat, command: command, startCommand: first, directory: worktree?.path ?? directory,
                                        name: title, branch: worktree?.branch, task: Self.excerpt(text))
            let place = worktree.map { "on branch \($0.branch), in \($0.path)" }
                ?? (here ? "in this folder" : "in this folder (not a git repository)")
            wait(for: thread, url, message: "Started thread \(Self.shortID(thread)) \"\(title)\" \(place).")
        }
    }
    private var starting = 0

    /// `command` with the task as its first message, read from a file (as Act on Selection does).
    private func firstCommand(_ command: String, task: String) -> String? {
        if testCommand != nil { return command }
        guard Attachments.prepareDirectory() else { return nil }
        let url = Attachments.directory.appendingPathComponent("thread-\(UUID().uuidString).txt")
        guard (try? Data(task.utf8).write(to: url)) != nil else { return nil }
        return StatusHooks.insertAfterExecutable(command, "\"$(cat \(ActController.quote(url.path)))\"")
    }

    static func task(_ text: String, worktree: ThreadWorktree?) -> String {
        let place = worktree.map {
            "You have your own git worktree on branch \($0.branch); stay in it. Commit your work on that branch unless the "
                + "project's instructions say not to commit. Don't push or merge."
        } ?? "You share your folder with that chat, and maybe other threads: change files only if the task asks for it."
        return """
        You're a thread: another Claude Code chat started you for the one task below. \(place) \
        Your last message goes back to that chat as your report, so end with what you did, what you checked and how it went \
        (tests, CI), the decisions that matter later, and anything left open or for the user to decide. Keep it short: no \
        diffs or long output, the chat gets the list of changed files with it.

        Task:
        \(text)
        """
    }

    // MARK: Reports

    private func wait(for thread: TerminalSession, _ url: URL, message: String) {
        waiting[thread.id, default: []].append((ThreadRequest.reportURL(for: url), Date()))
        answer(url, .init(ok: true, message: message, pid: ProcessInfo.processInfo.processIdentifier))
        startTimer()
    }

    private func deliver(_ text: String, to thread: TerminalSession) {
        thread.paste(String(text.prefix(Self.maxText)))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { thread.pressReturn() }  // after the paste lands
    }

    private func startTimer() {
        guard timer == nil else { return }
        // Ends no hook reports: the thread closed, its agent exited, or it never started.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkWaiting() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// A session's turn ended. Not yet its report if it's only pausing for background work.
    func turnEnded(_ thread: TerminalSession) {
        guard thread.parentID != nil, thread.stopReport?.isPaused != true else { return }
        // Taken now: a message sent while git runs below waits for its own report.
        if let requests = waiting.removeValue(forKey: thread.id) {
            Task {
                let reply = ThreadRequest.Reply(ok: true, message: await report(thread))
                for request in requests { Self.write(reply, to: request.url) }
            }
        }
        guard let next = queued[thread.id]?.first else { return }
        queued[thread.id]?.removeFirst()
        if queued[thread.id]?.isEmpty == true { queued[thread.id] = nil }
        waiting[thread.id] = [(ThreadRequest.reportURL(for: next.url), Date())]
        // The hook runs just before the agent is back at its prompt.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.deliver(next.text, to: thread) }
    }

    private func checkWaiting() {
        for id in Set(waiting.keys).union(queued.keys) {
            let requests = waiting[id] ?? []
            guard let thread = manager?.allSessions.first(where: { $0.id == id }) else {
                finish(id, .init(ok: false, message: "The user closed the thread."))
                continue
            }
            // A paused thread can go on and end without a status change (no prompt or tool use).
            if thread.status == .done || thread.status == .idle, let report = thread.stopReport, !report.isPaused,
               let date = thread.stopReportDate, let since = requests.map(\.since).min(), date > since {
                turnEnded(thread)
            } else if requests.isEmpty, !thread.exited, !Self.isBusy(thread) {
                turnEnded(thread)  // free, with only queued messages
            } else if thread.exited {
                finish(id, .init(ok: false, message: "The thread's agent exited. The user can restart it in Poppy."))
            } else if thread.conversationID == nil, thread.status == .idle, testCommand == nil,
                      let since = requests.map(\.since).min(), Date().timeIntervalSince(since) > Self.startTimeout {
                finish(id, .init(ok: false, message: "Thread \(Self.shortID(thread)) hasn't started on its task. It may be asking "
                                 + "the user something, like whether to trust the folder: ask them to open it in Poppy, then use 'wait'."))
            }
        }
        if waiting.isEmpty, queued.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    private func finish(_ id: UUID, _ reply: ThreadRequest.Reply) {
        for request in waiting.removeValue(forKey: id) ?? [] { Self.write(reply, to: request.url) }
        for request in queued.removeValue(forKey: id) ?? [] { Self.write(reply, to: ThreadRequest.reportURL(for: request.url)) }
    }

    private func report(_ thread: TerminalSession) async -> String {
        let worktree = thread.worktree
        let text = thread.stopReport?.message ?? thread.savedReport.map {  // before the next turn replaces it
            "(Its last report from before its agent restarted. A turn that was running then was cut off: `send` it a message "
                + "to go on.)\n\n" + $0.message
        } ?? "(no report yet)"
        let summary = await Task.detached { worktree?.summary }.value
        let cut = text.count > Self.maxReport ? String(text.prefix(Self.maxReport)) + "\n[cut; the rest is in the thread]" : text
        return (["Thread \(Self.shortID(thread)) \"\(thread.name)\":", summary].compactMap { $0 } + ["", cut]).joined(separator: "\n")
    }

    /// The thread's row was closed: its worktree goes too if that loses nothing.
    func closed(_ thread: TerminalSession) {
        if thread.parentID != nil { thread.removeThreadFiles() }
        guard let worktree = thread.worktree else { return }
        Task.detached {
            try? await Task.sleep(for: .seconds(2))  // its agent is still leaving the folder
            let removed = worktree.removeIfMerged()
            await MainActor.run { appLog("threads: \(worktree.branch) \(removed ? "removed, all merged" : "kept, it has unmerged work")") }
        }
    }

    private func answer(_ request: URL, _ reply: ThreadRequest.Reply) {
        Self.write(reply, to: ThreadRequest.replyURL(for: request))
    }

    private static func write(_ reply: ThreadRequest.Reply, to url: URL) {
        do { try JSONEncoder().encode(reply).write(to: url, options: .atomic) } catch {
            appLog("threads: could not write \(url.lastPathComponent): \(error)")
        }
    }

    static func shortID(_ session: TerminalSession) -> String { session.id.uuidString.prefix(4).lowercased() }

    /// Working, asking the user, or paused for background work.
    static func isBusy(_ thread: TerminalSession) -> Bool {
        !thread.exited && (thread.status == .working || thread.status == .waiting || thread.stopReport?.isPaused == true)
    }

    private static func describe(_ thread: TerminalSession) -> String {
        if thread.exited { return "exited" }
        if thread.stopReport?.isPaused == true { return "working" }
        return switch thread.status {
        case .working: "working"
        case .waiting: "waiting for the user"
        case .done, .idle: "finished"
        }
    }

    /// A thread in `list`: enough to tell whether new work belongs to it.
    private static func listing(_ thread: TerminalSession) -> String {
        let compactions = thread.compactions
        var lines = ["\(shortID(thread))  \(describe(thread))  \(thread.name)" + (thread.branch.map { "  (\($0))" } ?? "")
            + (compactions > 0 ? "  compacted \(compactions)x" : "")]
        if let task = thread.threadTask { lines.append("      task: \(task)") }
        if let report = thread.savedReport?.message { lines.append("      last report: \(excerpt(report))") }
        return lines.joined(separator: "\n")
    }

    /// The start of `text` on one line.
    static func excerpt(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 300 ? line.prefix(300) + "…" : line
    }

    // MARK: The tool and its instructions

    /// `<config dir>/bin/poppy-thread`, and the text telling Claude about it.
    private static func install() {
        guard let tool = ActController.installTool("poppy-thread", flag: ThreadClient.flag, purpose: "threads") else { return }
        instructionsPath = write(instructions(tool: tool), to: "poppy-thread.txt")
        parentInstructionsPath = write(instructions(tool: tool, parent: true), to: "poppy-thread-parent.txt")
    }

    private static func write(_ text: String, to name: String) -> String? {
        let url = ConfigPaths.directory.appendingPathComponent("bin/\(name)")
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            return url.path
        } catch {
            appLog("threads: could not write \(url.path): \(error)")
            return nil
        }
    }

    private static let onRequest = """
        This chat runs in Poppy, which can run threads: separate Claude Code sessions working in parallel, shown under this \
        chat in Poppy's sidebar. Start them only when the user asks for threads or for work to be split up or done in \
        parallel: each one uses their plan like a chat of its own.
        """

    private static let byDefault = """
        This is a parent chat in Poppy: the user opened it to plan and direct work that threads carry out. Threads are \
        separate Claude Code sessions, shown under this chat in Poppy's sidebar. The user has already agreed to them by \
        opening this kind of chat, so start them without being asked and without asking first.

        - Answer quick questions yourself, also about a subject a thread has worked on: when the answer is in this chat, in a \
        thread's report, or a short look away (a search, a file or two). Don't start or message a thread for those.
        - Don't do the work yourself. Every change to files, however small, every build or test run, and every review or \
        investigation that takes more than that short look goes to a thread. If a look turns out not to be enough, stop and \
        hand it over. Planning, and checking and merging finished work, are yours.
        - Reuse a thread while its work is open. Until its branch is merged, work on its subject goes to it with `send`, even \
        if the user doesn't name it: fixes, changes of mind, tests for its work, acting on what it found. Pass on what the \
        user said, plus anything from this chat it hasn't seen, including what you answered yourself. A busy thread can be \
        sent to as well; it takes the message when it's done.
        - Then retire it. Long threads get slow, costly and forgetful. Once its work is merged or done with, or `list` shows \
        it was compacted 2 times or more, give further work on its subject to a new thread. Put a handoff in the task: what \
        was done, the decisions and why, the files that matter, what's left. If its branch isn't merged, have the new thread \
        start by merging that branch into its own. Close a thread once its work is merged, or handed over and the new thread \
        has that branch.
        - Before every `start`, compare the request with your threads (run `list` unless you're sure of them). A request \
        with several subjects is split: each part to the thread with that work open, or a new one. Don't split a single \
        subject over several threads, or give a thread a new subject.
        - Keep notes: this chat gets compacted too, and the user may clear it. `notes --save` replaces your notes (at most \
        \(maxNotes) characters), and you get them back after that. Save them when something changes that you'd need to go on \
        without this conversation: the goal, the user's decisions and preferences with the reasons, what each thread is for \
        and where it stands, what's merged, what's open or waiting on the user. Rewrite them whole, and drop what's \
        finished. Don't put passwords or keys in them.
        - Give threads a worktree even if they only read at first, so the same thread can make changes later. Use `--here` \
        only when the subject is the uncommitted changes in this folder. If such a thread's subject then needs changes to \
        committed files, start one with a worktree and put the findings in its task.
        - Say which thread you gave something to.
        - If the request is unclear in a way that changes the task, ask before starting.
        - After starting threads, say in a line or two what each is doing and end your turn, so the user can go on talking \
        to you. When one reports, check it, tell the user the outcome and what they need to decide, and offer to merge it.
        - Check lightly, since what you read fills this chat: the report, its list of changed files, and the result of its \
        tests or CI. Open the diff only of files where something looks wrong, risky or unexplained; for a full review, ask \
        a thread.
        """

    private static func notesUsage(_ tool: String) -> String {
        """
        \(tool) notes --save <<'EOF'   (not in the background; without --save it prints them)
        the notes
        EOF
        """
    }

    static func instructions(tool: String, parent: Bool = false) -> String {
        """
        \(parent ? byDefault : onRequest)

        Run these with Bash. `start`, `send` and `wait` end when the thread's turn ends and print its report, so always run \
        them with run_in_background and carry on; you're told when each finishes.
        \(tool) start "short title" <<'EOF'
        the task
        EOF
        \(tool) send <id> <<'EOF'   (a follow-up to a thread that reported)
        \(tool) wait <id>   |   \(tool) list   |   \(tool) close <id>\(parent ? "\n" + notesUsage(tool) : "")

        - A thread sees nothing of this chat: write the task so it stands alone, with files, constraints and how to check it.
        - Each thread gets its own git worktree and branch from the last commit; uncommitted changes aren't in it. \
        `start --here "title"` works in this folder instead\(parent ? "" : ", for read-only tasks").
        - Give threads tasks that don't touch the same files.
        - \(parent ? "" : "When one reports, look at its branch before relying on it, and tell the user the outcome. ")\
        Don't merge unless they ask. Close threads whose work is merged or not needed; there can be \(maxThreads).
        - Threads ask the user for permissions in their own terminal; Poppy marks those orange.

        """
    }
}
