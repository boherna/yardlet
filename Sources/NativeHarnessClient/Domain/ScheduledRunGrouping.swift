import Foundation

enum ScheduledRunGrouping {
    struct Run: Equatable, Sendable {
        let scheduledTaskID: String
        let createdAt: Date?
    }

    static func schedules(runs: [String: Run], sessions: [SessionRecord]) -> ClaudeAppSchedules {
        let byProvider = Dictionary(runs.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        var families: [String: [(task: SessionRecord, run: Run)]] = [:]
        for session in sessions where session.harness == .claudeCode {
            guard let provider = session.providerSessionID?.lowercased(), let run = byProvider[provider] else { continue }
            families[run.scheduledTaskID, default: []].append((session, run))
        }
        let schedules = families.map { id, members in
            ClaudeAppSchedules.Schedule(id: id, runTaskIDs: members.sorted { lhs, rhs in
                let left = lhs.run.createdAt ?? lhs.task.createdAt, right = rhs.run.createdAt ?? rhs.task.createdAt
                return left == right ? lhs.task.id.uuidString > rhs.task.id.uuidString : left > right
            }.map(\.task.id))
        }.sorted { $0.id < $1.id }
        return ClaudeAppSchedules(schedules: schedules)
    }

    static func unnesting(runs: [String: Run], sessions: [SessionRecord]) -> [UUID: UUID?] {
        let byProvider = Dictionary(runs.map { ($0.key.lowercased(), $0.value.scheduledTaskID) },
                                    uniquingKeysWith: { first, _ in first })
        func schedule(_ session: SessionRecord) -> String? {
            guard session.harness == .claudeCode, let provider = session.providerSessionID?.lowercased() else { return nil }
            return byProvider[provider]
        }
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [UUID: UUID?] = [:]
        for session in sessions where !session.isLineageDetached {
            guard let parentID = session.parentTaskID, let parent = byID[parentID],
                  let own = schedule(session), schedule(parent) == own else { continue }
            result[session.id] = .some(nil)
        }
        return result
    }
}

struct ClaudeAppSchedules: Equatable, Sendable {
    struct Schedule: Equatable, Sendable, Identifiable {
        let id: String
        var runTaskIDs: [UUID]
    }

    var schedules: [Schedule] = []

    var runTaskIDs: Set<UUID> { Set(schedules.flatMap(\.runTaskIDs)) }
}
