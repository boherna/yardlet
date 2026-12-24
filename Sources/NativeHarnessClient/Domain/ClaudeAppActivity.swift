import Foundation

struct ClaudeAppActivity: Equatable, Sendable {
    var isWorking = false
    var waitsOnPerson = false
    var isUnread: Bool?
    var lastActivityAt: Date?
    var turnEndedAt: Date?

    var lastSeenAt: Date? {
        switch (lastActivityAt, turnEndedAt) {
        case let (activity?, ended?): max(activity, ended)
        case let (activity, ended): activity ?? ended
        }
    }

    func describes(taskActivity: Date) -> Bool {
        if isWorking { return true }
        guard let lastSeenAt else { return false }
        return lastSeenAt.addingTimeInterval(ClaudeAppActivity.tolerance) >= taskActivity
    }

    static let tolerance: TimeInterval = 2

    enum ReadingChange: Equatable {
        case unread(marksUnread: Bool)
        case readElsewhere
        case forget
    }

    static func readingChange(
        _ activity: ClaudeAppActivity, mirrored: Bool, isShown: Bool, hasUnread: Bool
    ) -> ReadingChange? {
        guard let isUnread = activity.isUnread else { return nil }
        if isUnread { return mirrored ? nil : .unread(marksUnread: !isShown) }
        guard mirrored else { return nil }
        return hasUnread ? .readElsewhere : .forget
    }
}

struct ClaudeAppActivityReader: Sendable {
    private struct Cached: Sendable {
        let modified: Date?
        let size: Int?
        let session: ClaudeDesktopSessionCatalog.Session?
    }

    private var files: [URL: Cached] = [:]

    mutating func read(
        root: URL, configDirectory: URL, busy: Set<String>, unread: Set<String>?
    ) -> [String: ClaudeAppActivity] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        var kept: [URL: Cached] = [:]
        var sessions: [ClaudeDesktopSessionCatalog.Session] = []
        for file in ClaudeDesktopSessionCatalog.sessionFiles(in: root) {
            let values = try? file.resourceValues(forKeys: keys)
            let modified = values?.contentModificationDate
            let size = values?.fileSize
            let cached: Cached
            if let known = files[file], known.modified == modified, known.size == size {
                cached = known
            } else {
                var session = (try? Data(contentsOf: file)).flatMap(ClaudeDesktopSessionCatalog.session(from:))
                if let asking = session, Self.asksOnlyInAQuote(asking, configDirectory: configDirectory) {
                    session?.waitsOnPerson = false
                }
                cached = Cached(modified: modified, size: size, session: session)
            }
            kept[file] = cached
            if let session = cached.session, !session.isArchived { sessions.append(session) }
        }
        files = kept
        var activity: [String: ClaudeAppActivity] = [:]
        for session in sessions {
            let id = session.cliSessionID.lowercased()
            if let known = activity[id], (known.lastActivityAt ?? .distantPast) >= (session.lastActivityAt ?? .distantPast) {
                continue
            }
            activity[id] = ClaudeAppActivity(
                isWorking: busy.contains(id), waitsOnPerson: session.waitsOnPerson,
                isUnread: unread.map { session.scheduledTaskID == nil && session.desktopSessionID.map($0.contains) == true },
                lastActivityAt: session.lastActivityAt, turnEndedAt: session.lastTurnEndedAt)
        }
        for id in busy where activity[id] == nil {
            activity[id] = ClaudeAppActivity(isWorking: true)
        }
        return activity
    }

    private static func asksOnlyInAQuote(
        _ session: ClaudeDesktopSessionCatalog.Session, configDirectory: URL
    ) -> Bool {
        guard session.waitsOnPerson, !session.isArchived, let id = session.askedInMessage,
              let transcript = ClaudeConversationCatalog.transcriptURL(
                  sessionID: session.cliSessionID, workspace: session.workspaceURL, configDirectory: configDirectory),
              let message = ClaudeTurnQuestion.message(id: id, in: transcript) else { return false }
        return ClaudeTurnQuestion.isOnlyQuoted(message)
    }
}

struct ClaudeAppActivityFollow {
    var reader = ClaudeAppActivityReader()
    var byConversation: [String: ClaudeAppActivity] = [:]
    var byTask: [UUID: ClaudeAppActivity] = [:]
    var unreadList = ClaudeAppUnreadList()
    var watch: Task<Void, Never>?
}
