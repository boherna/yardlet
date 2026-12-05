import Foundation
import YardletAgentTools

/// Hardened fork: a Claude Code `SendMessage` reaches only sessions whose CLI is running, and Yardlet starts a task's CLI
/// only for a turn, so a message to an idle Yardlet task comes back "No agent named … is reachable". Yardlet passes such
/// a message on itself: to the task in the sender's project that registers that name, through `send_message_to_task`'s
/// own path (its approvals, its refusals, and the turn it starts in an idle task), then tells the sender it went, so the
/// sender does not report it lost. Nothing is sent to a task that no project task names, or that two tasks name.
extension AppModel {
    /// Whether a `SendMessage` result is one of the CLI's refusals for a session that is not running: a name no running
    /// session registers (`{"success":false,"message":"No agent named '…' is reachable…"}`), or the address of a session
    /// whose process has ended (`"Failed to send to uds:/tmp/cc-socks/<pid>.sock: ENOENT…"`).
    static func isUnreachablePeerResult(_ output: String?) -> Bool {
        guard let data = output?.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              value["success"]?.boolValue == false,
              let message = value["message"]?.stringValue else { return false }
        return (message.hasPrefix("No agent named ") && message.contains(" is reachable"))
            || (message.hasPrefix("Failed to send to uds:") && (message.contains("ENOENT") || message.contains("ECONNREFUSED")))
    }

    /// The process a session's address names: `uds:<folder>/<pid>.sock`, the socket the CLI listens on; nil for a name.
    static func processID(inPeerAddress address: String) -> Int32? {
        guard address.hasPrefix("uds:"), address.hasSuffix(".sock") else { return nil }
        let file = address.split(separator: "/").last.map(String.init) ?? ""
        return Int32(file.dropLast(".sock".count)).flatMap { $0 > 1 ? $0 : nil }
    }

    /// The task in `sender`'s project, other than `sender`, that `name` reaches: the one whose Claude session
    /// registers that name (`ClaudeLaunchOption.launchSessionName`), or, for a session's address, the task whose CLI
    /// Yardlet started with that process (`TaskProcessRegistry.owner(ofProcess:)`). Nil for none, for two tasks of
    /// that name, for another project's task, or for a sender in no project.
    func peerMessageTarget(named name: String, from sender: SessionRecord,
                           processOwner: (Int32) -> TaskResourceOwner? = { TaskProcessRegistry.shared.owner(ofProcess: $0) })
        -> SessionRecord? {
        guard let projectID = project(for: sender)?.id else { return nil }
        if let processID = Self.processID(inPeerAddress: name) {
            guard case let .task(id)? = processOwner(processID), id != sender.id,
                  let task = store.sessions.first(where: { $0.id == id }), project(for: task)?.id == projectID
            else { return nil }
            return task
        }
        guard let wanted = ClaudeLaunchOption.launchSessionName(name)?.lowercased() else { return nil }
        let matches = store.sessions.filter { task in
            task.id != sender.id && project(for: task)?.id == projectID
                && ClaudeLaunchOption.launchSessionName(task.title)?.lowercased() == wanted
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// The name a session's address went by in `transcript`, the sender's own Claude conversation: the latest message
    /// that came from it (`<cross-session-message from="uds:…" from-name="…">`), as the raw lines of its file hold it.
    nonisolated static func peerName(forAddress address: String, inTranscript transcript: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: address)
        let pattern = #"from=\\?""# + escaped + #"\\?" from-name=\\?"([^"\\]{1,200})\\?""#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(transcript.startIndex..., in: transcript)
        guard let match = expression.matches(in: transcript, range: range).last,
              let name = Range(match.range(at: 1), in: transcript) else { return nil }
        return String(transcript[name])
    }

    /// The task a `SendMessage` named (`peerMessageTarget`); for a session's address that no process Yardlet knows
    /// of now names, as after Yardlet restarts, the name that address went by in the sender's own conversation, read
    /// from the end of its file (`peerName(forAddress:inTranscript:)`).
    func resolvePeerMessageTarget(_ peer: HarnessPeerMessage, from sender: SessionRecord) async -> SessionRecord? {
        if let target = peerMessageTarget(named: peer.to, from: sender) { return target }
        guard Self.processID(inPeerAddress: peer.to) != nil, let session = sender.providerSessionID else { return nil }
        let config = ClaudeSubagentTranscriptReader.configDirectory(connection: sender.connection,
                                                                     workspaceURL: sender.workspaceURL)
        guard let file = ClaudeConversationCatalog.transcriptURL(sessionID: session, workspace: sender.workspaceURL,
                                                                 configDirectory: config) else { return nil }
        let address = peer.to
        let name = await Task.detached(priority: .utility) { () -> String? in
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: size > Self.peerNameReadLimit ? size - Self.peerNameReadLimit : 0)
            guard let data = try? handle.readToEnd() else { return nil }
            return Self.peerName(forAddress: address, inTranscript: String(decoding: data, as: UTF8.self))
        }.value
        return name.flatMap { peerMessageTarget(named: $0, from: sender) }
    }

    /// How much of the end of a conversation file is read for an address's name.
    nonisolated static let peerNameReadLimit: UInt64 = 8 * 1_048_576

    /// Passes on a `SendMessage` the CLI could not deliver (`isUnreachablePeerResult`) from a turn of `senderID` now
    /// running, once per call.
    func relayUnreachablePeerMessage(_ activity: HarnessActivity, from senderID: UUID) {
        guard let peer = activity.peerMessage, Self.isUnreachablePeerResult(activity.output),
              let sender = store.sessions.first(where: { $0.id == senderID }),
              sender.status == .running || sender.status == .waitingForApproval,
              sessionTools.relayedPeerMessages.insert(activity.id).inserted else { return }
        Task { [weak self] in
            guard let self, let target = await resolvePeerMessageTarget(peer, from: sender) else { return }
            let result = await callSessionTool(
                named: SessionToolCatalog.sendMessageToTask,
                arguments: .object(["task_id": .string(target.id.uuidString), "message": .string(peer.message)]),
                callerID: senderID)
            let note = result.isError
                ? "Your SendMessage to “\(peer.to)” (\(target.title)) did not reach it, because that task was not "
                    + "running. Yardlet tried to pass it on as a Yardlet task message and could not: \(result.text)"
                : "Your SendMessage to “\(peer.to)” (\(target.title)) did not reach it, because that task was not "
                    + "running. Yardlet passed the same message on to it as a Yardlet task message, which starts it, so "
                    + "it was delivered: do not send it again or report it lost. Its answer comes as a message from that "
                    + "task."
            let message = TaskMessage(senderID: TaskMessage.yardletSenderID, senderName: "Yardlet", body: note)
            _ = await deliverTaskMessage(message, to: sender)
        }
    }
}
