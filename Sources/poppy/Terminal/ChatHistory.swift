import Foundation

/// A Claude Code conversation on this Mac, read from its transcript (DESIGN §7.22).
nonisolated struct Chat: Sendable, Equatable {
    var id: String
    /// Claude's title (or the user's `/rename`), else the first prompt.
    var title: String
    /// Where it ran, so it can be resumed there.
    var directory: String
    var date: Date
}

/// Reads Claude Code's transcripts (`<config>/projects/<folder>/<conversation>.jsonl`): only
/// each file's start and end, since they grow to tens of MB.
nonisolated enum ChatHistory {
    static let maxAge: TimeInterval = 30 * 86400
    static let maxChats = 100
    static let headBytes = 256 * 1024
    static let tailBytes = 256 * 1024
    /// Tried once more with this if the end had no title (a long tool result came last).
    static let longTailBytes = 2 * 1024 * 1024

    /// What a transcript said when it had this date and size; nil: not a chat to list.
    struct Entry: Sendable {
        var date: Date
        var size: Int
        var chat: Chat?
    }
    typealias Cache = [String: Entry]

    /// The chats of the last 30 days, newest first, plus `open` ones of any age. Only files
    /// that changed since `cache` are read.
    static func scan(_ root: URL, open: Set<String>, cache: Cache, now: Date = Date()) -> (chats: [Chat], cache: Cache) {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        var found: [(url: URL, date: Date, size: Int)] = []
        for folder in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for url in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
            where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(forKeys: keys), let date = values.contentModificationDate,
                      let size = values.fileSize else { continue }
                let id = url.deletingPathExtension().lastPathComponent
                guard open.contains(id) || now.timeIntervalSince(date) < maxAge else { continue }
                found.append((url, date, size))
            }
        }
        found.sort { $0.date > $1.date }
        var chats: [Chat] = []
        var next: Cache = [:]
        for file in found {
            let isOpen = open.contains(file.url.deletingPathExtension().lastPathComponent)
            guard isOpen || chats.count < maxChats else { continue }
            var entry = cache[file.url.path] ?? Entry(date: .distantPast, size: -1)
            if entry.date != file.date || entry.size != file.size {
                entry = Entry(date: file.date, size: file.size, chat: read(file.url, size: file.size, date: file.date))
            }
            next[file.url.path] = entry
            guard let chat = entry.chat else { continue }
            var isFolder: ObjCBool = false
            // A folder that's gone (e.g. a removed worktree) can't be resumed in.
            guard isOpen || (files.fileExists(atPath: chat.directory, isDirectory: &isFolder) && isFolder.boolValue) else { continue }
            chats.append(chat)
        }
        return (chats, next)
    }

    private static func read(_ url: URL, size: Int, date: Date) -> Chat? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        func bytes(from offset: Int, count: Int) -> Data {
            guard (try? handle.seek(toOffset: UInt64(max(offset, 0)))) != nil else { return Data() }
            return (try? handle.read(upToCount: count)) ?? Data()
        }
        let head = bytes(from: 0, count: headBytes)
        var tail = size > headBytes ? bytes(from: size - tailBytes, count: tailBytes) : head
        if size > tailBytes, title(in: tail) == nil {
            tail = bytes(from: size - longTailBytes, count: longTailBytes)
        }
        return chat(id: url.deletingPathExtension().lastPathComponent, folder: url.deletingLastPathComponent().lastPathComponent,
                    head: head, tail: tail, date: date)
    }

    /// Nil for a conversation with nothing to show: only slash commands, a subagent's, or a
    /// script's (`claude -p`).
    static func chat(id: String, folder: String, head: Data, tail: Data, date: Date) -> Chat? {
        var prompt: String?
        var directories: [String] = []
        for object in objects(in: head, containing: "\"cwd\"") {
            if object["isSidechain"] as? Bool == true { return nil }
            if (object["entrypoint"] as? String)?.hasPrefix("sdk") == true { return nil }
            if let directory = object["cwd"] as? String, directories.last != directory { directories.append(directory) }
            if prompt == nil { prompt = promptText(object) }
        }
        guard let title = title(in: tail) ?? title(in: head) ?? prompt else { return nil }
        // `claude --resume` looks in the folder the transcript is filed under; the agent may
        // have started, or moved, elsewhere.
        var directory = directories.first { encoded($0) == folder }
        if directory == nil {
            directory = objects(in: tail, containing: "\"cwd\"").lazy.compactMap { $0["cwd"] as? String }
                .first { encoded($0) == folder } ?? directories.first
        }
        guard let directory else { return nil }
        return Chat(id: id, title: title, directory: directory, date: date)
    }

    /// The last title in `data`; the user's own (`custom-title`) wins over Claude's.
    static func title(in data: Data) -> String? {
        var custom: String?
        var generated: String?
        for object in objects(in: data, containing: "-title\"") {
            switch object["type"] as? String {
            case "custom-title": custom = object["customTitle"] as? String
            case "ai-title": generated = object["aiTitle"] as? String
            default: break
            }
        }
        return [custom, generated].lazy.compactMap { $0.flatMap(firstLine) }.first
    }

    /// What the user typed first; nil for slash commands and text Claude Code added (both in tags).
    private static func promptText(_ object: [String: Any]) -> String? {
        guard object["type"] as? String == "user", object["isMeta"] as? Bool != true,
              let content = (object["message"] as? [String: Any])?["content"] else { return nil }
        let texts = content as? String != nil ? [content as? String]
            : (content as? [[String: Any]] ?? []).map { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        return texts.lazy.compactMap { $0.flatMap(firstLine) }.first { !$0.hasPrefix("<") && !$0.hasPrefix("Caveat:") }
    }

    private static func firstLine(_ text: String) -> String? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first
        return line.map { String($0.prefix(120)) }
    }

    /// Claude Code's name for a project folder: everything but ASCII letters and digits is "-".
    static func encoded(_ path: String) -> String {
        String(path.unicodeScalars.map { $0.isASCII && CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" })
    }

    /// The whole JSON lines that contain `text` (a cut first or last line doesn't parse).
    private static func objects(in data: Data, containing text: String) -> [[String: Any]] {
        let needle = Data(text.utf8)
        return data.split(separator: 0x0A).compactMap { line in
            guard line.range(of: needle) != nil else { return nil }
            return try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        }
    }
}

/// The app-wide list of chats, reread off the main thread when something may have changed.
final class ChatLibrary {
    private(set) var chats: [Chat] = []
    var onChange: (() -> Void)?
    /// The conversations open in Poppy: kept whatever their age.
    var openConversations: () -> Set<String> = { [] }
    /// Changed only by Poppy Dev's scripted tests.
    var root = (StatusHooks.directory(fromEnvironment: "CLAUDE_CONFIG_DIR")
        ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude")).appendingPathComponent("projects") {
        didSet { cache = [:] }
    }
    private var cache: ChatHistory.Cache = [:]
    private var scanning = false
    private var scanAgain = false

    func refresh() {
        guard !scanning else {
            scanAgain = true
            return
        }
        scanning = true
        let (root, open, cache) = (root, openConversations(), cache)
        Task {
            let result = await Task.detached { ChatHistory.scan(root, open: open, cache: cache) }.value
            scanning = false
            if root == self.root {
                self.cache = result.cache
                if result.chats != chats {
                    chats = result.chats
                    onChange?()
                }
            }
            if scanAgain {
                scanAgain = false
                refresh()
            }
        }
    }
}
