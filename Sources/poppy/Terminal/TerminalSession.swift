import AppKit
@preconcurrency import SwiftTerm

/// One agent: its terminal view and child process, command, folder, status and name
/// (DESIGN §9, §7.17). The view stays alive while the session isn't selected.
class TerminalSession {
    /// Kept across launches (`SavedSession.id`), so threads find their chat again.
    var id = UUID()
    /// A thread's chat, and its worktree's branch (DESIGN §9.19).
    var parentID: UUID?
    var branch: String?
    /// The start of its task, for `poppy-thread list`.
    var threadTask: String?
    /// A parent chat: it gives work to threads without being asked.
    var isParentChat = false
    var worktree: ThreadWorktree? { branch.map { ThreadWorktree(path: workingDirectory, branch: $0) } }
    /// Set by the user (Rename); nil means `defaultName`, which follows the folder.
    var customName: String?
    /// The folder name, numbered if another session already has it (set by PanelController).
    var defaultName = ""
    /// Its conversation's title, once Claude has named it (DESIGN §7.22).
    var chatTitle: String?
    var name: String { customName ?? chatTitle ?? defaultName }

    private var config: Config
    private var spec: LaunchSpec
    private weak var host: NSView?
    /// The view is in `host` only while the session is selected.
    private var attached = false
    private var currentView: PoppyTerminalView?

    var command: String { config.command }
    /// Not in the saved layout (an Act on Selection session, DESIGN §9.14).
    var isTransient = false
    /// The user has looked at it (the panel key on it); set where "done" is marked seen.
    private(set) var wasSeen = false
    /// When it last turned "done", for closing finished Act on Selection sessions.
    private(set) var doneAt: Date?
    /// Absolute and normalized (DESIGN §9.8).
    var workingDirectory: String { Config.normalize(spec.currentDirectory) }

    /// True after the child exits; the next Enter restarts it.
    private(set) var exited = false

    /// Called after `restart()` swaps in a new view, so focus can follow it.
    var onViewReplaced: (() -> Void)?

    /// Reported by the agent's hooks through `statusFile` (DESIGN §9.6).
    private(set) var status = AgentStatus.idle
    var onStatusChange: ((AgentStatus) -> Void)?
    private var statusFile: URL?
    /// When the running agent's status file was made.
    private var agentStarted: Date?
    /// App-wide, so two sessions never get the same `status-<pid>-<n>` file (DESIGN §9.6).
    private static var statusGeneration = 0
    private var statusTimer: Timer?
    /// Modification date of the last report acted on; a hook rewriting the same word is
    /// still a new report (e.g. "done" at the end of every turn).
    private var lastStatusDate: Date?
    /// The model the agent last called, if its hooks report it (Antigravity, DESIGN §9.12),
    /// through `statusFile` + ".model".
    private(set) var agentModel: String?
    var onModelChange: ((String?) -> Void)?
    private var lastModelDate: Date?
    /// The agent's conversation, as its hooks report it through `statusFile` + ".conversation";
    /// saved in the layout so the next launch resumes it (DESIGN §9.16).
    private(set) var conversationID: String?
    var onConversationChange: (() -> Void)?
    private var lastConversationDate: Date?
    static let statusPollInterval: TimeInterval = 0.25
    static let statusDirectory = ConfigPaths.directory.appendingPathComponent("run")

    var focusView: NSView? { currentView }
    /// For Poppy Dev's debug hook (DESIGN §12.2).
    var statusFilePath: String? { statusFile?.path }
    var agentPid: pid_t? { currentView?.process?.shellPid }
    var isShown: Bool { currentView?.superview != nil }
    /// The visible screen's text, for Poppy Dev's debug hook (DESIGN §12.2).
    var screenText: String {
        guard let terminal = currentView?.getTerminal() else { return "" }
        return (0..<terminal.rows).compactMap { terminal.getLine(row: $0)?.translateToString(trimRight: true) }
            .joined(separator: "\n")
    }

    /// `startCommand` runs the first time only (an Act on Selection session's first message);
    /// a restart, and the saved layout, use `config.command`. A saved `conversationID` is
    /// resumed by the first start only (DESIGN §9.16).
    init(config: Config, startCommand: String? = nil, conversationID: String? = nil) {
        self.config = config
        var first = config
        if let startCommand {
            first.command = startCommand
        } else if let conversationID, let resuming = StatusHooks.resuming(config.command, conversation: conversationID) {
            first.command = resuming
            self.conversationID = conversationID
        }
        spec = Self.launchSpec(for: first)
        logSpec()
        Self.removeStaleStatusFiles()
        Attachments.removeOldFiles()
    }

