import Foundation

/// A thread's git worktree and branch (DESIGN §9.19). Everything here blocks on git, so it
/// runs off the main actor.
nonisolated struct ThreadWorktree: Sendable, Equatable {
    var path: String
    var branch: String

    static let folder = ".claude/worktrees"

    struct Failure: Error { var message: String }

    /// A new branch `thread/<title>` from the last commit, checked out in
    /// `<repository>/.claude/worktrees/<title>`; nil if `directory` isn't in a repository.
    static func create(title: String, in directory: String) throws -> ThreadWorktree? {
        guard let top = git(["rev-parse", "--show-toplevel"], in: directory).output else { return nil }
        guard git(["rev-parse", "--verify", "HEAD"], in: top).output != nil else {
            throw Failure(message: "the repository has no commits yet; commit first, or use --here")
        }
        let base = slug(title)
        var name = base
        var number = 2
        while FileManager.default.fileExists(atPath: "\(top)/\(folder)/\(name)")
                || git(["rev-parse", "--verify", "refs/heads/thread/\(name)"], in: top).output != nil {
            name = "\(base)-\(number)"
            number += 1
        }
        ignoreFolder(in: top)
        let made = ThreadWorktree(path: "\(top)/\(folder)/\(name)", branch: "thread/\(name)")
        let result = git(["worktree", "add", "-b", made.branch, made.path, "HEAD"], in: top)
        guard result.output != nil else { throw Failure(message: "git couldn't make a worktree: \(result.error)") }
        return made
    }

    static let maxFiles = 30

    /// "Branch thread/x: 2 commits, 1 uncommitted file." for a report, and the files the
    /// branch changed.
    var summary: String {
        let commits = Self.git(["rev-list", "--count", "\(mainHead ?? "HEAD")..\(branch)"], in: path).output.flatMap(Int.init) ?? 0
        let changed = Self.git(["status", "--porcelain"], in: path).output?.split(separator: "\n").count ?? 0
        return "Branch \(branch): \(commits) commit\(commits == 1 ? "" : "s"), "
            + "\(changed) uncommitted file\(changed == 1 ? "" : "s"). Folder: \(path)" + changedFiles
    }

    /// The branch's changes since it left the main checkout's, a line per file (lines added,
    /// removed, path), so a chat can check a report without reading the diff.
    private var changedFiles: String {
        guard let head = mainHead,
              let lines = Self.git(["diff", "--numstat", "\(head)...\(branch)"], in: path).output?.split(separator: "\n"),
              !lines.isEmpty else { return "" }
        let shown = lines.prefix(Self.maxFiles).map { line in
            let parts = line.split(separator: "\t", maxSplits: 2)
            return parts.count == 3 ? "  +\(parts[0]) -\(parts[1])  \(parts[2])" : "  \(line)"
        }
        let more = lines.count - shown.count
        return "\nChanged files:\n" + shown.joined(separator: "\n") + (more > 0 ? "\n  and \(more) more" : "")
    }

    /// Removes the worktree and branch if nothing would be lost: no uncommitted or untracked
    /// files, and every commit is in the main checkout's branch. True if removed.
    func removeIfMerged() -> Bool {
        guard let main = mainCheckout, let head = mainHead,
              Self.git(["status", "--porcelain"], in: path).output == "",
              Self.git(["merge-base", "--is-ancestor", branch, head], in: main).output != nil,
              Self.git(["worktree", "remove", path], in: main).output != nil else { return false }  // no --force
        _ = Self.git(["branch", "-d", branch], in: main)
        return true
    }

    private var mainCheckout: String? {
        path.range(of: "/\(Self.folder)/").map { String(path[..<$0.lowerBound]) }
    }

    private var mainHead: String? {
        mainCheckout.flatMap { Self.git(["rev-parse", "HEAD"], in: $0).output }
    }

    static func slug(_ title: String) -> String {
        let words = title.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        var name = ""
        for word in words where name.count + word.count < 40 { name += (name.isEmpty ? "" : "-") + word }
        return name.isEmpty ? "thread" : name
    }

    /// The worktrees would show as untracked files: ignored in this clone only.
    private static func ignoreFolder(in top: String) {
        guard git(["check-ignore", "-q", "\(folder)/x"], in: top).output == nil,
              let common = git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: top).output else { return }
        let url = URL(fileURLWithPath: common).appendingPathComponent("info/exclude")
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data((text + "/\(folder)/\n").utf8).write(to: url)
    }

    /// Git's trimmed output, or nil if it failed.
    static func git(_ arguments: [String], in directory: String) -> (output: String?, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory] + arguments
        process.standardInput = FileHandle.nullDevice
        let (out, err) = (Pipe(), Pipe())
        process.standardOutput = out
        process.standardError = err
        guard (try? process.run()) != nil else { return (nil, "git didn't start") }
        let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let error = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return (process.terminationStatus == 0 ? trimmed(output) : nil, trimmed(error))
    }
}
