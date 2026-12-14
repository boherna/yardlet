import Foundation

/// What the Claude app's Code session list marks at the end of a session's row, read from the
/// app's own files: a turn running (its CLI's `sessions/<pid>.json` says busy), a question waiting
/// on the person (`ClaudeDesktopSessionCatalog.Session.waitsOnPerson`), and the blue unread dot
/// (`ClaudeAppUnreadList`). A Yardlet task on the same conversation shows the same mark while the
/// Claude app runs it (`AppModel.refreshClaudeAppActivity`). Nothing is written to the Claude app.
struct ClaudeAppActivity: Equatable, Sendable {
    var isWorking = false
    var waitsOnPerson = false
    /// On the app's unread list; nil when the list could not be read, which changes no task.
    var isUnread: Bool?
    var lastActivityAt: Date?
    var turnEndedAt: Date?

    /// The last time the Claude app worked in the conversation. A Yardlet task whose own last
    /// activity is later has gone on from it, so the Claude app's question or unread turn is no
    /// longer the task's.
    var lastSeenAt: Date? {
        switch (lastActivityAt, turnEndedAt) {
        case let (activity?, ended?): max(activity, ended)
        case let (activity, ended): activity ?? ended
        }
    }

    /// Whether this still describes a task whose last activity is `taskActivity`: the task has
    /// done nothing since the Claude app last worked in the conversation.
    func describes(taskActivity: Date) -> Bool {
        guard let lastSeenAt else { return false }
        return lastSeenAt.addingTimeInterval(ClaudeAppActivity.tolerance) >= taskActivity
    }

    /// The app writes its times a moment apart from Yardlet's.
    static let tolerance: TimeInterval = 2

    /// What a task's reading state does when its session goes onto or off the app's unread list.
    enum ReadingChange: Equatable {
        /// The session went onto the list: unless the person has the task in front of them, it is unread.
        case unread(marksUnread: Bool)
        /// The session left the list, read in the Claude app, and the task is still unread: it is read.
        case readElsewhere
        /// The session left the list and the task was read already.
        case forget
    }

    /// The change for a task the list made unread before (`mirrored`) or not. Reading the task in
    /// Yardlet while it stays on the list leaves it read.
    static func readingChange(
        _ activity: ClaudeAppActivity, mirrored: Bool, isShown: Bool, hasUnread: Bool
    ) -> ReadingChange? {
        guard let isUnread = activity.isUnread else { return nil }
        if isUnread { return mirrored ? nil : .unread(marksUnread: !isShown) }
        guard mirrored else { return nil }
        return hasUnread ? .readElsewhere : .forget
    }
}

/// Reads `ClaudeAppActivity` for every Claude app session, rereading only the session files whose
/// size or modification date changed since the last read. A value: each read hands back the reader
/// to keep for the next.
struct ClaudeAppActivityReader: Sendable {
    private struct Cached: Sendable {
        let modified: Date?
        let size: Int?
        let session: ClaudeDesktopSessionCatalog.Session?
    }

    private var files: [URL: Cached] = [:]

    /// The activity of each conversation the Claude app has open or runs, by lowercased CLI session
    /// ID. An archived session is left out; a conversation in several accounts' files is read
    /// from its most recently active one. `busy` are the conversations whose process says it runs a
    /// turn now (`ClaudeConversationCatalog.busySessionIDs`); `unread` the app's unread sessions by
    /// its own ID, nil when its list could not be read. A scheduled run is never unread here: Yardlet
    /// lists the runs apart from the tasks.
    mutating func read(root: URL, busy: Set<String>, unread: Set<String>?) -> [String: ClaudeAppActivity] {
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
                let session = (try? Data(contentsOf: file)).flatMap(ClaudeDesktopSessionCatalog.session(from:))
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
}

/// Hardened fork: what following the Claude app's row marks keeps between reads: the reader with the
/// files it read, the activity by conversation as last read, and the activity each task shows, kept
/// only while the Claude app's state is still the task's.
struct ClaudeAppActivityFollow {
    var reader = ClaudeAppActivityReader()
    var byConversation: [String: ClaudeAppActivity] = [:]
    var byTask: [UUID: ClaudeAppActivity] = [:]
    var unreadList = ClaudeAppUnreadList()
    var watch: Task<Void, Never>?
}