    /// Pastes `text` (e.g. attachment paths) into the agent as if typed (DESIGN §9.10).
    func paste(_ text: String) {
        currentView?.pasteText(text)
    }

    /// Return, as if pressed (Poppy Dev's `type` op, DESIGN §12.2).
    func pressReturn() {
        currentView?.send(txt: "\r")
    }

    /// An arrow key or Esc, as if pressed (Poppy Dev's `type` op).
    func pressKey(_ name: String) -> Bool {
        let sequences = ["up": "\u{1B}[A", "down": "\u{1B}[B", "right": "\u{1B}[C", "left": "\u{1B}[D", "escape": "\u{1B}"]
        guard let sequence = sequences[name], let currentView else { return false }
        currentView.send(txt: sequence)
        return true
    }

    /// The launch spec, with the command readied for status hooks (DESIGN §9.6).
    private static func launchSpec(for config: Config) -> LaunchSpec {
        var hooked = config
        if config.statusHooks {
            hooked.command = StatusHooks.prepare(command: config.command)
        }
        return ShellEnvironment.launchSpec(for: hooked)
    }

    private func logSpec() {
        appLog("agent: \(spec.executable) \(spec.args.joined(separator: " ")) in \(spec.currentDirectory)")
    }

    /// The terminal's look and copy on select, from the global settings, applied to the
    /// running view now (DESIGN §9.1).
    func setLook(from settings: Config) {
        let previous = TerminalLook(config)
        config.terminalFont = settings.terminalFont
        config.terminalFontSize = settings.terminalFontSize
        config.terminalTheme = settings.terminalTheme
        config.terminalOpacity = settings.terminalOpacity
        config.cursorStyle = settings.cursorStyle
        config.cursorBlink = settings.cursorBlink
        config.copyOnSelect = settings.copyOnSelect
        let look = TerminalLook(config)
        if look != previous, let currentView { look.apply(to: currentView, previous: previous) }
    }

    var copyOnSelect: Bool { config.copyOnSelect }

    /// Follow system: macOS switched between light and dark (DESIGN §9.1).
    func appearanceChanged() {
        let look = TerminalLook(config)
        if look.theme == .system, let currentView { look.apply(to: currentView, previous: look) }
    }

    /// Status hooks on or off from the next start (`restart()` recomputes the spec, DESIGN §9.6).
    func setStatusHooks(_ on: Bool) {
        config.statusHooks = on
    }

    /// Ends the current agent and starts `command` in `directory`: one restart for an
    /// agent switch, a directory change, or both (DESIGN §9.5, §9.8, §9.9).
    func switchTo(command: String, directory: String) {
        config.command = command
        config.cwd = directory
        restart()  // recomputes the spec
    }

    /// Shows the terminal in `host` (which has a fixed size), starting the agent the first
    /// time. A view that was detached is resized to the host once (one SIGWINCH).
    func attach(to host: NSView) {
        self.host = host
        attached = true
        guard let currentView else {
            startNewView()
            return
        }
        currentView.frame = host.bounds
        host.addSubview(currentView)
    }

    /// Takes the terminal out of its host; the agent keeps running and its output keeps
    /// going into the view's buffer.
    func detach() {
        attached = false
        currentView?.removeFromSuperview()
    }

    /// A restart starts a new conversation (DESIGN §9.16).
    func restart() {
        appLog("restarting agent")
        if conversationID != nil {
            conversationID = nil
            onConversationChange?()
        }
        Attachments.removeOldFiles()
        spec = Self.launchSpec(for: config)  // re-readies the hooks (e.g. a deleted Claude hooks file)
        logSpec()
        terminateChild(reap: true)
        currentView?.removeFromSuperview()
        currentView = nil
        startNewView()
        onViewReplaced?()
    }

