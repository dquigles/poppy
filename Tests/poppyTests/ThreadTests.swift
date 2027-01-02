import Foundation
import Testing
@testable import poppy

struct ThreadTests {
    // MARK: The command

    @Test func parsing() {
        let start = ThreadClient.parse(["start", "--here", "Fix the meter"], session: "S")
        #expect(start?.title == "Fix the meter" && start?.here == true && start?.session == "S")
        #expect(ThreadClient.parse(["send", "ab12"], session: "S")?.thread == "ab12")
        #expect(ThreadClient.parse(["list"], session: "S")?.op == "list")
        #expect(ThreadClient.parse(["notes"], session: "S")?.op == "notes")
        #expect(ThreadClient.parse(["notes", "--save"], session: "S")?.op == "save-notes")
        for bad in [[], ["start"], ["start", " "], ["start", "--nope"], ["send"], ["list", "x"], ["notes", "x"], ["rm", "x"]] {
            #expect(ThreadClient.parse(bad, session: "S") == nil, "\(bad)")
        }
    }

    @Test func slugs() {
        #expect(ThreadWorktree.slug("Fix the Meter's ring!") == "fix-the-meter-s-ring")
        #expect(ThreadWorktree.slug("../../etc") == "etc")
        #expect(ThreadWorktree.slug("日本") == "thread")
        #expect(ThreadWorktree.slug(String(repeating: "word ", count: 30)).count <= 40)
    }

    // MARK: Reports

    @Test @MainActor func stopReports() {
        let done = TerminalSession.StopReport(Data(#"{"last_assistant_message":"Fixed it.","background_tasks":[]}"#.utf8))
        #expect(done?.message == "Fixed it." && done?.isPaused == false)
        let paused = TerminalSession.StopReport(Data(#"{"last_assistant_message":"Waiting.","background_tasks":[{"id":"1"}]}"#.utf8))
        #expect(paused?.isPaused == true)
        #expect(TerminalSession.StopReport(Data("{}".utf8)) == nil)
    }

    // MARK: Sidebar

    @Test func threadsShowUnderTheirChat() {
        let groups = SidebarGroup.build(sessionKeys: ["/a", "/b", "/a", "/a"], parents: [nil, nil, nil, 0], chats: [])
        #expect(groups.map(\.sessions) == [[0, 3, 2], [1]])
    }

    // MARK: Parent chats

    @Test @MainActor func parentChatsStartThreadsUnasked() {
        let normal = ThreadController.instructions(tool: "/bin/t"), parent = ThreadController.instructions(tool: "/bin/t", parent: true)
        #expect(normal.contains("only when the user asks") && !parent.contains("only when the user asks"))
        #expect(parent.contains("without being asked"))
        #expect(parent.contains("Answer quick questions yourself") && !normal.contains("quick questions"))
        #expect(parent.contains("Then retire it") && parent.contains("Check lightly") && !normal.contains("retire"))
        #expect(parent.contains("/bin/t notes --save <<'EOF'") && !normal.contains("notes"))
        for text in [normal, parent] {
            #expect(text.contains("/bin/t start \"short title\" <<'EOF'"))
            #expect(text.count < 10_000)  // Claude Code cuts a hook's output there
        }
    }

    @Test @MainActor func excerpts() {
        #expect(ThreadController.excerpt("Read only.\n\n  Look at the parser.") == "Read only. Look at the parser.")
        #expect(ThreadController.excerpt(String(repeating: "a", count: 400)).count == 301)
    }

    // MARK: Worktrees

    private func repository() throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("poppy-repo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for command in [["init", "-q"], ["config", "user.name", "t"], ["config", "user.email", "t@example.com"],
                        ["commit", "-q", "--allow-empty", "-m", "first"]] {
            #expect(ThreadWorktree.git(command, in: url.path).output != nil)
        }
        return try #require(ThreadWorktree.git(["rev-parse", "--show-toplevel"], in: url.path).output)
    }

    @Test func worktreeIsRemovedOnlyWhenNothingIsLost() throws {
        let top = try repository()
        defer { try? FileManager.default.removeItem(atPath: top) }
        let first = try #require(try ThreadWorktree.create(title: "Fix it", in: top))
        let second = try #require(try ThreadWorktree.create(title: "Fix it", in: top))
        #expect(first.branch == "thread/fix-it" && second.branch == "thread/fix-it-2")
        #expect(ThreadWorktree.git(["status", "--porcelain"], in: top).output == "")  // not listed as untracked

        let file = first.path + "/new.txt"
        try Data("x".utf8).write(to: URL(fileURLWithPath: file))
        #expect(!first.removeIfMerged())  // untracked file
        #expect(first.summary.contains("0 commits, 1 uncommitted file."))
        _ = ThreadWorktree.git(["add", "."], in: first.path)
        _ = ThreadWorktree.git(["commit", "-q", "-m", "work"], in: first.path)
        #expect(!first.removeIfMerged())  // a commit nobody merged
        #expect(first.summary.contains("1 commit, 0 uncommitted files."))
        #expect(first.summary.contains("Changed files:\n  +1 -0  new.txt"))
        #expect(ThreadWorktree.git(["merge", "-q", first.branch], in: top).output != nil)
        #expect(first.removeIfMerged())
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(ThreadWorktree.git(["rev-parse", "--verify", first.branch], in: top).output == nil)
        #expect(second.removeIfMerged())
    }

    @Test func noWorktreeOutsideARepository() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("poppy-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try ThreadWorktree.create(title: "x", in: folder.path) == nil)
    }
}
