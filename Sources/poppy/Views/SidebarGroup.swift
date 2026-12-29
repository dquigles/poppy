import Foundation

/// A past conversation's row in the sidebar.
nonisolated struct SidebarChat: Equatable {
    var id: String
    var title: String
}

/// A folder in the sidebar: its open sessions, then its recent chats (DESIGN §7.22).
nonisolated struct SidebarGroup: Equatable {
    /// The folder; `noFolder` or `web` for sessions that don't belong to one.
    var key: String
    /// Indices into the pill's sessions.
    var sessions: [Int] = []
    var chats: [SidebarChat] = []
    /// Chats left out behind "Show N more".
    var more = 0
    var isCollapsed = false

    static let noFolder = ""
    static let web = "web"
    static let maxChats = 3
    /// Older chats wait behind "Show N more"; a folder with nothing newer (or open) isn't shown.
    static let recentAge: TimeInterval = 7 * 86400

    var title: String {
        switch key {
        case Self.noFolder: "No folder"
        case Self.web: "Web"
        default: (key as NSString).lastPathComponent
        }
    }

    /// The group a folder's sessions go in: a worktree's repository, and "No folder" for home
    /// and the Claude app's scratch folders.
    static func key(for directory: String, home: String = NSHomeDirectory()) -> String {
        if directory == home || directory == "/" || directory.hasPrefix(home + "/Library/Application Support/Claude/") {
            return noFolder
        }
        if let worktrees = directory.range(of: "/.claude/worktrees/") { return String(directory[..<worktrees.lowerBound]) }
        return directory
    }

    /// Folders with open sessions first, in the sessions' order, then the others by their
    /// newest chat. `chats` is newest first, without the open ones.
    /// `parents`: for each session that's a thread, its chat's index; it shows right under it.
    static func build(sessionKeys: [String], parents: [Int?] = [], chats: [Chat], collapsed: Set<String> = [],
                      showingAll: Set<String> = [], now: Date = Date()) -> [SidebarGroup] {
        var groups: [SidebarGroup] = []
        var positions: [String: Int] = [:]
        func position(_ key: String) -> Int {
            if let known = positions[key] { return known }
            groups.append(SidebarGroup(key: key, isCollapsed: collapsed.contains(key)))
            positions[key] = groups.count - 1
            return groups.count - 1
        }
        for (index, key) in sessionKeys.enumerated() where !parents.indices.contains(index) || parents[index] == nil {
            let threads = parents.indices.filter { parents[$0] == index }
            groups[position(key)].sessions += [index] + threads
        }
        for chat in chats {
            let key = key(for: chat.directory)
            let isRecent = now.timeIntervalSince(chat.date) < recentAge
            // Newest first: a folder not listed by now has no recent chat.
            guard isRecent || positions[key] != nil else { continue }
            let at = position(key)
            if (isRecent && groups[at].chats.count < maxChats) || showingAll.contains(groups[at].key) {
                groups[at].chats.append(SidebarChat(id: chat.id, title: chat.title))
            } else {
                groups[at].more += 1
            }
        }
        return groups
    }
}