    /// SIGHUP the shell's process group, else the shell itself. With `-i` the agent may be
    /// in its own job group; it still gets SIGHUP when the shell (the pty's session leader) exits.
    func terminateChild(reap: Bool = false) {
        removeStatusFile()
        guard let process = currentView?.process, process.running else { return }
        let pid = process.shellPid
        guard pid > 0 else { return }
        if kill(-pid, SIGHUP) == -1 {
            kill(pid, SIGHUP)
        }
        if reap {
            // The old view is discarded without waiting. Reap off the main thread so the child
            // can't linger as a zombie; if it ignores SIGHUP for 1s, SIGKILL it.
            // waitpid returns -1 (ECHILD) if SwiftTerm already reaped it.
            DispatchQueue.global().async {
                var status: Int32 = 0
                for _ in 0..<20 {
                    if waitpid(pid, &status, WNOHANG) != 0 { return }
                    usleep(50_000)
                }
                kill(-pid, SIGKILL)
                kill(pid, SIGKILL)
                _ = waitpid(pid, &status, 0)
            }
        }
    }

    private func startNewView() {
        guard let host else {
            appLog("terminal host is gone; not starting agent")
            return
        }
        let view = PoppyTerminalView(frame: host.bounds)
        view.autoresizingMask = [.width, .height]
        view.session = self
        view.processDelegate = self
        TerminalLook(config).apply(to: view)  // font, colors, opacity, cursor (DESIGN §9.1)
        // SwiftTerm's scroller is private; hide its view (trackpad scrollback still works).
        // With it hidden SwiftTerm reserves no width, and setFrameSize re-fits the columns
        // before the process starts.
        for case let scroller as NSScroller in view.subviews {
            scroller.isHidden = true
        }
        view.setFrameSize(host.bounds.size)
        view.registerForDrops()  // files and images (DESIGN §9.10)
        if attached { host.addSubview(view) }  // a restart while not selected stays out of it
        currentView = view
        exited = false
        // No status file or variable when status hooks are off (DESIGN §9.6).
        let statusURL = config.statusHooks ? newStatusFile() : nil
        let environment = spec.environment + (statusURL.map { ["POPPY_STATUS_FILE=\($0.path)"] + threadEnvironment } ?? [])
        view.startProcess(executable: spec.executable, args: spec.args, environment: environment,
                          execName: nil, currentDirectory: spec.currentDirectory)
        appLog("agent started (pid \(view.process.shellPid))")
    }
}

// MARK: - Threads (DESIGN §9.19)

extension TerminalSession {
    /// A thread's Stop hook saves its report; a chat can start threads and is told how.
    fileprivate var threadEnvironment: [String] {
        if parentID != nil { return ["POPPY_THREAD=\(threadFile.path)"] }
        guard config.threads, !isTransient, let path = isParentChat
            ? ThreadController.parentInstructionsPath : ThreadController.instructionsPath else { return [] }
        return ["POPPY_SESSION=\(id.uuidString)", "POPPY_THREADS=\(path)"]
            + (isParentChat ? ["POPPY_NOTES=\(notesFile.path)"] : [])
    }

    /// What's kept of a thread or parent chat across launches, by session id: `.report` and
    /// `.compactions` of a thread, `.notes.md` of a parent chat.
    static let threadDirectory = ConfigPaths.directory.appendingPathComponent("threads")
    private var threadFile: URL { Self.threadDirectory.appendingPathComponent(id.uuidString) }
    private var reportFile: URL { threadFile.appendingPathExtension("report") }
    private var compactionsFile: URL { threadFile.appendingPathExtension("compactions") }
    var notesFile: URL { threadFile.appendingPathExtension("notes.md") }

    /// How often the thread's conversation was compacted.
    var compactions: Int { (try? Data(contentsOf: compactionsFile))?.count ?? 0 }

    func removeThreadFiles() {
        for url in [reportFile, compactionsFile] { try? FileManager.default.removeItem(at: url) }
    }

    /// The input of the thread's last Stop hook.
    struct StopReport {
        var message: String
        /// It stopped to wait for background work, and will go on by itself.
        var isPaused: Bool

        init?(_ data: Data) {
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = object["last_assistant_message"] as? String else { return nil }
            self.message = message
            isPaused = (object["background_tasks"] as? [Any])?.isEmpty == false
        }
    }

    /// Its last report, also one from before its agent (or Poppy) restarted.
    var savedReport: StopReport? { (try? Data(contentsOf: reportFile)).flatMap(StopReport.init) }

    /// Only from the agent running now: an older one says nothing about what it's doing.
    var stopReport: StopReport? {
        guard let agentStarted, let date = stopReportDate, date >= agentStarted else { return nil }
        return savedReport
    }

    var stopReportDate: Date? {
        (try? FileManager.default.attributesOfItem(atPath: reportFile.path))?[.modificationDate] as? Date
    }
}

