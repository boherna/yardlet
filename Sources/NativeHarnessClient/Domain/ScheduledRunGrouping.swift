import Foundation

/// Hardened fork: the runs of a Claude app scheduled task (sessions whose file names a `scheduledTaskId`) are listed as
/// one row per schedule, its latest run, with the earlier runs folded under it, instead of a row each beside the
/// person's own sessions.
enum ScheduledRunGrouping {
    /// One run as the Claude app records it.
    struct Run: Equatable, Sendable {
        let scheduledTaskID: String
        /// When the app made the run's session; the latest run heads the family.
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
        return ClaudeAppSchedules(schedules: schedules, heads: heads(runs: runs, sessions: sessions))
    }

    /// The tasks that head a schedule's family as `sessions` stand: a run at the top level with another run of its
    /// schedule nested under it.
    static func heads(runs: [String: Run], sessions: [SessionRecord]) -> Set<UUID> {
        let byProvider = Dictionary(runs.map { ($0.key.lowercased(), $0.value.scheduledTaskID) },
                                    uniquingKeysWith: { first, _ in first })
        func schedule(_ session: SessionRecord) -> String? {
            guard session.harness == .claudeCode, let provider = session.providerSessionID?.lowercased() else { return nil }
            return byProvider[provider]
        }
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var heads = Set<UUID>()
        for session in sessions {
            guard let parentID = session.parentTaskID, let parent = byID[parentID], parent.parentTaskID == nil,
                  let own = schedule(session), schedule(parent) == own else { continue }
            heads.insert(parent.id)
        }
        return heads
    }

    /// Each Yardlet task's new place among its schedule's runs: nil for the latest run (top level), the latest run's
    /// task for every earlier one. Only Claude tasks whose provider session is a run (`runs`, by CLI session ID) are
    /// placed, and only when they are at the top level or already under another run of the same schedule: a run the
    /// person placed (`isLineageDetached`) or one another session started keeps its place. Tasks already where they
    /// belong are left out.
    static func parents(runs: [String: Run], sessions: [SessionRecord]) -> [UUID: UUID?] {
        guard !runs.isEmpty else { return [:] }
        let byProvider = Dictionary(runs.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        var families: [String: [(task: SessionRecord, run: Run)]] = [:]
        for session in sessions where session.harness == .claudeCode {
            guard let provider = session.providerSessionID?.lowercased(), let run = byProvider[provider] else { continue }
            families[run.scheduledTaskID, default: []].append((session, run))
        }
        var result: [UUID: UUID?] = [:]
        for runs in families.values {
            let ids = Set(runs.map(\.task.id))
            // Only runs at the top level or under another run of the schedule take part: one the person placed, or one
            // another session started (nested by its own lineage), keeps its place and never heads the family.
            let members = runs.filter { member in
                !member.task.isLineageDetached && member.task.parentTaskID.map(ids.contains) ?? true
            }
            // The latest run by when the app made it, else by when the task was made.
            guard let head = members.max(by: { lhs, rhs in
                let left = lhs.run.createdAt ?? lhs.task.createdAt, right = rhs.run.createdAt ?? rhs.task.createdAt
                return left == right ? lhs.task.id.uuidString < rhs.task.id.uuidString : left < right
            })?.task else { continue }
            for (task, _) in members {
                let wanted: UUID? = task.id == head.id ? nil : head.id
                if task.parentTaskID != wanted { result[task.id] = wanted }
            }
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
    /// The runs other runs of the same schedule are nested under, whose families start collapsed.
    var heads: Set<UUID> = []

    /// Every run's task, which the task list leaves to the Scheduled tasks list.
    var runTaskIDs: Set<UUID> { Set(schedules.flatMap(\.runTaskIDs)) }
}
