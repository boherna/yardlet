import Foundation

extension AppModel {

    func mergeSubfolderProjectsIntoRepositoriesOnce(defaults: UserDefaults = .yardlet) async {
        let key = "Yardlet.hardened.repositoryProjectsMerged"
        guard !isVisualFixture, hasRestoredIndex, !defaults.bool(forKey: key) else { return }
        await mergeSubfolderProjectsIntoRepositories()
        defaults.set(true, forKey: key)
    }

    func mergeSubfolderProjectsIntoRepositories(
        repositoryRoot: (URL) -> URL? = { GitRepositoryRoot.of($0) }
    ) async {
        for project in projects.projects where !project.isHidden && !project.hasMultipleRoots {
            guard let repository = repositoryRoot(project.primaryRoot),
                  !Project.isSamePath(repository, project.primaryRoot),
                  !projects.isChatFolder(repository) else { continue }
            if let owner = projects.project(containingRoot: repository), owner.isHidden { continue }
            let target = projects.ensureProject(forRoot: repository)
            guard target.id != project.id else { continue }
            for session in store.sessions where projects.project(for: session)?.id == project.id {
                _ = await moveTask(session, to: target)
            }
            if !store.sessions.contains(where: { projects.project(for: $0)?.id == project.id }) {
                projects.delete(project.id)
            }
        }
    }

    func groupScheduledRunsFromTheClaudeApp() async {
        guard !isVisualFixture, store.sessions.contains(where: { $0.harness == .claudeCode && $0.providerSessionID != nil })
        else { return }
        let root = claudeDesktopSessionsRoot
        let runs = await Task.detached(priority: .utility) { () -> [String: ScheduledRunGrouping.Run] in
            var runs: [String: ScheduledRunGrouping.Run] = [:]
            for session in ClaudeDesktopSessionCatalog.sessions(in: root) {
                guard let schedule = session.scheduledTaskID else { continue }
                runs[session.cliSessionID] = ScheduledRunGrouping.Run(scheduledTaskID: schedule,
                                                                      createdAt: session.createdAt)
            }
            return runs
        }.value
        let unnested = ScheduledRunGrouping.unnesting(runs: runs, sessions: store.sessions)
        if !unnested.isEmpty { try? await store.setScheduledRunParents(unnested) }
        let schedules = ScheduledRunGrouping.schedules(runs: runs, sessions: store.sessions)
        if schedules != claudeAppSchedules { claudeAppSchedules = schedules }
    }
}