// MARK: - Status (DESIGN §9.6)

extension TerminalSession {
    /// A fresh, empty status file for a new agent start (so an old agent that's still
    /// dying can't report into it), and polling starts. Nil if it can't be created.
    fileprivate func newStatusFile() -> URL? {
        removeStatusFile()
        setStatus(.idle)  // even if the new file can't be created
        Self.statusGeneration += 1
        let url = Self.statusDirectory.appendingPathComponent(
            "status-\(ProcessInfo.processInfo.processIdentifier)-\(Self.statusGeneration)")
        do {
            try FileManager.default.createDirectory(at: Self.statusDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: Self.threadDirectory, withIntermediateDirectories: true)
            agentStarted = Date()
            try Data().write(to: url)
        } catch {
            appLog("status: could not create \(url.path): \(error)")
            return nil
        }
        statusFile = url
        lastStatusDate = nil
        lastModelDate = nil
        lastConversationDate = nil
        if agentModel != nil {
            agentModel = nil
            onModelChange?(nil)
        }
        let timer = Timer(timeInterval: Self.statusPollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollStatus() }
        }
        RunLoop.main.add(timer, forMode: .common)  // also during menus and live resize
        statusTimer = timer
        return url
    }

    fileprivate func removeStatusFile() {
        statusTimer?.invalidate()
        statusTimer = nil
        if let statusFile {
            try? FileManager.default.removeItem(at: statusFile)
            try? FileManager.default.removeItem(at: Self.modelFile(for: statusFile))
            try? FileManager.default.removeItem(at: Self.conversationFile(for: statusFile))
        }
        statusFile = nil
    }

    /// Acts on a report only when the file changed (by modification date), so a status
    /// Poppy changed locally (markDoneSeen) isn't overwritten by an old report. The file is
    /// never truncated here, so no report can be lost between reading and clearing.
    private func pollStatus() {
        pollModel()
        pollConversation()
        guard let statusFile,
              let date = (try? FileManager.default.attributesOfItem(atPath: statusFile.path))?[.modificationDate] as? Date,
              date != lastStatusDate,
              let data = try? Data(contentsOf: statusFile) else { return }
        let word = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let reported = AgentStatus(rawValue: word) else { return }  // empty or mid-write
        lastStatusDate = date
        setStatus(reported)
    }

    static func modelFile(for statusFile: URL) -> URL {
        statusFile.deletingLastPathComponent().appendingPathComponent(statusFile.lastPathComponent + ".model")
    }

    static func conversationFile(for statusFile: URL) -> URL {
        statusFile.deletingLastPathComponent().appendingPathComponent(statusFile.lastPathComponent + ".conversation")
    }

    /// Like `pollModel`; a new id is saved in the layout (DESIGN §9.16).
    private func pollConversation() {
        guard let statusFile else { return }
        let url = Self.conversationFile(for: statusFile)
        guard let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
              date != lastConversationDate,
              let data = try? Data(contentsOf: url) else { return }
        let id = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        lastConversationDate = date
        guard id != conversationID else { return }
        conversationID = id
        appLog("status: conversation \(id)")
        onConversationChange?()
    }

    /// Independent of the status file: a model can change while the status stays "working".
    /// An empty read (mid-write) is retried on the next poll.
    private func pollModel() {
        guard let statusFile else { return }
        let url = Self.modelFile(for: statusFile)
        guard let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
              date != lastModelDate,
              let data = try? Data(contentsOf: url) else { return }
        let model = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return }
        lastModelDate = date
        guard model != agentModel else { return }
        agentModel = model
        appLog("status: model \(model)")
        onModelChange?(model)
    }

    fileprivate func setStatus(_ new: AgentStatus) {
        guard new != status else { return }
        appLog("status: \(status.rawValue) -> \(new.rawValue)")
        status = new
        if new == .done { doneAt = Date() }
        onStatusChange?(new)
    }

    /// The user has seen the panel: "done" goes back to idle.
    func markDoneSeen() {
        wasSeen = true
        if status == .done { setStatus(.idle) }
    }

    /// Removes status files left by Poppy processes that are no longer running.
    fileprivate static func removeStaleStatusFiles() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: statusDirectory.path) else { return }
        for name in names where name.hasPrefix("status-") {
            let parts = name.split(separator: "-")
            guard parts.count == 3, let pid = pid_t(parts[1]) else { continue }
            if kill(pid, 0) != 0 && errno == ESRCH {
                try? FileManager.default.removeItem(at: statusDirectory.appendingPathComponent(name))
            }
        }
    }
}

