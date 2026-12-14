import Foundation
import YardletAgentTools

extension AppModel {
    static func isUnreachablePeerResult(_ output: String?) -> Bool {
        guard let data = output?.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              value["success"]?.boolValue == false,
              let message = value["message"]?.stringValue else { return false }
        return (message.hasPrefix("No agent named ") && message.contains(" is reachable"))
            || (message.hasPrefix("Failed to send to uds:") && (message.contains("ENOENT") || message.contains("ECONNREFUSED")))
    }

    static func processID(inPeerAddress address: String) -> Int32? {
        guard address.hasPrefix("uds:"), address.hasSuffix(".sock") else { return nil }
        let file = address.split(separator: "/").last.map(String.init) ?? ""
        return Int32(file.dropLast(".sock".count)).flatMap { $0 > 1 ? $0 : nil }
    }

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

    nonisolated static func peerName(forAddress address: String, inTranscript transcript: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: address)
        let pattern = #"from=\\?""# + escaped + #"\\?" from-name=\\?"([^"\\]{1,200})\\?""#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(transcript.startIndex..., in: transcript)
        guard let match = expression.matches(in: transcript, range: range).last,
              let name = Range(match.range(at: 1), in: transcript) else { return nil }
        return String(transcript[name])
    }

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

    nonisolated static let peerNameReadLimit: UInt64 = 8 * 1_048_576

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
