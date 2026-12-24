import Foundation

extension AppModel {
    static let claudeAppActivityInterval: Duration = .seconds(3)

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
            let activity = reader.read(root: root, configDirectory: config, busy: busy, unread: unread)
            return (reader, unreadList, activity)
        }.value
        guard !Task.isCancelled else { return }
        claudeAppActivity.reader = reader
        claudeAppActivity.unreadList = unreadList
        await followClaudeAppActivity(activity)
    }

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

    private func isInFrontOfPerson(_ id: UUID) -> Bool {
        guard applicationAttention?.isActive ?? true else { return false }
        return store.selectedSessionID == id || splits.focusedSessionID == id || splits.groupedSessionIDs.contains(id)
    }

    func readClaudeAppTaskInFront() async {
        guard let id = store.selectedSessionID, isInFrontOfPerson(id),
              store.sessions.first(where: { $0.id == id })?.hasUnreadUpdate == true,
              claudeAppMirroredUnread().contains(id) else { return }
        await store.markRead(id: id)
    }

    private static let claudeAppMirroredUnreadKey = "Yardlet.claudeAppActivity.mirroredUnread"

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
