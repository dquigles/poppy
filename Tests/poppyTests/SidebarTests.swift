import Foundation
import Testing
@testable import poppy

struct SidebarTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func chat(_ id: String, _ directory: String, days: Double = 0) -> Chat {
        Chat(id: id, title: "title \(id)", directory: directory, date: now.addingTimeInterval(-days * 86400))
    }

    private func read(folder: String = "-w-poppy", _ lines: String...) -> Chat? {
        let data = Data(lines.joined(separator: "\n").utf8)
        return ChatHistory.chat(id: "x", folder: folder, head: data, tail: data, date: now)
    }

    private let prompt = #"{"type":"user","cwd":"/w/poppy","entrypoint":"cli","message":{"content":"fix the meter\nplease"}}"#

    // MARK: Folders

    @Test func openFoldersComeFirstThenByNewestChat() {
        let groups = SidebarGroup.build(sessionKeys: ["/w/b", "/w/a", "/w/b"],
                                        chats: [chat("1", "/w/c"), chat("2", "/w/a"), chat("3", "/w/d")], now: now)
        #expect(groups.map(\.title) == ["b", "a", "c", "d"])
        #expect(groups[0].sessions == [0, 2] && groups[1].sessions == [1])
        #expect(groups[1].chats.map(\.id) == ["2"])
    }

    @Test func longFoldersShowThreeChatsUntilAsked() {
        let chats = (1...8).map { chat("\($0)", "/w/a") }
        let short = SidebarGroup.build(sessionKeys: [], chats: chats, now: now)
        #expect(short[0].chats.count == 3 && short[0].more == 5)
        let all = SidebarGroup.build(sessionKeys: [], chats: chats, collapsed: ["/w/a"], showingAll: ["/w/a"], now: now)
        #expect(all[0].chats.count == 8 && all[0].more == 0 && all[0].isCollapsed)
    }

    @Test func olderChatsWaitBehindShowMoreAndOldFoldersAreLeftOut() {
        let chats = [chat("1", "/w/a", days: 1), chat("2", "/w/a", days: 8), chat("3", "/w/old", days: 9), chat("4", "/w/open", days: 10)]
        let groups = SidebarGroup.build(sessionKeys: ["/w/open"], chats: chats, now: now)
        #expect(groups.map(\.title) == ["open", "a"])
        #expect(groups[0].chats.isEmpty && groups[0].more == 1)
        #expect(groups[1].chats.map(\.id) == ["1"] && groups[1].more == 1)
    }

    @Test func folderKeys() {
        #expect(SidebarGroup.key(for: "/Users/me", home: "/Users/me") == SidebarGroup.noFolder)
        #expect(SidebarGroup.key(for: "/Users/me/Library/Application Support/Claude/scratch/x", home: "/Users/me") == SidebarGroup.noFolder)
        #expect(SidebarGroup.key(for: "/Users/me/poppy/.claude/worktrees/fix", home: "/Users/me") == "/Users/me/poppy")
        #expect(SidebarGroup.key(for: "/Users/me/poppy", home: "/Users/me") == "/Users/me/poppy")
    }

    // MARK: Transcripts

    @Test func titles() {
        let generated = #"{"type":"ai-title","aiTitle":"Old"}"# + "\n" + #"{"type":"ai-title","aiTitle":"Usage tracker"}"#
        #expect(read(prompt)?.title == "fix the meter")
        #expect(read(prompt, generated)?.title == "Usage tracker")
        #expect(read(prompt, #"{"type":"custom-title","customTitle":"Mine"}"#, generated)?.title == "Mine")
    }

    @Test func commandsScriptsAndSubagentsAreNotListed() {
        #expect(read(#"{"type":"user","cwd":"/w/poppy","message":{"content":"<command-name>/clear</command-name>"}}"#) == nil)
        #expect(read(#"{"type":"user","cwd":"/w/poppy","entrypoint":"sdk-cli","message":{"content":"hi"}}"#) == nil)
        #expect(read(#"{"type":"user","cwd":"/w/poppy","isSidechain":true,"message":{"content":"hi"}}"#) == nil)
        #expect(read("not json", "") == nil)
    }

    /// The transcript is filed under one folder, but the agent started in another.
    @Test func directoryIsTheOneItIsFiledUnder() {
        let moved = #"{"type":"assistant","cwd":"/w/my tabi"}"#
        #expect(read(folder: "-w-my-tabi", prompt, moved)?.directory == "/w/my tabi")
        #expect(read(prompt, moved)?.directory == "/w/poppy")
        #expect(read(folder: "-somewhere-else", prompt)?.directory == "/w/poppy")
    }

    @Test func scanSkipsOldAndMissingFoldersUnlessOpen() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("poppy-chats-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let work = root.appendingPathComponent("work")
        let folder = root.appendingPathComponent("projects/filed")
        for url in [work, folder] { try files.createDirectory(at: url, withIntermediateDirectories: true) }
        func write(_ id: String, directory: String, age: TimeInterval) throws {
            let url = folder.appendingPathComponent(id + ".jsonl")
            try Data("{\"type\":\"user\",\"cwd\":\"\(directory)\",\"message\":{\"content\":\"\(id)\"}}".utf8).write(to: url)
            try files.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        try write("new", directory: work.path, age: 10)
        try write("older", directory: work.path, age: 20)
        try write("ancient", directory: work.path, age: 90 * 86400)
        try write("gone", directory: "/no/such/folder", age: 5)
        let projects = root.appendingPathComponent("projects")
        let first = ChatHistory.scan(projects, open: [], cache: [:], now: now)
        #expect(first.chats.map(\.title) == ["new", "older"])
        let second = ChatHistory.scan(projects, open: ["ancient"], cache: first.cache, now: now)
        #expect(second.chats.map(\.title) == ["new", "older", "ancient"])
    }
}