extension TerminalSession: @preconcurrency LocalProcessTerminalViewDelegate {
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        guard source === currentView else { return }
        appLog("terminal size \(newCols)x\(newRows)")
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard source === currentView, let view = currentView else { return }
        exited = true
        // Stop polling: a report written just before exit mustn't change the status (or
        // auto-open) for a dead agent. The file stays until the next start or quit.
        statusTimer?.invalidate()
        statusTimer = nil
        setStatus(.idle)
        let desc = Self.describe(waitStatus: exitCode)
        appLog("agent exited (\(desc))")
        view.feed(text: "\r\n[Poppy] process exited (\(desc)). Press Enter to restart.\r\n")
    }

    /// SwiftTerm passes the raw waitpid status; decode it like WIFEXITED/WEXITSTATUS/WTERMSIG.
    private static func describe(waitStatus status: Int32?) -> String {
        guard let status else { return "signal" }
        let signal = status & 0x7f
        return signal == 0 ? "code \((status >> 8) & 0xff)" : "signal \(signal)"
    }
}

/// Terminal view that swallows input after the agent exits and restarts on Enter.
final class PoppyTerminalView: LocalProcessTerminalView {
    weak var session: TerminalSession?
    /// The colors installed last, so Follow system redraws only on a real switch.
    var appliedPalette: TerminalPalette?

    /// Copy on select (DESIGN §9.1): a mouse selection that just ended is copied, as ⌘C
    /// does. A plain click clears the selection, so it copies nothing.
    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        guard session?.copyOnSelect == true, selection.active,
              !selection.getSelectedText().isEmpty else { return }
        copy(self)
    }

    /// Pastes `text` as if typed, bracketed when the app asked for it (so an agent treats
    /// a path as one paste, e.g. Claude attaching an image, DESIGN §9.10).
    func pasteText(_ text: String) {
        let text = Attachments.sanitized(text)
        guard !text.isEmpty else { return }
        if terminal.bracketedPasteMode {
            send(data: EscapeSequences.bracketedPasteStart[0...])
            send(txt: text)
            send(data: EscapeSequences.bracketedPasteEnd[0...])
        } else {
            send(txt: text)
        }
    }

    /// ⌘V: files and images (e.g. a screenshot copied with ⌘⌃⇧4) paste as paths; text as usual.
    override func paste(_ sender: Any) {
        let pasteboard = NSPasteboard.general
        if Attachments.hasAttachment(pasteboard),
           Attachments.text(from: pasteboard, completion: { [weak self] text in self?.pasteText(text) }) {
            return
        }
        super.paste(sender)
    }

    // MARK: Drag and drop (DESIGN §9.10)

    func registerForDrops() {
        registerForDraggedTypes(Attachments.dropTypes)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Attachments.operation(for: sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { Attachments.operation(for: sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        Attachments.logDrag(sender, "on terminal")
        let pasteboard = sender.draggingPasteboard
        if Attachments.text(from: pasteboard, completion: { [weak self] text in self?.pasteText(text) }) {
            return true
        }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return false }
        pasteText(text)
        return true
    }

    /// macOS line-editing shortcuts, as Ghostty maps them by default. SwiftTerm sends
    /// Command keys through interpretKeyEvents, which turns these into text-editing
    /// commands it ignores, so translate them to the control bytes shells and TUIs expect.
    /// (keyDown isn't overridable; Command keys reach performKeyEquivalent first.)
    private static let commandKeyBytes: [UInt16: UInt8] = [
        51: 0x15,   // ⌘⌫  -> ^U  delete to start of line
        123: 0x01,  // ⌘←  -> ^A  start of line
        124: 0x05,  // ⌘→  -> ^E  end of line
    ]

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if event.type == .keyDown, flags == [.command], window?.firstResponder === self,
           let byte = Self.commandKeyBytes[event.keyCode] {
            send(source: self, data: [byte][...])
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if let session, session.exited {
            if data.contains(13) {
                // Deferred: restart() removes this view, which is still on the stack in keyDown.
                // Re-check when it runs so a second Enter can't kill the fresh agent.
                DispatchQueue.main.async { [weak session, weak self] in
                    guard let session, let self, session.exited, session.focusView === self else { return }
                    session.restart()
                }
            }
            return
        }
        super.send(source: source, data: data)
    }
}
