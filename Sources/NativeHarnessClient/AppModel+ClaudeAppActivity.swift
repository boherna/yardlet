import Foundation

/// Hardened fork: a task the Claude app runs shows the mark the Claude app's own list shows for it
/// (`ClaudeAppActivity`): the running dot while a turn runs there, the waiting mark while its last
/// turn asks the person something, and the unread dot while the app lists the session unread
/// (`ClaudeAppUnreadList`). The Claude app's files, its web storage and its processes'
/// registrations are only read.
extension AppModel {
    /// How often the Claude app's state is read again. Only changed files are reread.
    static let claudeAppActivityInterval: Duration = .seconds(3)

    /// Reads the Claude app's state now and then every `claudeAppActivityInterval`, until stopped.
    func startClaudeAppActivityWatch() {
        guard !isVisualFixture, claudeAppActivity.watch == nil else { return }
        claudeAppActivity.watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshClaudeAppActivity()
                try? await Task.sleep(for: Self.claudeAppActivityInterval)
            }
        }
    }

    /// One read of the Claude app's sessions, unread list and running processes, off the main
    /// thread, then the tasks whose conversation changed since the last read are brought in step.
    func refreshClaudeAppActivity() async {
        guard !isVisualFixture else { return }
        let connection = connections.defaultImportChoice(for: .claudeCode)?.connection
        let config = ClaudeSubagentTranscriptReader.configDirectory(connection: connection)
        let root = claudeDesktopSessionsRoot
        let unreadFolder = ClaudeAppUnreadList.defaultFolder()
        let follow = claudeAppActivity
        let (reader, unreadList, activity) = await Task.detached(priority: .utility) {
            var reader = follow.reader
            var unreadList = follow.unreadList
            let busy = ClaudeConversationCatalog.busySessionIDs(configDirectory: config)
            let unread = unreadList.read(folder: unreadFolder)
            let activity = reader.read(root: root, busy: busy, unread: unread)
            return (reader, unreadList, activity)
        }.value
        guard !Task.isCancelled else { return }
        claudeAppActivity.reader = reader
        claudeAppActivity.unreadList = unreadList
        await followClaudeAppActivity(activity)
    }

    /// Brings the tasks whose conversation's state changed in step with it. The work is in
    /// proportion to what changed: nothing when nothing did.
    func followClaudeAppActivity(_ activity: [String: ClaudeAppActivity]) async {
        let previous = claudeAppActivity.byConversation
        guard activity != previous else { return }
        claudeAppActivity.byConversation = activity
        let changed = Set(activity.keys).union(previous.keys).filter { activity[$0] != previous[$0] }
        var mirrored = claudeAppMirroredUnread()
        let before = mirrored
        let tasks = store.sessions.filter {
            $0.harness == .claudeCode && $0.providerSessionID.map { changed.contains($0.lowercased()) } == true
        }
        for task in tasks {
            let id = task.id
            let runsHere = handlesBySessionID[id] != nil || adaptersBySessionID[id] != nil
                || task.status == .running || task.status == .waitingForApproval
            let state = task.providerSessionID.flatMap { activity[$0.lowercased()] }
            let current = runsHere ? nil : state
            let describes = current?.describes(taskActivity: task.updatedAt) == true
            let shown = current.flatMap { $0.isWorking || describes ? $0 : nil }
            if claudeAppActivity.byTask[id] != shown {
                claudeAppActivity.byTask[id] = shown
                refreshAttentionDetail(for: id)
            }
            // A task Yardlet went on with is its own: the Claude app's list no longer speaks for it.
            guard let current, describes else {
                if state != nil, !runsHere { mirrored.remove(id) }
                continue
            }
            guard let change = ClaudeAppActivity.readingChange(
                current, mirrored: mirrored.contains(id), isShown: isInFrontOfPerson(id),
                hasUnread: task.hasUnreadUpdate) else { continue }
            switch change {
            case let .unread(marksUnread):
                mirrored.insert(id)
                if let ended = current.turnEndedAt { _ = try? await store.moveLastActivity(id: id, forwardTo: ended) }
                if marksUnread { await store.markUnread(id: id) }
            case .readElsewhere:
                mirrored.remove(id)
                await store.markRead(id: id)
            case .forget:
                mirrored.remove(id)
            }
        }
        if mirrored != before { saveClaudeAppMirroredUnread(mirrored) }
    }

    /// Adds the Claude app's state to a task's attention detail, unless Yardlet runs the task
    /// itself, which drops it until the Claude app works in the conversation again.
    func applyClaudeAppActivity(to detail: inout TaskAttentionDetail, of id: UUID) {
        guard let activity = claudeAppActivity.byTask[id] else { return }
        if handlesBySessionID[id] != nil || adaptersBySessionID[id] != nil {
            claudeAppActivity.byTask.removeValue(forKey: id)
            return
        }
        if activity.isWorking {
            detail.isRunningElsewhere = true
        } else if activity.waitsOnPerson, detail.idleRequest == nil {
            detail.idleRequest = .input
        }
    }

    /// The task is in front of the person: selected or in the split view shown.
    private func isInFrontOfPerson(_ id: UUID) -> Bool {
        store.selectedSessionID == id || splits.focusedSessionID == id || splits.groupedSessionIDs.contains(id)
    }

    private static let claudeAppMirroredUnreadKey = "Yardlet.claudeAppActivity.mirroredUnread"

    /// The tasks the Claude app's unread list made unread while their session is on it, so each is
    /// made unread once, a read in Yardlet stays read, and a read in the Claude app reads it here.
    /// Kept for the tasks in the index only.
    func claudeAppMirroredUnread() -> Set<UUID> {
        Set((preferences.stringArray(forKey: Self.claudeAppMirroredUnreadKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    private func saveClaudeAppMirroredUnread(_ ids: Set<UUID>) {
        let listed = Set(store.sessions.map(\.id))
        let kept = ids.filter(listed.contains)
        if kept.isEmpty {
            preferences.removeObject(forKey: Self.claudeAppMirroredUnreadKey)
        } else {
            preferences.set(kept.map(\.uuidString).sorted(), forKey: Self.claudeAppMirroredUnreadKey)
        }
    }
}
