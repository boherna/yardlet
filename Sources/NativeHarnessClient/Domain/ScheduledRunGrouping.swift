import Foundation

/// Hardened fork: the runs of a Claude app scheduled task (sessions whose file names a `scheduledTaskId`) are listed in
/// Scheduled tasks, one row per schedule, instead of a row each beside the person's own sessions.
enum ScheduledRunGrouping {
    /// One run as the Claude app records it.
    struct Run: Equatable, Sendable {
        let scheduledTaskID: String
        /// When the app made the run's session, which orders a schedule's runs.
        let createdAt: Date?
    }

    /// The Claude app's schedules as Yardlet holds their runs: what the Scheduled tasks list shows, grouped by project,
    /// and what the task list leaves out (`runTaskIDs`).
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

    /// The runs an earlier build nested under another run of their schedule, each back at the top level (nil): a run
    /// nested that way showed its schedule's earlier runs as its own agents. A run the person placed (`isLineageDetached`)
    /// or one nested under a task that is no run of its schedule keeps its place.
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

/// Hardened fork: the Claude app's scheduled tasks as Yardlet holds their runs (`ScheduledRunGrouping.schedules`).
struct ClaudeAppSchedules: Equatable, Sendable {
    struct Schedule: Equatable, Sendable, Identifiable {
        /// The app's `scheduledTaskId`.
        let id: String
        /// The tasks of its runs, latest first.
        var runTaskIDs: [UUID]
    }

    var schedules: [Schedule] = []

    /// Every run's task, which the task list leaves to the Scheduled tasks list.
    var runTaskIDs: Set<UUID> { Set(schedules.flatMap(\.runTaskIDs)) }
}
